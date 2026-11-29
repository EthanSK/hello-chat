// H Chat hands the exact current call and requested speed to Model Bar, then verifies it
// after restoring ordinary defaults. This never starts Voice or sends text. — GPT-6.1 Sol
import AppKit
import Foundation

enum ModelBarVoiceSpeed {
    struct Request: Encodable {
        let requestId: UUID
        let callToken: String
        let expiresAtMs: Int64
        var speed = "ultrafast"
        let chatTitle: String
        let verifyOnly: Bool
    }
    struct Receipt: Codable {
        let requestId: UUID
        let callToken: String
        let expiresAtMs: Int64
        let result: String
        let selectedSpeed: String?
        let displaySpeed: String?
        let model: String?
        let reasoning: String?
        let reason: String?

        func confirms(_ request: Request, at now: Date) -> Bool {
            requestId == request.requestId && VoicePeerCall(token: callToken) == VoicePeerCall(token: request.callToken)
                && expiresAtMs == request.expiresAtMs && expiresAtMs > Int64(now.timeIntervalSince1970 * 1000)
                && (request.verifyOnly ? result == "already-selected" : ["applied", "already-selected"].contains(result))
                && selectedSpeed == request.speed && displaySpeed == request.speed
                && model?.isEmpty == false && reasoning?.isEmpty == false
        }
    }

    @MainActor struct Environment {
        var available: (CodexChatSpeed.Speed) -> Bool = { endpoint(speed: $0.relayValue) != nil }
        var current: () async -> VoicePeerReceipt = { await Task.detached { VoicePeerControl.localStatus() }.value }
        var title: (UUID) throws -> String = { try CodexChatSpeed.uniqueTitle(thread: $0, database: VoiceTimeline.databaseURL()) }
        var open: (VoicePeerCall) async -> Bool = { call in
            guard let url = URL(string: "codex://threads/" + call.thread.uuidString.lowercased()) else { return false }
            // Ethan's requested sequence: Show Voice for this exact created call,
            // make it active, then let NativePicker await its own composer before
            // any speed read. Never inspect the previously selected pane. — GPT-6.1 Sol
            return await VoiceBridge.openChat(call.pid, url)
        }
        var read: (VoicePeerCall) async -> CodexChatSpeed.Result = { call in
            await Task.detached { CodexChatSpeed.perform(thread: call.thread, speed: nil, expectedCall: call) }.value
        }
        var transact: (VoicePeerCall, CodexChatSpeed.Speed, @escaping @Sendable () async -> CodexChatSpeed.Result) async -> CodexChatSpeed.Result = { call, speed, apply in
            guard let executable = try? CodexVoiceSpeed.executable(pid: call.pid) else {
                return .init(status: "unavailable", thread: call.thread, speed: nil, model: nil)
            }
            return await CodexVoiceSpeed.shared.preservingSpeedDefaults(thread: call.thread, speed: speed,
                pid: call.pid, executable: executable, apply: apply)
        }
        var relay: (Request) async -> Receipt? = { request in await Task.detached { send(request) }.value }
        var now: () -> Date = Date.init
    }

