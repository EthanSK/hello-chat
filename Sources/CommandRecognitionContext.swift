// The recognizer's editable hypothesis and displayed transcript restart together.
// Ethan's command can continue across those new lines. Keep a separate bounded
// command view on the capture clock, shared by every existing command owner.
import Foundation

struct CommandRecognitionContext {
    typealias Span = (word: String, start: Double, end: Double)
    struct Form {
        let words: [String]
        let takesArgument: Bool
        var allowsEmbedded = false
        var preservesDevicePause = false
        var acceptsCommandWordsAsArgument = false
    }
    private(set) var text = ""
    private(set) var spans: [Span] = []
    private(set) var prefixCount = 0
    private(set) var needsFreshWords = false
    private var frozenText = ""
    private var frozenSpans: [Span] = []
    private var anchor: Double?
    private var credit = 0.0
    private var previousCredit = 0.0
    private var eligibleStart = 0
    private var previousLastHost: Double?
    private var boundaryQuiet = 0.0
    private var eligibleForms: [Form]?
    private var restartForms: [Form] = []
    private(set) var claims: [StandaloneWake.Occurrence] = []
    mutating func claim(_ range: Range<Int>) {
        let timing = audioRange(range)
        claims.append(.init(words: range, audio: timing, timed: timing != nil))
    }
    private func audioRange(_ range: Range<Int>) -> Range<Double>? {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= spans.count,
              spans[range.lowerBound].start < spans[range.upperBound - 1].end else { return nil }
        return spans[range.lowerBound].start..<spans[range.upperBound - 1].end
    }
    private func claimed(_ range: Range<Int>) -> Bool {
        let audio = audioRange(range)
        return claims.contains { claim in
            claim.words.overlaps(range) || (claim.audio.flatMap { old in audio.map { old.overlaps($0) } } ?? false)
        }
    }
    private var finalized = false
    private var protectsTruncatedClause = false
    private var skippedFreshWords = 0
    private var junctionCredit = 0.0
    private var independentFixedForms: [[String]] = []
    var suppressed: Bool { protectsTruncatedClause }
    private(set) var customGroup = UUID()

    var hasPrefix: Bool { prefixCount > 0 }
    mutating func anchorClock(capturedAt: Double?, inputTime: Double?) {
        guard anchor == nil, let capturedAt, let inputTime, capturedAt.isFinite, inputTime.isFinite else { return }
        anchor = capturedAt - inputTime
    }
    func hostEnd(of range: Range<Int>) -> Double? {
        guard let span = audioRange(range) else { return nil }
        return span.upperBound + credit
    }
    func commandTime(_ decoderTime: Double) -> Double { decoderTime + (anchor ?? 0) - credit }

    mutating func endUtterance() { finalized = true }

    private static let token = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+")
    private static func suffix(_ text: String, startingAt index: Int) -> String {
        guard index > 0 else { return text }
        let source = text as NSString
        let ranges = token.matches(in: text, range: NSRange(location: 0, length: source.length))
        return ranges.indices.contains(index) ? source.substring(from: ranges[index].range.location) : ""
    }
    static func softLines(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return String(text.map { $0.isNewline ? Character(" ") : $0 })
    }
    func startupText(with raw: String) -> String {
        let fresh = Self.suffix(raw, startingAt: skippedFreshWords)
        return hasPrefix ? frozenText + " " + fresh : fresh
    }
    func currentRange(_ command: Range<Int>) -> Range<Int> {
        (skippedFreshWords + max(0, command.lowerBound - prefixCount))..<(skippedFreshWords + max(0, command.upperBound - prefixCount))
    }

