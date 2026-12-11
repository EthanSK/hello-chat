// Ethan's “every single command” can take a trailing count. One shared scheduler owns
// the total across streaming revisions, so “five” never becomes five more. — GPT-6.1 Sol
import Foundation

// Immutable ownership handed to off-main native writers. The scheduler changes
// only this locked permission, never exposes its MainActor records across threads.
// Capture-age expiry ends at the first real effect; cancellation remains separate. — GPT-6.1 Sol
final class SpokenDispatchPermission: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var expires: Double?
    private let clock: () -> Double
    init(expires: Double?, clock: @escaping () -> Double) { self.expires = expires; self.clock = clock }
    func permits() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active && expires.map { clock() <= $0 } != false
    }
    var deadline: Double? { lock.lock(); defer { lock.unlock() }; return expires }
    func didDispatch() { lock.lock(); defer { lock.unlock() }; expires = nil }
    func invalidate() { lock.lock(); defer { lock.unlock() }; active = false }
    // Read-only: lets the speaker owner tell a cancelled request from an expired one in its
    // result text. Changes nothing. — Claude Opus 5.5
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return !active }
    func check() throws { if !permits() { throw CancellationError() } }
    // check() then didDispatch() under one lock, for a native writer at its first real write
    // (visible finding 6): expiry can't pass between the two. Throws, changing nothing, if
    // cancelled or expired. — Claude Opus 5.5
    func claimDispatch() throws {
        lock.lock(); defer { lock.unlock() }
        guard active, expires.map({ clock() <= $0 }) != false else { throw CancellationError() }
        expires = nil
    }
}

// Findings 7 and 8 (GPT-6.2 Astra, root-qualified 8 December 2026): one spoken End or Wake
// occurrence, including every repeat count it later gains, may act only on the Codex Voice call
// its FIRST step saw. Without this, “Bye Chat … two times” could end a replacement call B after
// ending A, and a step that found no call could later end one that appeared afterwards. The
// binding is per spoken root, never per request: a fresh, independent phrase gets its own.
// The identity is read off the main thread by the live native owners (End: the saved ledger's
// call plus process id, VoiceCallMembership.identity; Wake: VoicePeerCall.token from the existing
// currentCall read); each occurrence only compares values from one source. Tests inject it. Manual End/Wake (button, menu, shortcut, App Shortcut,
// Agent Control) never use this. — Claude Opus 5.5
// Finding 9 reuses the same per-root binding for spoken Spotify volume, where the target is the
// running Spotify process (SpotifyVolumeControl.identity) instead of a call. A Spotify root is
// never an End/Wake root, so the two uses never share one binding. — Claude Opus 5.5
final class SpokenCallBinding: @unchecked Sendable {
    enum State: Equatable { case unbound, call(String), unidentified, none }
    private let lock = NSLock()
    private var current = State.unbound
    var state: State { lock.lock(); defer { lock.unlock() }; return current }
    // The first step binds whatever it found: an identified call, an active call whose identity
    // can't be read (only the first step may then act), or nothing. A repeat is admitted only for
    // the exact same identified call. Absence can never authorize a later call.
    func admit(_ identity: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch current {
        case .unbound: current = identity.map(State.call) ?? .unidentified; return true
        case .call(let bound): return identity == bound
        case .unidentified, .none: return false
        }
    }
    // The first step found no call to act on: later counts of this occurrence stay no-ops.
    func observeAbsent() { lock.lock(); defer { lock.unlock() }; if current == .unbound { current = .none } }
}

// A spoken End's ownership, handed to the off-main native End. The permission is the scheduler's
// own locked first-effect permit; nil on a spoken request means it was already retired, which
// refuses. — Claude Opus 5.5
struct SpokenEndRequest: Sendable {
    let permission: SpokenDispatchPermission?
    let binding: SpokenCallBinding
}
// The only refusal a bound End or Wake reports: a different (or no longer identifiable) call is
// present now. Nothing was sent. — Claude Opus 5.5
struct SpokenCallReplaced: LocalizedError {
    var errorDescription: String? { "Voice changed since this request, so it was left running." }
}

// One number vocabulary serves repeat counts and absolute command values. The
// caller owns units and limits; zero is a volume, never a repeat count. — GPT-6.1 Sol
enum CommandNumber {
    static func read(_ words: [String], at start: Int) -> (value: Int, words: Int)? {
        guard words.indices.contains(start) else { return nil }
        let units = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                     "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        let first = words[start]
        let next = words.indices.contains(start + 1) ? words[start + 1] : nil
        if (first == "one" || first == "a"), next == "hundred" { return (100, 2) }
        if let value = Int(first) { return (value, 1) }
        if let value = units.firstIndex(of: first) { return (value, 1) }
        if let index = tens.firstIndex(of: first) {
            if let next, let unit = units.firstIndex(of: next), (1...9).contains(unit) {
                return ((index + 2) * 10 + unit, 2)
            }
            return ((index + 2) * 10, 1)
        }
        return nil
    }
}

