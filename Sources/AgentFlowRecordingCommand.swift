// Ethan's Agent Flow command starts recording, never toggles an existing capture. It reuses
// Agent Flow's app-owned NewChatRecording wire with its explicit recording-only action.
// No chat, keyboard shortcut, paste destination or second recognizer is created. — Codex
import AppKit
import CoreFoundation

@MainActor final class AgentFlowRecording {
    static let bundleID = "com.ethansk.VoiceInkPlusPlus"
    static let requestName = Notification.Name("com.ethansk.AgentFlow.newChatRecording.v1")
    static let replyName = Notification.Name("com.ethansk.AgentFlow.newChatRecording.result.v1")
    static let installURL = URL(string: "https://github.com/EthanSK/AgentFlow/releases/latest")!
    enum Action: String { case recordingStatus, startRecording }
    enum Outcome: Equatable {
        case recording, starting, unavailable, expired, failed, uncertain
        var message: String {
            switch self {
            case .recording: return "Agent Flow is recording."
            case .starting: return "Sent the recording request to Agent Flow. Recording is starting."
            case .unavailable: return "Agent Flow recording is unavailable. Install or update Agent Flow."
            case .expired: return "The recording request expired."
            case .failed: return "Agent Flow couldn’t start recording."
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
            self.id = id; self.action = action; self.pid = Int32(pid); self.phase = phase
            self.recording = recording; self.starting = starting
        }
    }
    struct Access {
        var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
        var wall: () -> Double = { Date().timeIntervalSince1970 }
        var dependency: @MainActor () -> Dependency = AgentFlowRecording.dependency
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

    // Called only for an already-admitted spoken occurrence. The original H Chat permit must
    // still be current after launch and the read-only protocol probe, and before the single Start.
    func start(before deadline: Double, valid: @escaping () -> Bool,
               willAttempt: () -> Bool) async -> Outcome {
        guard deadline.isFinite, valid(), access.now() < deadline else { return .expired }
        guard dependency == .available else { return .unavailable }
        if access.target() == nil {
            guard await access.launch() else { return .unavailable }
        }
        guard valid(), access.now() < deadline, let target = access.target() else { return .expired }
        guard let status = await request(.recordingStatus, target: target, before: min(deadline, access.now() + 0.75), valid: valid),
              status.phase == "ready" else {
            return .unavailable
        }
        guard valid(), access.now() < deadline, access.target() == target, willAttempt() else { return .expired }
        // Mark attempt before sending. A missing/uncertain result never authorizes a retry.
        guard let reply = await request(.startRecording, target: target, before: deadline, valid: valid) else { return .uncertain }
        guard reply.phase == "ready" else { return .failed }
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
            access.send(id, action, sentAt, action == .startRecording ? sentAt + min(5, max(0, deadline - uptime)) : nil)
        }
    }
    private func finish(_ id: UUID, _ reply: Reply?) {
        guard let p = pending.removeValue(forKey: id) else { return }
        p.timeout?.cancel(); p.continuation.resume(returning: reply)
    }
    func cancel() { for id in Array(pending.keys) { finish(id, nil) } }

    static func dependency() -> Dependency {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID), let bundle = Bundle(url: url) else { return .missing }
        guard let value = bundle.object(forInfoDictionaryKey: "HChatRecordingStartProtocol") as? NSNumber,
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
