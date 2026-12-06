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
        var supportsLeadingHesitation = false
        var matchSpan: Int?
        func relation(_ tokens: ArraySlice<String>) -> PhraseMatcher.LiteralPrefix {
            PhraseMatcher.literalPrefix(tokens, compact: words.joined(), maximumSpan: matchSpan ??
                PhraseMatcher.maximumMatchSpan(expected: words, similar: false, ending: false, dictionaries: .init()))
        }
    }
    private(set) var text = ""
    private(set) var spans: [Span] = []
    private(set) var prefixCount = 0
    private(set) var needsFreshWords = false
    private var frozenText = ""
    private var frozenSpans: [Span] = []
    private var frozenHostEnds: [Double?] = []
    private var hostWordEnds: [Double?] = []
    private(set) var nativePointWords: Set<Int> = []
    private var frozenPointWords: Set<Int> = []
    private static func measured(_ span: Span, nativePoint: Bool) -> Bool {
        span.start.isFinite && span.end.isFinite && span.start >= 0
            && (span.end > span.start || nativePoint && span.end == span.start)
    }
    private func hasMeasuredTiming(_ index: Int) -> Bool {
        spans.indices.contains(index) && Self.measured(spans[index], nativePoint: nativePointWords.contains(index))
    }
    private var anchor: Double?
    private var credit = 0.0
    private var previousCredit = 0.0
    private var eligibleStart = 0
    private var previousLastHost: Double?
    private var boundaryQuiet = 0.0
    private var eligibleForms: [Form]?
    private var restartForms: [Form] = []
    private struct Claim { let words: Range<Int>; let audio: ClosedRange<Double>?; let action: String? }
    private var claims: [Claim] = []
    private var pendingQuiet = 0.0
    private(set) var canCompleteFrozen = false
    private(set) var quietCompleted = false
    mutating func observePendingAudio(level: Double, seconds: Double, capturedAt: Double?) {
        guard needsFreshWords, let capturedAt, capturedAt.isFinite, let last = previousLastHost,
              capturedAt >= last, anchor != nil else { canCompleteFrozen = false; quietCompleted = false; return }
        if level < 0.02 {
            pendingQuiet += max(0, seconds)
        } else {
            pendingQuiet = 0
            resumedBeforeWords = true
        }
        canCompleteFrozen = level < 0.02 && !resumedBeforeWords
        quietCompleted = canCompleteFrozen && pendingQuiet + 1e-9 >= SpeechOnset.pauseSeconds
            && capturedAt - last + 1e-9 >= SpeechOnset.pauseSeconds
    }
    mutating func permitSettlement(before first: Span, capturedAt: Double?, inputTime: Double?, minimumGap: Double, nativePoints: Bool = false) -> Bool {
        guard needsFreshWords, Self.measured(first, nativePoint: nativePoints), let capturedAt, let inputTime, let last = previousLastHost,
              capturedAt - inputTime + first.start - last >= minimumGap else { return false }
        canCompleteFrozen = true
        return true
    }
    var occurrenceTimings: SpeechOccurrenceTimings {
        // Only matching clocks remove measured quiet. Use the physical clock
        // for the receipt owner's identity and the scheduler's count attachment.
        let hasOnlyDecoderClock = anchor == nil && !hasPrefix
        let physical = spans.indices.map { index -> Span in
            let span = spans[index]
            if let end = hostWordEnds[index] {
                return (span.word, end - (span.end - span.start), end)
            }
            // Recording fixtures can legitimately supply model-relative times
            // without a capture anchor. A malformed rebased duration cannot.
            if hasOnlyDecoderClock && Self.measured(span, nativePoint: nativePointWords.contains(index)) { return span }
            return (span.word, span.end, span.end)
        }
        return .init(spans: physical, nativePoints: nativePointWords)
    }
    func claimedByBuiltIn(in range: Range<Int>) -> Bool {
        claimed(range, builtInsOnly: true)
    }
    func claimedByApp(in range: Range<Int>) -> Bool {
        let audio = audioRange(range)
        return claims.contains { claim in
            guard claim.action == "app" else { return false }
            switch (claim.audio, audio) {
            case let (old?, current?): return SpeechOccurrenceTimings.overlaps(old, current)
            case (nil, nil): return claim.words.overlaps(range)
            default: return false
            }
        }
    }
    mutating func claim(_ range: Range<Int>, action: String? = nil) {
        let timing = audioRange(range)
        claims.append(.init(words: range, audio: timing, action: action))
    }
    private func audioRange(_ range: Range<Int>) -> ClosedRange<Double>? {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= spans.count,
              range.allSatisfy(hasMeasuredTiming), let firstEnd = hostWordEnds[range.lowerBound],
              let end = hostWordEnds[range.upperBound - 1] else { return nil }
        let first = spans[range.lowerBound]
        // Matcher clocks may subtract verified quiet. Receipts and claims use
        // the original capture clock, where two separate recordings stay separate.
        let start = firstEnd - (first.end - first.start)
        return start <= end ? start...end : nil
    }
    private func claimed(_ range: Range<Int>, builtInsOnly: Bool = false) -> Bool {
        let audio = audioRange(range)
        return claims.contains { claim in
            if builtInsOnly && claim.action == "customScript" { return false }
            if let old = claim.audio, let audio { return SpeechOccurrenceTimings.overlaps(old, audio) }
            return claim.words.overlaps(range)
        }
    }
    private(set) var finalized = false
    private var genuineUtteranceStart: Int? = 0
    private var previousFinalTrivia = ""
    var beginsUtteranceAtEndpoint: Bool { genuineUtteranceStart == spans.count }

    private var stableNativeWords: Range<Int>?
    private var frozenNativeWords: Range<Int>?
    private var resumedBeforeWords = false
    mutating func observeStableNativeWords(_ source: String?, count: Int?, timings: [Span]?) {
        guard let source else { return }
        let words = PhraseMatcher.words(source)
        guard !words.isEmpty, count == words.count, timings?.map(\.word) == words,
              Array(spans.dropFirst(prefixCount)).map(\.word) == words else {
            stableNativeWords = frozenNativeWords
            return
        }
        let start = frozenNativeWords?.upperBound == prefixCount ? frozenNativeWords?.lowerBound : nil
        stableNativeWords = (start ?? prefixCount)..<spans.count
    }
    var hasNativeQuietCompletion: Bool {
        guard needsFreshWords, quietCompleted, !resumedBeforeWords, let start = genuineUtteranceStart,
              let stableNativeWords else { return false }
        return stableNativeWords.lowerBound <= start && stableNativeWords.upperBound == spans.count
    }
    func pendingNativeCustom() -> CustomCommandUtterance? {
        guard hasNativeQuietCompletion, let start = genuineUtteranceStart,
              start < spans.count, permitsNewOccurrence(in: start..<spans.count),
              let entire = Self.afterGenuineFinal(text, at: start, previousTrivia: previousFinalTrivia) else { return nil }
        return .init(entire, wordRange: start..<spans.count)
    }
    mutating func genuineFinals(_ native: [CustomCommandUtterance]) -> [CustomCommandUtterance] {
        var finals: [CustomCommandUtterance] = []
        guard !needsFreshWords else { return finals }
        for segment in native {
            let logicalText = Self.softLines(segment.text)
            let start = prefixCount + segment.wordRange.lowerBound, end = prefixCount + segment.wordRange.upperBound
            guard start >= prefixCount, end <= spans.count, start < end, spans[start..<end].map(\.word) == PhraseMatcher.words(logicalText) else {
                genuineUtteranceStart = nil
                continue
            }
            let knownStart = segment.wordRange.lowerBound > 0 ? start : genuineUtteranceStart
            if let knownStart, knownStart < end {
                let finalText: String?
                if knownStart < prefixCount {
                    finalText = Self.afterGenuineFinal(frozenText, at: knownStart, previousTrivia: previousFinalTrivia)
                        .map { $0 + " " + logicalText }
                } else {
                    finalText = Self.afterGenuineFinal(logicalText, at: max(0, knownStart - start), previousTrivia: previousFinalTrivia)
                }
                if let finalText { finals.append(.init(finalText, wordRange: knownStart..<end)) }
            }
            genuineUtteranceStart = end
            previousFinalTrivia = Self.trailingTrivia(logicalText)
        }
        return finals
    }

    private var junctionCredit = 0.0
    private var independentFixedForms: [Form] = []
    var sequence: DirectCommandSequence?
    private(set) var croppedProtectedLead = false
    private(set) var customGroup = UUID()

    var hasPrefix: Bool { prefixCount > 0 }
    mutating func anchorClock(capturedAt: Double?, inputTime: Double?) {
        guard anchor == nil, let capturedAt, let inputTime, capturedAt.isFinite, inputTime.isFinite else { return }
        anchor = capturedAt - inputTime
    }
    func hostEnd(of range: Range<Int>) -> Double? {
        guard audioRange(range) != nil, hostWordEnds.indices.contains(range.upperBound - 1) else { return nil }
        return hostWordEnds[range.upperBound - 1]
    }
    func commandTime(_ decoderTime: Double) -> Double { decoderTime + (anchor ?? 0) - credit }

    mutating func endUtterance() { finalized = true }
    mutating func lostUtteranceStart() { genuineUtteranceStart = nil }

    private static let token = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+")
    // Preserve quotation marks that belong to the next utterance. Strip only
    // the trailing characters that the preceding native final actually reported.
    private static func afterGenuineFinal(_ text: String, at word: Int, previousTrivia: String) -> String? {
        guard word > 0 else { return text }
        let source = text as NSString
        let tokens = token.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard tokens.indices.contains(word - 1) else { return nil }
        let suffix = source.substring(from: NSMaxRange(tokens[word - 1].range))
        guard suffix.hasPrefix(previousTrivia) else { return nil }
        return String(suffix.dropFirst(previousTrivia.count))
    }
    private static func trailingTrivia(_ text: String) -> String {
        let source = text as NSString
        let words = token.matches(in: text, range: NSRange(location: 0, length: source.length))
        return words.last.map { source.substring(from: NSMaxRange($0.range)) } ?? ""
    }
    private static func suffix(_ text: String, startingAt index: Int) -> String {
        guard index > 0 else { return text }
        let source = text as NSString
        let ranges = token.matches(in: text, range: NSRange(location: 0, length: source.length))
        return ranges.indices.contains(index) ? source.substring(from: ranges[index].range.location) : ""
    }
    private static func prefix(_ text: String, wordCount: Int) -> String {
        let source = text as NSString
        let ranges = token.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard ranges.indices.contains(wordCount) else { return text }
        return source.substring(to: ranges[wordCount].range.location).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func softLines(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return String(text.map { $0.isNewline ? Character(" ") : $0 })
    }
    func startupText(with raw: String) -> String {
        hasPrefix ? frozenText + " " + raw : raw
    }
    func currentRange(_ command: Range<Int>) -> Range<Int> {
        max(0, command.lowerBound - prefixCount)..<max(0, command.upperBound - prefixCount)
    }

    // Only the continuation decision uses configured forms. Actual values, names,
    // repeats, mentions and finality remain exclusively with their command detectors.
    private func unfinished(_ forms: [Form], forHandoff: Bool = false) -> (start: Int, forms: [Form])? {
        let words = spans.map(\.word)
        let starts = StandaloneWake.tokenize(text).1
        guard !words.isEmpty else { return nil }
        var direct = StandaloneWake()
        var embedded = StandaloneWake(speakerRoute: true)
        embedded.update(text, at: 0, timings: spans, commandSequence: sequence)
        direct.update(text, at: 0, timings: spans, commandSequence: sequence)
        let first = max(starts.last(where: { $0 < words.count }) ?? 0, words.count - max(1, (forms.map { $0.words.count }.max() ?? 0) + ShowChatPhrase.maximumTitleWords))
        for start in first..<words.count {
            let tail = words[start...]
            let fitting = forms.filter { form in
                let relation = form.relation(tail)
                return relation == .partial || form.takesArgument && relation == .complete
            }
            let range = start..<words.count
            guard !fitting.isEmpty, !claimed(range), range.allSatisfy(hasMeasuredTiming) else { continue }
            // The normal owners see the retained left context and decide final
            // admission. Handoff uses stricter evidence to defer an install.
            if !forHandoff { return (start, fitting) }
            if direct.permitsDirectCommandPrefix(in: range) { return (start, fitting) }
            let hesitations = fitting.filter(\.supportsLeadingHesitation)
            if !hesitations.isEmpty && direct.permitsDirectCommandPrefix(in: range, allowLeadingHesitation: true) { return (start, hesitations) }
            let permitted = fitting.filter(\.allowsEmbedded)
            if !permitted.isEmpty, embedded.permitsDirectCommandPrefix(in: range, allowEmbedded: true) { return (start, permitted) }
        }
        return nil
    }
    func protectsHandoff(at time: Double, forms: [Form], pause: Double) -> Bool {
        guard time.isFinite, let last = spans.last, anchor != nil || needsFreshWords,
              let unfinished = unfinished(forms, forHandoff: true) else { return false }
        let earliest = max(time - credit, last.end)
        let quiet = min(max(0, earliest - last.end), max(0, pause))
        let length = spans.count - unfinished.start
        let gap = earliest - last.end
        let prefix = spans[unfinished.start...]
        let silence = zip(prefix, prefix.dropFirst()).reduce(CommandPhraseTiming.silenceAllowance(for: gap, quiet: quiet)) {
            $0 + CommandPhraseTiming.silenceAllowance(for: $1.1.start - $1.0.end)
        }
        return unfinished.forms.contains { form in
            let count = max(form.words.count, length + 1)
            return (form.preservesDevicePause && quiet > 0 || CommandPhraseTiming.acceptsContinuationGap(gap, quiet: quiet))
                && earliest - spans[unfinished.start].start - silence <= PhraseMatcher.maximumDuration(for: count) + 1e-9
        }
    }

    // Carry only the bounded evidence and occurrence owners that apply to this
    // model boundary. Every other reset discards the command view.
    mutating func boundary(rollover: Bool, quiet: Double?, forms: [Form], titlePrefix: Range<Int>? = nil, pendingAppName: Bool = false) -> Bool {
        guard (rollover || quiet != nil), (!needsFreshWords || rollover), let last = spans.last, (anchor != nil || (rollover && needsFreshWords)),
              hasMeasuredTiming(spans.count - 1) else { self = Self(); return false }
        let overlongTitle = titlePrefix.map { spans.count - $0.upperBound > ShowChatPhrase.maximumTitleWords } ?? false
        let unfinished = unfinished(forms).flatMap { candidate in
            // A wake/device/value literal inside a protected title is title data.
            !overlongTitle && (titlePrefix == nil || titlePrefix?.lowerBound == candidate.start) ? candidate : nil
        }
        if let unfinished {
            let tail = spans[unfinished.start...].map(\.word)
            restartForms = unfinished.forms.filter { $0.relation(tail[...]) == .partial }
        } else { restartForms = [] }
        independentFixedForms = forms.filter { !$0.takesArgument }
        let previousWords = spans.count
        let trim: Int
        var retainedEnd = previousWords
        if (!rollover || finalized) && unfinished == nil { self = Self(); return false }
        // Include the longest configured command, the supported 32-word title
        // and nearby contextual words. Trim only older context at a provider rollover.
        let bound = max(64, (forms.map { $0.words.count }.max() ?? 0) + ShowChatPhrase.maximumTitleWords + 4)
        let minimum = max(0, previousWords - bound)
        if minimum > 0, let titlePrefix {
            // This owner has already established the real title prefix. If
            // the title is too long, keep its first disqualifying word too.
            // That preserves title ownership and its existing 32-word limit.
            trim = titlePrefix.lowerBound
            retainedEnd = min(previousWords, titlePrefix.upperBound + ShowChatPhrase.maximumTitleWords + 1)
        } else {
            // Retain the actual nearby words so every detector can apply its
            // own quote/negation/direct-address rules to the fresh phrase.
            trim = minimum
        }
        eligibleForms = unfinished?.forms
        let atGenuineStart = trim > 0 && trim == genuineUtteranceStart
        let retainedRaw = atGenuineStart ? Self.afterGenuineFinal(text, at: trim, previousTrivia: previousFinalTrivia) : Self.suffix(text, startingAt: trim)
        if let start = genuineUtteranceStart {
            genuineUtteranceStart = retainedRaw != nil && start >= trim && retainedEnd == previousWords ? start - trim : nil
        }
        if trim > 0 {
            let sentenceStart = StandaloneWake.tokenize(text).1.last(where: { $0 <= trim }) ?? 0
            croppedProtectedLead = (sentenceStart == 0 && croppedProtectedLead)
                || spans[sentenceStart..<trim].contains { DirectCommandSequence.protectedLead.contains($0.word) }
        }
        eligibleStart = max(0, (unfinished?.start ?? trim) - trim)
        previousCredit = credit
        let suffix = retainedRaw ?? Self.suffix(text, startingAt: trim)
        frozenText = retainedEnd == previousWords ? suffix : Self.prefix(suffix, wordCount: retainedEnd - trim)
        frozenSpans = Array(spans[trim..<retainedEnd])
        frozenHostEnds = Array(hostWordEnds[trim..<retainedEnd])
        frozenPointWords = Set(nativePointWords.filter { $0 >= trim && $0 < retainedEnd }.map { $0 - trim })
        guard !frozenSpans.isEmpty, (trim..<retainedEnd).allSatisfy(hasMeasuredTiming),
              frozenHostEnds.allSatisfy({ $0 != nil }), zip(frozenSpans, frozenSpans.dropFirst()).allSatisfy({ $0.start <= $1.start && $0.end <= $1.end }) else {
            self = Self(); return false
        }
        let retainedWords = trim..<retainedEnd
        let retainedRecording = audioRange(retainedWords)
        claims = claims.compactMap { claim in
            if let old = claim.audio, let retainedRecording {
                guard SpeechOccurrenceTimings.overlaps(old, retainedRecording) else { return nil }
                // Editable words may have moved before this trim. Retain the
                // recording even if its original words are temporarily absent.
                let covered = retainedWords.filter { index in
                    audioRange(index..<(index + 1)).map { SpeechOccurrenceTimings.overlaps(old, $0) } == true
                }
                let words = covered.first.map { ($0 - trim)..<((covered.last ?? $0) + 1 - trim) } ?? 0..<0
                return .init(words: words, audio: old, action: claim.action)
            }
            guard claim.words.overlaps(retainedWords) else { return nil }
            return .init(words: (max(trim, claim.words.lowerBound) - trim)..<(min(retainedEnd, claim.words.upperBound) - trim),
                         audio: claim.audio, action: claim.action)
        }
        frozenNativeWords = stableNativeWords.flatMap { proven in
            let retained = proven.clamped(to: retainedWords)
            return retained.isEmpty ? nil : (retained.lowerBound - trim)..<(retained.upperBound - trim)
        }
        stableNativeWords = frozenNativeWords
        if !needsFreshWords { resumedBeforeWords = false }
        if trim > 0 { customGroup = UUID() }
        text = frozenText; spans = frozenSpans; hostWordEnds = frozenHostEnds; nativePointWords = frozenPointWords
        // A second lossless rotation can precede the first new words. Keep the
        // original physical endpoint, including words beyond an overlong title's retained prefix.
        if !needsFreshWords { previousLastHost = last.end + credit }
        // Only an unfinished direct command earns its measured junction credit.
        // A complete root must keep the real repeat-count attachment gap.
        boundaryQuiet = eligibleForms == nil || pendingAppName ? 0 : max(0, min(quiet ?? 0, SpeechOnset.pauseSeconds))
        if !needsFreshWords { pendingQuiet = max(0, quiet ?? 0) }
        canCompleteFrozen = false; quietCompleted = false
        anchor = nil; needsFreshWords = true; finalized = false; prefixCount = spans.count
        return true
    }

    // Ordinary revisions replace the new suffix. Until it arrives, no action can
    // be admitted from frozen old words alone. Return false if continuity failed.
    mutating func update(_ raw: String, timings: [Span], capturedAt: Double?, inputTime: Double?, nativePoints: Bool = false) -> Bool {
        anchorClock(capturedAt: capturedAt, inputTime: inputTime)
        let fresh = Self.softLines(raw), words = PhraseMatcher.words(fresh)
        var kept = true
        if needsFreshWords || hasPrefix {
            guard !words.isEmpty else { needsFreshWords = true; return true }
            let aligned = words == timings.map(\.word) && timings.allSatisfy { Self.measured($0, nativePoint: nativePoints) }
                && zip(timings, timings.dropFirst()).allSatisfy { $0.start <= $1.start && $0.end <= $1.end }
            // A provider can first publish the right words without reliable spans.
            // Preserve the pending join for a later timed revision of this fragment.
            if !aligned, let at = capturedAt, let last = previousLastHost, CommandPhraseTiming.acceptsContinuationGap(at - last, quiet: boundaryQuiet) { needsFreshWords = true; return true }
            let gap = timings.first.flatMap { first in anchor.flatMap { origin in previousLastHost.map { origin + first.start - $0 } } }
            let eligible = eligibleForms.map { forms in
                let prefix = frozenSpans.dropFirst(eligibleStart).map(\.word), joined = prefix + words
                return forms.contains { form in
                    // Either half can still be streaming. The fresh fragment must
                    // agree with the remaining literal words of a fixed command.
                    form.relation(joined[...]) != .different
                }
            } ?? true
            let devicePause = eligibleForms?.contains(where: \.preservesDevicePause) == true && boundaryQuiet > 0
            let gapAllowed = gap.map {
                devicePause ? $0 <= boundaryQuiet + PhraseMatcher.maximumDuration(for: eligibleForms?.map { $0.words.count }.max() ?? frozenSpans.count + 1)
                    : CommandPhraseTiming.acceptsContinuationGap($0, quiet: boundaryQuiet)
            } ?? false
            let restarted = restartForms.contains { $0.relation(words[...]) == .complete }
            let freshCommand = independentFixedForms.contains { $0.relation(words[...]) == .complete }
            let abandonedArgument = freshCommand && eligibleForms?.allSatisfy { form in
                form.takesArgument && !form.acceptsCommandWordsAsArgument
                    && form.relation(frozenSpans.dropFirst(eligibleStart).map(\.word)[...]) == .complete
            } == true
            if aligned, eligible, !restarted, !abandonedArgument, let gap, gap >= -0.05, gapAllowed {
                junctionCredit = devicePause ? max(0, gap) : min(max(0, gap), boundaryQuiet)
                // Only one measured junction is removed from detector clocks. The
                // real total-duration and ordering policy is checked again on admission.
                credit = previousCredit + junctionCredit
                if devicePause {
                    frozenText = frozenText.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?;")))
                }
            } else {
                let startsKnownUtterance = genuineUtteranceStart == prefixCount
                self = Self()
                if !startsKnownUtterance { lostUtteranceStart() }
                anchorClock(capturedAt: capturedAt, inputTime: inputTime); kept = false
            }
            needsFreshWords = false; canCompleteFrozen = false; quietCompleted = false
        }
        let freshSpans = timings.map { (word: $0.word, start: commandTime($0.start), end: commandTime($0.end)) }
        let joined = frozenText.isEmpty ? fresh : frozenText + " " + fresh
        if text != joined { finalized = false; stableNativeWords = frozenNativeWords }
        text = joined
        prefixCount = frozenSpans.count
        spans = frozenSpans + freshSpans
        nativePointWords = frozenPointWords
        if nativePoints, timings.map(\.word) == words {
            nativePointWords.formUnion(timings.indices.filter { timings[$0].start == timings[$0].end && Self.measured(timings[$0], nativePoint: true) }.map { prefixCount + $0 })
        }
        hostWordEnds = frozenHostEnds + timings.map { span in
            guard Self.measured(span, nativePoint: nativePoints) else { return nil }
            return anchor.map { $0 + span.end }
        }
        return kept
    }

    func permitsNewOccurrence(in range: Range<Int>, allowsFreshCount: Bool = false) -> Bool {
        if needsFreshWords {
            return canCompleteFrozen && range.upperBound <= prefixCount && audioRange(range) != nil && !claimed(range)
        }
        if range.upperBound <= prefixCount {
            // Some owners (including bare Rewind) wait for an explicit count.
            // A new suffix can qualify their unclaimed old root just as it does
            // in one editable batch. Scheduling still measures the actual gap.
            guard allowsFreshCount, !claimed(range), hostEnd(of: range) != nil else { return false }
            let current = CommandRepetition.tokens(text)
            guard case .value(_, let used) = CommandRepetition.count(in: current.words, after: range.upperBound) else { return false }
            let end = range.upperBound + used
            return end > prefixCount && end <= spans.count
                && (range.upperBound..<end).allSatisfy { hostWordEnds[$0] != nil }
                && !current.boundaries.contains { $0 >= range.upperBound && $0 < end }
        }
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

    func nativeFinal(_ utterance: CustomCommandUtterance, registry: CustomScriptPhrases? = nil,
                     earlierCustoms: [Range<Int>] = [], matches: (String) -> Bool) -> CustomCommandUtterance? {
        guard !needsFreshWords else { return nil }
        let fresh = Self.softLines(utterance.text)
        let range = (prefixCount + utterance.wordRange.lowerBound)..<(prefixCount + utterance.wordRange.upperBound)
        if utterance.wordRange.lowerBound > 0, let registry, registry.longestKey > 0 {
            let freshWords = PhraseMatcher.words(fresh)
            guard range.upperBound <= spans.count, spans[range].map(\.word) == freshWords,
                  !claimed(range), !earlierCustoms.contains(where: { $0.overlaps(range) }) else { return nil }
            if let joined = continuedNativeCustom(freshWords.joined(), range: range, registry: registry, earlierCustoms: earlierCustoms) {
                return joined
            }
        }
        guard hasPrefix, utterance.wordRange.lowerBound == 0 else { return .init(fresh, wordRange: range) }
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

    // Apple may finalize a required word before the rest of a saved literal.
    // Prefer the eligible whole request, even if the latest segment is an alias
    // on its own. An earlier completed occurrence keeps its original recording.
    private func continuedNativeCustom(_ suffix: String, range: Range<Int>, registry: CustomScriptPhrases,
                                       earlierCustoms: [Range<Int>]) -> CustomCommandUtterance? {
        guard !suffix.isEmpty, suffix.count < registry.longestKey else { return nil }
        let words = spans.map(\.word), physical = occurrenceTimings
        var prefix = "", length = suffix.count
        var whole: CustomCommandUtterance?
        var detector = StandaloneWake()
        detector.update(text, at: 0, timings: spans)
        for start in stride(from: range.lowerBound - 1, through: 0, by: -1) {
            length += words[start].count
            if length > registry.longestKey || detector.sentenceStarts.contains(start + 1) { break }
            prefix = words[start] + prefix
            let full = start..<range.upperBound
            guard registry.containsCompactKey(prefix + suffix), !claimed(full),
                  !earlierCustoms.contains(where: { $0.overlaps(full) }),
                  physical.hasMeasuredWords(in: full), detector.permitsDirectCommand(in: full),
                  !detector.sentenceStarts.contains(where: { $0 > start && $0 < range.upperBound }),
                  PhraseMatcher.closeInTime(start: start, end: range.upperBound, tokens: words, timings: physical.spans) else { continue }
            let raw = Self.suffix(Self.prefix(text, wordCount: range.upperBound), startingAt: start)
            let quotes = "\"“”‘’'"
            guard Self.prefix(text, wordCount: start).last.map(quotes.contains) != true,
                  Self.prefix(text, wordCount: range.lowerBound).last.map(quotes.contains) != true,
                  raw.last.map(quotes.contains) != true,
                  !raw.contains(where: { "\"“”‘".contains($0) }) else { continue }
            whole = .init(words[full].joined(separator: " "), wordRange: full)
        }
        return whole
    }
}