enum CommandRepetition {
    static let preferencePrefix = "repeatCount."
    static let maximum = 100
    private static let tokenizer = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+|[.!?;\\n]+")
    static func tokens(_ text: String) -> (words: [String], boundaries: Set<Int>, invalidCounts: Set<Int>) {
        let text = text.lowercased() as NSString
        var words: [String] = [], boundaries: Set<Int> = [], invalidCounts: Set<Int> = []
        var previousEnd = 0
        for match in tokenizer.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
            let value = text.substring(with: match.range)
            if value.rangeOfCharacter(from: .alphanumerics) != nil {
                // Tokenization otherwise turns “-5” into five repeats and “10.5” into ten.
                // Keep indices in the original word stream, so a value or title can still
                // own its own punctuation. Found and fixed by GPT-6.2 Astra.
                if match.range.location > previousEnd,
                   match.range.location - previousEnd > 1 || text.character(at: previousEnd) != 32 {
                    let between = text.substring(with: NSRange(location: previousEnd, length: match.range.location - previousEnd))
                    if let sign = between.trimmingCharacters(in: .whitespacesAndNewlines).last, "-−+".contains(sign),
                       value.first?.isNumber == true || CommandNumber.read([value], at: 0) != nil {
                        invalidCounts.insert(words.count)
                    }
                    if (between == "." || between == ","), words.last?.last?.isNumber == true, value.first?.isNumber == true {
                        // Either side could become a suffix after resolving a
                        // numeric app or chat name. Keep the literal intact.
                        invalidCounts.insert(words.count - 1)
                        invalidCounts.insert(words.count)
                    }
                }
                words.append(value)
                previousEnd = NSMaxRange(match.range)
            } else { boundaries.insert(words.count) }
        }
        return (words, boundaries, invalidCounts)
    }
    enum Count: Equatable { case absent, value(Int, words: Int), invalid }
    static func enabled(_ command: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferencePrefix + command) as? Bool ?? true
    }
    static func setEnabled(_ enabled: Bool, command: String, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: preferencePrefix + command)
    }
    // Only number words are count aliases: “to” and “for” stay ordinary speech.
    // Existing command arguments are excluded by the caller's accepted range. — GPT-6.1 Sol
    static func count(in words: [String], after end: Int, followedByCommand: ((Int) -> Bool)? = nil) -> Count {
        guard words.indices.contains(end) else { return .absent }
        let first = words[end]
        if ["zero", "minus", "negative"].contains(first) { return .invalid }
        guard let number = CommandNumber.read(words, at: end) else { return first.allSatisfy(\.isNumber) ? .invalid : .absent }
        var used = number.words
        let value = number.value
        guard (1...maximum).contains(value) else { return .invalid }
        let explicitTimes = words.indices.contains(end + used) && words[end + used] == "times"
        if explicitTimes { used += 1 }
        if words.indices.contains(end + used) {
            let next = words[end + used]
            if !explicitTimes, value == maximum {
                let tail = end + used + (next == "and" ? 1 : 0)
                if CommandNumber.read(words, at: tail) != nil { return .invalid }
            }
            if Int(next) != nil || ["hundred", "thousand", "point", "percent", "second", "seconds", "sec", "secs", "minute", "minutes", "min", "mins", "hour", "hours", "day", "days",
                "later", "tomorrow", "after", "when", "if", "unless"].contains(next) { return .invalid }
            // A bare count ends the command. “Hello Chat, three ideas for dinner” keeps
            // “three ideas” as the opening request; “three times, ...” is explicit repetition.
            if !explicitTimes && !(next == "please" && end + used + 1 == words.count)
                && followedByCommand?(end + used) != true { return .absent }
        }
        return .value(value, words: used)
    }
    // The scheduler's count after a command, once its caller has found the written or physical
    // boundary (`limit`). Extracted unchanged from RepeatedCommands.count(after:requiresTimes:) so
    // the transcript's argument colour (OI-196) reads the same count rule as admission. — Claude Opus 5.5
    // OI-178/OI-186 (Percentage Zoom, Ethan's contract, 8 December 2026): for a command whose
    // bare number is its own argument (`bareNumberIsArgument`, Zoom in/out), only “N times” is a
    // repeat count. A bare “N” or “N percent” is a percentage, never N steps, so the scheduler
    // refuses it as a count (.invalid): it can't silently become N key presses. The owner reads
    // the percentage through ZoomPercent before admission. — Claude Opus 5.5
    static func scheduledCount(in words: [String], after end: Int, limit: Int, invalidCounts: Set<Int>, requiresTimes: Bool,
                               bareNumberIsArgument: Bool = false) -> Count {
        guard limit > end else { return .absent }
        guard !invalidCounts.contains(end) else { return .invalid }
        // A valid Zoom amount (“twenty”, “one hundred fifty percent”) is the zoom owner's own
        // argument, not a count: the root stays one occurrence of its trigger words, and its owner
        // reads the amount at the first start and at every revision (ZoomPercent.spoken). Keeping
        // the root on the trigger alone lets a corrected amount (“twenty” → “thirty”) still
        // relocate the same root. — Claude Opus 5.5
        if bareNumberIsArgument, ZoomPercent.argument(in: words, after: end, limit: limit, invalidCounts: invalidCounts) != nil { return .absent }
        let count = CommandRepetition.count(in: Array(words.prefix(limit)), after: end)
        if requiresTimes, case .value(_, let used) = count, words[end + used - 1] != "times" { return .absent }
        if bareNumberIsArgument, case .value(_, let used) = count, words[end + used - 1] != "times" { return .invalid }
        return count
    }
}

