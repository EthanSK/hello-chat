// ================================================================
// **MOVED FROM — MOVE HISTORY**
// 2026-12-16 • VoiceCallMonitor.swift
// Extraction of existing workspace, AX and file observers. Each client now
// owns its own subscription and receives hints independently of call policy.
// ================================================================
import AppKit
import ApplicationServices

/// A change is a reason to re-read live controls. No event proves a call.
@MainActor public final class VoiceChangeEvents {
    public enum Change { case workspace, controls, sessions }
    private let launchDate: () -> Date?
    private let notify: (Change) -> Void
    public var onMetadataChanged: (() -> Void)?
    private var started = false
    private var generation = UUID()
    private var previousSessions: Set<String>?
    private static var callbacks: [ObjectIdentifier: () -> Void] = [:]
    private var metadataTask: Task<Void, Never>?
    private var metadataAgain = false
    private var workspace: [NSObjectProtocol] = []
    private var observer: AXObserver?
    private var observedPID: pid_t?
    private var registrations: [(AXUIElement, CFString)] = []
    private var fileSources: [String: DispatchSourceFileSystemObject] = [:]
    private let fileQueue = DispatchQueue(label: "CodexVoiceChangeDetector.files", qos: .utility)
    private let database: URL

    public init(database: URL = VoiceTimeline.databaseURL(),
                launchDate: @escaping () -> Date?,
                notify: @escaping (Change) -> Void) {
        self.database = database
        self.launchDate = launchDate
        self.notify = notify
    }

    public func start() {
        guard !started else { return }
        started = true
        let epoch = generation
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didWakeNotification] {
            workspace.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.bundleIdentifier != "com.openai.codex" { return }
                Task { @MainActor [weak self] in
                    guard let self, self.started, self.generation == epoch else { return }
                    self.installFileObservers()
                    self.notify(.workspace)
                }
            })
        }
        installFileObservers()
        metadataChanged()
    }

    public func stop() {
        started = false
        generation = UUID()
        previousSessions = nil
        metadataTask?.cancel(); metadataTask = nil; metadataAgain = false
        for token in workspace { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspace.removeAll(); removeAccessibilityObserver()
        for source in fileSources.values { source.cancel() }
        fileSources.removeAll()
    }

    public var eventSourceCounts: (workspace: Int, controls: Int, files: Int) {
        (workspace.count, registrations.count, fileSources.count)
    }

    private func metadataChanged() {
        guard started else { return }
        if metadataTask != nil { metadataAgain = true; return }
        let generation = self.generation
        metadataTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.metadataAgain = false
                let database = self.database, launchDate = self.launchDate
                let value = await Task.detached(priority: .utility) {
                    guard let launched = launchDate() else { return Optional<Set<String>>.none }
                    return VoiceTimeline.activeSessions(database: database, since: launched)
                }.value
                guard !Task.isCancelled, self.started, self.generation == generation else { break }
                // Most SQLite writes are unrelated to call boundaries. They
                // must not cause repeated AX scans of a busy conversation.
                if let value, value != self.previousSessions {
                    self.previousSessions = value
                    self.notify(.sessions)
                }
                self.onMetadataChanged?()
            } while self.metadataAgain && !Task.isCancelled && self.started
            if self.generation == generation { self.metadataTask = nil }
        }
    }

    /// Supply the elements from the latest read. Serialize calls within one subscription.
    public func bind(pid: pid_t?, callElements: [AXUIElement], audioElements: [AXUIElement] = [],
                     observesAudioState: Bool = false) async {
        guard started else { return }
        installFileObservers()
        guard let pid, AXIsProcessTrusted() else { removeAccessibilityObserver(); return }
        if observedPID != pid {
            removeAccessibilityObserver()
            var created: AXObserver?
            // The callback may arrive after stop. Never dereference an unretained client.
            guard AXObserverCreate(pid, { source, _, _, _ in
                Task { @MainActor in VoiceChangeEvents.callbacks[ObjectIdentifier(source)]?() }
            }, &created) == .success, let created else { return }
            Self.callbacks[ObjectIdentifier(created)] = { [weak self] in self?.notify(.controls) }
            observer = created; observedPID = pid
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        }
        guard let observer else { return }
        // The existing refresh task serializes rebinding, but remote AX work must
        // not stall speech frames or UI. A stopped/replaced observer sheds only its
        // own late registrations. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        let previous = registrations, expectedGeneration = generation
        registrations.removeAll()
        let entries = await VoiceObserverRegistration().replace(observer: observer, pid: pid,
            previous: previous, call: callElements, audio: audioElements, readAudio: observesAudioState,
            context: Unmanaged.passUnretained(observer).toOpaque())
        guard started, generation == expectedGeneration, observedPID == pid,
              self.observer.map({ CFEqual($0, observer) }) == true else {
            await Task.detached(priority: .utility) {
                for (element, name) in entries { AXObserverRemoveNotification(observer, element, name) }
            }.value
            return
        }
        registrations = entries
    }

    private func removeAccessibilityObserver() {
        if let observer {
            Self.callbacks[ObjectIdentifier(observer)] = nil
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            let retiring = registrations
            // Detach the run-loop callback synchronously; only this retired observer's
            // remote removals continue off-main. — GPT-6.1 Sol
            Task { await VoiceObserverRegistration().retire(observer: observer, entries: retiring) }
        }
        registrations.removeAll(); observer = nil; observedPID = nil
    }

    private func installFileObservers() {
        let paths = [database.deletingLastPathComponent().path, database.path, database.path + "-wal"]
        for path in paths where fileSources[path] == nil {
            let descriptor = open(path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: fileQueue)
            let epoch = generation
            source.setEventHandler { [weak self, weak source] in
                let replaced = source?.data.contains(.rename) == true || source?.data.contains(.delete) == true || source?.data.contains(.revoke) == true
                Task { @MainActor [weak self] in
                    guard let self, self.started, self.generation == epoch,
                          let source, self.fileSources[path] === source else { return }
                    if replaced { self.fileSources.removeValue(forKey: path)?.cancel() }
                    self.installFileObservers()
                    self.metadataChanged()
                }
            }
            source.setCancelHandler { close(descriptor) }
            fileSources[path] = source; source.resume()
        }
    }
}
