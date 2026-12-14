// H Chat's exact-chat speed action uses Codex's native composer menu without
// typing, sending messages or changing model/reasoning. Optional Voice-chat
// reuse shares the same retained surface/ownership checks for its one Start
// button press, separate from speed selection. — GPT-6.1 Sol
import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import SQLite3

enum CodexChatSpeed {
    typealias Speed = CodexSpeed
    struct Selection: Equatable {
        let model: String
        let speed: Speed
        let draft: String
    }
    struct Result: Codable {
        let status: String
        let thread: UUID?
        let speed: Speed?
        let model: String?
        var error: String? = nil
        var succeeded: Bool { ["observed", "unchanged", "confirmed"].contains(status) }
        var message: String {
            if succeeded, let speed { return "\(speed.rawValue) selected for the next turn." }
            if status == "inactive" { return "Codex Voice is off." }
            if status == "changed" { return "The Voice call changed. Try again in the current call." }
            switch status {
            case "ambiguousChat": return "The Voice chat needs a unique title in Codex."
            case "multiplePanes": return "Open the Voice chat in one Codex pane, then try again."
            case "busy": return "Another Codex settings action is running. Try again when it finishes."
            case "unsupported": return "That speed isn’t available for this model."
            case "interrupted": return "Stopped because the Codex selection changed."
            case "defaultsUnconfirmed": return "Couldn’t restore the previous new-chat defaults."
            case "modelBarUnavailable": return "Install or open the latest Model Bar, then try again."
            // Startup after a settled click found a non-Standard speed: Ethan (or
            // something he ran) already chose one, so the setup left it alone.
            case "manualSpeedKept": return "Kept the speed already chosen for this Voice chat."
            default: return "Codex didn’t confirm the speed. Try again after the Voice chat loads."
            }
        }
    }
    protocol Picker {
        func read() throws -> Selection
        func select(_ speed: Speed) throws
        func finish() throws
    }
    enum Failure: String, Error {
        case unavailable, ambiguousChat, wrongChat, multiplePanes, busy, unsupported, interrupted, unconfirmed
    }

    static func physicalInputCounters() -> [UInt32] { NativePicker.inputCounters() }

    // Names for the physicalInputCounters() slots, in the same order as
    // NativePicker.inputCounters(): keyDown first, then the three mouse-down kinds.
    static let physicalInputNames = ["key", "left_mouse", "right_mouse", "other_mouse"]

    // BUG FIX (2026-12-03, Ethan: new Voice chats never reached Ultrafast).
    // The "physical" counters read .hidSystemState, and H Chat's own global Start
    // shortcut is posted at .cghidEventTap. A Mac Mini probe proved one such
    // synthetic keyDown raises the hidSystemState keyDown counter by exactly 1,
    // while postToPid and idle leave it unchanged. Model Bar's after-launch setup
    // compared against the pre-shortcut reading, so every voice-started call
    // cancelled itself as "physical-input-changed" before requesting Ultrafast.
    // This returns the baseline that includes exactly that one own keyDown.
    // Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
    // Genuine extra key presses or any mouse click still differ from it, so
    // real user interaction keeps cancelling the setup.
    static func includingOwnKeyDown(_ counters: [UInt32]) -> [UInt32] {
        guard let keyDowns = counters.first else { return counters }
        var adjusted = counters
        adjusted[0] = keyDowns &+ 1   // UInt32 counters can wrap; never trap.
        return adjusted
    }

    // Fixed diagnostic labels for which counters moved, e.g. "key" or
    // "key,left_mouse". No key codes or content are ever recorded.
    static func changedInputs(from baseline: [UInt32], to current: [UInt32]) -> String {
        guard baseline.count == current.count else { return "shape" }
        let names = zip(baseline, current).enumerated().compactMap { index, pair in
            pair.0 == pair.1 ? nil : (index < physicalInputNames.count ? physicalInputNames[index] : "input\(index)")
        }
        return names.isEmpty ? "none" : names.joined(separator: ",")
    }

    // Shared read-only native sidebar proof for Ethan's Show chat. No menu,
    // shortcut, focus or call action is performed by either reader. — GPT-6.1 Sol
    static func pinnedChatTitles(pid: Int32, launched: Date, input: [UInt32], deadline: TimeInterval,
                                 catalogueTitles: Set<String>? = nil) throws -> Set<String> {
        try NativePicker.pinnedChatTitles(pid: pid, launched: launched, input: input, deadline: deadline, catalogueTitles: catalogueTitles)
    }
    // A current Pinned row must name exactly one complete catalogue title.
    // Control labels and unreadable/ambiguous rows cannot become partial search results. — GPT-6.1 Sol
    static func pinnedTitle(labels: [String], catalogueTitles: Set<String>) -> String? {
        let names = Set(labels).intersection(catalogueTitles)
        return names.count == 1 ? names.first : nil
    }
    static func confirmsShownChat(thread: UUID, title: String, pid: Int32, launched: Date, input: [UInt32]) -> Bool {
        (try? NativePicker.confirmsShownChat(thread: thread, title: title, pid: pid, launched: launched, input: input)) == true
    }