    // One mutation followed by one explicitly read-only bar verification. Uncertain mutation
    // results are terminal; restoring defaults must never trigger a replay. — GPT-6.1 Sol
    @MainActor static func perform(call: VoicePeerCall, speed: CodexChatSpeed.Speed = .ultrafast, valid: @escaping () -> Bool = { true }, environment: Environment? = nil) async -> CodexChatSpeed.Result {
        let e = environment ?? Environment()
        func failed(_ status: String = "unconfirmed") -> CodexChatSpeed.Result {
            .init(status: status, thread: call.thread, speed: nil, model: nil)
        }
        func current() async -> Bool {
            let state = await e.current()
            return valid() && !Task.isCancelled && state.status == .active && state.call == call
        }
        guard await current() else { return failed("changed") }
        // Check the existing bar endpoint before opening a speed transaction or its temporary
        // draft. The independent Show Voice handoff remains owned by GateModel.
        // Found by Claude Opus 5.5; fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        guard e.available(speed) else { return failed("modelBarUnavailable") }
        guard await e.open(call), await current(), let title = try? e.title(call.thread) else { return failed("changed") }
        let before = await e.read(call)
        guard before.succeeded, let originalModel = before.model, await current() else {
            return failed(before.succeeded ? "unconfirmed" : before.status)
        }
        func request(verifyOnly: Bool) -> Request {
            .init(requestId: UUID(), callToken: call.token,
                  expiresAtMs: Int64(e.now().timeIntervalSince1970 * 1000) + 30_000,
                  speed: speed.relayValue, chatTitle: title, verifyOnly: verifyOnly)
        }
        var appliedReceipt: Receipt?
        let apply: @Sendable () async -> CodexChatSpeed.Result = { @MainActor in
            // The defaults owner can temporarily hold an empty window. Bind the bar to this
            // call again before asking it to operate; never use whichever composer is focused. — GPT-6.1 Sol
            guard await current() else { return failed("changed") }
            guard e.available(speed) else { return failed("modelBarUnavailable") }
            guard await e.open(call), await current(), (try? e.title(call.thread)) == title else { return failed("changed") }
            let input = request(verifyOnly: before.speed == speed)
            guard let receipt = await e.relay(input) else { return failed("modelBarUnavailable") }
            guard receipt.confirms(input, at: e.now()), await current() else { return failed("modelBarUnconfirmed") }
            appliedReceipt = receipt
            return .init(status: "confirmed", thread: call.thread, speed: speed, model: receipt.model)
        }
        let applied: CodexChatSpeed.Result
        if before.speed == speed {
            // An already-selected native state needs bar confirmation, but no temporary
            // defaults mutation or extra draft window. — GPT-6.1 Sol
            applied = await apply()
        } else {
            guard e.available(speed) else { return failed("modelBarUnavailable") }
            applied = await e.transact(call, speed, apply)
        }
        guard applied.succeeded, await current(), await e.open(call), await current() else {
            return applied.succeeded ? failed("changed") : applied
        }
        let after = await e.read(call)
        guard after.succeeded, after.model == originalModel, after.speed == speed,
              await current(), (try? e.title(call.thread)) == title else { return failed() }
        let verification = request(verifyOnly: true)
        guard let receipt = await e.relay(verification), receipt.confirms(verification, at: e.now()),
              receipt.model == appliedReceipt?.model, receipt.reasoning == appliedReceipt?.reasoning,
              await current() else { return failed() }
        return .init(status: "confirmed", thread: call.thread, speed: speed, model: originalModel)
    }

    // Extraction of the existing send endpoint guards, now also used before the speed
    // transaction. Keep the same unique process, executable and minimum-build checks.
    // This is not a call or selected-composer identity receipt. — GPT-6.1 Sol
    private static func endpoint(speed: String) -> (app: NSRunningApplication, executable: URL)? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.ethansk.codex-model-bar")
            .filter { !$0.isTerminated }
        guard running.count == 1, let app = running.first, let bundleURL = app.bundleURL,
              let bundle = Bundle(url: bundleURL), bundle.bundleIdentifier == "com.ethansk.codex-model-bar",
              let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(version), build >= (speed == "ultrafast" ? 60 : 61),
              let executable = bundle.executableURL, sameExecutable(app.executableURL, expected: executable) else { return nil }
        return (app, executable)
    }

    // NSBundle can return a URL relative to its MacOS folder while the running
    // application reports an absolute URL. Raw URL equality rejects the SAME
    // installed file on the M5. Keep exact file identity; normalize only the base
    // representation, not another path or executable. — GPT-6.1 Sol
    static func sameExecutable(_ reported: URL?, expected: URL) -> Bool {
        reported?.isFileURL == true && expected.isFileURL && reported?.absoluteURL == expected.absoluteURL
    }

    // The bar's versioned CLI relays to its already running signed desktop process. A bounded
    // failure never launches another bar, selects a different chat or retries. — GPT-6.1 Sol
    private static func send(_ request: Request) -> Receipt? {
        guard let (app, executable) = endpoint(speed: request.speed),
              let data = try? JSONEncoder().encode(request), data.count <= 4096 else { return nil }
        let process = Process(), input = Pipe(), output = Pipe()
        let finished = DispatchSemaphore(value: 0)
        process.executableURL = executable; process.arguments = ["--voice-speed-v1"]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run(); try input.fileHandleForWriting.write(contentsOf: data); try input.fileHandleForWriting.close()
        } catch { if process.isRunning { process.terminate() }; return nil }
        let remaining = Double(request.expiresAtMs) / 1000 - Date().timeIntervalSince1970
        guard remaining > 0, finished.wait(timeout: .now() + min(31, remaining + 0.5)) == .success else {
            if process.isRunning { process.terminate() }; return nil
        }
        guard !Task.isCancelled, process.terminationStatus == 0, !app.isTerminated,
              let bytes = try? output.fileHandleForReading.read(upToCount: 4097), bytes.count <= 4096 else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: bytes)
    }
}