// OI-178/OI-186 (Percentage Zoom). The percentage after Zoom in/out, read from the same words
// and boundary (`limit`) the scheduler uses for its count: a positive number, optionally followed
// by “percent” or “per cent”. Literal policy (Ethan, 6 and 8 December 2026): the complete numeric
// phrase counts wherever it is heard, so other words may follow it (“Zoom in twenty and open
// Safari”); there is no sentence, opener or negation rule. Two forms are excluded because they are
// a different request: “Zoom in three times” (a repeat; `spoken` reads it first) and a percentage
// followed by a repeat count (“twenty percent three times”), which is ambiguous and refused.
// Signed or decimal values are already refused by the tokenizer's invalid counts. Returns the
// value and the words it covers, so the transcript can colour exactly those. — Claude Opus 5.5
enum ZoomPercent {
    static func argument(in words: [String], after end: Int, limit: Int, invalidCounts: Set<Int>) -> (value: Int, words: Int)? {
        let limit = min(limit, words.count)
        let bounded = Array(words.prefix(limit))
        guard end < limit, !invalidCounts.contains(end), let number = ZoomAmount.read(bounded, at: end),
              number.value > 0 else { return nil }
        var used = number.words
        if end + used < limit, words[end + used] == "times" { return nil }
        if end + used < limit, words[end + used] == "percent" { used += 1 }
        else if end + used + 1 < limit, words[end + used] == "per", words[end + used + 1] == "cent" { used += 2 }
        if case .value(_, let count) = CommandRepetition.scheduledCount(in: words, after: end + used, limit: limit,
                invalidCounts: invalidCounts, requiresTimes: true), count > 0 { return nil }
        return (number.value, used)
    }
    // What the words after a Zoom in/out trigger currently ask for. The scheduler and GateModel's
    // zoom owner read this one rule, at the first start and at every streaming revision.
    static func spoken(in words: [String], after end: Int, limit: Int, invalidCounts: Set<Int>) -> ZoomSpoken {
        let limit = min(limit, words.count)
        guard end < limit else { return .bare }
        if case .value(let count, let used) = CommandRepetition.scheduledCount(in: words, after: end, limit: limit,
                invalidCounts: invalidCounts, requiresTimes: true), words[end + used - 1] == "times" { return .times(count) }
        if invalidCounts.contains(end) { return .invalid }
        if let percent = argument(in: words, after: end, limit: limit, invalidCounts: invalidCounts) { return .percent(percent.value) }
        // A number that is neither a count nor a usable percentage (zero, “150 times”, a
        // percentage with a repeat count) refuses rather than becoming an unnumbered step.
        return ZoomAmount.read(Array(words.prefix(limit)), at: end) != nil ? .invalid : .bare
    }
}

enum ZoomSpoken: Equatable { case bare, times(Int), percent(Int), invalid }

// Zoom amounts reach 500%, beyond CommandNumber's 0–100 counts: digits, or number words up to
// “nine hundred and ninety nine” (“one hundred fifty”, “a hundred and ten”, “two hundred”).
// Values outside Chrome's range are refused later with the actual number, never clamped.
// — Claude Opus 5.5
enum ZoomAmount {
    static let supportedChromeFactors: ClosedRange<Double> = 0.25 ... 5
    static func read(_ words: [String], at start: Int) -> (value: Int, words: Int)? {
        guard words.indices.contains(start) else { return nil }
        if let value = Int(words[start]) { return (value, 1) }
        let units = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        let leading = words[start] == "a" ? 1 : units.firstIndex(of: words[start]).map { $0 + 1 }
        if let leading, words.indices.contains(start + 1), words[start + 1] == "hundred" {
            var index = start + 2
            var value = leading * 100
            let and = words.indices.contains(index) && words[index] == "and" ? 1 : 0
            if let rest = CommandNumber.read(words, at: index + and), (1 ... 99).contains(rest.value) {
                value += rest.value; index += and + rest.words
            }
            return (value, index - start)
        }
        return CommandNumber.read(words, at: start)
    }
}

