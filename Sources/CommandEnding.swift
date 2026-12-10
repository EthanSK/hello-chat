import Foundation

// Real command owners supply complete ranges. Never dispatch or store an action. — GPT-6.2 Astra
extension PhrasePattern {
    var endKey: String {
        if let registeredSlot { return HomeCommand.containing(registeredSlot)?.id ?? registeredSlot.rawValue }
        if ownerKey.hasPrefix("input:") { return PhraseSlot.switchInputPhrase.rawValue }
        if ownerKey.hasPrefix("speaker:") { return HomeCommand.speakerOutput.id }
        return ownerKey
    }
}
struct CommandEnding {
    static let threshold = 0.300
    var enabled = Set<String>()
    var counts = Set<String>()
    var words = [String]()
    var starts = Set<Int>()
    var completed: [Range<Int>] = []
    var requiresBeginning = false
    var utteranceStart: Int?
    var utteranceStarts: Set<Int> = []
    var playback: CommandPlaybackEvidence?
    var rejectionWords: CommandRejectionWords?
    var finalized = false
    var rejected: [String: [Range<Int>]] = [:]
    enum Decision: Equatable {
        case literal, nextCommand, measuredGap, quietTail, pending, continued, precedingSpeech, rejectionWord
        var allows: Bool {
            switch self {
            case .literal, .nextCommand, .measuredGap, .quietTail: return true
            case .pending, .continued, .precedingSpeech, .rejectionWord: return false
            }
        }
    }
    func decision(_ key: String, range: Range<Int>, valueCountWords: Int?,
                  clock: SpeechOccurrenceTimings, logical: [SpeechOccurrenceTimings.Span]?,
                  progress: Double?, quiet: Double, checkedAt: Int = Int(Date().timeIntervalSince1970 * 1000)) -> Decision {
        if rejected[key]?.contains(range) == true { return .rejectionWord }
        guard enabled.contains(key) || rejectionWords != nil else { return .literal }
        guard range.lowerBound >= 0, !range.isEmpty, range.upperBound <= words.count else { return .pending }
        var end = range.upperBound
        if counts.contains(key) {
            if let count = valueCountWords {
                guard count >= 0, count <= words.count - end else { return .pending }
                end += count
            } else if case .value(_, let used) = CommandRepetition.count(in: words, after: end, followedByCommand: starts.contains) {
                end += used
            }
        }
        guard end <= words.count else { return .pending }
        // Explicit rejection words apply even while video bypasses sentence timing.
        // Suffix words need the next real word or an observed speech ending; no
        // network classification, timer or action is created here. — GPT-6.1 Sol
        if rejectionMatch(key, range: range, valueCountWords: valueCountWords) != nil { return .rejectionWord }
        if rejectionWords?.needsFollowingContext(key, words: words, end: end, starts: utteranceStarts) == true, !finalized {
            guard let logical, logical.map(\.word) == words, let progress,
                  progress.isFinite, quiet.isFinite, logical[end - 1].end.isFinite,
                  progress - logical[end - 1].end + 1e-9 >= Self.threshold,
                  quiet + 1e-9 >= Self.threshold else { return .pending }
        }
        guard enabled.contains(key) else { return .literal }
        if playback?.permits(key, range: range, words: words, clock: clock, now: checkedAt) == true { return .literal }
        if requiresBeginning && !hasBeginning(before: range.lowerBound, clock: clock) { return .precedingSpeech }
        var next = end
        while next < words.count && DirectCommandSequence.argumentJoiners.contains(words[next]) { next += 1 }
        if starts.contains(next) { return .nextCommand }
        guard clock.spans.map(\.word) == words, clock.hasMeasuredWords(in: (end - 1)..<end) else { return .pending }
        if end < words.count {
            guard clock.hasMeasuredWords(in: end..<(end + 1)) else { return .pending }
            let pause = clock.spans[end].start - clock.spans[end - 1].end
            return pause + 1e-9 >= Self.threshold ? .measuredGap : .continued
        }
        guard let logical, logical.map(\.word) == words, let progress, progress.isFinite, quiet.isFinite,
              logical[end - 1].end.isFinite, progress - logical[end - 1].end + 1e-9 >= Self.threshold,
              quiet + 1e-9 >= Self.threshold else { return .pending }
        return .quietTail
    }

