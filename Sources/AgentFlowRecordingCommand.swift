// Ethan’s Start and Stop Agent Flow control the one current dictation, regardless of its origin. It reuses
// Agent Flow's app-owned NewChatRecording wire with its explicit recording-only action.
// Send Agent Flow binds just the new recording to one Codex recipient. Agent Flow owns delivery. — GPT-6.3 Astra
import AppKit
import CoreFoundation

@MainActor final class AgentFlowRecording {
    static let bundleID = "com.ethansk.VoiceInkPlusPlus"
    static let requestName = Notification.Name("com.ethansk.AgentFlow.newChatRecording.v1")
    static let replyName = Notification.Name("com.ethansk.AgentFlow.newChatRecording.result.v1")
    static let installURL = URL(string: "https://github.com/EthanSK/AgentFlow/releases/latest")!
    enum Action: String { case recordingStatus, startRecording, stopRecording, sendToCurrentCodexChat, sendToNewCodexChat }
    enum Recipient {
        case current, new
        var action: Action { self == .new ? .sendToNewCodexChat : .sendToCurrentCodexChat }
    }
    enum Outcome: Equatable {
        case sendUnavailable, busy, recording, starting, stopping, stopped, idle, stopUnavailable, unavailable, expired, failed, uncertain
        var message: String {
            switch self {
            case .sendUnavailable: return "Update Agent Flow to send dictation to a Codex chat."
            case .busy: return "Agent Flow is busy. Finish the current recording first."
            case .recording: return "Agent Flow is recording."
            case .starting: return "Sent the recording request to Agent Flow. Recording is starting."
            case .stopping: return "Agent Flow is stopping the recording."
            case .stopped: return "Agent Flow stopped recording."
            case .idle: return "Agent Flow isn’t recording."
            case .stopUnavailable: return "Couldn’t confirm Stop support. Check that Agent Flow is running and up to date."
            case .unavailable: return "Agent Flow recording is unavailable. Install or update Agent Flow."
            case .expired: return "The recording request expired."
            case .failed: return "Agent Flow declined the recording request."
            case .uncertain: return "Sent the recording request. Recording couldn’t be confirmed."
            }
        }
    }
    enum Dependency: Equatable { case missing, updateRequired, available }
    struct Target: Equatable { let pid: Int32; let launchedAt: Date }
    struct Reply {
        let id: UUID
        let action: Action
        let pid: Int32
        let phase: String
        let recording: Bool
        let starting: Bool
        let canStop: Bool
        let canSend: Bool
        let stopping: Bool
        init?(object: Any?, fields: [AnyHashable: Any]?) {
            func integer(_ v: Any?) -> Int? {
                guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      n.doubleValue.isFinite, n.doubleValue.rounded() == n.doubleValue,
                      n.doubleValue >= 0, n.doubleValue <= Double(Int32.max) else { return nil }
                return n.intValue
            }
            func boolean(_ v: Any?) -> Bool? {
                guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
                return n.boolValue
            }
            guard let object = object as? String, object.utf8.count == 36, let id = UUID(uuidString: object),
                  let fields, integer(fields["version"]) == 1,
                  integer(fields["recordingStartOnlyProtocol"]) == 1,
                  let action = (fields["action"] as? String).flatMap(Action.init(rawValue:)),
                  let pid = integer(fields["providerPid"]), pid > 1,
                  let phase = fields["phase"] as? String, ["creating", "ready", "failed"].contains(phase),
                  let recording = boolean(fields["recording"]), let starting = boolean(fields["starting"]),
                  !(recording && starting) else { return nil }
            if fields["recordingStopProtocol"] != nil || fields["stopping"] != nil {
                guard integer(fields["recordingStopProtocol"]) == 1, let stopping = boolean(fields["stopping"]),
                      !stopping || (!recording && !starting) else { return nil }
                self.stopping = stopping
                self.canStop = true
            } else {
                guard action != .stopRecording else { return nil }
                self.stopping = false
                self.canStop = false
            }
            self.canSend = integer(fields["recordingCodexSendProtocol"]) == 1
            if action == .sendToCurrentCodexChat || action == .sendToNewCodexChat {
                guard canSend else { return nil }
            }
            self.id = id; self.action = action; self.pid = Int32(pid); self.phase = phase
            self.recording = recording; self.starting = starting
        }
    }
    struct Access {
        var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
        var wall: () -> Double = { Date().timeIntervalSince1970 }
        var dependency: @MainActor () -> Dependency = AgentFlowRecording.dependency
        var sendDependency: @MainActor () -> Dependency = { AgentFlowRecording.dependency(stop: false, send: true) }
        var target: @MainActor () -> Target? = AgentFlowRecording.target
        var launch: @MainActor () async -> Bool = AgentFlowRecording.launch
        var send: @MainActor (UUID, Action, Double, Double?) -> Void = { id, action, sentAt, expiresAt in
            var fields: [String: Any] = ["version": 1, "action": action.rawValue, "sentAt": sentAt]
            if let expiresAt { fields["expiresAt"] = expiresAt }
            DistributedNotificationCenter.default().postNotificationName(requestName, object: id.uuidString,
                userInfo: fields, deliverImmediately: true)
        }
    }
    private struct Pending {
        let target: Target
        let action: Action
        let deadline: Double
        let valid: () -> Bool
        let continuation: CheckedContinuation<Reply?, Never>
        var timeout: Task<Void, Never>?
    }
    private let access: Access
    private var observer: NSObjectProtocol?
    private var pending: [UUID: Pending] = [:]
    init(access: Access = .init(), observeNative: Bool = true) {
        self.access = access
        if observeNative {
            observer = DistributedNotificationCenter.default().addObserver(forName: Self.replyName, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.receive(object: note.object, fields: note.userInfo) }
            }
        }
    }
    deinit {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        for p in pending.values { p.timeout?.cancel(); p.continuation.resume(returning: nil) }
    }
    var dependency: Dependency { access.dependency() }

    // Read only: this never opens Agent Flow or reserves a recording.
    func status(before deadline: Double, valid: @escaping () -> Bool) async -> Reply? {
        guard dependency == .available, let target = access.target() else { return nil }
        return await request(.recordingStatus, target: target,
            before: min(deadline, access.now() + 0.75), valid: valid)
    }

    func start(before deadline: Double, valid: @escaping () -> Bool,
               willAttempt: () -> Bool) async -> Outcome {
        await control(stop: false, before: deadline, valid: valid, willAttempt: willAttempt)
    }

    // Inspect the existing recorder before making a request. Repeated Start never
    // adopts an existing recording. Stop never launches an app or sends a toggle.
    func control(stop: Bool, recipient: Recipient? = nil, before deadline: Double, valid: @escaping () -> Bool,
                 willAttempt: () -> Bool) async -> Outcome {
        guard deadline.isFinite, valid(), access.now() < deadline else { return .expired }
        guard dependency == .available else { return .unavailable }
        if recipient != nil, stop || access.sendDependency() != .available { return .sendUnavailable }
        if access.target() == nil {
            guard !stop else { return .stopUnavailable }
            guard await access.launch() else { return .unavailable }
        }
        guard valid(), access.now() < deadline, let target = access.target() else { return .expired }
        guard let state = await request(.recordingStatus, target: target, before: min(deadline, access.now() + 0.75), valid: valid),
              state.phase == "ready" else { return .unavailable }
        guard valid(), access.now() < deadline, access.target() == target else { return .expired }
        if recipient != nil {
            guard state.canSend, state.canStop else { return .sendUnavailable }
            guard !state.recording, !state.starting, !state.stopping else { return .busy }
        } else if stop {
            guard state.canStop else { return .stopUnavailable }
            if state.stopping { return .stopping }
            if !state.recording && !state.starting { return .idle }
        } else {
            if state.stopping { return .failed }
            if state.recording { return .recording }
            if state.starting { return .starting }
        }
        guard willAttempt() else { return .expired }
        let action: Action = recipient?.action ?? (stop ? .stopRecording : .startRecording)
        guard let reply = await request(action, target: target, before: deadline, valid: valid) else { return .uncertain }
        guard reply.phase == "ready" else { return .failed }
        if stop {
            if reply.stopping { return .stopping }
            return !reply.recording && !reply.starting ? .stopped : .uncertain
        }
        if reply.recording { return .recording }
        return reply.starting ? .starting : .uncertain
    }
    func receive(object: Any?, fields: [AnyHashable: Any]?) {
        guard let reply = Reply(object: object, fields: fields), let p = pending[reply.id],
              reply.pid == p.target.pid, reply.action == p.action else { return }
        guard access.now() < p.deadline, p.valid(), access.target() == p.target else { finish(reply.id, nil); return }
        if reply.phase == "creating" { return }
        finish(reply.id, reply)
    }
    private func request(_ action: Action, target: Target, before deadline: Double,
                         valid: @escaping () -> Bool) async -> Reply? {
        guard deadline.isFinite, access.now() < deadline, valid(), access.target() == target else { return nil }
        return await withCheckedContinuation { continuation in
            let id = UUID()
            let timeout = Task { @MainActor [weak self] in
                let seconds = max(0, deadline - (self?.access.now() ?? deadline))
                do { try await Task.sleep(nanoseconds: UInt64(min(seconds, 10) * 1_000_000_000)) }
                catch { return }
                self?.finish(id, nil)
            }
            pending[id] = .init(target: target, action: action, deadline: deadline, valid: valid, continuation: continuation, timeout: timeout)
            let uptime = access.now(), sentAt = access.wall()
            access.send(id, action, sentAt, action != .recordingStatus ? sentAt + min(5, max(0, deadline - uptime)) : nil)
        }
    }
    private func finish(_ id: UUID, _ reply: Reply?) {
        guard let p = pending.removeValue(forKey: id) else { return }
        p.timeout?.cancel(); p.continuation.resume(returning: reply)
    }
    func cancel() { for id in Array(pending.keys) { finish(id, nil) } }

    static func dependency() -> Dependency { dependency(stop: false) }
    static func dependency(stop: Bool, send: Bool = false) -> Dependency {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID), let bundle = Bundle(url: url) else { return .missing }
        guard let value = bundle.object(forInfoDictionaryKey: send ? "HChatRecordingCodexSendProtocol" : stop ? "HChatRecordingStopProtocol" : "HChatRecordingStartProtocol") as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue == 1 else { return .updateRequired }
        return .available
    }
    static func target() -> Target? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
        guard apps.count == 1, let app = apps.first, let launchedAt = app.launchDate else { return nil }
        return .init(pid: app.processIdentifier, launchedAt: launchedAt)
    }
    static func launch() async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        let config = NSWorkspace.OpenConfiguration(); config.activates = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
                continuation.resume(returning: app != nil && error == nil)
            }
        }
    }
}
