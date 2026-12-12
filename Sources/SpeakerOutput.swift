// Configurable spoken speaker destinations and the existing microphone-preserving routing helper.
import Foundation
import Darwin

struct SpeakerDestination: Codable, Identifiable, Equatable {
    var id = UUID()
    var names: String
    var output: String
    var command: SpeakerDestinationCommand? = nil
}

// Ethan's per-output custom CLI replaces normal default-output selection. Only
// saved executable/arguments are used; recognized words never enter a shell.
// — GPT-6.1 Sol
struct SpeakerDestinationCommand: Codable, Equatable {
    var executable: String
    var arguments: [String] = []
    var workingDirectory: String? = nil
    var expectedState: String? = nil
    var thenSelectOutput: Bool? = nil
    var enabled: Bool? = nil
    // Optional typed audio-mode binding (Ethan, 8 December 2026). Only an explicitly saved,
    // known provider lets H Chat run this executable's fixed `status`/`stop` commands when
    // switching to another speaker. It is never inferred from the executable's name or from
    // the saved Start arguments. Stored as text so an unknown value from a newer build or a
    // hand edit can't make the whole speaker list fail to load; `issue` refuses it instead.
    // — Claude Opus 5.5
    var provider: String? = nil
    var isEnabled: Bool { enabled != false }
    var modeProvider: SpeakerModeProvider? { provider.flatMap(SpeakerModeProvider.init(rawValue:)) }

    var issue: String? {
        guard isEnabled else { return nil }
        guard executable.hasPrefix("/"), !executable.contains("\0"), executable.count <= 4096 else {
            return "Enter a full command path starting with /."
        }
        guard arguments.count <= 64, arguments.allSatisfy({ $0.count <= 4096 && !$0.contains("\0") }),
              workingDirectory.map({ $0.hasPrefix("/") && !$0.contains("\0") && $0.count <= 4096 }) != false,
              expectedState.map({ !$0.isEmpty && $0.count <= 128 && !$0.contains("\0") }) != false else {
            return "Check the command arguments, folder and expected state."
        }
        if provider != nil && modeProvider == nil { return "Choose a supported relay for this command." }
        return nil
    }

    // Bounded stdio uses the same native poll/termination pattern as the existing
    // Codex config client. A failed/uncertain script never falls back to routing.
    // The process control now lives in BoundedCommand so typed mode providers reuse
    // exactly the same limits; these messages are unchanged. — GPT-6.1 Sol, Claude Opus 5.5
    func run(dispatchBefore: Double? = nil, gate: SpeakerLaunchGate? = nil, timeout: TimeInterval = 30) -> SpeakerSwitchOutcome {
        guard isEnabled, issue == nil else {
            return .failure("The output command isn't an executable file.", beforeDispatch: true)
        }
        let data: Data, status: Int32
        switch BoundedCommand.run(executable: executable, arguments: arguments, workingDirectory: workingDirectory,
                                  dispatchBefore: dispatchBefore, gate: gate, timeout: timeout) {
        case .notExecutable: return .failure("The output command isn't an executable file.", beforeDispatch: true)
        case .expired: return .failure("The output command expired.", beforeDispatch: true)
        case .couldNotStart: return .failure("Couldn't start the output command.", beforeDispatch: true)
        case .timedOut: return .failure("The output command timed out. Its effect is unconfirmed.")
        case .unreadable: return .failure("Couldn't read the output command result.")
        case .tooLarge: return .failure("The output command returned too much text. Its effect is unconfirmed.")
        case .abnormalExit: return .failure("The output command didn't finish successfully. Its effect is unconfirmed.")
        case .exited(let code, let output): status = code; data = output
        }
        struct Result: Decodable { let ok: Bool; let state: String?; let message: String? }
        let result = try? JSONDecoder().decode(Result.self, from: data)
        if status != 0 {
            // A configured relay can explain a permission refusal in its JSON.
            // Keep that bounded display text separate from confirmation; never retry.
            // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            if result?.ok == false, let detail = BoundedCommand.displayText(result?.message) {
                return .failure("Output command: \(detail)")
            }
            return .failure("The output command didn't finish successfully. Its effect is unconfirmed.")
        }
        if let expectedState {
            guard let result, result.ok, result.state == expectedState else {
                return .failure("The output command didn't confirm the expected state.")
            }
        }
        return .init(phase: expectedState == nil ? .submitted : .confirmed,
                     message: expectedState.map { "Output command confirmed: \($0)." } ?? "Output command completed. Audio routing wasn't checked.")
    }
}

// One bounded child-process runner shared by saved output commands and typed mode providers.
// It launches the saved executable directly (no shell), gives it no input, discards stderr
// (an unread stderr pipe could otherwise fill and block the child), caps stdout at 64 KiB and
// enforces one overall deadline. A stuck child is terminated, then killed. `dispatchBefore`
// is checked immediately before launch so an expired request never starts anything.
// Extracted unchanged from SpeakerDestinationCommand.run. — GPT-6.1 Sol, Claude Opus 5.5
enum BoundedCommand {
    enum Result: Equatable {
        case notExecutable, expired, couldNotStart
        // The child may already have acted for these: callers must treat its effect as unknown.
        case timedOut, unreadable, tooLarge, abnormalExit
        case exited(status: Int32, output: Data)
    }

    // `gate`, when given, is admitted after all preflight and process setup, immediately before
    // `process.run()`, and told the moment the child started (review r2 follow-up).
    static func run(executable: String, arguments: [String], workingDirectory: String?,
                    dispatchBefore: Double? = nil, gate: SpeakerLaunchGate? = nil, timeout: TimeInterval) -> Result {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return .notExecutable }
        let process = Process(), pipe = Pipe(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in done.signal() }
        let deadline = ProcessInfo.processInfo.systemUptime + max(0.01, min(timeout, 30))
        defer {
            if process.isRunning {
                process.terminate()
                if done.wait(timeout: .now() + 1) != .success, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        do {
            guard dispatchBefore.map({ ProcessInfo.processInfo.systemUptime <= $0 }) != false else { return .expired }
            if let gate, !gate.admit() { return .expired }
            try process.run()
            gate?.started()
        } catch { return .couldNotStart }
        try? pipe.fileHandleForWriting.close()
        let fd = pipe.fileHandleForReading.fileDescriptor
        var data = Data(), bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return .timedOut }
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&item, 1, Int32(ceil(remaining * 1000)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return .timedOut }
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { return .unreadable }
            if count == 0 { break }
            guard data.count + count <= 65536 else { return .tooLarge }
            data.append(contentsOf: bytes.prefix(count))
        }
        guard done.wait(timeout: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime)) == .success,
              process.terminationReason == .exit else { return .abnormalExit }
        return .exited(status: process.terminationStatus, output: data)
    }

    // A command's own explanation, shown as plain text: one line, no control characters,
    // at most 240 characters. Never used as proof of success. — GPT-6.1 Sol
    static func displayText(_ message: String?) -> String? {
        guard let message else { return nil }
        let readable = message.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let detail = String(String(String.UnicodeScalarView(readable)).prefix(240))
        return detail.isEmpty ? nil : detail
    }
}

// HEADSET MODE DEPARTURE (Ethan, 8 December 2026). After a natural Headset test, “Switch audio
// computer” reported Confirmed twice while Scarlett to Headset Relay was still running and still
// held the Scarlett monitor mute: macOS was already on Scarlett, so selecting it changed nothing
// and the relay never saw a route change. The old per-destination Stop hooks were removed by
// Ethan and must stay removed. Instead the Headset command carries an explicit typed provider,
// and leaving that mode for ANY other speaker (including one already selected) first reads the
// provider's status and, only when it is running, stops it once. Ordinary selection, and its
// success, happen only after a complete stopped acknowledgement.
//
// Relay contract (RELAY-PROVIDER-CONTRACT.md, kept with the relay app outside this repository):
//   - endpoint: the executable saved on the Headset command (no personal path in source)
//   - fixed argv ["status"] (read-only) and ["stop"] (directional, idempotent)
//   - a stopped acknowledgement needs exit 0, ok true, state "stopped", running false,
//     busy false and ownsMonitorMute false, all present as real JSON booleans
//   - when the relay app isn't running the CLI answers a reduced stopped result with no
//     busy/ownsMonitorMute. That doesn't prove the physical monitor mute was restored, so it
//     is refused rather than filled in.
//   - after a failed Start the relay stays "error" (or "permission_required") until stopped. A
//     fully known idle one (every flag present and false) takes the same single Stop and needs
//     the same complete acknowledgement (review r3, F1).
// Nothing here touches the microphone, the alert output, H Chat's capture or Codex Voice.
// — Claude Opus 5.5
enum SpeakerModeProvider: String, CaseIterable, Codable {
    case scarlettRelayV1
    var bundleID: String {
        switch self { case .scarlettRelayV1: return "com.ethansk.ScarlettEPOSRelay" }
    }
    // User-facing product name of the relay app; it appears in results and the setting.
    var title: String {
        switch self { case .scarlettRelayV1: return "Scarlett to Headset Relay" }
    }
    static let statusArguments = ["status"]
    static let stopArguments = ["stop"]
}

// One configured provider endpoint. Two destinations naming the same executable in the same
// working folder are one relay, so `key` (provider + standardized path + standardized working
// folder) dedups them and identifies the destination's own mode. A different working folder is a
// different launch, so it is never relabelled as the same endpoint or the same queued plan
// (review r1, 8 December 2026). — Claude Opus 5.5
struct SpeakerModeEndpoint: Equatable {
    let provider: SpeakerModeProvider
    let executable: String
    let workingDirectory: String?
    var key: String { provider.rawValue + "\u{0}" + executable + "\u{0}" + (workingDirectory ?? "") }