// UI-independent ownership and scheduling. The owner supplies the existing action and receipt;
// this type neither chooses an app/device nor emits a key, toggle, speech or call. — GPT-6.1 Sol
@MainActor final class RepeatedCommands {
    enum Outcome: String { case confirmed, submitted, failedBeforeDispatch, unknown, superseded }
    struct Progress: Equatable {
        let id: UUID
        let requested: Int
        let completed: Int
        let outcome: Outcome?
        var reopened = false
    }
    struct Attempt {
        let action: String
        let spokenAt: Double
        let startedAt: Double
    }
    private final class Record {
        let id: UUID
        let command: String?
        // A shared Home preference can cover several recognizer owners. Preserve
        // the accepted action as well as the group key used for cancellation.
        var revisionOwner: String?
        // Aliases can have different admission rules even within one action.
        // Retain the original policy if a newer match expires before begin.
        // Found by Claude Opus 5.5. Fixed by GPT-6.2 Astra.
        var revisionCheck: ((Range<Int>) -> Bool)?
        var invalidSuffixes = Set<Int>()
        let serialGroup: String?
        var words: [String]
        var range: Range<Int>
        var audio: ClosedRange<Double>?
        let repeats: Bool
        let requiresTimes: Bool
        // OI-178/OI-186: Zoom in/out; a bare number is a percentage, not a count (see scheduledCount).
        var bareNumberIsArgument = false
        let valueArgument: Bool
        let run: (UUID) -> Void
        // OI194/OI199: the owner's start, frozen with run (matched cue, label and spoken time),
        // so a delayed first step never reparses the transcript. Called once by claimStart.
        var start: (UUID) -> Void = { _ in }
        // History is exported by speech time, but Last Command follows the actual first start.
        // Keep both on the existing root through revisions and history rotation. — GPT-6.2 Astra
        var spokenAt: Double?
        var startedAt: Double?
        var transferredStep: UUID?
        var requested: Int
        var completed = 0
        var activeStep: UUID?
        var firstStep: UUID?
        var executing: Bool { activeStep != nil }
        var stopped = false
        var stopOutcome = Outcome.superseded
        var confirmed = true
        var published: Progress?
        var acceptsRevisions = true
        var valueChanged = false
        var dispatchPermission: SpokenDispatchPermission!
        // Findings 7/8: the Voice call this spoken occurrence's first step saw. Every step of the
        // root shares it, a fresh phrase gets a new record, and it retires with the record (the
        // existing 256-record bound), so no separate map is kept. — Claude Opus 5.5
        let callBinding = SpokenCallBinding()
        init(id: UUID, command: String?, serialGroup: String?, words: [String], range: Range<Int>, audio: ClosedRange<Double>?, repeats: Bool,
             requiresTimes: Bool, valueArgument: Bool, requested: Int, run: @escaping (UUID) -> Void) {
            self.id = id; self.command = command; self.serialGroup = serialGroup; self.words = words; self.range = range; self.audio = audio
            self.repeats = repeats; self.requiresTimes = requiresTimes; self.requested = requested; self.run = run
            self.valueArgument = valueArgument
        }
    }
    private var records: [Record] = []
    private var steps: [UUID: Record] = [:]
    private var words: [String] = []
    private var occurrenceClock = SpeechOccurrenceTimings()
    private var timings: [SpeechOccurrenceTimings.Span]? { occurrenceClock.spans.isEmpty ? nil : occurrenceClock.spans }
    private var boundaries: Set<Int> = []
    private var invalidCounts: Set<Int> = []
    private var contextFinal = false
    var onProgress: (Progress) -> Void = { _ in }
    // The scheduler already proved which unique measured trigger moved, or accepted the value
    // correction. Feedback can follow that decision but can never authorize it. — GPT-6.2 Astra
    var onFeedbackRevision: (UUID, Range<Int>?) -> Void = { _, _ in }
    // OI-178/OI-186 (Chrome Zoom): the zoom owner's answer to a revised argument on one of its
    // roots (`bareNumberIsArgument`). `declined` keeps the existing native rules below (counts add
    // steps; a percentage after a sent step stops as unknown). `unchanged` records nothing here.
    // `retarget` re-runs one step of the same root through the existing value re-run path
    // (`valueChanged` while executing), so the owner sets the newly computed factor with its
    // confirmed successor: one receipt, one cue. `stop` ends the root as unknown. — Claude Opus 5.5
    enum ArgumentRevision { case declined, unchanged, retarget, stop }
    var argumentOwner: ((UUID, ZoomSpoken) -> ArgumentRevision)?
    // Cancellation stops future repeats but may still own an in-flight native
    // effect. A warm update must drain that physical step too. — Codex
    var hasPendingWork: Bool { records.contains { $0.executing || (!$0.stopped && $0.completed < $0.requested) } }
    func contains(_ id: UUID) -> Bool { records.contains { $0.id == id } }
    func root(for step: UUID) -> UUID? { steps[step]?.id }
    func activeRoot(for step: UUID) -> UUID? {
        guard let record = steps[step], record.activeStep == step else { return nil }
        return record.id
    }
    func isFirst(_ step: UUID) -> Bool { steps[step].map { $0.firstStep == step } ?? true }
    // OI194/OI199 (Ethan, 6–7 December 2026): Last Command shows an accepted action when H Chat
    // starts trying it, and its cue plays then, “while the user is waiting for the result”. One
    // start per spoken root: true once, only for a mapped first step that is active, unstopped and
    // still permitted, and it runs the root's frozen start. Unlike isFirst, an unknown ID, a repeat
    // or value-revision step, and a root cancelled or expired before transfer never start. This is
    // not didDispatch: capture-age expiry still ends only at the first real effect. Owning tests:
    // CommandRepetitionTests (start claims), CommandRegressionIntegrationTests (lifecycle per
    // root). UNRUN. — Claude Opus 5.5
    @discardableResult func claimStart(_ step: UUID) -> Bool {
        guard let record = steps[step], record.firstStep == step, record.startedAt == nil, shouldRun(step) else { return false }
        record.startedAt = Date().timeIntervalSince1970
        record.start(record.id)
        return true
    }
    func attemptStarted(root: UUID) -> Bool { records.contains { $0.id == root && $0.startedAt != nil } }
    func attempt(root: UUID) -> Attempt? {
        guard let record = records.first(where: { $0.id == root }), let action = record.revisionOwner,
              let spoken = record.spokenAt, let started = record.startedAt else { return nil }
        return Attempt(action: action, spokenAt: spoken, startedAt: started)
    }

