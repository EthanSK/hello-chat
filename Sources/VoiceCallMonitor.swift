// Observe real native call controls and metadata-only saved call boundaries.
// This observer sends no shortcuts, starts no server and never ends a call.
import AppKit
import ApplicationServices
import Foundation
import SQLite3
import CodexVoiceChangeDetector

typealias VoiceTimeline = CodexVoiceChangeDetector.VoiceTimeline

// Chat selection stays in the host. The detector reads only session boundaries.
extension VoiceTimeline {
    enum RecentChat: Equatable { case thread(UUID), none, unknown }

    // "Last known Voice chat" means the most recently started saved local call.
    // Use the same ledger even after H Chat or Codex restarts. Its catalogue
    // excludes missing chats, and ordinary chat activity never changes the order.
    static func mostRecentChat(database: URL) -> RecentChat {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else { if let db { sqlite3_close(db) }; return .unknown }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT l.thread_id, MAX(json_extract(l.payload_json, '$.occurredAtMs')) AS started
            FROM thread_timeline_ledger l
            JOIN local_thread_catalog c ON c.host_id = l.host_id AND c.thread_id = l.thread_id
            WHERE l.host_id = 'local' AND c.missing_candidate = 0
              AND l.record_id LIKE 'session:%:started' AND json_valid(l.payload_json)
              AND json_extract(l.payload_json, '$.type') = 'session-started'
              AND json_type(l.payload_json, '$.occurredAtMs') = 'integer'
            GROUP BY l.thread_id ORDER BY started DESC LIMIT 2
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return .unknown }
        defer { sqlite3_finalize(statement) }
        let first = sqlite3_step(statement)
        if first == SQLITE_DONE { return .none }
        guard first == SQLITE_ROW, let raw = sqlite3_column_text(statement, 0),
              let id = UUID(uuidString: String(cString: raw)) else { return .unknown }
        let started = sqlite3_column_int64(statement, 1)
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return .thread(id)
        case SQLITE_ROW: return sqlite3_column_int64(statement, 1) == started ? .unknown : .thread(id)
        default: return .unknown
        }
    }

    // Verify the same session's End even if a replacement has since started.
    static func hasEnded(database: URL, thread: UUID, session: UUID, since: Date) -> Bool? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else { if let db { sqlite3_close(db) }; return nil }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT 1 FROM thread_timeline_ledger
            WHERE host_id = 'local' AND lower(thread_id) = ? AND json_valid(payload_json)
              AND lower(json_extract(payload_json, '$.sessionId')) = ?
              AND json_extract(payload_json, '$.type') = 'session-ended'
              AND json_extract(payload_json, '$.occurredAtMs') >= ?
            LIMIT 1
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, thread.uuidString.lowercased(), -1, transient)
        sqlite3_bind_text(statement, 2, session.uuidString.lowercased(), -1, transient)
        sqlite3_bind_double(statement, 3, since.timeIntervalSince1970 * 1000)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: return nil
        }
    }
}

@MainActor final class VoiceCallMonitor {
    // An unknown guard alone cannot explain a failed native read. Preserve only
    // the collector's numeric/error evidence, never chat labels or speech. — GPT-6.1 Sol
    nonisolated static func recordIncompleteRead(_ state: VoiceSnapshot, readAudio: Bool,
                                                diagnostics: Diagnostics = .shared) {
        guard !state.controlsComplete else { return }
        diagnostics.record("voice.controls.incomplete", numbers: [
            "codex_pid": Double(state.pid ?? 0), "scan_nodes": Double(state.scanNodes),
            "scan_timeouts": Double(state.scanTimeouts), "scan_depth": Double(state.scanDepth)
        ], info: ["failure": state.scanFailure, "accessibility_allowed": String(state.accessibilityAllowed),
                  "application_ready": String(state.applicationReady),
                  "application_has_window": String(state.applicationHasWindow), "read_audio": String(readAudio)])
    }