    // Only an enabled, valid command with a known provider binds a mode. A disabled command keeps
    // its details but uses ordinary routing, so it is not consulted either. An arbitrary custom
    // command without a provider is never probed.
    init?(_ command: SpeakerDestinationCommand?) {
        guard let command, command.isEnabled, command.issue == nil, let provider = command.modeProvider else { return nil }
        self.provider = provider
        self.executable = URL(fileURLWithPath: command.executable).standardizedFileURL.path
        self.workingDirectory = command.workingDirectory.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path }
    }
}

// The live permission behind one speaker transaction (review r2, 8 December 2026).
//
// Bug it guards against: the r1 patch handed the detached selector only the largest numeric
// deadline. While a 15-second status read was running, End, a listening stop or turning the
// command off invalidated the spoken request's SpokenDispatchPermission, but the unexpired number
// still let Stop and the route launch. After a Stop the deadline was dropped with no cancellation
// check at all.
//
// Contract:
// - Members are the admitted receipts' EXISTING locked permissions (never copies). An in-flight
//   join adds its own permission. The control API supplies one deadline-only permission.
// - `ticket()` is nil unless at least one member still permits. Before the first real effect a
//   member must be unexpired and uncancelled; afterwards only cancellation matters.
// - Every launch goes through a `SpeakerLaunchGate` (review r2 follow-up, below). The gate asks
//   for a fresh ticket at the last moment, inside the code that performs the write: right before
//   `process.run()` for status, Stop, the destination command and the audio helper, and right
//   before the CoreAudio output write. Device listing, favourites and process setup all happen
//   before that final check, so a request cancelled during them changes nothing.
// - `launched(_:)` is called by the gate the moment the FIRST real effect started (Stop, the
//   destination's command, or the route), not after waiting for its answer. It retires capture
//   age through the existing didDispatch for exactly the members that were live at that final
//   check; they are "carried". Members that had already expired or been cancelled are not
//   resurrected and don't own the result (`owns` is false, so the owner finishes them as
//   superseded rather than Confirmed). A read-only status is not an effect and retires nothing.
// - Thread-safe: read off the main actor by the detached selector; GateModel only joins and asks
//   `owns` on the main actor. No MainActor state is read from the detached work. — Claude Opus 5.5
final class SpeakerDispatchAuthority: @unchecked Sendable {
    // `issuedAt` is the member count when the ticket was issued: anyone who joins after it is
    // joining the step this ticket is about to launch.
    struct Ticket { let receipts: [UUID]; let deadline: Double?; var issuedAt = 0 }
    private let lock = NSLock()
    private var members: [(receipt: UUID, permission: SpokenDispatchPermission)]
    private var carried: Set<UUID>?   // nil until the first real effect launched.

    init(_ members: [(UUID, SpokenDispatchPermission)]) { self.members = members.map { (receipt: $0.0, permission: $0.1) } }
    // Agent Control: one request bounded only by its own deadline, on the same uptime clock as
    // BoundedCommand. Nil means unbounded (direct calls and tests that don't care).
    convenience init(deadline: Double?) {
        self.init([(UUID(), SpokenDispatchPermission(expires: deadline, clock: { ProcessInfo.processInfo.systemUptime }))])
    }

    var hasLaunched: Bool { lock.lock(); defer { lock.unlock() }; return carried != nil }
    // After `ticket()` returned nil: true when the request ran out of time rather than being
    // cancelled. Only possible before launch; afterwards age is retired, so only cancellation ends it.
    var expired: Bool {
        lock.lock(); defer { lock.unlock() }
        return carried == nil && members.contains { !$0.permission.isCancelled }
    }

    // A matching request joined while this selection was in flight. Its transfer already passed
    // on the main actor. Once an effect has started, the joiner shares that action, so its age is
    // retired too, as it would have been had it been there at launch.
    func join(_ receipt: UUID, _ permission: SpokenDispatchPermission) {
        lock.lock(); defer { lock.unlock() }
        members.append((receipt: receipt, permission: permission))
        if carried != nil, permission.permits() { permission.didDispatch(); carried?.insert(receipt) }
    }

    func ticket() -> Ticket? {
        lock.lock(); defer { lock.unlock() }
        let live = members.filter { carried?.contains($0.receipt) != false && $0.permission.permits() }
        guard !live.isEmpty else { return nil }
        // Before launch the latest live deadline bounds the launch itself; one unbounded member,
        // or a retired age after launch, means no numeric bound (cancellation is still checked).
        let deadlines = live.map(\.permission.deadline)
        let deadline = carried == nil && !deadlines.contains(where: { $0 == nil }) ? deadlines.compactMap { $0 }.max() : nil
        return Ticket(receipts: live.map(\.receipt), deadline: deadline, issuedAt: members.count)
    }

    func launched(_ ticket: Ticket) {
        lock.lock(); defer { lock.unlock() }
        guard carried == nil else { return }
        // Bug found by the existing owner fixtures (r2 Mac Mini run): a matching request that
        // joined while this first step was already running (after its ticket, before it returned)
        // joined that very step, so it carries it too if it is still live. — Claude Opus 5.5
        let joinedDuringLaunch = members.count > ticket.issuedAt
            ? members[ticket.issuedAt...].filter { $0.permission.permits() }.map(\.receipt) : []
        let live = Set(ticket.receipts + joinedDuringLaunch)
        for member in members where live.contains(member.receipt) { member.permission.didDispatch() }
        carried = live
    }

    // Review r3 (F2, Fable and Astra, 8 December 2026). Bug: a success with no launch (the output
    // was already selected, or a typed Stop row whose relay was already stopped) went to every
    // admitted or joined participant, because `owns` was true for all until an effect launched. A
    // participant that had expired or been cancelled during the reads was then finished as
    // Confirmed, and a repeated command could even count it. Such a success now records who was
    // live at its final check (the ticket just admitted, or a fresh one); only they own it, and
    // the owner supersedes the rest. A read is not a launch: no didDispatch, no age retired, and
    // `carried` stays nil. Failures with no effect keep `owns` true for everyone, as before.
    // — Claude Opus 5.5
    private var observedOwners: Set<UUID>?

    func observed(_ ticket: Ticket) {
        lock.lock(); defer { lock.unlock() }
        guard carried == nil else { return }   // After a real effect its carriers own the result.
        observedOwners = Set(ticket.receipts)
    }

    // Before any effect every participant shares the (nothing-happened) result, unless a no-effect
    // success recorded who was live when it was observed. After an effect, only the participants
    // that carried it do.
    func owns(_ receipt: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let carried { return carried.contains(receipt) }
        return observedOwners?.contains(receipt) ?? true
    }
}

// The last-moment check for one launch (review r2 follow-up, 8 December 2026).
//
// Bug it guards against (found by GPT-6.2 Astra's r2 review): r2 took the ticket before the
// final preflight and handed only its number onward. After a Stop the number is nil, so a request
// cancelled while CoreAudio devices were being listed, or while the helper's favourites were read
// or a process was being set up, still changed the output. `launched` also ran only after the
// child answered, so a valid join could age out during a long Stop, and with several participants
// an earlier one that expired during preflight could still be reported Confirmed.
//
// Contract: the code that performs a write calls `admit()` immediately before it (after every
// blocking preflight) and `started()` as soon as the write has begun. `admit()` takes a fresh
// ticket from the authority; false means nothing may launch and `refused` becomes true, so the
// caller reports the request as ended instead of as a routing failure. `started()` records the
// participants of that final check (effect gates only; status is read-only). No lock is held
// while the child runs or the hardware is called. — Claude Opus 5.5
final class SpeakerLaunchGate: @unchecked Sendable {
    private let lock = NSLock()
    private let authority: SpeakerDispatchAuthority
    private let effect: Bool
    // The numeric bound when this gate was issued. Informational: `admit()` checks each live
    // member's own expiry, which is what actually decides.
    let deadline: Double?
    private var pending: SpeakerDispatchAuthority.Ticket?
    private var wasRefused = false

    init(_ authority: SpeakerDispatchAuthority, effect: Bool, deadline: Double?) {
        self.authority = authority; self.effect = effect; self.deadline = deadline
    }

    func admit() -> Bool {
        let ticket = authority.ticket()
        lock.lock(); defer { lock.unlock() }
        pending = ticket
        if ticket == nil { wasRefused = true }
        return ticket != nil
    }

    func started() {
        lock.lock(); let ticket = pending; lock.unlock()
        guard effect, let ticket else { return }
        authority.launched(ticket)
    }

    // The admitted check found nothing to change and the caller reports success without a
    // launch (review r3, F2): only the participants of this final check own that result.
    func observed() {
        lock.lock(); let ticket = pending; lock.unlock()
        guard let ticket else { return }
        authority.observed(ticket)
    }

    // True when the final check found no live participant: cancelled or expired at the write.
    var refused: Bool { lock.lock(); defer { lock.unlock() }; return wasRefused }
}

extension SpeakerDispatchAuthority {
    // A gate for the next launch, or nil when nobody is live even now (checked early too, so a
    // request that already ended doesn't start a status read).
    func gate(effect: Bool) -> SpeakerLaunchGate? {
        guard let ticket = ticket() else { return nil }
        return SpeakerLaunchGate(self, effect: effect, deadline: ticket.deadline)
    }
}