    // A first claim is required, not advisory. A repeat or corrected amount shares that start
    // but owns a new step. Recheck the original deadline after start feedback and history
    // work, without marking any physical effect sent. Found and fixed by GPT-6.2 Astra.
    func transfer(_ step: UUID, onExpired: () -> Void = {}) -> Bool {
        guard let record = steps[step], record.transferredStep != step, shouldRun(step, onExpired: onExpired) else { return false }
        record.transferredStep = step
        if record.firstStep == step {
            guard claimStart(step) else { return false }
        } else if record.startedAt == nil { return false }
        return shouldRun(step, onExpired: onExpired)
    }
    // App identity is resolved before its first dispatch, so a numeric app name wins over a count.
    func setArgumentRange(_ range: Range<Int>, for step: UUID) -> Bool {
        guard let record = steps[step], record.firstStep == step, record.completed == 0 else { return false }
        let removed = record.range.upperBound - range.upperBound
        guard removed > 0, record.words.count > removed,
              !record.repeats || !record.invalidSuffixes.contains(range.upperBound),
              case .value(let count, let used) = CommandRepetition.count(in: record.words, after: record.words.count - removed),
              used == removed else { return false }
        // The catalog can finish after ASR resets. Use this receipt's accepted words,
        // never a later transcript, when resolving its already-finalized app argument.
        record.words = Array(record.words.dropLast(removed)); record.range = range
        record.acceptsRevisions = false
        if record.repeats { record.requested = count }
        publish(record, nil)
        return true
    }
    func shouldRun(_ step: UUID, onExpired: () -> Void = {}) -> Bool {
        guard let record = steps[step], record.activeStep == step, !record.stopped else { return false }
        guard !record.dispatchPermission.permits() else { return true }
        // Cancellation is irreversible. A still-active permit can only have refused here due
        // to the original deadline. Report that decision without reading the clock twice.
        if !record.dispatchPermission.isCancelled { onExpired() }
        return false
    }
    var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    func dispatchDeadline(for step: UUID) -> Double? {
        guard let record = steps[step], record.completed == 0 else { return nil }
        return record.dispatchPermission.deadline
    }
    func dispatchPermission(for step: UUID) -> SpokenDispatchPermission? { steps[step]?.dispatchPermission }
    func callBinding(for step: UUID) -> SpokenCallBinding? { steps[step]?.callBinding }
    // Findings 7/8: a spoken End or Wake step's ownership for the native owner. nil for an ID the
    // scheduler doesn't own (manual actions keep their unbound behaviour). — Claude Opus 5.5
    func spokenEndRequest(for step: UUID) -> SpokenEndRequest? {
        guard let record = steps[step] else { return nil }
        return SpokenEndRequest(permission: record.dispatchPermission, binding: record.callBinding)
    }
    func didDispatch(_ step: UUID) {
        // A real first effect (such as launching Codex) owns its bounded follow-up
        // readiness work; expiry must not interrupt an action already started.
        steps[step]?.dispatchPermission.didDispatch()
    }
    func invalidateValue(_ root: UUID) {
        guard let record = records.first(where: { $0.id == root }), record.valueArgument, !record.stopped else { return }
        onFeedbackRevision(root, nil)
        record.stopped = true; record.stopOutcome = .unknown
        record.dispatchPermission.invalidate()
        if !record.executing { publish(record, .unknown) }
    }

    // Only absolute, idempotent value commands use this: ASR's “forty” →
    // “forty five” completes the same logical action and durable receipt.
    // Relative actions and toggles retain their existing no-replay policy. — GPT-6.1 Sol
    @discardableResult func reviseValue(_ root: UUID, range: Range<Int>, reapply: Bool = true, finishingUtterance: Bool = false, authorize: () -> Bool) -> Bool {
        guard let record = records.first(where: { $0.id == root }), record.valueArgument, !record.stopped,
              record.acceptsRevisions || (finishingUtterance && contextFinal),
              range.lowerBound >= 0, range.upperBound <= words.count, !range.isEmpty else { return false }
        if record.repeats, count(after: range.upperBound, requiresTimes: record.requiresTimes, bareNumberIsArgument: record.bareNumberIsArgument) == .invalid { return false }
        guard authorize() else { return false }
        onFeedbackRevision(root, range)
        record.range = range; record.words = Array(words[range])
        record.audio = occurrenceClock.hasMeasuredWords(in: range) ? occurrenceClock.audioRange(in: range) : nil
        if reapply {
            if record.executing { record.valueChanged = true }
            else if record.completed > 0 { record.completed -= 1 }
        }
        if record.repeats { revise(record, after: range.upperBound) }
        publish(record, nil)
        if !record.executing { advance(record) }
        return true
    }

