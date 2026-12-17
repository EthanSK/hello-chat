// Exact app-owned wire with injected native identity/transport. Never launches an app,
// starts recording, plays sound, creates a chat or posts a real notification. — GPT-6.1 Sol
import Foundation

@main struct AgentFlowRecordingCommandTests {
    @MainActor final class Fixture {
        var current: AgentFlowRecording.Target? = .init(pid: 1234, launchedAt: Date(timeIntervalSince1970: 50))
        var dependency: AgentFlowRecording.Dependency = .available
        var allowed = true, failStatus = false, omitStartReply = false, changeIdentity = false
        var sent: [AgentFlowRecording.Action] = []
        var writes: [AgentFlowRecording.Action] { sent.filter { $0 != .recordingStatus } }
        var instants: [Double] = []
        var starting = false
        var onProbe: (() -> Void)?
        var loseReply = false
        var launches = 0, attempts = 0
        var expiryWasOriginal = false
        var sendVersion: Any? = nil, hasSendBundle = false
        var supportsStop = false, recording = false, droppingStop = false, stopping = false
        lazy var client: AgentFlowRecording = {
            var access = AgentFlowRecording.Access()
            access.sendDependency = { self.hasSendBundle ? .available : .updateRequired }
            access.dependency = { self.dependency }; access.target = { self.current }
            access.launch = { self.launches += 1; self.current = .init(pid: 1234, launchedAt: Date(timeIntervalSince1970: 50)); return true }
            access.send = { id, action, sentAt, expiresAt in
                if action != .recordingStatus { self.expiryWasOriginal = expiresAt != nil && expiresAt! - sentAt < 0.21 }
                self.sent.append(action)
                if action == .recordingStatus { self.onProbe?() }
                else { self.instants.append(ProcessInfo.processInfo.systemUptime) }
                if self.changeIdentity { self.current = .init(pid: 1234, launchedAt: Date(timeIntervalSince1970: 51)) }
                if action == .startRecording && self.omitStartReply { return }
                if action == .startRecording { self.recording = true }
                if action == .sendToCurrentCodexChat || action == .sendToNewCodexChat {
                    if self.omitStartReply { return }
                    self.recording = true
                }
                if action == .stopRecording {
                    if self.droppingStop { return }
                    self.recording = false
                    self.starting = false
                }
                if self.loseReply && action != .recordingStatus { return }
                self.client.receive(object: id.uuidString, fields: self.fields(action, phase: action == .recordingStatus && self.failStatus ? "failed" : "ready"))
            }
            return .init(access: access, observeNative: false)
        }()
        func fields(_ action: AgentFlowRecording.Action, phase: String = "ready") -> [AnyHashable: Any] {
            var values: [AnyHashable: Any] = ["version": 1, "action": action.rawValue, "recordingStartOnlyProtocol": 1,
             "providerPid": 1234, "phase": phase, "recording": recording || action == .startRecording, "starting": starting]
            if supportsStop { values["recordingStopProtocol"] = 1; values["stopping"] = stopping }
            if let sendVersion { values["recordingCodexSendProtocol"] = sendVersion }
            return values
        }
        func issue(_ stop: Bool, seconds: Double = 2) async -> AgentFlowRecording.Outcome {
            await client.control(stop: stop, before: ProcessInfo.processInfo.systemUptime + seconds,
                valid: { self.allowed }, willAttempt: { self.attempts += 1; return self.allowed })
        }
        func stop() async -> AgentFlowRecording.Outcome {
            await client.control(stop: true, before: ProcessInfo.processInfo.systemUptime + 0.1,
                valid: { self.allowed }, willAttempt: { self.attempts += 1; return self.allowed })
        }
        func run(seconds: Double = 0.2) async -> AgentFlowRecording.Outcome {
            await client.start(before: ProcessInfo.processInfo.systemUptime + seconds,
                valid: { self.allowed }, willAttempt: { self.attempts += 1; return self.allowed })
        }
    }
    @MainActor static func main() async {
        var n = 0
        func check(_ value: Bool, _ text: String) { n += 1; precondition(value, text) }
        for recipient in [AgentFlowRecording.Recipient.current, .new] {
            for mode in ["supported", "old", "absent", "boolean", "busy", "stopping", "uncertain", "replaced"] {
                let provider = Fixture()
                provider.supportsStop = true
                provider.hasSendBundle = mode != "old"
                if mode != "absent" { provider.sendVersion = 1 }
                if mode == "boolean" { provider.sendVersion = true }
                provider.recording = mode == "busy"
                provider.stopping = mode == "stopping"
                provider.omitStartReply = mode == "uncertain"
                provider.changeIdentity = mode == "replaced"
                let result = await provider.client.control(stop: false, recipient: recipient,
                    before: ProcessInfo.processInfo.systemUptime + 0.2, valid: { true },
                    willAttempt: { provider.attempts += 1; return true })
                let maySend = mode == "supported" || mode == "uncertain"
                check(provider.sent.filter { $0 != .recordingStatus } == (maySend ? [recipient.action] : []), "Only one explicit recipient request")
                check(provider.attempts == (maySend ? 1 : 0), "No fallback or adoption of another recording")
                if mode == "supported" { check(result == .recording && provider.expiryWasOriginal, "Only a new recording was confirmed") }
                if mode == "uncertain" { check(result == .uncertain, "Never retry a lost reply") }
            }
        }
        // Drive the actual typed owner in both directions, without a live provider.
        for stopFirst in [false, true] {
            let pair = Fixture()
            pair.supportsStop = true
            pair.recording = stopFirst
            check(pair.client.intervalMilliseconds == 450, "Default interval")
            check(await pair.issue(stopFirst) == (stopFirst ? .stopped : .recording), "First action")
            check(await pair.issue(!stopFirst) == (stopFirst ? .recording : .stopped), "Last action")
            check(pair.instants.count == 2 && pair.instants[1] - pair.instants[0] >= 0.449,
                  "Opposite writes must be spaced from actual dispatch")
            check(pair.recording == stopFirst && pair.attempts == 2, "Final state, no replay")
            let burst = Fixture()
            burst.supportsStop = true
            burst.recording = stopFirst
            burst.client.intervalMilliseconds = 80
            _ = await burst.issue(stopFirst)
            let middle = Task { @MainActor in await burst.issue(!stopFirst) }
            try? await Task.sleep(for: .milliseconds(5))
            let last = await burst.issue(stopFirst)
            check(await middle.value == .superseded, "Intermediate reversal is superseded")
            check(last == (stopFirst ? .idle : .recording) && burst.writes == [stopFirst ? .stopRecording : .startRecording],
                  "Start Stop Start and Stop Start Stop keep the first state without an extra toggle")
        }
        let settling = Fixture()
        settling.supportsStop = true
        settling.stopping = true
        settling.onProbe = { [weak settling] in if settling?.sent.count == 2 { settling?.stopping = false } }
        check(await settling.issue(false) == .recording && settling.writes == [.startRecording],
              "Start follows a finishing Stop after a fresh idle read")
        settling.recording = false; settling.starting = true; settling.client.intervalMilliseconds = 0
        check(await settling.issue(true, seconds: 0.2) == .stopped && !settling.starting,
              "Stop binds a starting recording, with spacing off")
        let inflight = Fixture()
        inflight.supportsStop = true
        inflight.loseReply = true
        let original = Task { @MainActor in await inflight.issue(false, seconds: 1.2) }
        for _ in 0..<500 where inflight.writes.isEmpty { await Task.yield() }
        inflight.loseReply = false
        let during = await inflight.client.status(before: ProcessInfo.processInfo.systemUptime + 0.3, valid: { true })
        check(during?.recording == true, "Status stays responsive with a recording write in flight")
        check(await inflight.issue(true, seconds: 1.05) == .stopped && inflight.writes == [.startRecording, .stopRecording],
              "A lost acknowledgement cannot block the next request or cause a resend")
        check(await original.value == .uncertain, "Keep original uncertainty separate from later control")
        let short = Fixture()
        short.supportsStop = true
        _ = await short.issue(false)
        check(await short.issue(true, seconds: 0.02) == .expired && short.writes == [.startRecording],
              "Never extend a permit to wait out the gap")
        let cancelled = Task { @MainActor in await short.issue(true) }
        try? await Task.sleep(for: .milliseconds(5))
        short.client.cancel()
        check(await cancelled.value == .expired && short.writes == [.startRecording], "Cancel pending state on shutdown")
        short.client.intervalMilliseconds = 60
        short.recording = false
        _ = await short.issue(false)
        let replaced = Task { @MainActor in await short.issue(true) }
        try? await Task.sleep(for: .milliseconds(5))
        short.current = .init(pid: 1234, launchedAt: Date(timeIntervalSince1970: 51))
        check(await replaced.value == .expired && short.writes == [.startRecording, .startRecording],
              "Do not stop another provider after replacement")
        let manual = Fixture()
        manual.supportsStop = true
        manual.client.intervalMilliseconds = 60
        _ = await manual.issue(false)
        let pendingStop = Task { @MainActor in await manual.issue(true) }
        try? await Task.sleep(for: .milliseconds(5))
        manual.recording = false
        check(await pendingStop.value == .idle && manual.attempts == 1, "Respect an intervening manual stop")
        let f = Fixture(); let id = UUID()
        let fields = f.fields(.recordingStatus)
        check(AgentFlowRecording.Reply(object: id.uuidString, fields: fields) != nil, "Exact typed provider reply is readable")
        for (key, value) in [("version", true as Any), ("recordingStartOnlyProtocol", true), ("providerPid", true),
                             ("recording", 1), ("starting", 0), ("phase", "sent"), ("action", "toggle"), ("providerPid", 0)] {
            var bad = fields; bad[key] = value
            check(AgentFlowRecording.Reply(object: id.uuidString, fields: bad) == nil, "Malformed/old/toggle replies never authorize recording")
        }
        check(AgentFlowRecording.Reply(object: "unknown", fields: fields) == nil, "Reply needs the exact UUID identity")
        let live = Fixture(); live.recording = true; live.client.intervalMilliseconds = 0
        check(await live.run() == .recording && live.sent == [.recordingStatus] && live.attempts == 0, "Start during mouse recording sends no action")
        check(await live.stop() == .stopUnavailable && live.attempts == 0, "Old protocol cannot stop")
        live.supportsStop = true; live.sent = []
        check(await live.stop() == .stopped && live.sent == [.recordingStatus,.stopRecording] && live.expiryWasOriginal, "Stop the shared recording once")
        check(await live.stop() == .idle && live.attempts == 1, "Stop at idle has no effect")
        live.stopping = true
        check(await live.run() == .expired && live.attempts == 1, "Start cannot reopen during Stop")
        live.stopping = false; live.recording = true; live.droppingStop = true
        check(await live.stop() == .uncertain && live.attempts == 2, "Lost Stop acknowledgement is never retried")
        live.current = nil
        check(await live.stop() == .stopUnavailable && live.launches == 0, "No Stop cold launch")
        var malformed = f.fields(.recordingStatus)
        malformed["recordingStopProtocol"] = true; malformed["stopping"] = false
        check(AgentFlowRecording.Reply(object: id.uuidString, fields: malformed) == nil, "No boolean protocol marker")
        live.client.cancel()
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