// How H Chat talks to a provider. Production launches the saved executable through
// BoundedCommand; tests inject a recorder or harmless fixture scripts. — Claude Opus 5.5
struct SpeakerModeTransport: Sendable {
    // The gate is checked by the transport immediately before it launches; a refused gate
    // returns `.expired` without launching. Fakes must do the same (see the tests).
    var run: @Sendable (_ endpoint: SpeakerModeEndpoint, _ arguments: [String], _ gate: SpeakerLaunchGate, _ timeout: TimeInterval) -> BoundedCommand.Result
    static let process = Self { endpoint, arguments, gate, timeout in
        BoundedCommand.run(executable: endpoint.executable, arguments: arguments, workingDirectory: endpoint.workingDirectory,
                           gate: gate, timeout: timeout)
    }
}

enum SpeakerModeDeparture {
    enum Result {
        case clear(stopped: [SpeakerModeEndpoint])
        case refused(SpeakerSwitchOutcome)
    }
    // Status is read-only and normally answers within its control socket's 12-second timeout.
    static let statusTimeout: TimeInterval = 15
    static let stopTimeout: TimeInterval = 30

    // The parsed fields of a status or Stop answer. Every field must be present with its real
    // JSON type; a missing field stays nil and is never treated as false. — Claude Opus 5.5
    struct Report {
        let ok: Bool?, state: String?, running: Bool?, busy: Bool?, ownsMonitorMute: Bool?, message: String?
        let sourceUID: String?, destinationUID: String?, targetOutputUID: String?, muteMonitors: Bool?
        init?(_ data: Data) {
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            func flag(_ key: String) -> Bool? {
                guard let number = object[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                return number.boolValue
            }
            sourceUID = object["sourceUID"] as? String
            destinationUID = object["destinationUID"] as? String
            targetOutputUID = object["targetOutputUID"] as? String
            muteMonitors = flag("muteMonitors")
            ok = flag("ok"); running = flag("running"); busy = flag("busy"); ownsMonitorMute = flag("ownsMonitorMute")
            state = object["state"] as? String
            message = object["message"] as? String
        }
        // The complete stopped acknowledgement: nothing left to clean up.
        var isCleanlyStopped: Bool {
            ok == true && state == "stopped" && running == false && busy == false && ownsMonitorMute == false
        }
        // Actively relaying and idle enough to accept Stop. Owning the monitor mute is expected here.
        var isRunning: Bool {
            ok == true && state == "running" && running == true && busy == false && ownsMonitorMute != nil
        }
        // Review r3 (F1, Fable and Astra, 8 December 2026): after a failed Start (for example the
        // headset was off) the relay stays in "error", or "permission_required" without Microphone
        // consent, until something stops it. Every later switch to another speaker was refused, so
        // one failed Headset start blocked Computer, Kitchen and Bose. The relay's own Stop
        // returns that idle state to a complete stopped status, so this exact, fully known idle
        // state may take the same single gated Stop with the same strict acknowledgement. Every
        // flag must be present and false: an error that still owns the monitor mute, is busy or is
        // missing a field stays refused. — Claude Opus 5.5
        var isIdleAfterFailedStart: Bool {
            ok == true && (state == "error" || state == "permission_required")
                && running == false && busy == false && ownsMonitorMute == false
        }
    }

    // Leave every configured mode other than the destination's own. Runs inside the existing
    // serial speaker owner, so cleanup and the following selection are one transaction. Every
    // launch first asks `authority` for a live ticket (review r2): a cancelled or expired request
    // never starts status, Stop or anything after them.
    static func leave(_ endpoints: [SpeakerModeEndpoint], keeping own: SpeakerModeEndpoint?, authority: SpeakerDispatchAuthority,
                      transport: SpeakerModeTransport,
                      beforeStop: (SpeakerModeEndpoint, Report) -> String? = { _, _ in nil }) -> Result {
        var seen = Set<String>(), stopped: [SpeakerModeEndpoint] = []
        for endpoint in endpoints where endpoint.key != own?.key && seen.insert(endpoint.key).inserted {
            let title = endpoint.provider.title
            // 1. Read-only status. Nothing has changed yet, so any refusal is "before dispatch"
            //    unless an earlier endpoint in this same transaction was already stopped. Status is
            //    not an effect, so it retires no capture age.
            guard let statusGate = authority.gate(effect: false) else { return ended(after: stopped, authority) }
            let status = transport.run(endpoint, SpeakerModeProvider.statusArguments, statusGate, statusTimeout)
            let report: Report
            switch status {
            // The gate refused at launch: cancelled or expired, reported as such.
            case .expired: return ended(after: stopped, authority)
            case .exited(0, let data):
                guard let parsed = Report(data) else { return refuse(SpeakerSwitchText.unreadable(title), after: stopped) }
                report = parsed
            case .exited(_, let data):
                return refuse(explained(Report(data), SpeakerSwitchText.unreadable(title), title), after: stopped)
            default: return refuse(SpeakerSwitchText.unreadable(title), after: stopped)
            }
            if report.isCleanlyStopped { continue } // Already stopped with no owned mute: no Stop needed.
            guard report.isRunning || report.isIdleAfterFailedStart else {
                // Busy, stopping, restoration_required, an error that owns the monitor mute or lacks
                // a field, unknown, a stopped answer that still owns the monitor mute, or the reduced
                // app-absent answer: never Stop blindly or route.
                let reason: String
                if report.busy == true || report.state == "stopping" { reason = SpeakerSwitchText.busy(title) }
                else if report.state == "restoration_required" || report.ownsMonitorMute == true {
                    reason = SpeakerSwitchText.muteNotRestored(title)
                } else if report.ok == true && report.state == "stopped" && report.running == false {
                    reason = SpeakerSwitchText.muteUnconfirmed(title)
                } else { reason = SpeakerSwitchText.unreadable(title) }
                return refuse(explained(report, reason, title), after: stopped)
            }
            // 2. Stop once (running, or idle after a failed Start). The request must still be live
            //    immediately before launch (the status read can take up to 15 s, long enough for End
            //    or a disabled command). Its launch is the transaction's first real effect: capture
            //    age retires for the participants that were live at that moment, cancellation keeps
            //    applying. A timed-out or unconfirmed Stop is never repeated here, and nothing routes
            //    after it.
            // The gate records the participants the moment Stop launches (inside the transport),
            // so a join admitted during a long Stop shares it even if the original age runs out
            // while H Chat waits for the answer.
            if let reason = beforeStop(endpoint, report) { return refuse(reason, after: stopped) }
            guard let stopGate = authority.gate(effect: true) else { return ended(after: stopped, authority) }
            let result = transport.run(endpoint, SpeakerModeProvider.stopArguments, stopGate, stopTimeout)
            let unconfirmed = SpeakerSwitchText.stopUnconfirmed(title)
            switch result {
            case .notExecutable, .couldNotStart:
                return refuse(SpeakerSwitchText.couldNotStart(title), after: stopped)
            case .expired: return ended(after: stopped, authority)
            // This Stop launched, so its own failure is never "before dispatch".
            case .exited(0, let data):
                guard let ack = Report(data), ack.isCleanlyStopped else {
                    return refuse(explained(Report(data), unconfirmed, title), after: stopped, launched: true)
                }
                stopped.append(endpoint)
            case .exited(_, let data): return refuse(explained(Report(data), unconfirmed, title), after: stopped, launched: true)
            default: return refuse(unconfirmed, after: stopped, launched: true)
            }
        }
        return .clear(stopped: stopped)
    }

    // The request was cancelled or expired before the next launch. Before any Stop nothing
    // changed; after one, say what did change and that audio wasn't switched.
    static func ended(after stopped: [SpeakerModeEndpoint], _ authority: SpeakerDispatchAuthority) -> Result {
        .refused(SpeakerOutput.Arrival(stopped: stopped, command: nil, note: nil).ended(expired: authority.expired))
    }