    // Only Show Voice uses this post-navigation action. A successful AXPress is
    // a request, never proof of the final scroll position. — GPT-6.3 Astra
    enum ScrollRequest: String { case skipped, attempted, sent }
    static func requestLatest(thread: UUID, pid: Int32, launched: Date, input: [UInt32],
                              stillCurrent: () -> Bool) -> ScrollRequest {
        guard let title = try? uniqueTitle(thread: thread, database: VoiceTimeline.databaseURL()) else { return .skipped }
        return (try? NativePicker.scrollToLatest(thread: thread, title: title, pid: pid, launched: launched,
                                                input: input, stillCurrent: stillCurrent)) ?? .skipped
    }

    static func perform(thread: UUID, speed: Speed?, picker: Picker) -> Result {
        var selected: Selection?
        do {
            let before = try picker.read()
            selected = before
            if let speed, before.speed != speed {
                try picker.select(speed)
                let after = try picker.read()
                guard after.model == before.model, after.draft == before.draft, after.speed == speed
                else { throw Failure.unconfirmed }
                selected = after
            }
            try picker.finish()
            return Result(status: speed == nil ? "observed" : (before.speed == speed ? "unchanged" : "confirmed"),
                          thread: thread, speed: selected?.speed, model: selected?.model)
        } catch {
            try? picker.finish()
            return Result(status: (error as? Failure)?.rawValue ?? "unconfirmed", thread: thread,
                          speed: nil, model: nil, error: String(describing: error))
        }
    }

