import Foundation

// Refactor of SpotifyVolumePhrase: share its existing occurrence/revision handling
// with typed spoken values. Value parsing stays with each command; no new silence
// or utterance-end gate is added. — GPT-6.1 Sol
struct SpokenValuePhrase<Value: Equatable> {
    struct Command {
        let id: UUID
        let value: Value
        let range: Range<Int>
        let pattern: PhrasePattern
        var count = 1
        var revised = false
        var invalid = false
        var countWords = 0
    }
    private struct Occurrence { let id = UUID(); var prefix: Range<Int>; var audio: ClosedRange<Double>?; var value: Value?; var count = 1; var range: Range<Int>?; var finalized = false; var incompleteFinalEnd: Double?; var cancelled = false }
    private var occurrenceClock = SpeechOccurrenceTimings()
    private var detector = StandaloneWake()
    private var text = ""
    private var words: [String] = []
    private var checkedText: String?
    private var admitted: [Occurrence] = []
    private var timings: [(word: String, start: Double, end: Double)]?

    private let parse: (String, [String], Int) -> (value: Value, end: Int)?
    init(parse: @escaping (String, [String], Int) -> (value: Value, end: Int)?) { self.parse = parse }
    mutating func reset() { self = Self(parse: parse) }
    mutating func audio(level: Double, seconds: Double, at time: Double) { detector.audio(level: level, seconds: seconds, at: time) }
    mutating func update(_ text: String, at time: Double, timings: [(word: String, start: Double, end: Double)]?,
                         commandSequence: DirectCommandSequence? = nil, occurrenceTimings: SpeechOccurrenceTimings? = nil) {
        let next = PhraseMatcher.words(text)
        let common = zip(words, next).prefix { $0 == $1 }.count
        var suffix = 0
        while suffix < min(words.count, next.count) - common,
              words[words.count - suffix - 1] == next[next.count - suffix - 1] { suffix += 1 }
        let suffixStart = words.count - suffix, shift = next.count - words.count
        occurrenceClock = (occurrenceTimings ?? .init(spans: timings ?? [])).aligned(with: next)
        let timed = occurrenceClock.spans.contains { $0.end > $0.start } || !occurrenceClock.nativePoints.isEmpty
        let ambiguousRemoval = next.count < words.count && admitted.filter({ !$0.cancelled && !$0.finalized }).count > 1 && !timed
        for index in admitted.indices {
            if ambiguousRemoval { admitted[index].cancelled = true; continue }
            if admitted[index].audio != nil, timed { continue }
            let prefix = admitted[index].prefix
            if prefix.upperBound <= common { continue }
            if prefix.lowerBound >= suffixStart {
                admitted[index].prefix = (prefix.lowerBound + shift)..<(prefix.upperBound + shift)
                admitted[index].range = nil
            } else { admitted[index].cancelled = true }
        }
        self.text = text; words = next; self.timings = timings
        detector.update(text, at: time, timings: timings, commandSequence: commandSequence, occurrenceTimings: occurrenceTimings)
    }
    mutating func endUtterance() {
        let last = words.count - 1
        let measuredEnd = last >= 0 && !detector.sentenceStarts.contains(words.count)
            && occurrenceClock.hasMeasuredWords(in: last..<(last + 1)) ? occurrenceClock.spans[last].end : nil
        for index in admitted.indices {
            admitted[index].finalized = true
            admitted[index].incompleteFinalEnd = admitted[index].value == nil ? measuredEnd : nil
        }
    }
    mutating func cancelPending(prefixes: [PhrasePattern], endPatterns: [PhrasePattern]) {
        let prefixes = recognitionPrefixes(prefixes)
        detector.cancelPending(patterns: prefixes, endPatterns: endPatterns)
        guard let end = endPatterns.flatMap({ $0.matches(in: words, timings: timings) }).map(\.end).max() else { return }
        for index in admitted.indices where admitted[index].prefix.upperBound <= end { admitted[index].cancelled = true }
    }
    mutating func poll(at time: Double, prefixes: [PhrasePattern], freshWordsFrom: Int = 0, onDecision: ((String) -> Void)? = nil) -> [Command] {
        guard checkedText != text else { return [] }
        let prefixes = recognitionPrefixes(prefixes)
        guard let first = prefixes.first else { return [] }
        checkedText = text
        let prefixesByPosition = ranges(prefixes)
        for index in admitted.indices where !admitted[index].cancelled {
            if let audio = admitted[index].audio, timings?.map(\.word) == words {
                let matches = prefixesByPosition.filter { prefixAudio($0).map { SpeechOccurrenceTimings.overlaps($0, audio) } == true }
                guard matches.count == 1 else { admitted[index].cancelled = true; continue }
                if admitted[index].prefix != matches[0] { admitted[index].range = nil }
                admitted[index].prefix = matches[0]
            }
            if let range = prefixesByPosition.first(where: { $0.lowerBound == admitted[index].prefix.lowerBound && $0.overlaps(admitted[index].prefix) }) {
                admitted[index].prefix = range
            }
        }
        if detector.poll(at: time, phrase: first.text, similar: first.similar, rejectNegated: true,
                         patterns: prefixes, directOnly: true, collectOccurrences: true,
                         onDecision: { decision, _, _ in onDecision?("prefix_" + decision) }) {
            for occurrence in detector.occurrences {
                if let prefix = prefixesByPosition.first(where: { $0.overlaps(occurrence.words) }),
                   !admitted.contains(where: { !$0.cancelled && $0.prefix.overlaps(prefix) }) {
                    admitted.append(Occurrence(prefix: prefix, audio: prefixAudio(prefix)))
                }
            }
        }
        let candidates = commands(prefixes: prefixes)
        var result: [Command] = []
        for index in admitted.indices {
            var occurrence = admitted[index]
            guard !occurrence.cancelled, !occurrence.finalized || occurrence.incompleteFinalEnd != nil else { continue }
            guard let candidate = candidates.first(where: { $0.range.lowerBound == occurrence.prefix.lowerBound }),
                  detector.permitsDirectCommand(in: candidate.range) else {
                onDecision?(candidates.contains(where: { $0.range.lowerBound == occurrence.prefix.lowerBound }) ? "rejected_context" : "no_valid_value")
                if let previous = occurrence.value, words.count > freshWordsFrom {
                    admitted[index].cancelled = true
                    result.append(Command(id: occurrence.id, value: previous, range: occurrence.prefix,
                        pattern: PhrasePattern(text: words[occurrence.prefix].joined(separator: " "), similar: false), revised: true, invalid: true))
                }
                continue
            }
            if let end = occurrence.incompleteFinalEnd {
                // A model end can fall inside a natural pause. Only a formerly
                // unanswered prefix and an actual word after that exact recording
                // endpoint can complete it. Measure the full request on real audio.
                let physical = occurrenceClock.spans
                guard occurrenceClock.hasMeasuredWords(in: candidate.range),
                      let oldLast = candidate.range.last(where: { abs(physical[$0].end - end) <= 1e-9 }),
                      oldLast + 1 < candidate.range.upperBound, physical[oldLast + 1].start >= end,
                      !detector.sentenceStarts.contains(oldLast + 1),
                      PhraseMatcher.closeInTime(start: candidate.range.lowerBound, end: candidate.range.upperBound,
                                                tokens: words, timings: physical) else { continue }
                occurrence.finalized = false
                occurrence.incompleteFinalEnd = nil
            }
            guard
                  occurrence.value != candidate.value || occurrence.count != candidate.count || occurrence.range != candidate.range else { continue }
            let revised = occurrence.value != nil
            occurrence.value = candidate.value; occurrence.count = candidate.count; occurrence.range = candidate.range; admitted[index] = occurrence
            onDecision?("accepted_value")
            // Count words can revise a root even when the value range is entirely
            // in the old generation. Only the detector's contributing fresh words
            // can authorize a revision after rotation.
            guard !revised || candidate.range.upperBound + candidate.countWords > freshWordsFrom else { continue }
            result.append(Command(id: occurrence.id, value: candidate.value, range: candidate.range, pattern: candidate.pattern, count: candidate.count, revised: revised))
        }
        return result
    }