    // Nothing changed yet → failed before dispatch. After an earlier Stop in this transaction the
    // audio already changed, so the outcome is unknown.
    // Review r3 (F3): with two bound relays (different executable or working folder), a refusal
    // for the second one used to drop "Stopped …" for the first, and the second one's Stop
    // failures skipped even the phase change. Every refusal now goes through the same partial
    // result as the destination's own (`Arrival.finish`): verified Stops first, then the failing
    // relay's explanation. Only provider titles appear, never a saved path. — Claude Opus 5.5
    private static func refuse(_ message: String, after stopped: [SpeakerModeEndpoint], launched: Bool = false) -> Result {
        let arrival = SpeakerOutput.Arrival(stopped: stopped, command: nil, note: SpeakerOutput.stopNote(stopped))
        return .refused(arrival.finish(.failure(message, beforeDispatch: !launched && stopped.isEmpty)))
    }
    // Prefer the relay's own bounded explanation, keeping H Chat's "wasn't switched" ending.
    private static func explained(_ report: Report?, _ fallback: String, _ title: String) -> String {
        guard let detail = BoundedCommand.displayText(report?.message) else { return fallback }
        return SpeakerSwitchText.relayDetail(title, detail)
    }
}

// Every result string this feature adds, in one place so wording review edits one list. Drafted
// against the product-copy guide (full corrections + historical examples); see the handoff for the
// side-by-side references. `title` is the provider's product name. — Claude Opus 5.5
enum SpeakerSwitchText {
    static func busy(_ title: String) -> String { "\(title) is busy. Audio wasn't switched." }
    static func muteNotRestored(_ title: String) -> String { "\(title) hasn't restored the monitor mute. Audio wasn't switched." }
    static func muteUnconfirmed(_ title: String) -> String { "\(title) didn't confirm the monitor mute was restored. Audio wasn't switched." }
    static func unreadable(_ title: String) -> String { "Couldn't read \(title) status. Audio wasn't switched." }
    // The relay's text may not end with punctuation; never run it into the next sentence.
    static func relayDetail(_ title: String, _ detail: String) -> String {
        let sentence = detail.last.map { ".!?".contains($0) } == true ? detail : detail + "."
        return "\(title): \(sentence) Audio wasn't switched."
    }
    static func couldNotStart(_ title: String) -> String { "Couldn't start \(title). Audio wasn't switched." }
    static func stopUnconfirmed(_ title: String) -> String { "\(title) didn't confirm it stopped. Audio wasn't switched." }
    // Keep absence and actual name ambiguity separate (Ethan's Bathroom report, 8 December).
    static let unavailable = "Connect this output in macOS Sound settings."
    static let duplicate = "Outputs with the same name must be renamed first."
    static let reconnectAttempted = "Reconnect attempted."
    static let expired = "The speaker request expired."
    static func stopped(_ title: String) -> String { "Stopped \(title)." }
    static func alreadyStopped(_ title: String) -> String { "\(title) is already stopped." }
    // Review r2: cancellation (End, listening stopped, command turned off) between steps.
    static let ended = "The speaker request was cancelled before anything changed."
    static func endedAfterStop(_ titles: [String]) -> String {
        titles.map(stopped).joined(separator: " ") + " The speaker request was cancelled. Audio wasn't switched."
    }
    // Reuses "Output command completed." from the existing unverified-success result.
    static let endedAfterCommand = "Output command completed. The speaker request was cancelled. The output wasn't selected."
    // Review r3 (F4): a saved speaker command names a relay this build can't use. Reuses the
    // settings issue's "supported relay" wording.
    static let unsupportedRelay = "A speaker command uses an unsupported relay. Audio wasn't switched."
}

struct SpeakerOutputSettings: Codable, Equatable {
    static let defaultsKey = "speakerOutputSettings"
    private static let previousPrefixes = "Switch speakers\nSwitch audio\nChange audio"
    private static let singularPrefixes = previousPrefixes + "\nSwitch speaker"
    private static let returnPrefixes = singularPrefixes + "\nSwitch back"
    private static let outputPrimaryPrefixes = "Switch output\n" + returnPrefixes
    static let defaultPrefixes = "Switch audio\nSwitch output\nSwitch speakers\nChange audio\nSwitch speaker\nSwitch back"
    var prefixes = defaultPrefixes
    var destinations: [SpeakerDestination] = []
    var prefixSpellings: [String: [String]]?

    static func builtInSpellings(for prefix: String) -> [String] {
        switch PhraseList.key(prefix) {
        case "switchoutput": return ["Switch the output", "Change output"]
        case "switchspeakers": return ["Switch the speakers", "Change speakers"]
        case "switchspeaker": return ["Switch the speaker", "Change speaker"]
        case "switchaudio": return ["Switch the audio", "Switch output"]
        case "changeaudio": return ["Change the audio", "Change output"]
        case "switchback": return ["Switch back over"]
        default: return []
        }
    }

    func cleaned() -> Self {
        var settings = self
        let rows = Self.lines(prefixes)
        settings.prefixes = rows.joined(separator: "\n")
        let keys = Set(rows.map(PhraseList.key))
        settings.prefixSpellings = prefixSpellings?.filter { keys.contains($0.key) }
        if settings.prefixSpellings?.isEmpty == true { settings.prefixSpellings = nil }
        for index in settings.destinations.indices {
            settings.destinations[index].names = Self.lines(destinations[index].names).joined(separator: "\n")
        }
        return settings
    }

    // A shipped spelling must never switch off previously valid commands.
    // `plurals` (Switch audio's default-on Plurals choice) also adds each prefix's and
    // spelling's PluralForms, such as “Switch outputs”, under the same rule: one at a time,
    // kept only when it adds no ambiguity or conflict. Since 5 December it also adds each
    // speaker name's PluralForms.namePlural (“Headset” → “Headsets”) the same way. The result
    // is a derived copy; saved prefixes, names and spelling lists are never rewritten.
    // — Claude Opus 5.5
    func omittingConflictingBuiltIns(avoiding otherPatterns: [PhrasePattern], plurals: Bool = false, literalPhrases: [String] = []) -> Self {
        var conflicts = SpeakerPhraseConflicts(otherPatterns)
        var settings = self
        let stockPrefixes = Self.lines(prefixes).filter { prefixSpellings?[PhraseList.key($0)] == nil }
        var overrides = prefixSpellings ?? [:]
        for prefix in stockPrefixes { overrides[PhraseList.key(prefix)] = [] }
        settings.prefixSpellings = overrides
        for prefix in stockPrefixes {
            let key = PhraseList.key(prefix)
            for spelling in Self.builtInSpellings(for: prefix) {
                settings.prefixSpellings?[key, default: []].append(spelling)
                if settings.issue != nil || settings.conflictingPhrase(using: &conflicts, alternateSpellings: true) != nil {
                    settings.prefixSpellings?[key]?.removeLast()
                }
            }
        }
        guard plurals else { return settings }
        var known = Set(settings.prefixForms(alternateSpellings: true).map { PhraseList.key($0.text) })
        for prefix in Self.lines(prefixes) {
            let key = PhraseList.key(prefix)
            let listed = settings.prefixSpellings?[key] ?? []
            for plural in ([prefix] + listed).compactMap(PluralForms.plural(of:))
            where known.insert(PhraseList.key(plural)).inserted && !PluralForms.appears(plural, inAny: literalPhrases) {
                settings.prefixSpellings?[key, default: []].append(plural)
                if settings.issue != nil || settings.conflictingPhrase(using: &conflicts, alternateSpellings: true) != nil {
                    settings.prefixSpellings?[key]?.removeLast()
                }
            }
        }
        return settings.addingNamePlurals(conflicts: &conflicts, literalPhrases: literalPhrases)
    }

    // Ethan's missed “Switch audio headsets” (5 December 2026, 00:26:17 GMT): the prefix was
    // pluralised but the saved name “Headset” was matched only exactly. A name's plural is
    // skipped when any saved name already has those words, and when any command it would form
    // lies inside a custom-script phrase. The remaining plurals are first validated together:
    // ambiguity and conflicts only grow as phrases are added, so when all of them pass, adding
    // them one at a time would keep every one, and the usual case pays for one validation.
    // Otherwise each is tried in saved order and kept only when it adds no ambiguity or
    // conflict, so a plural can never disable a valid speaker command.
    // Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
    private func addingNamePlurals(conflicts: inout SpeakerPhraseConflicts, literalPhrases: [String]) -> Self {
        var claimed = Set(destinations.flatMap { Self.lines($0.names) }.map(PhraseList.key))
        let forms = prefixForms(alternateSpellings: true)
        var additions: [(destination: Int, plural: String)] = []
        for (index, destination) in destinations.enumerated() {
            for name in Self.lines(destination.names) {
                guard let plural = PluralForms.namePlural(of: name), claimed.insert(PhraseList.key(plural)).inserted,
                      !forms.contains(where: { PluralForms.appears("\($0.text)\($0.connector) \(plural)", inAny: literalPhrases) })
                else { continue }
                additions.append((index, plural))
            }
        }
        func adding(_ chosen: ArraySlice<(destination: Int, plural: String)>, to settings: Self) -> Self {
            var next = settings
            for addition in chosen { next.destinations[addition.destination].names += "\n" + addition.plural }
            return next
        }
        guard !additions.isEmpty else { return self }
        let all = adding(additions[...], to: self)
        if all.issue == nil, all.conflictingPhrase(using: &conflicts, alternateSpellings: true) == nil { return all }
        // An already invalid list can't gain anything; skip the per-name checks. — Claude Opus 5.5
        guard issue == nil, conflictingPhrase(using: &conflicts, alternateSpellings: true) == nil else { return self }
        var settings = self
        for index in additions.indices {
            let next = adding(additions[index...index], to: settings)
            if next.issue == nil, next.conflictingPhrase(using: &conflicts, alternateSpellings: true) == nil { settings = next }
        }
        return settings
    }

    private func prefixForms(alternateSpellings: Bool) -> [(text: String, connector: String)] {
        Self.lines(prefixes).flatMap { prefix in
            let alternate = prefixSpellings?[PhraseList.key(prefix)] ?? Self.builtInSpellings(for: prefix)
            let forms = alternateSpellings ? [prefix] + alternate : [prefix]
            return forms.flatMap { form in
                Self.connectors(for: prefix).map { (form, $0) }
            }
        }
    }