    static func perform(thread: UUID, speed: Speed?, expectedCall: VoicePeerCall? = nil) -> Result {
        do {
            try FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let lock = open(AppPaths.support.appendingPathComponent("codex-chat-speed.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard lock >= 0 else { throw Failure.unavailable }
            defer { close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
            defer { flock(lock, LOCK_UN) }
            return perform(thread: thread, speed: speed, picker: try NativePicker(thread: thread, expectedCall: expectedCall))
        }
        catch { return Result(status: (error as? Failure)?.rawValue ?? "unavailable", thread: thread, speed: nil, model: nil) }
    }

    // The menu, Settings and native Shortcuts all enter here. The shared Model Bar
    // flow owns exact-chat navigation; opening here too caused a second navigation.
    // Unknown evidence must not be reported as a proved call replacement.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    @MainActor static func currentVoice(
        available: @MainActor () -> Bool = { ModelBarVoiceSpeed.Environment().available() },
        resolve: () async -> VoicePeerReceipt = { await Task.detached { VoicePeerControl.localStatus() }.value },
        apply: (VoicePeerCall) async -> Result = { call in
            // Keep the button/menu/Shortcuts route on the same draft-free operation
            // as spoken speed. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            await ModelBarVoiceSpeed.perform(call: call, modelPolicy: .preserve)
        }
    ) async -> Result {
        let before = await resolve()
        guard before.status == .active, let call = before.call else {
            return Result(status: before.status == .inactive ? "inactive" : "unavailable", thread: nil, speed: nil, model: nil)
        }
        // The shared button path needs the same dependency preflight as spoken speed.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        guard available() else { return Result(status: "modelBarUnavailable", thread: call.thread, speed: nil, model: nil) }
        let beforeApply = await resolve()
        guard !Task.isCancelled else {
            return Result(status: "interrupted", thread: call.thread, speed: nil, model: nil)
        }
        if let failure = ownershipFailure(beforeApply, expected: call) {
            return Result(status: failure, thread: call.thread, speed: nil, model: nil)
        }
        let result = await apply(call)
        let after = await resolve()
        guard !Task.isCancelled else {
            return Result(status: "interrupted", thread: call.thread, speed: nil, model: nil)
        }
        if let failure = ownershipFailure(after, expected: call) {
            return Result(status: failure, thread: call.thread, speed: nil, model: nil)
        }
        return result
    }

    // Sharing this read classification keeps every speed entry point strict without
    // turning an incomplete read into evidence of a different call.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    static func ownershipFailure(_ receipt: VoicePeerReceipt, expected: VoicePeerCall) -> String? {
        switch receipt.status {
        case .active:
            guard let call = receipt.call else { return "unavailable" }
            return call == expected ? nil : "changed"
        case .changed: return "changed"
        case .inactive, .ended: return "inactive"
        case .unknown, .resolved, .endRequested, .disabled: return "unavailable"
        }
    }

    // AX exposes the chat name, not its UUID. Bind a unique live catalogue name to the exact
    // requested UUID; an archived duplicate or concurrent rename makes the action refuse. — GPT-6.1 Sol
    static func uniqueTitle(thread: UUID, database: URL) throws -> String {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; throw Failure.unavailable
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let query = """
            SELECT display_title, EXISTS(SELECT 1 FROM local_thread_catalog other
                WHERE other.host_id='local' AND other.missing_candidate=0
                  AND other.display_title=c.display_title AND other.thread_id!=c.thread_id)
            FROM local_thread_catalog c
            WHERE host_id='local' AND lower(thread_id)=? AND missing_candidate=0 AND length(display_title)>0
            """
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { throw Failure.unavailable }
        defer { sqlite3_finalize(statement) }
        let id = thread.uuidString.lowercased()
        _ = id.withCString { sqlite3_bind_text(statement, 1, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw Failure.wrongChat }
        guard sqlite3_column_int(statement, 1) == 0 else { throw Failure.ambiguousChat }
        let title = String(cString: text)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.ambiguousChat }
        return title
    }

    // Only this retained native surface can start a call in an existing chat.
    // Both configured Voice keyboard shortcuts create a new chat in Codex.
    // Regression: WakeReuseDispatchTests demonstrates that reuse navigation plus its
    // bounded picker read can outlast a spoken Start's first-effect deadline. The
    // 7 Dec 2026 live wakes logged key preparation after 2–4 s, then CancellationError;
    // their exact expiry/invalidation branch is unrecorded. Count a freshly accepted
    // navigation as the first native effect, as cold launch and Show Chat already do.
    // End, revision and stop invalidation still cancel. — Claude Opus 5.5; clarified by GPT-6.1 Sol
    @MainActor static func prepareVoiceReuse(pid: Int32, beforeNavigate: (() throws -> Void)? = nil,
                                             didNavigate: (() -> Void)? = nil) async throws -> VoiceChatReuseTarget? {
        let settings = VoiceChatReuseSettings()
        guard settings.enabled, let thread = settings.rememberedThread,
              let url = URL(string: "codex://threads/" + thread.uuidString.lowercased()),
              !Task.isCancelled else { return nil }
        // Check the catalogue before navigation too. A duplicate title cannot
        // supply the UUID-to-AX binding, even if a deep link is accepted.
        let eligible = await Task.detached {
            guard let metadata = VoiceChatReuseMetadata.live(thread: thread), metadata.available,
                  !metadata.archived, metadata.voiceCreated else { return false }
            return (try? uniqueTitle(thread: thread, database: VoiceTimeline.databaseURL())) != nil
        }.value
        guard eligible else { return nil }
        // No call has been attempted: an unavailable settings lease uses the
        // same ordinary new-chat fallback as an unavailable retained surface.
        guard let lease = try? NativeReuseLease() else { return nil }
        let input = NativePicker.inputCounters()
        guard VoiceBridge.currentApplication()?.processIdentifier == pid,
              try await reuseNavigation(pid, url, beforeNavigate: beforeNavigate, didNavigate: didNavigate,
                                        open: VoiceBridge.openChat) else { return nil }
        try Task.checkCancellation()
        guard NativePicker.inputCounters() == input else { throw Failure.interrupted }
        let prepared = await Task.detached { () -> NativePicker? in
            guard VoiceBridge.currentApplication()?.processIdentifier == pid else { return nil }
            guard let picker = try? NativePicker(thread: thread, expectedCall: nil,
                                                readDeadline: ProcessInfo.processInfo.systemUptime + 2),
                  settings.eligibility(metadata: VoiceChatReuseMetadata.live(thread: thread), pinned: settings.pinnedOnly ? (try? picker.pinned()) : nil) == .eligible(thread),
                  (try? picker.voiceStartButton()) != nil else { return nil }
            return picker
        }.value
        try Task.checkCancellation()
        guard NativePicker.inputCounters() == input else { throw Failure.interrupted }
        guard let prepared else { return nil }
        return VoiceChatReuseTarget(thread: thread, press: { check in
            try await Task.detached {
                defer { lease.release() }
                try check()
                guard NativePicker.inputCounters() == input, VoiceChatReuseSettings() == settings,
                      settings.eligibility(metadata: VoiceChatReuseMetadata.live(thread: thread), pinned: settings.pinnedOnly ? (try? prepared.pinned()) : nil) == .eligible(thread),
                      VoicePeerControl.shortcutStatus().status == .inactive else { throw Failure.interrupted }
                let button = try prepared.voiceStartButton()
                try check()
                // This is the only mutating call. Even AXError cannot prove it
                // did nothing, so report attempted and forbid a second route.
                do { try NativePicker.press(button) }
                catch { throw VoiceChatReusePressAttempted(underlying: error) }
            }.value
        })
    }

    // The only effect before a reuse press is this navigation. A stale or withdrawn spoken
    // Start throws here (no navigation, no fallback Start); the injected `open` re-checks at
    // its own effect boundary and reports the accepted link through `didOpen`. Testable with
    // an inert `open`; production passes VoiceBridge.openChat. — Claude Opus 5.5
    @MainActor static func reuseNavigation(_ pid: Int32, _ url: URL, beforeNavigate: (() throws -> Void)?,
                                           didNavigate: (() -> Void)?,
                                           open: @MainActor (Int32?, URL, Bool, () -> Bool, () -> Void) async -> Bool) async throws -> Bool {
        try beforeNavigate?()
        // Not `(try? beforeNavigate?()) != nil`: with no guard that is nil, which would refuse
        // every no-handler (manual/button) caller. No guard permits; only a throwing guard refuses.
        // Found in review by the coordinator, 7 Dec 2026. — Claude Opus 5.5
        return await open(pid, url, true, {
            guard let beforeNavigate else { return true }
            do { try beforeNavigate(); return true } catch { return false }
        }, { didNavigate?() })
    }

    private final class NativeReuseLease {
        private var descriptor: Int32
        private let lock = NSLock()
        init() throws {
            try FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            descriptor = Darwin.open(AppPaths.support.appendingPathComponent("codex-chat-speed.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw Failure.unavailable }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); descriptor = -1; throw Failure.busy }
        }
        func release() {
            lock.lock(); defer { lock.unlock() }
            if descriptor >= 0 { flock(descriptor, LOCK_UN); close(descriptor); descriptor = -1 }
        }
        deinit { release() }
    }

    private final class NativePicker: Picker {
        let thread: UUID
        let database: URL
        let title: String
        let pid: pid_t
        let launched: Date
        let app: AXUIElement
        let window: AXUIElement
        let pane: AXUIElement
        let composer: AXUIElement
        var trigger: AXUIElement
        let model: String
        let draft: String
        let input: [UInt32]
        let hadFocus: Bool
        let expectedCall: VoicePeerCall?
        var ownsMenu = false

        init(thread: UUID, expectedCall: VoicePeerCall?, readDeadline: TimeInterval? = nil) throws {
            guard AXIsProcessTrusted(), DesktopSessionState.current == .interactive,
                  let running = VoiceBridge.currentApplication(), let launched = running.launchDate else { throw Failure.unavailable }
            let database = VoiceTimeline.databaseURL()
            let title = try uniqueTitle(thread: thread, database: database)
            let pid = running.processIdentifier
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            let initialInput = Self.inputCounters()
            // A deep-link window appears before its pane/composer. Wait for the whole
            // owned surface inside the existing readiness bound, not only its title. — GPT-6.1 Sol
            let surface: (AXUIElement, AXUIElement, AXUIElement, AXUIElement) = try Self.wait {
                try Self.checkReadDeadline(readDeadline)
                guard !Task.isCancelled, Self.inputCounters() == initialInput else { throw Failure.interrupted }
                let windows = try Self.children(app, key: kAXWindowsAttribute).filter {
                    try Self.checkReadDeadline(readDeadline)
                    return Self.string(kAXSubroleAttribute, $0) == kAXStandardWindowSubrole && Self.string(kAXTitleAttribute, $0) == title
                }
                guard windows.count <= 1 else { throw Failure.wrongChat }
                guard let window = windows.first else { return nil }
                let panes = try Self.search(window, stopAtPane: true, deadline: readDeadline) { Self.isPane($0) }
                guard panes.count <= 1 else { throw Failure.multiplePanes }
                guard let pane = panes.first else { return nil }
                let rows = try Self.search(window, stopAtPane: true, deadline: readDeadline) { Self.string(kAXRoleAttribute, $0) == kAXButtonRole && Self.label($0) == title }
                guard rows.count <= 1 else { throw Failure.wrongChat }
                guard let row = rows.first, Self.string("AXARIACurrent", row) == "page" else { return nil }
                let composers = try Self.search(pane, deadline: readDeadline) { Self.string(kAXRoleAttribute, $0) == kAXTextAreaRole }
                let triggers = try Self.search(pane, deadline: readDeadline) { Self.string(kAXRoleAttribute, $0) == kAXPopUpButtonRole && Self.string(kAXTitleAttribute, $0).hasPrefix("GPT-") }
                guard composers.count == 1, triggers.count == 1, let composer = composers.first, let trigger = triggers.first,
                      (VoiceBridge.attribute("AXDOMClassList", composer) as? [String])?.contains("ProseMirror") == true else { return nil }
                return (window, pane, composer, trigger)
            }
            let (window, pane, composer, trigger) = surface
            guard try Self.menuItems(app, deadline: readDeadline).isEmpty else { throw Failure.busy }
            try Self.checkReadDeadline(readDeadline)
            self.thread = thread; self.database = database; self.title = title; self.pid = pid; self.launched = launched
            self.app = app; self.window = window; self.pane = pane; self.composer = composer; self.trigger = trigger
            self.expectedCall = expectedCall
            model = Self.string(kAXTitleAttribute, trigger); draft = Self.string(kAXValueAttribute, composer)
            input = initialInput; hadFocus = VoiceBridge.attribute(kAXFocusedAttribute, composer) as? Bool == true
        }

        func read() throws -> Selection {
            try owned()
            try open()
            let speed = try Self.wait {
                let items = try Self.menuItems(self.app).compactMap { item -> Speed? in
                    let text = Self.string(kAXTitleAttribute, item)
                    return Speed.allCases.first { text == "Speed " + $0.rawValue }
                }
                guard items.count <= 1 else { throw Failure.wrongChat }
                return items.first
            }
            return Selection(model: model, speed: speed, draft: draft)
        }

        func voiceStartButton() throws -> AXUIElement {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            try owned(deadline: deadline)
            guard try Self.menuItems(app, deadline: deadline).isEmpty else { throw Failure.busy }
            let buttons = try Self.search(pane, deadline: deadline) {
                Self.string(kAXRoleAttribute, $0) == kAXButtonRole && Self.label($0) == "Start voice chat"
            }
            guard buttons.count == 1, VoiceBridge.attribute(kAXEnabledAttribute, buttons[0]) as? Bool == true else { throw Failure.unavailable }
            try Self.checkReadDeadline(deadline)
            return buttons[0]
        }

        func pinned() throws -> Bool {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            try owned(deadline: deadline)
            let list = try Self.pinnedList(in: window, deadline: deadline)
            let groups = try Self.search(list, deadline: deadline) { Self.string(kAXSubroleAttribute, $0) == "AXApplicationGroup" }
            let matching = try groups.filter { group in
                try Self.checkReadDeadline(deadline)
                let entries = Self.children(group)
                guard entries.count <= 16 else { throw Failure.unavailable }
                return try entries.contains {
                    try Self.checkReadDeadline(deadline)
                    return Self.string(kAXRoleAttribute, $0) == kAXButtonRole && Self.label($0) == title
                }
            }
            guard matching.count <= 1 else { throw Failure.wrongChat }
            guard let group = matching.first else { return false }
            let labels: [String] = try Self.children(group).compactMap {
                try Self.checkReadDeadline(deadline)
                return Self.string(kAXRoleAttribute, $0) == kAXButtonRole ? Self.label($0) : nil
            }
            guard labels.filter({ $0 == title }).count == 1, labels.filter({ $0 == "Unpin chat" }).count == 1,
                  labels.filter({ $0 == "Archive chat" }).count == 1, !labels.contains("Pin chat") else { throw Failure.unavailable }
            try Self.checkReadDeadline(deadline)
            return true
        }

        // Mechanical extraction of pinned()'s header/list traversal. Its existing
        // single-title check above keeps the same row policy. — GPT-6.1 Sol
        private static func pinnedList(in window: AXUIElement, deadline: TimeInterval) throws -> AXUIElement {
            // Native proof: the current account's Pinned header is immediately
            // followed by its AXContentList. Private account pin stores disagree.
            var stack = [window], lists: [AXUIElement] = [], visited = 0
            while let parent = stack.popLast() {
                try Self.checkReadDeadline(deadline)
                visited += 1; guard visited <= 2000 else { throw Failure.unavailable }
                let children = Self.children(parent)
                // Current Codex wraps the list beside its Pinned toggle/menu controls.
                // Bind that exact native section; do not borrow a neighbouring Recent list.
                // Older direct-header layouts below remain supported. — GPT-6.1 Sol
                let classes = VoiceBridge.attribute("AXDOMClassList", parent) as? [String] ?? []
                if classes.contains("group/nav-section") {
                    let headers = children.filter {
                        Self.string(kAXRoleAttribute, $0) == kAXButtonRole && Self.label($0) == "Pinned" &&
                        (VoiceBridge.attribute("AXDOMClassList", $0) as? [String] ?? []).contains("group/section-toggle")
                    }
                    if headers.count == 1 {
                        var pending = children, nested: [AXUIElement] = [], count = 0
                        while let node = pending.popLast() {
                            try Self.checkReadDeadline(deadline)
                            count += 1; guard count <= 128 else { throw Failure.unavailable }
                            if Self.string(kAXRoleAttribute, node) == kAXListRole && Self.string(kAXSubroleAttribute, node) == "AXContentList" {
                                nested.append(node); continue
                            }
                            let nodeClasses = VoiceBridge.attribute("AXDOMClassList", node) as? [String] ?? []
                            if nodeClasses.contains("group/nav-section") { continue }
                            if ![kAXButtonRole, kAXPopUpButtonRole, kAXTextAreaRole, kAXStaticTextRole].contains(Self.string(kAXRoleAttribute, node)) {
                                pending.append(contentsOf: Self.children(node))
                            }
                        }
                        guard nested.count == 1 else { throw Failure.unavailable }
                        lists.append(nested[0])
                    }
                }
                for index in children.indices {
                    try Self.checkReadDeadline(deadline)
                    guard Self.string(kAXRoleAttribute, children[index]) == kAXButtonRole,
                          Self.label(children[index]) == "Pinned", index + 1 < children.count else { continue }
                    let list = children[index + 1]
                    guard Self.string(kAXRoleAttribute, list) == kAXListRole,
                          Self.string(kAXSubroleAttribute, list) == "AXContentList" else { continue }
                    lists.append(list)
                }
                if !Self.isPane(parent), Self.string(kAXSubroleAttribute, parent) != "AXContentList",
                   ![kAXStaticTextRole, kAXImageRole, kAXButtonRole, kAXTextAreaRole].contains(Self.string(kAXRoleAttribute, parent)) {
                    stack.append(contentsOf: children)
                }
            }
            var unique: [AXUIElement] = []
            for list in lists where !unique.contains(where: { CFEqual($0, list) }) { unique.append(list) }
            guard unique.count == 1 else { throw Failure.unavailable }
            return unique[0]
        }

        private static func searchWindow(pid: Int32, launched: Date, input: [UInt32], deadline: TimeInterval) throws -> AXUIElement {
            try checkReadDeadline(deadline)
            guard AXIsProcessTrusted(), DesktopSessionState.current == .interactive, !Task.isCancelled,
                  inputCounters() == input, let running = VoiceBridge.currentApplication(),
                  running.processIdentifier == pid, running.launchDate == launched else { throw Failure.interrupted }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            guard let focused = VoiceBridge.attribute(kAXFocusedWindowAttribute, app),
                  CFGetTypeID(focused) == AXUIElementGetTypeID() else { throw Failure.unavailable }
            let window = unsafeBitCast(focused, to: AXUIElement.self)
            guard string(kAXSubroleAttribute, window) == kAXStandardWindowSubrole,
                  children(app, key: kAXWindowsAttribute).contains(where: { CFEqual($0, window) }),
                  try menuItems(app, deadline: deadline).isEmpty else { throw Failure.unavailable }
            return window
        }

        static func pinnedChatTitles(pid: Int32, launched: Date, input: [UInt32], deadline: TimeInterval,
                                     catalogueTitles: Set<String>?) throws -> Set<String> {
            let window = try searchWindow(pid: pid, launched: launched, input: input, deadline: deadline)
            let list = try pinnedList(in: window, deadline: deadline)
            if let catalogueTitles {
                var names = Set<String>()
                let rows = children(list)
                guard rows.count <= 2000 else { throw Failure.unavailable }
                for row in rows {
                    try checkReadDeadline(deadline)
                    let nodes = try search(row, deadline: deadline) {
                        string(kAXRoleAttribute, $0) == kAXButtonRole || string(kAXSubroleAttribute, $0) == "AXApplicationGroup"
                    }
                    guard let title = CodexChatSpeed.pinnedTitle(labels: nodes.map(label), catalogueTitles: catalogueTitles) else { throw Failure.unavailable }
                    names.insert(title)
                }
                guard CFEqual(window, try searchWindow(pid: pid, launched: launched, input: input, deadline: deadline)) else { throw Failure.interrupted }
                return names
            }
            let groups = try search(list, deadline: deadline) { string(kAXSubroleAttribute, $0) == "AXApplicationGroup" }
            var titles = Set<String>()
            for group in groups {
                try checkReadDeadline(deadline)
                let entries = children(group)
                guard entries.count <= 16 else { throw Failure.unavailable }
                let labels = entries.filter { string(kAXRoleAttribute, $0) == kAXButtonRole }.map(label)
                guard labels.filter({ $0 == "Unpin chat" }).count == 1,
                      labels.filter({ $0 == "Archive chat" }).count == 1, !labels.contains("Pin chat") else { throw Failure.unavailable }
                let names = labels.filter { $0 != "Unpin chat" && $0 != "Archive chat" }
                guard names.count == 1, let name = names.first, !name.isEmpty,
                      name.utf16.count <= 4096, titles.insert(name).inserted else { throw Failure.ambiguousChat }
            }
            guard CFEqual(window, try searchWindow(pid: pid, launched: launched, input: input, deadline: deadline)) else { throw Failure.interrupted }
            return titles
        }

        static func scrollToLatest(thread: UUID, title: String, pid: Int32, launched: Date, input: [UInt32],
                                   stillCurrent: () -> Bool) throws -> ScrollRequest {
            // Let the deep link settle. Never press a sidebar item, a global
            // shortcut or a similarly named control inside message text.
            let deadline = ProcessInfo.processInfo.systemUptime + 0.85
            let baseline = CGEventSource.counterForEventType(.hidSystemState, eventType: .scrollWheel)
            func selectedWindow() throws -> AXUIElement {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      CGEventSource.counterForEventType(.hidSystemState, eventType: .scrollWheel) == baseline else {
                    throw Failure.interrupted
                }
                return try searchWindow(pid: pid, launched: launched, input: input, deadline: deadline)
            }
            let candidate: (AXUIElement, AXUIElement) = try wait {
                let window = try selectedWindow()
                guard string(kAXTitleAttribute, window) == title else { return nil }
                let panes = try search(window, stopAtPane: true, deadline: deadline) { isPane($0) }
                guard panes.count <= 1 else { throw Failure.multiplePanes }
                guard let pane = panes.first else { return nil }
                // One walk for both footer controls. A missing arrow can also
                // mean the conversation is already at its latest message.
                let items = try search(pane, deadline: deadline) {
                    let role = string(kAXRoleAttribute, $0)
                    return role == kAXTextAreaRole || (role == kAXButtonRole && label($0) == "Scroll to bottom")
                }
                let buttons = items.filter { string(kAXRoleAttribute, $0) == kAXButtonRole }
                guard buttons.count <= 1 else { throw Failure.ambiguousChat }
                guard let button = buttons.first, items.count == 2 else { return nil }
                return (window, button)
            }
            let (window, button) = candidate
            guard try uniqueTitle(thread: thread, database: VoiceTimeline.databaseURL()) == title,
                  stillCurrent(), CFEqual(window, try selectedWindow()), string(kAXTitleAttribute, window) == title,
                  label(button) == "Scroll to bottom", !Task.isCancelled else { return .skipped }
            return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success ? .sent : .attempted
        }

        static func confirmsShownChat(thread: UUID, title: String, pid: Int32, launched: Date, input: [UInt32]) throws -> Bool {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            return try wait {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw Failure.interrupted }
                let window = try searchWindow(pid: pid, launched: launched, input: input, deadline: deadline)
                guard try uniqueTitle(thread: thread, database: VoiceTimeline.databaseURL()) == title else { throw Failure.wrongChat }
                guard string(kAXTitleAttribute, window) == title else { return nil }
                let panes = try search(window, stopAtPane: true, deadline: deadline) { isPane($0) }
                guard panes.count <= 1 else { throw Failure.multiplePanes }
                guard let pane = panes.first else { return nil }
                let rows = try search(window, stopAtPane: true, deadline: deadline) { string(kAXRoleAttribute, $0) == kAXButtonRole && label($0) == title }
                guard rows.count <= 1 else { throw Failure.wrongChat }
                guard rows.count == 1, string("AXARIACurrent", rows[0]) == "page",
                      try search(pane, deadline: deadline, matching: { string(kAXRoleAttribute, $0) == kAXTextAreaRole }).count == 1 else { return nil }
                return true
            }
        }

        func select(_ speed: Speed) throws {
            try owned(); try open()
            let current = try Self.menuItems(app).filter { Self.string(kAXTitleAttribute, $0).hasPrefix("Speed ") }
            guard current.count == 1 else { throw Failure.unsupported }
            try owned(); try Self.press(current[0])
            let option: AXUIElement = try Self.wait {
                let items = try Self.menuItems(self.app).filter {
                    let text = Self.string(kAXTitleAttribute, $0)
                    return text == speed.rawValue || text.hasPrefix(speed.rawValue + " ")
                }
                guard items.count <= 1 else { throw Failure.wrongChat }
                return items.first
            }
            try owned(); try Self.press(option)
            // Read back the native menu's real value; no fixed post-click delay or message. — GPT-6.1 Sol
            _ = try Self.wait { () -> Bool? in
                try self.owned()
                if try Self.menuItems(self.app).isEmpty { self.ownsMenu = false; try self.open() }
                return try Self.menuItems(self.app).contains { Self.string(kAXTitleAttribute, $0) == "Speed " + speed.rawValue } ? true : nil
            }
        }

        func finish() throws {
            guard ownsMenu else { return }
            defer { ownsMenu = false }
            // Cancellation still permits cleanup of our own menu; input and identity remain checked.
            try owned(allowCancellation: true)
            let items = try Self.menuItems(app)
            if !items.isEmpty {
                try Self.press(trigger)
            }
            // Opus found that the model label can settle after the menu disappears.
            // Resolve the re-rendered button and both conditions together. — GPT-6.1 Sol
            _ = try Self.wait {
                try self.owned(allowCancellation: true)
                return try Self.menuItems(self.app).isEmpty && Self.string(kAXTitleAttribute, self.trigger) == self.model ? true : nil
            }
            guard Self.string(kAXTitleAttribute, trigger) == model,
                  Self.string(kAXValueAttribute, composer) == draft else { throw Failure.unconfirmed }
            if hadFocus, Self.inputCounters() == input {
                _ = AXUIElementSetAttributeValue(composer, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            }
        }

        private func open() throws {
            if ownsMenu { return }
            try owned()
            guard try Self.menuItems(app).isEmpty else { throw Failure.busy }
            try Self.press(trigger); ownsMenu = true
        }

        private func owned(allowCancellation: Bool = false, deadline: TimeInterval? = nil) throws {
            try Self.checkReadDeadline(deadline)
            guard (allowCancellation || !Task.isCancelled), Self.inputCounters() == input else { throw Failure.interrupted }
            if let expectedCall {
                let current = VoicePeerControl.localStatus()
                guard current.status == .active, current.call == expectedCall else { throw Failure.interrupted }
            }
            guard let running = VoiceBridge.currentApplication(), running.processIdentifier == pid, running.launchDate == launched,
                  try uniqueTitle(thread: thread, database: database) == title,
                  Self.string(kAXTitleAttribute, window) == title,
                  Self.children(app, key: kAXWindowsAttribute).contains(where: { CFEqual($0, window) }),
                  Self.string(kAXValueAttribute, composer) == draft else { throw Failure.wrongChat }
            let panes = try Self.search(window, stopAtPane: true, deadline: deadline) { Self.isPane($0) }
            guard panes.count == 1, CFEqual(panes[0], pane) else { throw Failure.multiplePanes }
            let rows = try Self.search(window, stopAtPane: true, deadline: deadline) { Self.string(kAXRoleAttribute, $0) == kAXButtonRole && Self.label($0) == title }
            guard rows.count == 1, Self.string("AXARIACurrent", rows[0]) == "page" else { throw Failure.wrongChat }
            let triggers = try Self.search(pane, deadline: deadline) {
                Self.string(kAXRoleAttribute, $0) == kAXPopUpButtonRole &&
                    (Self.string(kAXTitleAttribute, $0).hasPrefix("GPT-") || Self.string(kAXTitleAttribute, $0) == "Select effort")
            }
            guard triggers.count == 1 else { throw Failure.wrongChat }
            trigger = triggers[0]
            let label = Self.string(kAXTitleAttribute, trigger)
            guard label == model || (ownsMenu && label == "Select effort") else { throw Failure.interrupted }
            try Self.checkReadDeadline(deadline)
        }

        static func inputCounters() -> [UInt32] {
            [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
        }
        private static func string(_ key: String, _ e: AXUIElement) -> String { VoiceBridge.attribute(key, e) as? String ?? "" }
        private static func label(_ e: AXUIElement) -> String {
            let value = string(kAXDescriptionAttribute, e); return value.isEmpty ? string(kAXTitleAttribute, e) : value
        }
        private static func children(_ e: AXUIElement, key: String = kAXChildrenAttribute) -> [AXUIElement] {
            VoiceBridge.attribute(key, e) as? [AXUIElement] ?? []
        }
        private static func isPane(_ e: AXUIElement) -> Bool {
            (VoiceBridge.attribute("AXDOMClassList", e) as? [String] ?? []).contains { $0.contains("--thread-floating-content-top-inset") }
        }
        private static func checkReadDeadline(_ deadline: TimeInterval?) throws {
            if let deadline, ProcessInfo.processInfo.systemUptime >= deadline { throw Failure.unavailable }
        }
        private static func search(_ root: AXUIElement, stopAtPane: Bool = false, menusOnly: Bool = false,
                                   deadline: TimeInterval? = nil, matching: (AXUIElement) -> Bool) throws -> [AXUIElement] {
            var stack = [root], found: [AXUIElement] = [], visited = 0
            while let e = stack.popLast() {
                try checkReadDeadline(deadline)
                visited += 1
                guard visited <= 2000 else { throw Failure.unavailable }
                if matching(e) { found.append(e) }
                let role = string(kAXRoleAttribute, e)
                if menusOnly && ([kAXListRole, kAXOutlineRole].contains(role) ||
                    ["AXLandmarkNavigation", "AXLandmarkComplementary"].contains(string(kAXSubroleAttribute, e))) { continue }
                if (stopAtPane && isPane(e)) || [kAXStaticTextRole, kAXImageRole, kAXButtonRole, kAXPopUpButtonRole, kAXTextAreaRole].contains(role) { continue }
                stack.append(contentsOf: children(e))
            }
            return found
        }
        private static func menuItems(_ app: AXUIElement, deadline: TimeInterval? = nil) throws -> [AXUIElement] {
            try children(app, key: kAXWindowsAttribute).flatMap { window in
                try checkReadDeadline(deadline)
                // Opus observed untitled page-content menu items with no open menu.
                // Only named actionable items count as an open composer menu. — GPT-6.1 Sol
                return try search(window, menusOnly: true, deadline: deadline) {
                    string(kAXRoleAttribute, $0) == kAXMenuItemRole && !string(kAXTitleAttribute, $0).isEmpty
                }
            }
        }
        static func press(_ e: AXUIElement) throws {
            guard AXUIElementPerformAction(e, kAXPressAction as CFString) == .success else { throw Failure.unconfirmed }
        }
        private static func wait<T>(_ read: () throws -> T?) throws -> T {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            repeat {
                if let value = try read() { return value }
                Thread.sleep(forTimeInterval: 0.045)
            } while ProcessInfo.processInfo.systemUptime < deadline
            throw Failure.unconfirmed
        }
    }
}