    private func ranges(_ prefixes: [PhrasePattern]) -> [Range<Int>] {
        var unique: Set<Range<Int>> = []
        for prefix in prefixes {
            for match in prefix.matches(in: words, timings: timings) { unique.insert(match.start..<match.end) }
        }
        let matches: [Range<Int>] = unique.sorted {
            if $0.lowerBound == $1.lowerBound { return $0.upperBound > $1.upperBound }
            return $0.lowerBound < $1.lowerBound
        }
        var result: [Range<Int>] = []
        for range in matches where !result.contains(where: { $0.overlaps(range) }) { result.append(range) }
        return result
    }
    private func prefixAudio(_ range: Range<Int>) -> ClosedRange<Double>? {
        occurrenceClock.hasMeasuredWords(in: range) ? occurrenceClock.audioRange(in: range) : nil
    }
    // Match configured spelling forms individually. The general matcher prefers
    // an exact short prefix, which can otherwise hide its longer “… to” form.
    private func recognitionPrefixes(_ prefixes: [PhrasePattern]) -> [PhrasePattern] {
        var seen = Set<String>()
        return prefixes.flatMap { prefix -> [PhrasePattern] in
            let variants = prefix.similar ? prefix.dictionaries[PhraseList.key(prefix.text)] ?? [] : []
            return [prefix] + variants.map { prefix.valuePrefixSpelling($0) }
        }.filter { seen.insert(PhraseList.key($0.text)).inserted }
    }