    // Every explicitly bound audio mode, one per relay endpoint, in saved order. Ordinary rows
    // (no command) and arbitrary custom commands contribute nothing. — Claude Opus 5.5
    var modeEndpoints: [SpeakerModeEndpoint] {
        var seen = Set<String>()
        return destinations.compactMap { SpeakerModeEndpoint($0.command) }.filter { seen.insert($0.key).inserted }
    }
    // Review r3 (F4, Astra, 8 December 2026). Bug: `modeEndpoints` silently leaves out an enabled
    // command whose saved provider H Chat can't use (an unknown value from a newer build or a hand
    // edit, or a provider on an invalid command). Speech was already off for such a list (`issue`),
    // but Agent Control's output.switch could still select another output under that incomplete
    // plan, without stopping the relay that row claims. Both selection paths refuse while this is
    // true, before any status, Stop or route. Disabled rows and rows without a provider don't
    // count, and the list stays loaded and editable so it can be corrected. — Claude Opus 5.5
    var hasUnresolvedModeProvider: Bool {
        destinations.contains { destination in
            guard let command = destination.command, command.isEnabled, command.provider != nil else { return false }
            return SpeakerModeEndpoint(command) == nil
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: defaultsKey), let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }
    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
    // Upgrade the original editable prefix list once. A custom list or a later deletion wins.
    func upgradingDefaultPrefixes(in defaults: UserDefaults, avoiding otherPatterns: [PhrasePattern]) -> Self? {
        let originalUpgrade = "speakerSingularPrefix20261120"
        let returnUpgrade = "speakerReturnPrefix20261122"
        guard !defaults.bool(forKey: returnUpgrade) else { return nil }
        let isOriginal = !defaults.bool(forKey: originalUpgrade) && prefixes == Self.previousPrefixes
        defer {
            defaults.set(true, forKey: originalUpgrade)
            defaults.set(true, forKey: returnUpgrade)
        }
        guard isOriginal || prefixes == Self.singularPrefixes else { return nil }
        var upgraded = self
        upgraded.prefixes = Self.defaultPrefixes
        let effective = upgraded.omittingConflictingBuiltIns(avoiding: otherPatterns)
        guard effective.issue == nil, effective.conflictingPhrase(with: otherPatterns) == nil else { return nil }
        upgraded.save(to: defaults)
        return upgraded
    }
    // Promote Ethan's “Switch audio” on stock lists while keeping the older phrases usable
    // with alternate spellings off. A previously removed “Switch output” stays removed.
    func promotingAudioDefault(in defaults: UserDefaults, avoiding otherPatterns: [PhrasePattern]) -> Self? {
        let key = "speakerAudioPrimary20261201"
        guard !defaults.bool(forKey: key) else { return nil }
        defer { defaults.set(true, forKey: key) }
        let needsOutputAlias = prefixes == Self.returnPrefixes && !defaults.bool(forKey: "speakerOutputPrimary20261128")
        guard prefixes == Self.outputPrimaryPrefixes || needsOutputAlias else { return nil }
        var next = self
        next.prefixes = Self.defaultPrefixes
        let effective = next.omittingConflictingBuiltIns(avoiding: otherPatterns)
        guard effective.issue == nil, effective.conflictingPhrase(with: otherPatterns) == nil else { return nil }
        next.save(to: defaults)
        return next
    }
    // Ethan wants requested dictionary additions in every build, not only his local settings.
    // Upgrade aliases on the configured headset once, without inserting personal hardware.
    // Other destinations and later deletions win. Found by Gemini 4 Neon.
    // Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func addingHeadsetDefault(in defaults: UserDefaults, avoiding otherPatterns: [PhrasePattern]) -> Self? {
        let key = "speakerHeadsetDefault20261128"
        guard !defaults.bool(forKey: key) else { return nil }
        let output = "JLab GO Work Pop"
        guard let index = destinations.firstIndex(where: { $0.output == output }) else { return nil }
        defer { defaults.set(true, forKey: key) }
        var next = self
        for name in ["Headset", "Headphones", "JLab", output] where !Self.lines(next.destinations[index].names).contains(name) {
            let before = next.destinations[index].names
            next.destinations[index].names = ([before, name].filter { !$0.isEmpty }).joined(separator: "\n")
            if next.issue != nil || next.conflictingPhrase(with: otherPatterns) != nil { next.destinations[index].names = before }
        }
        if next.destinations[index].names.isEmpty { next.destinations.remove(at: index) }
        guard next != self else { return nil }
        next.save(to: defaults)
        return next
    }
    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !PhraseMatcher.words($0).isEmpty }
    }
    // “Switch back now to the kitchen speakers” must still name a configured output.
    // A bare “switch back” never chooses a previous or inferred device.
    static func connectors(for prefix: String) -> [String] {
        PhraseMatcher.words(prefix) == ["switch", "back"]
            ? [" to", " to the", " now to", " now to the"]
            : ["", " to"]
    }
    // Ambiguous destination names cannot safely choose a device. Identical aliases for one
    // output are harmless; a prefix of another destination could fire before its final word.
    var issue: String? { issue(alternateSpellings: true) }
    private func issue(alternateSpellings: Bool) -> String? {
        var names: [([String], String)] = []
        for destination in destinations {
            let output = destination.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !output.isEmpty, !Self.lines(destination.names).isEmpty else { return "Enter a name and output for each speaker." }
            if let issue = destination.command?.issue { return issue }
            if destinations.contains(where: {
                $0.id != destination.id && $0.output.trimmingCharacters(in: .whitespacesAndNewlines) == output
                    && ($0.command?.isEnabled == true ? $0.command : nil) != (destination.command?.isEnabled == true ? destination.command : nil)
            }) {
                return "Names for the same output must use the same command."
            }
            for name in Self.lines(destination.names) {
                let words = PhraseMatcher.words(name)
                if names.contains(where: { old, device in device != output && (words.starts(with: old) || old.starts(with: words)) }) {
                    return "Speaker names for different outputs must be distinct."
                }
                names.append((words, output))
            }
        }
        // Different prefix/name combinations can also produce the same complete command.
        var phrases: [(String, String)] = []
        for (prefix, connector) in prefixForms(alternateSpellings: alternateSpellings) {
            for (words, output) in names {
                let key = PhraseList.key("\(prefix)\(connector) " + words.joined(separator: " "))
                if phrases.contains(where: { other, device in device != output && (key.hasPrefix(other) || other.hasPrefix(key)) }) {
                    return "Speaker phrases for different outputs must be distinct."
                }
                phrases.append((key, output))
            }
        }
        return nil
    }
    func conflictingPhrase(with otherPatterns: [PhrasePattern], alternateSpellings: Bool = true) -> String? {
        var conflicts = SpeakerPhraseConflicts(otherPatterns)
        return conflictingPhrase(using: &conflicts, alternateSpellings: alternateSpellings)
    }

    private func conflictingPhrase(using conflicts: inout SpeakerPhraseConflicts, alternateSpellings: Bool) -> String? {
        guard !conflicts.isEmpty else { return nil }
        return commands(alternateSpellings: alternateSpellings).first { conflicts.contains($0.pattern.text) }?.pattern.text
    }
    // Both recognition engines identify a speaker by its saved output, even when one heard its alias.
    // With `plurals` (Switch audio's Plurals choice and alternate spellings both on), a name's
    // PluralForms.namePlural names the same output, so Voice's “headsets” finds H Chat's receipt.
    // A plural that two outputs would share stays unresolved. — Claude Opus 5.5
    func receiptTarget(_ spoken: String, plurals: Bool = false) -> String? {
        let words = PhraseList.key(spoken)
        guard !words.isEmpty, issue == nil else { return nil }
        let outputs = Set(destinations.compactMap { destination -> String? in
            let output = destination.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let names = Self.lines(destination.names)
            let forms = names + [output] + (plurals ? names.compactMap(PluralForms.namePlural(of:)) : [])
            return forms.contains(where: { PhraseList.key($0) == words }) ? output.lowercased() : nil
        })
        return outputs.count == 1 ? outputs.first : nil
    }
    var commands: [(pattern: PhrasePattern, output: String)] { commands(alternateSpellings: true) }

    // Reserve multiword speaker prefixes while their destination is arriving. A custom bare
    // “Switch” must not take ownership of every app command. Found by Claude Opus 5.5.
    // Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func commandPrefixes(alternateSpellings: Bool) -> [PhrasePattern] {
        var seen = Set<String>()
        return prefixForms(alternateSpellings: alternateSpellings).compactMap { form, _ in
            guard PhraseMatcher.words(form).count > 1, seen.insert(PhraseList.key(form)).inserted else { return nil }
            return PhrasePattern(text: form, similar: false)
        }
    }

    func commands(alternateSpellings: Bool) -> [(pattern: PhrasePattern, output: String)] {
        guard issue(alternateSpellings: alternateSpellings) == nil else { return [] }
        var result: [(PhrasePattern, String)] = [], seen = Set<String>()
        for (prefix, connector) in prefixForms(alternateSpellings: alternateSpellings) {
            for destination in destinations {
                for name in Self.lines(destination.names) {
                    let phrase = "\(prefix)\(connector) \(name)"
                    if seen.insert(PhraseList.key(phrase)).inserted {
                        let output = destination.output.trimmingCharacters(in: .whitespacesAndNewlines)
                        // OI-196: the spoken name is this command's destination argument.
                        result.append((PhrasePattern(text: phrase, similar: false, targetOwner: "speaker:" + output)
                            .presentingDestination(prefix: prefix, connector: connector), output))
                    }
                }
            }
        }
        return result
    }
}

// The speaker editor used to run every other command's recognizer against every
// prefix/name combination on redraw. Index the same finite spellings once. The
// real matcher still decides shortlisted collisions, including contextual exclusions.
private struct SpeakerPhraseConflicts {
    let patterns: [PhrasePattern]
    var isEmpty: Bool { patterns.isEmpty }
    private var bySpelling: [String: [Int]] = [:]
    private var exactPrefixes: Set<[String]> = []
    private var results: [String: Bool] = [:]

    init(_ patterns: [PhrasePattern]) {
        self.patterns = patterns
        for (index, pattern) in patterns.enumerated() {
            let words = PhraseMatcher.words(pattern.text)
            for end in words.indices { exactPrefixes.insert(Array(words[...end])) }
            let forms = PhraseMatcher.knownSpellings(for: pattern.text, similar: pattern.similar,
                                                     ending: pattern.ending, dictionaries: pattern.dictionaries)
            for key in Set(forms.map(PhraseList.key)) { bySpelling[key, default: []].append(index) }
        }
    }