// The existing call observer supplies the exact identity when native Voice opens before its
// saved thread exists. Only an H Chat-dispatched new call can arm this handoff. — GPT-6.1 Sol
struct ModelBarVoiceLaunch {
    enum Readiness: String {
        case notArmed, armed, waitingForCall, identityUnconfirmed, missingStart, wrongProcess, olderCall
        case titlePending, callEnded, callReplaced, expired, ready
    }
    private(set) var pending: (sent: Date, pid: Int32, call: VoicePeerCall?)?
    private(set) var readiness: Readiness = .notArmed
    private var navigationClaim: VoicePeerCall?
    mutating func arm(sent: Date, pid: Int32) { pending = (sent, pid, nil); navigationClaim = nil; readiness = .armed }
    mutating func cancel() { pending = nil; navigationClaim = nil; readiness = .notArmed }
    // Identity comes before Show Voice; a title is only required for the later
    // native composer read. Never wait for a title before showing the new chat.
    // Each bound call gets one navigation admission, without replay on uncertainty. — GPT-6.1 Sol
    mutating func takeNavigation(_ state: VoicePeerReceipt, at now: Date) -> VoicePeerCall? {
        _ = take(state, at: now, composerReady: false)
        guard readiness == .titlePending, let call = pending?.call, navigationClaim != call else { return nil }
        navigationClaim = call
        return call
    }
    mutating func take(_ state: VoicePeerReceipt, at now: Date, composerReady: Bool = true) -> VoicePeerCall? {
        guard var pending else { readiness = .notArmed; return nil }
        guard (0...30).contains(now.timeIntervalSince(pending.sent)) else {
            self.pending = nil; readiness = .expired; return nil
        }
        if pending.call != nil, state.status == .inactive {
            self.pending = nil; readiness = .callEnded; return nil
        }
        guard state.status == .active, let call = state.call else {
            readiness = state.status == .inactive ? .waitingForCall : .identityUnconfirmed; return nil
        }
        // Bind before waiting for a title. Otherwise a later manual/replacement call could
        // consume the first call's request. Unknown reads retain the binding; a proven End
        // or another active identity retires it. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        if let bound = pending.call, bound != call {
            self.pending = nil; readiness = .callReplaced; return nil
        }
        guard call.pid == pending.pid else { readiness = .wrongProcess; return nil }
        guard let started = state.startedAtMilliseconds else { readiness = .missingStart; return nil }
        guard Double(started) >= pending.sent.timeIntervalSince1970 * 1000 else { readiness = .olderCall; return nil }
        pending.call = call; self.pending = pending
        guard composerReady else { readiness = .titlePending; return nil }
        self.pending = nil
        readiness = .ready
        return call
    }
}