    var onChange: ((VoiceCallObservation) -> Void)?
    var onSessionStarted: ((Date) -> Void)?
    var onMetadataChanged: (() -> Void)?
    var observesAudioState = false { didSet { if oldValue != observesAudioState { refresh() } } }
    private var lastSessionStart: Int64?
    private var tracker = VoiceCallTracker()
    private var started = false
    private var generation = UUID()
    private var refreshTask: Task<Void, Never>?
    private var refreshAgain = false
    typealias ReadEvidence = (VoiceCallRead, pid_t?, [AXUIElement], TimeInterval, [AXUIElement])
    private let readEvidence: ((URL, Bool) async -> ReadEvidence)?
    private var admissionReads: [(TimeInterval, CheckedContinuation<Void, Never>)] = []
    private lazy var events = VoiceChangeEvents(database: database, launchDate: { VoiceBridge.currentApplication()?.launchDate }) {
        [weak self] _ in self?.refresh()
    }
    private let database: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         read: ((URL, Bool) async -> ReadEvidence)? = nil) {
        database = VoiceTimeline.databaseURL(home: home)
        readEvidence = read
    }

    func start() {
        guard !started else { refresh(); return }
        started = true; generation = UUID(); tracker = VoiceCallTracker()
        // An injected collector owns its trigger as well as its data. Do not
        // connect inert fixtures to live app or database notifications.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        if readEvidence == nil {
            events.onMetadataChanged = { [weak self] in self?.onMetadataChanged?() }
            events.start()
        }
        refresh()
    }

    func stop() {
        started = false; generation = UUID(); refreshAgain = false
        refreshTask?.cancel(); refreshTask = nil
        let waiting = admissionReads; admissionReads.removeAll()
        for (_, continuation) in waiting { continuation.resume() }
        events.stop()
    }

    // Notification prepare must not reject solely on an older cached unknown.
    // Join this existing observer's next fresh settled publication, including its
    // existing two-negative-read rule. No new observer, timer or assumed idle.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func refreshForAdmission() async {
        guard started else { return }
        await withCheckedContinuation { continuation in
            admissionReads.append((ProcessInfo.processInfo.systemUptime, continuation))
            refresh()
        }
    }

    // Native notifications coalesce behind one background read. There is no
    // extra delay in Start/End and no full-tree polling loop while idle.
    func refresh() {
        guard started else { return }
        if refreshTask != nil { refreshAgain = true; return }
        let generation = self.generation
        refreshTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.refreshAgain = false
                let database = self.database, readAudio = self.observesAudioState
                let evidence: ReadEvidence
                if let readEvidence { evidence = await readEvidence(database, readAudio) }
                else { evidence = await Task.detached(priority: .utility) {
                    let observedAt = ProcessInfo.processInfo.systemUptime
                    let absent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
                        .filter { !$0.isTerminated }.isEmpty
                    // Bound saved boundaries by the same verified process as
                    // the native controls. An unresolved process or launch is
                    // unknown evidence, never "no sessions since now".
                    let app = VoiceBridge.currentApplication()
                    let previousLedger = readAudio ? app?.launchDate.flatMap { VoiceTimeline.sessions(database: database, since: $0) } : nil
                    var callElements: [AXUIElement] = []
                    var audioElements: [AXUIElement] = []
                    let state = VoiceBridge.snapshot(requireEnd: true, readCallAudioState: readAudio,
                        observeCallElements: { callElements = $0 }, observeAudioElements: { audioElements = $0 })
                    Self.recordIncompleteRead(state, readAudio: readAudio)
                    let launch = state.pid != nil && app?.processIdentifier == state.pid ? app?.launchDate : nil
                    let ledger = launch.flatMap { VoiceTimeline.sessions(database: database, since: $0) }
                    let sameCall = readAudio && ledger?.active.count == 1 && previousLedger?.active == ledger?.active
                    let native = state.endControlAvailable || state.microphone != nil
                    let composer = !native && readAudio && state.controlsComplete
                        ? Self.liveComposer(audioElements, deadline: observedAt + 2) : false
                    let read = VoiceCallRead(controlsPresent: native || composer == true,
                        controlsComplete: state.controlsComplete && composer != nil, applicationAbsent: absent, process: state.pid,
                        ledger: ledger, ledgerResolved: launch != nil, accessibilityAllowed: state.accessibilityAllowed,
                        identityEligible: native,
                        microphoneMuted: sameCall ? state.microphone.map { $0 == .muted } : nil,
                        outputSilenced: sameCall ? state.outputMuted : nil)
                    return (read, state.pid, callElements, observedAt, audioElements)
                }.value }
                guard !Task.isCancelled, self.started, self.generation == generation else { break }
                if let started = evidence.0.ledger?.startedAtMilliseconds.values.max(), started != self.lastSessionStart {
                    self.lastSessionStart = started
                    self.onSessionStarted?(Date(timeIntervalSince1970: Double(started) / 1_000))
                }
                let result = self.tracker.observe(evidence.0)
                // Publish known call ownership before remote registration can suspend.
                // Found by GPT-6.2 Astra; fixed by GPT-6.1 Sol. — GPT-6.1 Sol
                for var observation in result.observations {
                    observation.observedAt = evidence.3
                    self.onChange?(observation)
                }
                if !result.readAgain {
                    let ready = self.admissionReads.filter { $0.0 <= evidence.3 }
                    self.admissionReads.removeAll { $0.0 <= evidence.3 }
                    for (_, continuation) in ready { continuation.resume() }
                }
                self.refreshAgain = self.refreshAgain || result.readAgain
                guard !Task.isCancelled, self.started, self.generation == generation else { break }
                if self.readEvidence == nil {
                    await self.events.bind(pid: evidence.1, callElements: evidence.2, audioElements: evidence.4,
                                           observesAudioState: readAudio)
                    guard !Task.isCancelled, self.started, self.generation == generation else { break }
                }
            } while self.refreshAgain && !Task.isCancelled && self.started
            if self.generation == generation { self.refreshTask = nil }
        }
    }

    // When audio observation is enabled, a missing End discards both mute
    // states. Steer can occupy that slot. Reuse the two scoped controls from
    // this read without granting a new command or mute-state permission.
    nonisolated static func liveComposer(_ audio: [AXUIElement], deadline: Double,
                                         environment e: VoiceBridge.ControlReadEnvironment = .init()) -> Bool? {
        guard audio.count == 2 else { return false }
        var failed = false
        func field(_ key: String, _ node: AXUIElement) -> CFTypeRef? {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { failed = true; return nil }
            e.timeout(node, Float(min(0.04, remaining)))
            let (status, value) = e.attribute(key, node)
            if status == .success { return value }
            if status != .attributeUnsupported && status != .noValue { failed = true }
            return nil
        }
        guard let parent = field(kAXParentAttribute, audio[0]),
              CFGetTypeID(parent) == AXUIElementGetTypeID(),
              let other = field(kAXParentAttribute, audio[1]) else { return nil }
        let group = parent as! AXUIElement
        guard CFEqual(parent, other), field(kAXRoleAttribute, group) as? String == kAXGroupRole,
              let children = field(kAXChildrenAttribute, group) as? [AXUIElement],
              children.count <= 32, audio.allSatisfy({ key in children.contains { CFEqual($0, key) } }) else { return nil }
        var actions: [String] = [], hasEditor = false
        for child in children {
            guard let role = field(kAXRoleAttribute, child) as? String else { return nil }
            if role == kAXTextAreaRole { hasEditor = true }
            guard role == kAXButtonRole else { continue }
            let title = field(kAXTitleAttribute, child) as? String ?? ""
            let label = title.isEmpty ? field(kAXDescriptionAttribute, child) as? String ?? "" : title
            if label.lowercased().contains("voice chat") { return false }
            if field(kAXEnabledAttribute, child) as? Bool == true,
               field("AXHidden", child) as? Bool != true { actions.append(label) }
        }
        return failed ? nil : VoiceComposer.isLive(buttons: actions, hasEditor: hasEditor)
    }

    var eventSourceCounts: (workspace: Int, controls: Int, files: Int) {
        events.eventSourceCounts
    }
}