    mutating func contains(_ phrase: String) -> Bool {
        if let cached = results[phrase] { return cached }
        let words = PhraseMatcher.words(phrase)
        var candidates = Set<Int>()
        for start in words.indices {
            var compact = ""
            for word in words[start...] {
                compact += word
                if let indices = bySpelling[compact] { candidates.formUnion(indices) }
            }
        }
        // LITERAL POLICY: any configured phrase inside a speaker phrase can fire on the partial
        // hypothesis before the destination arrives, wherever it sits, so any match conflicts.
        // The former direct-prefix exception for a bare Back/Forward alias is removed; stock
        // “Go back” never matches “Switch back to Kitchen”. — Claude Opus 5.5
        let conflict = exactPrefixes.contains(words) || candidates.contains { index in
            !patterns[index].matches(in: words).isEmpty
        }
        results[phrase] = conflict
        return conflict
    }
}

extension StandaloneWake {
    /// A physical output command owns its words even while Voice is collecting its opening.
    /// Deliver the selected output and its word range together so the app and receipt use the same match.
    /// LITERAL POLICY: every genuine non-overlapping request in one hypothesis is delivered in
    /// spoken order, so a later unrelated name never erases an earlier one; the serialized
    /// output queue still settles on the most recent destination. Nested names at one start
    /// keep one owner (the longest). `directOnly` only builds this family's own sequence
    /// when no shared one was supplied. — Claude Opus 5.5
    mutating func dispatchSpeaker(at time: Double, commands: [(pattern: PhrasePattern, output: String)], utteranceEnded: Bool = false,
                                  onDecision: ((String, Double, Double) -> Void)? = nil,
                                  dispatch: (String, Range<Int>) -> Void) {
        guard let first = commands.first,
              poll(at: time, phrase: first.pattern.text, similar: false,
                   patterns: commands.map(\.pattern), directOnly: true, collectOccurrences: true, utteranceEnded: utteranceEnded, onDecision: onDecision)
        else { return }
        for occurrence in occurrences {
            guard let index = occurrence.patternIndex, commands.indices.contains(index) else { continue }
            dispatch(commands[index].output, occurrence.words)
        }
    }
}

// Bluetooth selection can take seconds. Serialize physical output changes and keep the
// most recent requested destination. Equivalent requests share the same verified result.
struct SpeakerOutputQueue {
    struct Request {
        let output: String
        let command: SpeakerDestinationCommand?
        // Configured audio modes to leave, frozen at admission like `command`. They ARE part of
        // the plan identity (review r1, 8 December 2026): a Computer request admitted before the
        // Headset relay was bound must never answer a later Computer request that has to stop
        // that relay, nor reuse an obsolete endpoint or working folder.
        var modes: [SpeakerModeEndpoint] = []
        var receipts: [UUID]
        func plans(_ output: String, _ command: SpeakerDestinationCommand?, _ modes: [SpeakerModeEndpoint]) -> Bool {
            self.output == output && self.command == command && self.modes == modes
        }
    }
    private(set) var active: Request?
    private var pending: Request?
    private var selecting = false

    // “Switch audio” can arrive while a matching selection is already awaiting its result.
    // Only a live participant joins that result. Before selection, even a matching receipt
    // waits for its own transfer check. Found and fixed by GPT-6.2 Astra.
    func joinsSelection(_ output: String, command: SpeakerDestinationCommand? = nil, modes: [SpeakerModeEndpoint] = []) -> Bool {
        selecting && active?.plans(output, command, modes) == true
    }

    mutating func beginSelection(participants: [UUID]) {
        active?.receipts = participants
        selecting = !participants.isEmpty
    }

    mutating func enqueue(_ output: String, command: SpeakerDestinationCommand? = nil, modes: [SpeakerModeEndpoint] = [],
                          receipt: UUID) -> [UUID] {
        let request = Request(output: output, command: command, modes: modes, receipts: [receipt])
        guard active != nil else { active = request; return [] }
        if pending?.plans(output, command, modes) == true { pending?.receipts.append(receipt); return [] }
        let superseded = pending?.receipts ?? []
        if active?.plans(output, command, modes) == true {
            pending = nil
            active?.receipts.append(receipt)
        } else {
            pending = request
        }
        return superseded
    }

    mutating func finished() -> [UUID] {
        let receipts = active?.receipts ?? []
        active = pending
        pending = nil
        selecting = false
        return receipts
    }
}

struct SpeakerOutputResult: Decodable {
    let status: String
    let output: String?
    let warnings: [String]?
    let errors: [String]?
    let connectionAttempted: Bool?
    private enum CodingKeys: String, CodingKey {
        case status, output, warnings, errors
        case connectionAttempted = "connection_attempted"
    }
}

struct SpeakerSwitchOutcome {
    let phase: SpokenCommandJournal.Phase
    let message: String
    var verified: Bool { phase == .confirmed }
    static func failure(_ message: String, beforeDispatch: Bool = false) -> Self {
        Self(phase: beforeDispatch ? .failedBeforeDispatch : .unknown, message: message)
    }
}

// Ethan's Headset is a logical speaker. The Mac still reports the relay's source as
// its output. BedroomAudio owns the physical Previous output. Remember only the
// matching relay session, and only while that same Bedroom selection lasts.
// Both speech and agent controls serialize this instance in GateModel.
final class SpeakerRouteHandoff: @unchecked Sendable {
    private struct Session {
        let endpoint: SpeakerModeEndpoint
        let source: String
        let destination: String
        let mute: Bool
    }
    private struct Return {
        let session: Session
        let helper: SpeakerDestinationCommand
        let selected: NativeOutputRouting.Identity
        let unchanged: () -> Bool
    }
    private var previous: Return?
    private let hardware: NativeOutputRouting.Hardware
    private let favourite: (String) -> Bool
    private let watch: () -> (() -> Bool)
    private let run: (SpeakerDestinationCommand, SpeakerLaunchGate) -> SpeakerSwitchOutcome

    init(hardware: NativeOutputRouting.Hardware = .native,
         favourite: @escaping (String) -> Bool = { SpeakerOutput.helper.installed && SpeakerOutput.helper.favourites().contains($0) },
         watch: @escaping () -> (() -> Bool) = NativeOutputRouting.watchSelection,
         run: @escaping (SpeakerDestinationCommand, SpeakerLaunchGate) -> SpeakerSwitchOutcome = { $0.run(gate: $1) }) {
        self.hardware = hardware
        self.favourite = favourite
        self.watch = watch
        self.run = run
    }

    func select(_ output: String, command: SpeakerDestinationCommand?, leaving modes: [SpeakerModeEndpoint],
                authority: SpeakerDispatchAuthority, transport: SpeakerModeTransport = .process,
                route: (String, SpeakerLaunchGate) -> SpeakerSwitchOutcome = { SpeakerOutput.switchTo($0, gate: $1) }) -> SpeakerSwitchOutcome {
        let enabled = command.flatMap { $0.isEnabled ? $0 : nil }
        let preflight = enabled?.provider == nil && enabled?.arguments == ["preflight"]
            && enabled?.expectedState == "reachable" && enabled?.thenSelectOutput == true
        let restore = enabled?.provider == nil && enabled?.arguments == ["restore"]
            && enabled?.expectedState == "restored" && enabled?.thenSelectOutput != true
        // Do not move arbitrary scripts ahead of cleanup. Some create their own output.
        guard !modes.isEmpty, enabled == nil || preflight || restore else {
            previous = nil
            return SpeakerOutput.select(output, command: command, leaving: modes, authority: authority, transport: transport, route: route)
        }
        guard let before = try? hardware.snapshot() else {
            return .failure("Couldn't check the current speaker. Audio wasn't switched.", beforeDispatch: true)
        }
        if previous?.selected != before.output || previous?.unchanged() != true { previous = nil }
        if let saved = previous, restore, let enabled,
           saved.helper.executable == enabled.executable, saved.helper.workingDirectory == enabled.workingDirectory,
           modes.contains(saved.session.endpoint),
           (try? hardware.devices().filter({ $0.uid == saved.session.destination }).count) != 1 {
            return .failure("Couldn't find Headset. Audio wasn't switched.", beforeDispatch: true)
        }
        let changed = "Audio devices changed. Audio wasn't switched."
        let unavailable = "Couldn't find \(output). Audio wasn't switched."
        var target: NativeOutputRouting.Device?
        func ready() -> Bool {
            guard (try? hardware.snapshot()) == before else { return false }
            if let target { return (try? hardware.devices().filter { $0.name == output }) == [target] }
            return true
        }
        if !restore {
            guard let matches = try? hardware.devices().filter({ $0.name == output }), matches.count <= 1 else {
                return .failure("Couldn't identify a single output for \(output). Audio wasn't switched.", beforeDispatch: true)
            }
            target = matches.first
            guard target != nil || (!preflight && favourite(output)) else {
                return .failure(unavailable, beforeDispatch: true)
            }
            if preflight, let enabled {
                // The configured reachability check is read-only. It cannot retire
                // speech expiry, and must never run a second time after Stop.
                guard let gate = authority.gate(effect: false) else { return ended(authority) }
                let result = run(enabled, gate)
                if gate.refused { return ended(authority) }
                guard result.verified else {
                    return .failure("Couldn't confirm \(output) was reachable. Audio wasn't switched. " + result.message, beforeDispatch: true)
                }
            }
        }
        var active: Session?
        let departure = SpeakerOutput.depart(output, command: nil, leaving: modes, authority: authority, transport: transport) { endpoint, report in
            guard ready() else { return changed }
            guard report.isRunning else { return nil }
            guard !restore else { return "Headset is already active. Audio wasn't switched." }
            guard modes.count == 1, active == nil, let source = report.sourceUID, source == before.output.uid,
                  let destination = report.destinationUID, !destination.isEmpty, let mute = report.muteMonitors else {
                return "Couldn't verify the Headset route. Audio wasn't switched."
            }
            active = Session(endpoint: endpoint, source: source, destination: destination, mute: mute)
            return nil
        }
        let arrival: SpeakerOutput.Arrival
        switch departure {
        case .done(let outcome): return outcome
        case .arrive(let next): arrival = next
        }
        guard let gate = authority.gate(effect: true) else { return arrival.ended(expired: authority.expired) }
        let result: SpeakerSwitchOutcome
        if !ready() {
            result = .failure(changed, beforeDispatch: true)
        } else if restore, let enabled {
            let saved = previous.flatMap { $0.unchanged() ? $0 : nil }
            result = run(enabled, gate)
            if !gate.refused { previous = nil }
            if result.verified, let saved, saved.helper.executable == enabled.executable,
               saved.helper.workingDirectory == enabled.workingDirectory, modes.contains(saved.session.endpoint) {
                guard let after = try? hardware.snapshot(), after.output.uid == saved.session.source,
                      after.input == before.input, after.alerts == before.alerts,
                      resume(saved.session, at: after, authority: authority, transport: transport) else {
                    return .failure("Previous output restored, but couldn't confirm Headset restarted. Check the speaker and monitors.")
                }
                return .init(phase: .confirmed, message: "Restored Headset and its monitor setting.")
            }
        } else {
            result = route(output, gate)
        }
        if gate.refused { return arrival.ended(expired: authority.expired) }
        if let active, arrival.stopped.contains(active.endpoint) {
            guard result.verified else {
                // Compensate only our acknowledged Stop, with the original Mac
                // routes intact. Never reselect a device or retry the failed switch.
                if resume(active, at: before, authority: authority, transport: transport) {
                    return .failure("Couldn't switch to \(output). Restored Headset and its monitor setting. " + result.message)
                }
                return .failure("Couldn't confirm \(output) or restore Headset. Check the speaker and monitors. " + result.message)
            }
            if preflight, let enabled, let target {
                let unchanged = watch()
                if let after = try? hardware.snapshot(), after.output == .init(id: target.id, uid: target.uid),
                   after.input == before.input, after.alerts == before.alerts, unchanged() {
                    previous = Return(session: active, helper: enabled, selected: after.output, unchanged: unchanged)
                } else {
                    previous = nil
                    return .failure("Couldn't confirm the new output and Previous speaker. Check Sound settings.")
                }
            }
        }
        if result.verified && !preflight { previous = nil }
        return arrival.finish(result)
    }