    private func commands(prefixes: [PhrasePattern]) -> [Command] {
        var seen = Set<Range<Int>>()
        return prefixes.filter { !$0.awaitsCustomArgumentContinuation(words) }.flatMap { $0.matches(in: words, timings: timings) }.compactMap { match in
            guard let parsed = parse(text, words, match.end), parsed.end > match.end, parsed.end <= words.count else { return nil }
            let range = match.start..<parsed.end
            guard PhraseMatcher.closeInTime(start: range.lowerBound, end: range.upperBound, tokens: words, timings: timings),
                  seen.insert(range).inserted else { return nil }
            let requested: Int, countWords: Int
            if case .value(let value, let used) = CommandRepetition.count(in: words, after: parsed.end), words[parsed.end + used - 1] == "times" { requested = value; countWords = used }
            else { requested = 1; countWords = 0 }
            return Command(id: UUID(), value: parsed.value, range: range,
                           pattern: PhrasePattern(text: words[range].joined(separator: " "), similar: false), count: requested, countWords: countWords)
        }
    }
    // Reuse this command's actual argument parser when deriving shared boundaries;
    // an incomplete prefix cannot delimit another command. No admission/state change.
    // — GPT-6.1 Sol
    func completeArgumentRanges(in text: String, timings: [(word: String, start: Double, end: Double)]?,
                                prefixes: [PhrasePattern]) -> [Range<Int>] {
        var frame = Self(parse: parse)
        frame.text = text; frame.words = PhraseMatcher.words(text); frame.timings = timings
        return frame.commands(prefixes: frame.recognitionPrefixes(prefixes)).map(\.range)
    }
}

typealias SpotifyVolumePhrase = SpokenValuePhrase<Int>

extension SpokenValuePhrase.Command where Value == Int {
    var volume: Int { value }
}

extension SpokenValuePhrase where Value == Int {
    // Extraction of the original Spotify numeric/unit/sign validation; existing
    // callers keep SpotifyVolumePhrase() and its volume result. — GPT-6.1 Sol
    init() { self.init(parse: Self.parseVolume) }
    // The grammar now lives in VolumeCommandGrammar; this keeps the legacy absolute-only entry. — Claude Opus 5.5
    fileprivate static func parseVolume(_ text: String, _ words: [String], _ start: Int) -> (value: Int, end: Int)? {
        VolumeCommandGrammar.absolute(text, words, start)
    }
}


// Relative amounts share the existing occurrence and numeric-boundary guards.
// The legacy Int parser stays absolute for existing callers. — GPT-6.1 Sol
// Spotify, Output and YouTube/Video volume all use this one shared grammar. — Claude Opus 5.5
typealias VolumeCommandPhrase = SpokenValuePhrase<VolumeAdjustment>
typealias OutputCommandVolumePhrase = VolumeCommandPhrase
extension SpokenValuePhrase where Value == VolumeAdjustment {
    init() { self.init(parse: Self.parseAdjustment) }
    fileprivate static func parseAdjustment(_ text: String, _ words: [String], _ start: Int) -> (value: VolumeAdjustment, end: Int)? {
        VolumeCommandGrammar.parse(text, words, start)
    }
}


typealias ChatSpeedPhrase = SpokenValuePhrase<CodexSpeed>

extension SpokenValuePhrase where Value == CodexSpeed {
    // “Set speed” takes a named choice, never a model change or an implicit default.
    // Revisions share the original command receipt just like Spotify volume. — GPT-6.1 Sol
    init() { self.init { _, words, start in
        var at = start
        if ["to", "two", "too"].contains(words[safe: at] ?? "") { at += 1 }
        let speed: CodexSpeed, end: Int
        switch words[safe: at] {
        case "standard": speed = .standard; end = at + 1
        case "fast": speed = .fast; end = at + 1
        case "ultrafast": speed = .ultrafast; end = at + 1
        case "ultra" where words[safe: at + 1] == "fast": speed = .ultrafast; end = at + 2
        default: return nil
        }
        return (speed, end)
    } }
}

// The presets and percentages share the same admitted occurrence, revisions and receipt.
// “Normal” is a saved pre-Voice level, never a factory percentage. — GPT-6.1 Sol
enum SpotifyVolumeChoice: Equatable {
    case percent(Int), relative(Int), preset(SpotifyVolumePreset)
    var isRelative: Bool { if case .relative = self { return true }; return false }
    var receiptTarget: String {
        switch self { case .percent(let value): return String(value); case .relative(let value): return VolumeAdjustment.relative(value).receiptTarget; case .preset(let preset): return preset.rawValue }
    }
}
typealias SpotifyCommandVolumePhrase = SpokenValuePhrase<SpotifyVolumeChoice>
extension SpokenValuePhrase where Value == SpotifyVolumeChoice {
    init() { self.init { text, words, start in
        if let parsed = VolumeCommandGrammar.parse(text, words, start) {
            switch parsed.value {
            case .absolute(let value): return (.percent(value), parsed.end)
            case .relative(let value): return (.relative(value), parsed.end)
            }
        }
        guard words.indices.contains(start) else { return nil }
        switch words[start] {
        case "normal": return (.preset(.normal), start + 1)
        case "lower", "lowered": return (.preset(.lowered), start + 1)
        default: return nil
        }
    } }
}