    func reset() { cancelPending(); boundary() }
    func endUtterance() { contextFinal = true; records.forEach { $0.acceptsRevisions = false } }
    func boundary() {
        records.forEach { $0.acceptsRevisions = false }
        words = []; occurrenceClock = .init(); boundaries = []; invalidCounts = []; contextFinal = false
    }
    func cancelPending(command: String? = nil) {
        for record in records where !record.stopped && (command == nil || record.command == command) {
            record.stopped = true
            record.dispatchPermission.invalidate()
            if !record.executing && record.completed < record.requested { publish(record, .superseded) }
        }
    }
    // Poll after ordinary End priority checks. A partial update must not send an earlier repeat
    // before a new End in that same transcript has had a chance to cancel it. — GPT-6.1 Sol
    func poll() { for record in records where !record.executing && !record.stopped && record.completed < record.requested { advance(record) } }
    func update(_ words: [String], timings: [(word: String, start: Double, end: Double)]?, boundaries: Set<Int> = [], nativePoints: Set<Int> = [],
                invalidCounts: Set<Int> = [], permitsRevision: (String, Range<Int>) -> Bool = { _, _ in true }) {
        if words != self.words { contextFinal = false }
        self.words = words
        self.boundaries = boundaries
        self.invalidCounts = invalidCounts
        self.occurrenceClock = SpeechOccurrenceTimings(spans: timings ?? [], nativePoints: nativePoints).aligned(with: words)
        // A Zoom root revises its own argument even when repeat counts are off for it. — Claude Opus 5.5
        for record in records where !record.stopped && (record.repeats || record.bareNumberIsArgument && argumentOwner != nil)
                && record.acceptsRevisions && !record.valueArgument {
            guard let range = relocated(record) else { continue }
            // A revision can add “I said” or “don't” around the same timed phrase.
            // Never undo a sent step, nor turn a new count into extra effects after
            // the revised occurrence becomes a mention. — GPT-6.2 Astra
            let permitted = record.revisionCheck?(range) ?? record.revisionOwner.map { permitsRevision($0, range) } ?? true
            if !permitted {
                record.acceptsRevisions = false
                if record.completed < record.requested {
                    record.stopped = true
                    record.dispatchPermission.invalidate()
                    if !record.executing { publish(record, .superseded) }
                }
                continue
            }
            if record.audio != nil, occurrenceClock.hasMeasuredWords(in: range) { onFeedbackRevision(record.id, range) }
            revise(record, after: range.upperBound)
        }
    }

    @discardableResult func begin(id: UUID, range: Range<Int>, repeats: Bool, requiresTimes: Bool = false,
                                 bareNumberIsArgument: Bool = false, valueArgument: Bool = false,
                                 discard: Bool = false, command: String? = nil, revisionOwner: String? = nil,
                                 revisionCheck: ((Range<Int>) -> Bool)? = nil, sealedArgument: Bool = false, serialGroup: String? = nil, firstDispatchBefore: Double? = nil,
                                 spokenAt: Double? = nil, onInvalidCount: () -> Void = {},
                                 onAccepted: (UUID) -> Void = { _ in }, onStart: @escaping (UUID) -> Void = { _ in },
                                 run: @escaping (UUID) -> Void) -> UUID? {
        guard !records.contains(where: { $0.id == id }), range.lowerBound >= 0,
              range.upperBound <= words.count, !range.isEmpty else { return nil }
        // Keep all requested actions in spoken order; a later request cannot silently turn
        // two three-step rewinds into four steps. Explicit End still cancels the queue. — GPT-6.1 Sol
        records.forEach { $0.acceptsRevisions = false }
        let count = repeats ? count(after: range.upperBound, requiresTimes: requiresTimes, bareNumberIsArgument: bareNumberIsArgument) : .absent
        // An invalid supplied count must not become one live action. Found and fixed by GPT-6.1 Sol.
        // Command feedback (8 December 2026): report this typed denial to the caller, which shows a
        // skip with its reason. Reporting only; the refusal itself is unchanged. — Claude Opus 5.5
        guard count != .invalid else { onInvalidCount(); return nil }
        let requested: Int
        if case .value(let value, _) = count { requested = value } else { requested = 1 }
        let audio = occurrenceClock.hasMeasuredWords(in: range) ? occurrenceClock.audioRange(in: range) : nil
        let record = Record(id: id, command: command, serialGroup: serialGroup, words: Array(words[range]), range: range, audio: audio,
                            repeats: repeats, requiresTimes: requiresTimes, valueArgument: valueArgument, requested: requested, run: run)
        record.bareNumberIsArgument = bareNumberIsArgument
        record.dispatchPermission = .init(expires: firstDispatchBefore, clock: clock)
        record.start = onStart
        record.spokenAt = spokenAt
        record.revisionOwner = revisionOwner ?? command
        record.revisionCheck = revisionCheck
        // Keep punctuation evidence with the receipt even if a delayed catalog
        // lookup splits a suffix after a recognizer reset. Literal names win first.
        record.invalidSuffixes = invalidCounts.filter(range.contains)
        record.acceptsRevisions = !contextFinal && !sealedArgument
        records.append(record)
        if records.count > 256, let retired = records.firstIndex(where: { !$0.executing && ($0.stopped || $0.completed >= $0.requested) }) {
            let removed = records.remove(at: retired)
            steps = steps.filter { $0.value !== removed }
        }
        if discard {
            record.stopped = true
            record.dispatchPermission.invalidate()
            publish(record, .superseded)
            return nil
        }
        // G5: capture an admitted action's baseline after range/count/discard refusal, but before
        // any synchronous first dispatch or queue publication. A queued root is accepted here too.
        // Found by Gemini 4 Neon. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        onAccepted(id)
        publish(record, nil)
        advance(record)
        return record.firstStep
    }