    func rejectionMatch(_ key: String, range: Range<Int>, valueCountWords: Int? = nil) -> CommandRejectionWords.Match? {
        guard range.lowerBound >= 0, !range.isEmpty, range.upperBound <= words.count else { return nil }
        var end = range.upperBound
        if counts.contains(key) {
            if let count = valueCountWords, count >= 0, count <= words.count - end { end += count }
            else if case .value(_, let used) = CommandRepetition.count(in: words, after: end, followedByCommand: starts.contains) { end += used }
        }
        var beginnings = utteranceStarts
        if let utteranceStart { beginnings.insert(utteranceStart) }
        return rejectionWords?.match(key, words: words, range: range.lowerBound..<end, starts: beginnings)
    }

    // Ethan's 9 December policy requires both ends outside video playback. A complete
    // command chain shares its first real beginning; joiners only connect known complete
    // commands and never classify ordinary sentence intent. — GPT-6.1 Sol
    private func hasBeginning(before first: Int, clock: SpeechOccurrenceTimings) -> Bool {
        guard clock.spans.map(\.word) == words else { return false }
        var start = first
        while start >= 0 && start < words.count {
            guard clock.hasMeasuredWords(in: start..<(start + 1)) else { return false }
            if utteranceStart == start || utteranceStarts.contains(start) { return true }
            if start > 0, clock.hasMeasuredWords(in: (start - 1)..<start),
               clock.spans[start].start - clock.spans[start - 1].end + 1e-9 >= Self.threshold { return true }
            guard let prior = completed.filter({ candidate in
                candidate.lowerBound >= 0 && candidate.lowerBound < start && candidate.upperBound <= start
                    && clock.hasMeasuredWords(in: candidate)
                    && words[candidate.upperBound..<start].allSatisfy(DirectCommandSequence.argumentJoiners.contains)
            }).max(by: { $0.upperBound < $1.upperBound }) else { return false }
            start = prior.lowerBound
        }
        return false
    }
}

// A recognizer final can arrive before the configured ending. This retains
// proof of that final only. It is not a Voice intent, resolved target, dispatch or saved script.
// A caller rechecks the original owner and deadline at the actual admission edge. — GPT-6.2 Astra
struct FinalEndingProof {
    enum Owner: Equatable { case custom(UInt64), title, bareInput, finalEnd(UUID) }
    struct Scope: Equatable {
        var capture: UUID
        var document: UUID
        var owner: Owner
        var settings: UInt64
    }
    let scope: Scope
    let range: Range<Int>
    let deadline: Double
    private let measured: [SpeechOccurrenceTimings.Span]
    private let points: Set<Int>
    var audioIdentity: ClosedRange<Double>? {
        guard let first = measured.first, let last = measured.last else { return nil }
        return first.start...last.end
    }
    init?(scope: Scope, range: Range<Int>, clock: SpeechOccurrenceTimings, deadline: Double, now: Double) {
        guard now.isFinite, deadline.isFinite, deadline >= now, range.upperBound == clock.spans.count,
              clock.hasMeasuredWords(in: range) else { return nil }
        self.scope = scope; self.range = range; self.deadline = deadline
        measured = Array(clock.spans[range]); points = clock.nativePoints.filter { range.contains($0) }
    }
    static func consume(_ slot: inout Self?, scope: Scope, clock: SpeechOccurrenceTimings,
                        now: Double, owns: Bool, decision: CommandEnding.Decision) -> Range<Int>? {
        guard let proof = slot else { return nil }
        slot = nil
        guard owns, scope == proof.scope, now.isFinite, now <= proof.deadline,
              clock.hasMeasuredWords(in: proof.range),
              clock.nativePoints.filter({ proof.range.contains($0) }) == proof.points,
              zip(clock.spans[proof.range], proof.measured).allSatisfy({ $0 == $1 })
        else { return nil }
        switch decision {
        case .pending, .continued, .precedingSpeech, .rejectionWord: slot = proof; return nil
        case .literal, .nextCommand, .measuredGap, .quietTail: return proof.range
        }
    }
}
