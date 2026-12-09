// Exact app-owned wire with injected native identity/transport. Never launches an app,
// starts recording, plays sound, creates a chat or posts a real notification. — GPT-6.1 Sol
import Foundation

@main struct AgentFlowRecordingCommandTests {
    @MainActor final class Fixture {
        var current: AgentFlowRecording.Target? = .init(pid: 1234, launchedAt: Date(timeIntervalSince1970: 50))
        var dependency: AgentFlowRecording.Dependency = .available
        var allowed = true, failStatus = false, omitStartReply = false, changeIdentity = false
        var sent: [AgentFlowRecording.Action] = []
        var launches = 0, attempts = 0
        var expiryWasOriginal = false
        lazy var client: AgentFlowRecording = {
            var access = AgentFlowRecording.Access()
            access.dependency = { self.dependency }; access.target = { self.current }
            access.launch = { self.launches += 1; self.current = .init(pid: 1234, launchedAt: Date(timeIntervalSince1970: 50)); return true }
            access.send = { id, action, sentAt, expiresAt in
                if action == .startRecording { self.expiryWasOriginal = expiresAt != nil && expiresAt! - sentAt < 0.21 }
                self.sent.append(action)
                if self.changeIdentity { self.current = .init(pid: 1234, launchedAt: Date(timeIntervalSince1970: 51)) }
                if action == .startRecording && self.omitStartReply { return }
                self.client.receive(object: id.uuidString, fields: self.fields(action, phase: action == .recordingStatus && self.failStatus ? "failed" : "ready"))
            }
            return .init(access: access, observeNative: false)
        }()
        func fields(_ action: AgentFlowRecording.Action, phase: String = "ready") -> [AnyHashable: Any] {
            ["version": 1, "action": action.rawValue, "recordingStartOnlyProtocol": 1,
             "providerPid": 1234, "phase": phase, "recording": action == .startRecording, "starting": false]
        }
        func run(seconds: Double = 0.2) async -> AgentFlowRecording.Outcome {
            await client.start(before: ProcessInfo.processInfo.systemUptime + seconds,
                valid: { self.allowed }, willAttempt: { self.attempts += 1; return self.allowed })
        }
    }
    @MainActor static func main() async {
        var n = 0
        func check(_ value: Bool, _ text: String) { n += 1; precondition(value, text) }
        let f = Fixture(); let id = UUID()
        let fields = f.fields(.recordingStatus)
        check(AgentFlowRecording.Reply(object: id.uuidString, fields: fields) != nil, "Exact typed provider reply is readable")
        for (key, value) in [("version", true as Any), ("recordingStartOnlyProtocol", true), ("providerPid", true),
                             ("recording", 1), ("starting", 0), ("phase", "sent"), ("action", "toggle"), ("providerPid", 0)] {
            var bad = fields; bad[key] = value
            check(AgentFlowRecording.Reply(object: id.uuidString, fields: bad) == nil, "Malformed/old/toggle replies never authorize recording")
        }
        check(AgentFlowRecording.Reply(object: "unknown", fields: fields) == nil, "Reply needs the exact UUID identity")
        let result = await f.run()
        check(result == .recording && f.sent == [.recordingStatus, .startRecording] && f.attempts == 1 && f.expiryWasOriginal,
              "Read-only dependency proof precedes exactly one directional Start")
        for dependency in [AgentFlowRecording.Dependency.missing, .updateRequired] {
            let x = Fixture(); x.dependency = dependency
            check(await x.run() == .unavailable && x.sent.isEmpty && x.attempts == 0 && x.launches == 0,
                  "Missing/old provider never receives an effect or speculative toggle")
            x.client.cancel()
        }
        let stale = Fixture(); stale.allowed = false
        check(await stale.run() == .expired && stale.sent.isEmpty && stale.attempts == 0, "An expired command never launches or sends")
        let refused = Fixture(); refused.failStatus = true
        check(await refused.run() == .unavailable && refused.sent == [.recordingStatus] && refused.attempts == 0,
              "Failed read-only handshake never cues or starts")
        let changed = Fixture(); changed.changeIdentity = true
        check(await changed.run() == .unavailable && changed.sent == [.recordingStatus] && changed.attempts == 0,
              "Same PID with a changed native lifetime refuses before effect")
        let missing = Fixture(); missing.omitStartReply = true
        check(await missing.run(seconds: 0.02) == .uncertain && missing.sent == [.recordingStatus, .startRecording] && missing.attempts == 1,
              "Lost effect reply remains uncertain and never retries Start")
        let cold = Fixture(); cold.current = nil
        check(await cold.run() == .recording && cold.launches == 1 && cold.sent == [.recordingStatus, .startRecording],
              "Cold app opening is followed by real protocol read, then one Start")
        let readOnly = Fixture()
        let status = await readOnly.client.status(before: ProcessInfo.processInfo.systemUptime + 0.2, valid: { true })
        check(status?.phase == "ready" && readOnly.sent == [.recordingStatus] && readOnly.launches == 0 && readOnly.attempts == 0,
              "Explicit status uses the same real protocol without launch, admission or recording")
        let stopped = Fixture(); stopped.current = nil
        let absent = await stopped.client.status(before: ProcessInfo.processInfo.systemUptime + 0.2, valid: { true })
        check(absent == nil && stopped.sent.isEmpty && stopped.launches == 0, "Status never cold-launches an absent provider")
        var lateClock = 100.0
        var lateClient: AgentFlowRecording!
        var lateAccess = AgentFlowRecording.Access()
        lateAccess.now = { lateClock }; lateAccess.dependency = { .available }; lateAccess.target = { f.current }
        lateAccess.send = { id, action, _, _ in
            lateClock = 101
            lateClient.receive(object: id.uuidString, fields: f.fields(action))
        }
        lateClient = AgentFlowRecording(access: lateAccess, observeNative: false)
        check(await lateClient.status(before: 100.5, valid: { true }) == nil,
              "A late reply cannot beat the original deadline even before its timeout task runs")
        lateClient.cancel(); readOnly.client.cancel(); stopped.client.cancel()
        for x in [f, stale, refused, changed, missing, cold] { x.client.cancel() }
        print("Agent Flow recording: \(n) checks passed; zero app/recording/Voice effects.")
    }
}