    // Returns true only for a step owned here; ordinary button/shortcut results stay independent.
    // A confirmed speaker read can finish without a write. Keep its first-write deadline so
    // a later count cannot overwrite a newer route after expiry. Other owners retain their
    // existing completion behavior. Found by GPT-6.2 Astra. Fixed by GPT-6.1 Sol.
    @discardableResult func finish(_ id: UUID, _ outcome: Outcome, hasDispatched: Bool = true) -> Bool {
        guard let record = steps[id] else { return false }
        // Native completion and its teardown can both report a result. Each physical run has
        // its own token, while all runs still share one user-facing ownership receipt. — GPT-6.1 Sol
        guard record.activeStep == id else { return true }
        record.activeStep = nil
        if record.valueChanged, !record.stopped, outcome == .confirmed || outcome == .submitted {
            record.valueChanged = false
            // The completed native value is obsolete. Confirm the latest value
            // before counting this logical run; never start a second owner.
            advance(record)
            return true
        }
        if record.stopped {
            let successful = outcome == .confirmed || outcome == .submitted
            if successful {
                record.completed += 1
                record.confirmed = record.confirmed && outcome == .confirmed
            }
            // Cancelling unstarted repeats cannot erase the physical action's actual result.
            // Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            let result: Outcome
            if outcome == .unknown || record.stopOutcome == .unknown { result = .unknown }
            else if successful && record.completed >= record.requested { result = record.confirmed ? .confirmed : .submitted }
            else { result = record.stopOutcome }
            publish(record, result)
            poll()
            return true
        }
        switch outcome {
        case .confirmed, .submitted:
            if hasDispatched { record.dispatchPermission.didDispatch() }
            record.completed += 1
            record.confirmed = record.confirmed && outcome == .confirmed
            if record.stopped { publish(record, .superseded) }
            else { advance(record) }
        default:
            record.stopped = true
            record.dispatchPermission.invalidate()
            publish(record, record.completed > 0 ? .unknown : outcome)
        }
        poll()
        return true
    }