    private func ended(_ authority: SpeakerDispatchAuthority) -> SpeakerSwitchOutcome {
        .failure(authority.expired ? SpeakerSwitchText.expired : SpeakerSwitchText.ended, beforeDispatch: true)
    }

    private func resume(_ session: Session, at original: NativeOutputRouting.Snapshot,
                        authority: SpeakerDispatchAuthority, transport: SpeakerModeTransport) -> Bool {
        func sameRoute() -> Bool {
            guard (try? hardware.snapshot()) == original, original.output.uid == session.source,
                  let devices = try? hardware.devices() else { return false }
            return devices.filter { $0.uid == session.destination }.count == 1
        }
        guard sameRoute(), let status = authority.gate(effect: false),
              case .exited(0, let bytes) = transport.run(session.endpoint, ["status"], status, SpeakerModeDeparture.statusTimeout),
              let report = SpeakerModeDeparture.Report(bytes), report.isCleanlyStopped,
              report.targetOutputUID == session.destination, sameRoute(),
              let start = authority.gate(effect: true) else { return false }
        // Never use --prepare-source here. It could undo a newer output selection.
        let arguments = ["start", session.mute ? "--mute-monitors" : "--no-mute-monitors"]
        guard case .exited(0, let data) = transport.run(session.endpoint, arguments, start, 30),
              let live = SpeakerModeDeparture.Report(data), live.isRunning,
              live.sourceUID == session.source, live.destinationUID == session.destination,
              live.muteMonitors == session.mute, sameRoute() else { return false }
        return true
    }
}

enum SpeakerOutput {
    // `modes` are the configured audio modes (see SpeakerModeDeparture) to leave before this
    // destination's own action. With none configured this is exactly the previous behavior and
    // runs no provider CLI. `authority` carries the live spoken permissions (review r2); callers
    // without one get a deadline-only permission, as before. — Claude Opus 5.5
    static func select(_ output: String, command: SpeakerDestinationCommand?, leaving modes: [SpeakerModeEndpoint] = [],
                       dispatchBefore: Double? = nil, authority: SpeakerDispatchAuthority? = nil,
                       transport: SpeakerModeTransport = .process,
                       route: (String, SpeakerLaunchGate) -> SpeakerSwitchOutcome = { switchTo($0, gate: $1) }) -> SpeakerSwitchOutcome {
        let authority = authority ?? SpeakerDispatchAuthority(deadline: dispatchBefore)
        switch depart(output, command: command, leaving: modes, authority: authority, transport: transport) {
        case .done(let outcome): return outcome
        case .arrive(let arrival):
            // Nil: the request ended before the destination's launch; `ended` already names any Stop.
            guard let outcome = arrive(output, command: arrival.command, authority: authority, route: route) else {
                return arrival.ended(expired: authority.expired)
            }
            return arrival.finish(outcome)
        }
    }

    // What remains after leaving the configured modes. Production finishes it with `arrive`; the
    // DEBUG speaker-owner fixture finishes it at its injected final edge, so both share this
    // departure code. — Claude Opus 5.5
    struct Arrival {
        let stopped: [SpeakerModeEndpoint]
        // The destination's own saved command, or nil for an ordinary route (also when a typed
        // Stop row was satisfied by the strict departure).
        let command: SpeakerDestinationCommand?
        // "Stopped …" or "… is already stopped.", put before the destination's own result.
        let note: String?

        func finish(_ outcome: SpeakerSwitchOutcome) -> SpeakerSwitchOutcome {
            guard let note else { return outcome }
            // After a Stop the audio already changed, so a later before-dispatch refusal is unknown.
            let phase = stopped.isEmpty || outcome.phase != .failedBeforeDispatch ? outcome.phase : .unknown
            return SpeakerSwitchOutcome(phase: phase, message: note + " " + outcome.message)
        }
        // The request was cancelled or expired before the next launch. Before any Stop nothing
        // changed; after one, say what did change and that audio wasn't switched.
        func ended(expired: Bool) -> SpeakerSwitchOutcome {
            guard stopped.isEmpty else { return .failure(SpeakerSwitchText.endedAfterStop(stopped.map(\.provider.title))) }
            return .failure(expired ? SpeakerSwitchText.expired : SpeakerSwitchText.ended, beforeDispatch: true)
        }
    }
    enum Departure { case done(SpeakerSwitchOutcome), arrive(Arrival) }
    // "Stopped {title}." for each verified Stop, or nil when none ran. Shared by the departure's
    // own refusals and the destination's result.
    static func stopNote(_ stopped: [SpeakerModeEndpoint]) -> String? {
        stopped.isEmpty ? nil : stopped.map { SpeakerSwitchText.stopped($0.provider.title) }.joined(separator: " ")
    }

    static func depart(_ output: String, command: SpeakerDestinationCommand?, leaving modes: [SpeakerModeEndpoint],
                       authority: SpeakerDispatchAuthority, transport: SpeakerModeTransport,
                       beforeStop: (SpeakerModeEndpoint, SpeakerModeDeparture.Report) -> String? = { _, _ in nil }) -> Departure {
        // Selecting the Headset again keeps its own relay: its Start is idempotent, so it never
        // stops itself first.
        let own = SpeakerModeEndpoint(command)
        // Typed Stop row (8 December 2026): a destination whose own command is the SAME typed relay
        // with exactly the provider's fixed Stop argv (for example a Scarlett row saved as
        // relayctl stop + the relay binding) is not "keeping" the relay. The strict departure below
        // checks and, if needed, stops it with the full acknowledgement, so running that same Stop
        // again afterwards would be a duplicate Stop. Its command is therefore satisfied by the
        // strict ack and only its follow-up output selection runs. An untyped command is never
        // matched by its text: it still runs exactly as saved. — Claude Opus 5.5
        let ownIsTypedStop = own != nil && command?.arguments == SpeakerModeProvider.stopArguments
        // The typed Stop row must itself be checked even if a caller's snapshot omitted it, so
        // "already stopped" is never claimed without a strict status read.
        var leaving = modes
        if ownIsTypedStop, let own, !modes.contains(where: { $0.key == own.key }) { leaving.append(own) }
        let stopped: [SpeakerModeEndpoint]
        switch SpeakerModeDeparture.leave(leaving, keeping: ownIsTypedStop ? nil : own, authority: authority, transport: transport, beforeStop: beforeStop) {
        case .refused(let outcome): return .done(outcome)
        case .clear(let ended): stopped = ended
        }
        let stoppedNote = Self.stopNote(stopped)
        if ownIsTypedStop, let own, let command {
            let note = stoppedNote ?? SpeakerSwitchText.alreadyStopped(own.provider.title)
            guard command.thenSelectOutput == true else {
                // Review r3 (F2): with no Stop needed nothing launched, so this Confirmed result
                // belongs only to the participants still live after the (up to 15 s) status read:
                // a fresh ticket here, recorded as the terminal observation. Nobody live → the
                // request ended, nothing changed. After a real Stop the participants that carried it
                // own the result, as before. — Claude Opus 5.5
                if stopped.isEmpty {
                    guard let ticket = authority.ticket() else {
                        return .done(Arrival(stopped: [], command: nil, note: nil).ended(expired: authority.expired))
                    }
                    authority.observed(ticket)
                }
                return .done(SpeakerSwitchOutcome(phase: .confirmed, message: note))
            }
            return .arrive(Arrival(stopped: stopped, command: nil, note: note))
        }
        return .arrive(Arrival(stopped: stopped, command: command, note: stoppedNote))
    }