    // Only the continuation decision uses configured forms. Actual values, names,
    // repeats, mentions and finality remain exclusively with their command detectors.
    private func unfinished(_ forms: [Form]) -> (start: Int, forms: [Form])? {
        let words = spans.map(\.word)
        let starts = StandaloneWake.tokenize(text).1
        guard !words.isEmpty else { return nil }
        var direct = StandaloneWake()
        var embedded = StandaloneWake(speakerRoute: true)
        embedded.update(text, at: 0, timings: spans)
        direct.update(text, at: 0, timings: spans)
        let first = max(starts.last(where: { $0 < words.count }) ?? 0, words.count - max(1, (forms.map { $0.words.count }.max() ?? 0) + ShowChatPhrase.maximumTitleWords))
        for start in first..<words.count {
            let tail = words[start...]
            let fitting = forms.filter { form in
                (tail.count < form.words.count && form.words.starts(with: tail))
                || (form.takesArgument && tail.starts(with: form.words))
            }
            let range = start..<words.count
            guard !fitting.isEmpty, !claimed(range), spans[range].allSatisfy({ $0.end > $0.start }) else { continue }
            if direct.permitsDirectCommandPrefix(in: range) { return (start, fitting) }
            let permitted = fitting.filter(\.allowsEmbedded)
            if !permitted.isEmpty, embedded.permitsDirectCommandPrefix(in: range, allowEmbedded: true) { return (start, permitted) }
        }
        return nil
    }
    func protectsHandoff(at time: Double, forms: [Form], pause: Double) -> Bool {
        guard time.isFinite, let last = spans.last, anchor != nil || needsFreshWords,
              let unfinished = unfinished(forms) else { return false }
        let earliest = max(time - credit, last.end)
        let quiet = min(max(0, earliest - last.end), max(0, pause))
        let length = spans.count - unfinished.start
        return unfinished.forms.contains { form in
            let count = max(form.words.count, length + 1)
            return (form.preservesDevicePause && quiet > 0 || earliest - last.end - quiet <= PhraseMatcher.maximumWordGap)
                && earliest - spans[unfinished.start].start - quiet <= PhraseMatcher.maximumDuration(for: count)
        }
    }

    // Carry only the bounded evidence and occurrence owners that apply to this
    // model boundary. Every other reset discards the command view.
    mutating func boundary(rollover: Bool, quiet: Double?, forms: [Form], protectsTitle: Bool = false, pendingAppName: Bool = false) -> Bool {
        guard (rollover || quiet != nil), (!needsFreshWords || rollover), let last = spans.last, (anchor != nil || (rollover && needsFreshWords)),
              last.end.isFinite, last.end > last.start else { self = Self(); return false }
        let unfinished = unfinished(forms)
        if let unfinished {
            let tail = spans[unfinished.start...].map(\.word)
            restartForms = unfinished.forms.filter { $0.words.count > tail.count && $0.words.starts(with: tail) }
        } else { restartForms = [] }
        independentFixedForms = forms.filter { !$0.takesArgument }.map(\.words)
        let previousWords = spans.count
        let trim: Int
        if !rollover || finalized {
            guard let unfinished else { self = Self(); return false }
            trim = unfinished.start
            eligibleForms = unfinished.forms
        } else {
            // Include the longest configured command, the supported 32-word title
            // and nearby contextual words. Trim only older context at a provider rollover.
            let bound = max(64, (forms.map { $0.words.count }.max() ?? 0) + ShowChatPhrase.maximumTitleWords + 4)
            let minimum = max(0, previousWords - bound)
            if minimum == 0 {
                trim = 0
            } else if !protectsTitle, let safe = StandaloneWake.tokenize(text).1.first(where: { $0 >= minimum && $0 < previousWords }) {
                trim = safe
            } else if !protectsTitle, let unfinished, unfinished.start >= minimum {
                // Its directness and ownership were checked against the complete
                // old clause, before cutting anything from the front.
                trim = unfinished.start
            } else {
                // Dropping left context from an unclosed long quote, negation, or
                // title must never turn its suffix into a fresh command.
                trim = minimum
                protectsTruncatedClause = true
            }
            eligibleForms = unfinished?.forms
        }
        eligibleStart = max(0, (unfinished?.start ?? trim) - trim)
        previousCredit = credit
        frozenText = Self.suffix(text, startingAt: trim)
        frozenSpans = Array(spans.dropFirst(trim))
        guard !frozenSpans.isEmpty, frozenSpans.allSatisfy({ $0.start.isFinite && $0.end > $0.start }) else {
            self = Self(); return false
        }
        claims = claims.compactMap { claim in
            guard claim.words.upperBound > trim else { return nil }
            return .init(words: max(0, claim.words.lowerBound - trim)..<(claim.words.upperBound - trim), audio: claim.audio, timed: claim.timed)
        }
        if trim > 0 { customGroup = UUID() }
        skippedFreshWords = 0
        text = frozenText; spans = frozenSpans
        previousLastHost = last.end + credit
        // Only an unfinished direct command earns its measured junction credit.
        // A complete root must keep the real repeat-count attachment gap.
        boundaryQuiet = eligibleForms == nil || pendingAppName ? 0 : max(0, min(quiet ?? 0, SpeechOnset.pauseSeconds))
        anchor = nil; needsFreshWords = true; finalized = false; prefixCount = spans.count
        return true
    }