    private func relocated(_ record: Record) -> Range<Int>? {
        guard record.words.count <= words.count else { return nil }
        if let audio = record.audio, timings != nil {
            let matches = (0...(words.count - record.words.count)).compactMap { start -> Range<Int>? in
                let range = start..<(start + record.words.count)
                guard words[range].elementsEqual(record.words), occurrenceClock.hasMeasuredWords(in: range),
                      let candidate = occurrenceClock.audioRange(in: range), SpeechOccurrenceTimings.overlaps(audio, candidate) else { return nil }
                return range
            }
            return matches.count == 1 ? matches[0] : nil
        }
        return record.range.upperBound <= words.count && words[record.range].elementsEqual(record.words) ? record.range : nil
    }
    private func revise(_ record: Record, after end: Int) {
        // OI-178/OI-186: a percentage heard after Zoom's first step was already sent (“Zoom out”,
        // then “twenty”) is .invalid here, so the root stops as unknown below: no further keys,
        // never N steps, and the one sent step is not relabelled as not sent. — Claude Opus 5.5
        if record.bareNumberIsArgument, let owner = argumentOwner {
            switch owner(record.id, zoomSpoken(after: end)) {
            case .declined: break
            case .unchanged: return
            case .retarget:
                // Same steps as reviseValue's reapply: the in-flight run finishes first, then the
                // latest value runs once more; a finished root reopens for one more run.
                if record.executing { record.valueChanged = true }
                else if record.completed > 0 { record.completed -= 1 }
                publish(record, nil)
                if !record.executing { advance(record) }
                return
            case .stop:
                record.stopped = true; record.stopOutcome = .unknown
                record.dispatchPermission.invalidate()
                if !record.executing { publish(record, .unknown) }
                return
            }
        }
        // Only the zoom owner reaches here for a root without repeat counts; it has no count.
        guard record.repeats else { return }
        let count = count(after: end, requiresTimes: record.requiresTimes, bareNumberIsArgument: record.bareNumberIsArgument)
        let value: Int
        switch count {
        case .absent: value = 1
        case .value(let requested, _): value = requested
        case .invalid:
            record.stopped = true; record.stopOutcome = .unknown
            record.dispatchPermission.invalidate()
            // The first run may still be in flight: never label it failed-before-dispatch.
            if !record.executing { publish(record, .unknown) }
            return
        }
        guard value != record.requested else { return }
        guard value >= record.completed + (record.executing ? 1 : 0) else {
            // A later lower ASR count cannot undo an already-sent action. Stop; never compensate.
            record.stopped = true; record.dispatchPermission.invalidate(); record.stopOutcome = .unknown; publish(record, .unknown); return
        }
        record.requested = value
    }
    private func advance(_ record: Record) {
        guard !record.executing, !record.stopped else { return }
        // Explicit multi-step requests retain their ordering. A single running action belongs
        // to its existing executor (e.g. latest-wins speaker queue), rather than freezing all
        // unrelated controls. Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        guard let index = records.firstIndex(where: { $0 === record }),
              !records[..<index].contains(where: {
                  // Custom scripts share one process owner. Keep successive scripts in spoken
                  // order while ordinary one-shot controls remain independent. No timer or new
                  // queue is added; the original capture deadline still gates each first run.
                  // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
                  (!$0.stopped && $0.requested > 1 && ($0.executing || $0.completed < $0.requested)) ||
                  (record.serialGroup != nil && $0.serialGroup == record.serialGroup &&
                    ($0.executing || (!$0.stopped && $0.completed < $0.requested)))
              }) else { return }
        guard record.completed < record.requested else {
            publish(record, record.confirmed ? .confirmed : .submitted); return
        }
        let step = UUID()
        record.activeStep = step
        if record.firstStep == nil { record.firstStep = step }
        steps[step] = record
        publish(record, nil)
        record.run(step)
    }
    private func count(after end: Int, requiresTimes: Bool, bareNumberIsArgument: Bool = false) -> CommandRepetition.Count {
        guard end < words.count else { return .absent }
        return CommandRepetition.scheduledCount(in: words, after: end, limit: countLimit(after: end), invalidCounts: invalidCounts,
                                                requiresTimes: requiresTimes, bareNumberIsArgument: bareNumberIsArgument)
    }
    // OI-178/OI-186: the Zoom percentage after `end`, within exactly the boundary the count uses.
    // — Claude Opus 5.5
    func zoomPercent(after end: Int) -> (value: Int, words: Int)? {
        guard end < words.count else { return nil }
        return ZoomPercent.argument(in: words, after: end, limit: countLimit(after: end), invalidCounts: invalidCounts)
    }
    func zoomSpoken(after end: Int) -> ZoomSpoken {
        guard end < words.count else { return .bare }
        return ZoomPercent.spoken(in: words, after: end, limit: countLimit(after: end), invalidCounts: invalidCounts)
    }
    // OI-178/OI-186: the zoom owner fell back to native shortcuts after the Bridge was unavailable
    // before any write. Apply the root's current count with the existing native rules, so a
    // “three times” heard while the Bridge was being asked still sends three steps. — Claude Opus 5.5
    func recountNative(_ root: UUID) {
        guard let record = records.first(where: { $0.id == root }), !record.stopped, record.repeats,
              let range = relocated(record) else { return }
        let owner = argumentOwner
        argumentOwner = nil
        revise(record, after: range.upperBound)
        argumentOwner = owner
    }
    // Where a count after `end` must stop. Extracted unchanged from count(after:requiresTimes:)
    // so the Zoom percentage reads the same boundary. — Claude Opus 5.5
    private func countLimit(after end: Int) -> Int {
        // A physical gap ends the preceding count before parsing, just as a written
        // boundary does. Thus “zoom in three [pause] also…” stays three and an
        // unrelated later zero cannot veto it. No new wait. Found by Claude Opus 5.5
        // and GPT-6.2 Astra. Fixed by GPT-6.2 Astra.
        var limit = boundaries.filter { $0 >= end }.min() ?? words.count
        if let timings, end > 0 {
            for i in end..<limit where occurrenceClock.hasMeasuredWords(in: (i - 1)..<(i + 1)) {
                if timings[i].start - timings[i - 1].end + 1e-9 >= DesktopSpeechBoundaries.commandGapSeconds {
                    limit = i
                    break
                }
            }
        }
        return limit
    }
    private func publish(_ record: Record, _ outcome: Outcome?) {
        let progress = Progress(id: record.id, requested: record.requested, completed: record.completed, outcome: outcome)
        guard record.published != progress else { return }
        if outcome == nil, let old = record.published, old.outcome == nil,
           old.requested == progress.requested, progress.completed % 10 != 0 { return }
        // Reopening an already-finished request changes presentation, not its cue or identity.
        // Keep this transition out of progress equality, or advance() would publish it twice.
        var update = progress
        update.reopened = outcome == nil && record.published?.outcome != nil && record.completed < record.requested
        record.published = progress
        onProgress(update)
    }
}