// A fresh unique call identity can survive Electron replacing its AX nodes on activation.
// It is supplementary evidence for an already identified native End, never proof from input IO. — GPT-6.1 Sol
enum VoiceCallMembership {
    // Finding 7: the identity of the one active Voice call in the current Codex process, as the
    // saved ledger's thread:session key plus the process id, or nil when it can't be identified
    // (no app, no ledger, zero or several active saved calls). Reads the same saved ledger as
    // validator() below; it adds no polling. A spoken End's first step binds this value, and each
    // later count of that phrase must read the same value before it may act. Only compared with
    // itself, so it needs no VoicePeerCall normalisation (this file is also built without that
    // type in the pure test recipes). — Claude Opus 5.5
    static func identity() -> String? {
        guard let app = VoiceBridge.currentApplication(), let launched = app.launchDate,
              let active = VoiceTimeline.sessions(database: VoiceTimeline.databaseURL(), since: launched)?.startedAtMilliseconds,
              active.count == 1, let id = active.keys.first else { return nil }
        return id + ":\(app.processIdentifier)"
    }
    static func validator() -> (() -> Bool)? {
        guard let app = VoiceBridge.currentApplication(), let launched = app.launchDate,
              let expected = VoiceTimeline.sessions(database: VoiceTimeline.databaseURL(), since: launched)?.startedAtMilliseconds,
              expected.count == 1 else { return nil }
        let pid = app.processIdentifier
        return {
            guard let current = VoiceBridge.currentApplication(), current.processIdentifier == pid,
                  current.launchDate == launched else { return false }
            return VoiceTimeline.sessions(database: VoiceTimeline.databaseURL(), since: launched)?.startedAtMilliseconds == expected
        }
    }
}