    // Ordinary revisions replace the new suffix. Until it arrives, no action can
    // be admitted from frozen old words alone. Return false if continuity failed.
    mutating func update(_ raw: String, timings: [Span], capturedAt: Double?, inputTime: Double?) -> Bool {
        anchorClock(capturedAt: capturedAt, inputTime: inputTime)
        var fresh = Self.softLines(raw), words = PhraseMatcher.words(fresh), timings = timings
        var kept = true
        if protectsTruncatedClause {
            if let start = StandaloneWake.tokenize(fresh).1.first(where: { $0 > 0 && $0 < words.count }) {
                self = Self(); anchorClock(capturedAt: capturedAt, inputTime: inputTime)
                skippedFreshWords = start; kept = false
            } else if let last = previousLastHost, let first = timings.first, let anchor, anchor + first.start - last > PhraseMatcher.maximumWordGap {
                self = Self(); anchorClock(capturedAt: capturedAt, inputTime: inputTime); kept = false
            } else { return true }
        }
        if skippedFreshWords > 0 {
            fresh = Self.suffix(fresh, startingAt: skippedFreshWords)
            timings = Array(timings.dropFirst(skippedFreshWords)); words = PhraseMatcher.words(fresh)
        }
        if needsFreshWords || hasPrefix {
            guard !words.isEmpty else { needsFreshWords = true; return true }
            let aligned = words == timings.map(\.word) && timings.allSatisfy { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
                && zip(timings, timings.dropFirst()).allSatisfy { $0.start <= $1.start }
            // A provider can first publish the right words without reliable spans.
            // Preserve the pending join for a later timed revision of this fragment.
            if !aligned, let at = capturedAt, let last = previousLastHost, at - last <= PhraseMatcher.maximumWordGap + boundaryQuiet { needsFreshWords = true; return true }
            let gap = timings.first.flatMap { first in anchor.flatMap { origin in previousLastHost.map { origin + first.start - $0 } } }
            let eligible = eligibleForms.map { forms in
                let prefix = frozenSpans.dropFirst(eligibleStart).map(\.word), joined = prefix + words
                return forms.contains { form in
                    // Either half can still be streaming. The fresh fragment must
                    // agree with the remaining literal words of a fixed command.
                    joined.starts(with: form.words) || form.words.starts(with: joined)
                }
            } ?? true
            let devicePause = eligibleForms?.contains(where: \.preservesDevicePause) == true && boundaryQuiet > 0
            let maximumGap = devicePause ? boundaryQuiet + PhraseMatcher.maximumDuration(for: eligibleForms?.map { $0.words.count }.max() ?? frozenSpans.count + 1) : boundaryQuiet + PhraseMatcher.maximumWordGap
            let restarted = restartForms.contains { words.starts(with: $0.words) }
            let freshCommand = independentFixedForms.contains { !$0.isEmpty && words.starts(with: $0) }
            let abandonedArgument = freshCommand && eligibleForms?.allSatisfy { form in
                form.takesArgument && !form.acceptsCommandWordsAsArgument
                    && frozenSpans.dropFirst(eligibleStart).map(\.word).starts(with: form.words)
            } == true
            if aligned, eligible, !restarted, !abandonedArgument, let gap, gap >= -0.05, gap <= maximumGap {
                junctionCredit = devicePause ? max(0, gap) : min(max(0, gap), boundaryQuiet)
                // Only one measured junction is removed from detector clocks. The
                // real total-duration and ordering policy is checked again on admission.
                credit = previousCredit + junctionCredit
                if devicePause {
                    frozenText = frozenText.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?;")))
                }
            } else {
                self = Self(); anchorClock(capturedAt: capturedAt, inputTime: inputTime); kept = false
            }
            needsFreshWords = false
        }
        let freshSpans = timings.map { (word: $0.word, start: commandTime($0.start), end: commandTime($0.end)) }
        let joined = frozenText.isEmpty ? fresh : frozenText + " " + fresh
        if text != joined { finalized = false }
        text = joined
        prefixCount = frozenSpans.count
        spans = frozenSpans + freshSpans
        return kept
    }

    func wasClaimedBeforeBoundary(in range: Range<Int>) -> Bool {
        hasPrefix && claims.contains { $0.words.upperBound <= prefixCount && $0.words.overlaps(range) }
    }

    func permitsNewOccurrence(in range: Range<Int>) -> Bool {
        guard !suppressed, !needsFreshWords, range.upperBound > prefixCount else { return false }
        guard range.lowerBound < prefixCount else { return true }
        guard !claimed(range), !StandaloneWake.tokenize(text).1.contains(where: { $0 > range.lowerBound && $0 < range.upperBound }) else { return false }
        let left = Self.suffix(frozenText, startingAt: range.lowerBound)
        let quotes = CharacterSet(charactersIn: "\"“”‘’")
        guard left.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.last.map({ !quotes.contains($0) }) != false else { return false }
        guard range.upperBound <= spans.count else { return false }
        if boundaryQuiet == 0 {
            return PhraseMatcher.closeInTime(start: range.lowerBound, end: range.upperBound, tokens: spans.map(\.word), timings: spans)
        }
        let real = spans.enumerated().map { index, span in
            let restore = index >= prefixCount ? junctionCredit : 0
            return (word: span.word, start: span.start + restore, end: span.end + restore)
        }
        return PhraseMatcher.closeInTime(start: range.lowerBound, end: range.upperBound, tokens: real.map(\.word),
            timings: real, pauseJunction: .init(index: prefixCount, quietSeconds: boundaryQuiet))
    }

    func nativeFinal(_ utterance: CustomCommandUtterance, matches: (String) -> Bool) -> CustomCommandUtterance? {
        guard !needsFreshWords, !suppressed, utterance.wordRange.lowerBound >= skippedFreshWords else { return nil }
        let fresh = Self.softLines(utterance.text)
        let range = (prefixCount + utterance.wordRange.lowerBound - skippedFreshWords)..<(prefixCount + utterance.wordRange.upperBound - skippedFreshWords)
        guard hasPrefix, utterance.wordRange.lowerBound == skippedFreshWords else { return .init(fresh, wordRange: range) }
        var detector = StandaloneWake()
        detector.update(text, at: 0, timings: spans)
        for start in 0..<prefixCount {
            let joined = Self.suffix(frozenText, startingAt: start) + " " + fresh
            let full = start..<range.upperBound
            if matches(joined), permitsNewOccurrence(in: full), detector.permitsDirectCommand(in: full) {
                return .init(joined, wordRange: full)
            }
        }
        guard detector.permitsDirectCommand(in: range) else { return nil }
        return .init(fresh, wordRange: range)
    }
}