    // The destination's own effect: its saved command (and optional follow-up route) or the
    // ordinary route. The request must be live immediately before each launch; the first launch
    // that actually starts retires capture age for the participants live at that moment.
    // Internal (not private) only so the DEBUG speaker-owner fixture can finish with this same code
    // and the real router on fake devices (review r3, F2).
    static func arrive(_ output: String, command: SpeakerDestinationCommand?, authority: SpeakerDispatchAuthority,
                       route: (String, SpeakerLaunchGate) -> SpeakerSwitchOutcome) -> SpeakerSwitchOutcome? {
        // Each gate is admitted inside the runner or router at the actual write; a refusal there
        // means the request ended (nil), not that routing failed.
        guard let gate = authority.gate(effect: true) else { return nil }
        if let command, command.isEnabled {
            let result = command.run(gate: gate)
            if gate.refused { return nil }
            guard result.phase == .confirmed || result.phase == .submitted else { return result }
            guard command.thenSelectOutput == true else { return result }
            // The saved command admitted and began this transaction. Like a
            // dispatched repeated command, finish its explicit follow-up under
            // the route's own bound rather than expiring between effects.
            // Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            // Cancellation still applies (review r2): End after the command means no route.
            guard let next = authority.gate(effect: true) else { return .failure(SpeakerSwitchText.endedAfterCommand) }
            let routed = route(output, next)
            if next.refused { return .failure(SpeakerSwitchText.endedAfterCommand) }
            // The command has already run, even when route admission now fails.
            return routed.verified ? routed : .failure(routed.message)
        }
        let routed = route(output, gate)
        return gate.refused ? nil : routed
    }
    // Ethan, 7 December 2026: speaker routing belongs to the Switch Audio Output skill, not Live
    // Voice. Its helper and private per-machine settings now live there (see
    // AudioOutputHelper). The old Live Voice script is only a temporary forwarder for older
    // H Chat builds, so this build no longer looks at it. — Claude Opus 5.5
    static var helper: AudioOutputHelper { .resolve() }
    static var helperInstalled: Bool { helper.installed }
    // CoreAudio's connected inventory works on a fresh install. An installed
    // helper additionally supplies its reconnectable favourites, read from its
    // settings file. Listing never runs the helper or any audio operation. — GPT-6.1 Sol
    static func available(helper: AudioOutputHelper = Self.helper, connected: () -> [String] = connectedOutputs) -> [String] {
        let devices = Dictionary(grouping: connected(), by: { $0 })
        let favourites = helper.installed ? helper.favourites() : []
        let names = Set(devices.keys).union(favourites)
        return names.filter { devices[$0, default: []].count < 2 }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    static func connectedOutputs() -> [String] {
        (try? NativeOutputRouting.Hardware.native.devices().map(\.name)) ?? []
    }
    // Preserve the shared helper's proven Bluetooth reconnect/input policy.
    // Only its absence selects the connected-only native path: an uncertain
    // helper result is never retried through another transport. — GPT-6.1 Sol
    // `gate` (from the speaker owner) is admitted at the actual write: the helper's launch or the
    // native output write, after inventory and favourites were read. — Claude Opus 5.5
    static func switchTo(_ output: String, dispatchBefore: Double? = nil, gate: SpeakerLaunchGate? = nil,
                         helper: AudioOutputHelper = Self.helper, native: NativeOutputRouting = .init(),
                         connected: () -> [String] = connectedOutputs) -> SpeakerSwitchOutcome {
        guard helper.installed else {
            return native.switchTo(output, dispatchBefore: dispatchBefore, gate: gate)
        }
        let matches = connected().filter { $0 == output }
        guard matches.count < 2 else { return .failure(SpeakerSwitchText.duplicate, beforeDispatch: true) }
        guard !matches.isEmpty || helper.favourites().contains(output) else {
            return .failure(SpeakerSwitchText.unavailable, beforeDispatch: true)
        }
        return run(output, helper: helper, dispatchBefore: dispatchBefore, gate: gate)
    }
    static func run(_ output: String, helper: AudioOutputHelper, dispatchBefore: Double? = nil, gate: SpeakerLaunchGate? = nil) -> SpeakerSwitchOutcome {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        // `--config` names the same settings file H Chat listed favourites from. The helper
        // would otherwise resolve it from its own CODEX_HOME, which a Finder-launched app
        // may not share. Options go before `--`, so a device name can't become an option.
        process.arguments = [helper.script.path, "--config", helper.config.path, "--", output]
        process.standardOutput = pipe
        // The helper returns structured errors on stdout. An unread stderr pipe can fill
        // and block both the helper and H Chat's completion receipt. Found and fixed by GPT-6.1 Sol.
        process.standardError = FileHandle.nullDevice
        do {
            guard dispatchBefore.map({ ProcessInfo.processInfo.systemUptime <= $0 }) != false else {
                return .failure("The speaker request expired.", beforeDispatch: true)
            }
            // Last check, immediately before the helper launches (review r2 follow-up).
            if let gate, !gate.admit() { return .failure("The speaker request expired.", beforeDispatch: true) }
            try process.run()
            gate?.started()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let result = try? JSONDecoder().decode(SpeakerOutputResult.self, from: data) else { return .failure("Couldn't read audio switch result.") }
            if result.status == "ok", (result.errors ?? []).isEmpty, process.terminationStatus == 0 {
                guard result.output == output else { return .failure("The selected output didn't match the requested speaker.") }
                let message = (["Switched speakers to \(output)"] + (result.warnings ?? [])).joined(separator: ". ")
                return SpeakerSwitchOutcome(phase: .confirmed, message: message)
            }
            let errors = (result.errors ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let detail = errors.isEmpty ? "Couldn't switch audio." : errors.joined(separator: " ")
            // This optional helper receipt proves only connect dispatch, never connection or routing.
            // Old helpers remain compatible; missing/false fields never imply an attempt.
            return .failure(result.connectionAttempted == true ? SpeakerSwitchText.reconnectAttempted + " " + detail : detail)
        } catch { return .failure("Couldn't start audio switch: \(error.localizedDescription)", beforeDispatch: true) }
    }
}

// Where H Chat finds the optional Switch Audio Output skill, which owns microphone-preserving
// speaker switching and Bluetooth reconnection. Its contract is
// ~/.codex/skills/switch-audio-output/references/audio-configuration.md:
//   - helper: <Codex home>/skills/switch-audio-output/scripts/switch-output.py
//   - settings: <Codex home>/state/switch-audio-output/audio-output.json, private to this Mac
//     and never in Git. `devices` maps soundcore/sonos/default/bose to exact output names;
//     `bluetooth_addresses` maps exact output names to verified addresses.
// <Codex home> is CODEX_HOME when it's an absolute path, otherwise ~/.codex, as in
// VoiceStartupContract.installBundled. Command fixtures set CODEX_HOME to their private
// profile, so tests never reach Ethan's real helper. — Claude Opus 5.5
struct AudioOutputHelper: Equatable {
    let script: URL
    let config: URL

    static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        let codexHome = environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        return Self(script: codexHome.appendingPathComponent("skills/switch-audio-output/scripts/switch-output.py"),
                    config: codexHome.appendingPathComponent("state/switch-audio-output/audio-output.json"))
    }

    // Presence of the helper script decides the route, exactly as the old Live Voice path did.
    // The settings file is optional: without it the helper still switches connected outputs.
    var installed: Bool { FileManager.default.isReadableFile(atPath: script.path) }

    // Reconnectable favourites shown in Speaker settings even while disconnected: the configured
    // default output plus every output with a verified Bluetooth address. This matches the old
    // DEFAULT + BLUETOOTH_ADDRESSES constants, which are now placeholders in the helper itself.
    //
    // Read in Swift, never by running Python: opening settings must not run helper code or
    // touch audio. Validation mirrors the helper's load_local_configuration. When the helper
    // would refuse the file ("Invalid local audio configuration; no routing attempted"),
    // nothing is offered from it, so H Chat never lists a device the helper won't route. A
    // missing file or missing section simply adds nothing; placeholder names are never listed.
    // Values are never logged. — Claude Opus 5.5
    func favourites() -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: config) else { return [] }
        defer { try? handle.close() }
        // Bound the read: this is a tiny hand-edited file, so anything larger isn't it.
        guard let data = try? handle.read(upToCount: 65_537), data.count <= 65_536,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let devices = root["devices"] ?? [String: Any]()
        let addresses = root["bluetooth_addresses"] ?? [String: Any]()
        guard let names = devices as? [String: Any], let verified = addresses as? [String: Any] else { return [] }
        let roles: Set<String> = ["soundcore", "sonos", "default", "bose"]
        guard Set(names.keys).isSubset(of: roles),
              names.values.allSatisfy({ ($0 as? String).map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true })
        else { return [] }
        // The helper's own pattern: six hex pairs separated by colons or hyphens.
        let address = #"^(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$"#
        guard verified.values.allSatisfy({ ($0 as? String)?.range(of: address, options: .regularExpression) != nil })
        else { return [] }
        let defaultOutput = names["default"] as? String
        return ([defaultOutput].compactMap { $0 } + verified.keys)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
