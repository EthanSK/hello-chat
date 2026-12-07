import Foundation

// Ethan's "HUD" is the Live transcription view in the native window.
// Preserve the model's actual text, punctuation and case while colouring only
// complete matcher spans. Discussion filtering still owns activation separately.
enum PhraseHighlights {
    struct Accepted: Equatable {
        let range: Range<Int>
        fileprivate let prefix: [String]

        init?(phrase: String, range: Range<Int>, in transcript: String) {
            let words = PhraseMatcher.words(transcript)
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words.count,
                  words[range].elementsEqual(PhraseMatcher.words(phrase)) else { return nil }
            self.range = range
            // A revision or a held scroll position must not color a different
            // occurrence that happens to occupy the same word indices.
            prefix = Array(words.prefix(range.upperBound))
        }
    }

    struct Run: Equatable {
        var text: String
        var kind: PhraseMatcher.MatchKind?
    }

    private struct Span {
        let start: Int
        let end: Int
        let kind: PhraseMatcher.MatchKind
        var priority: Int { kind == .exact ? 0 : (kind == .dictionary ? 1 : 2) }
    }

    static func runs(in text: String, phrase: String, endPhrase: String = "", similar: Bool, limit: Int? = nil,
                     controlPhrases: [String] = PhraseMatcher.controlPhrases, dictionaries: PhraseDictionaries = .init(),
                     patterns: [PhrasePattern]? = nil, accepted: [Accepted] = []) -> [Run] {
        let phrases = patterns ?? configuredPatterns(phrase: phrase, endPhrase: endPhrase, similar: similar,
                                                    controlPhrases: controlPhrases, dictionaries: dictionaries)
        let source = tokenize(text)
        let sequence = Sequence(text: text, patterns: phrases)
        return render(text, source: source, candidates: phrases.flatMap { spans($0, in: source.tokens, sequence: sequence) },
                      accepted: accepted, limit: limit)
    }

    // The current recognition segment keeps matches separately from accepted
    // command marks. Append/rewrite scans include the matcher's own left context;
    // unchanged text and accepted-mark-only changes never rerun phrase matching.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    final class Cache {
        private var text: String?
        private var source = Tokenized(tokens: [], ranges: [])
        private var patterns: [PhrasePattern] = []
        private var matches: [[Span]] = []
        private(set) var scannedTokenCount = 0

        func runs(in text: String, patterns: [PhrasePattern], accepted: [Accepted] = []) -> [Run] {
            scannedTokenCount = 0
            if self.patterns != patterns {
                self.text = nil; self.patterns = patterns; matches = []
            }
            if self.text != text {
                let next = tokenize(text)
                let sequence = Sequence(text: text, patterns: patterns)
                var common = 0
                while common < min(source.tokens.count, next.tokens.count),
                      source.tokens[common] == next.tokens[common] { common += 1 }
                for (index, pattern) in patterns.enumerated() {
                    var start = 0
                    var retained: [Span] = []
                    if self.text != nil, index < matches.count, let context = pattern.highlightContextWords {
                        if source.tokens == next.tokens { continue }
                        start = max(0, common - context)
                        // Resume before a greedy match crossing the context edge.
                        // Its earlier start must keep ownership over nested aliases.
                        if let crossing = matches[index].first(where: { $0.start < start && $0.end > start }) {
                            start = crossing.start
                        }
                        retained = matches[index].filter { $0.end <= start }
                    }
                    scannedTokenCount += next.tokens.count - start
                    let updated = retained + spans(pattern, in: next.tokens, startingAt: start, sequence: sequence)
                    if index < matches.count { matches[index] = updated } else { matches.append(updated) }
                }
                self.text = text; source = next
            }
            return render(text, source: source, candidates: matches.flatMap { $0 }, accepted: accepted, limit: nil)
        }
    }

    static func configuredPatterns(phrase: String, endPhrase: String, similar: Bool,
                                   controlPhrases: [String], dictionaries: PhraseDictionaries = .init()) -> [PhrasePattern] {
        [PhrasePattern(text: phrase, similar: similar, dictionaries: dictionaries),
         PhrasePattern(text: endPhrase, similar: similar, ending: true, dictionaries: dictionaries)]
            + controlPhrases.map { PhrasePattern(text: $0, similar: similar, dictionaries: dictionaries) }
    }

    private struct Tokenized {
        let tokens: [String]
        let ranges: [Range<String.Index>]
    }
    // Extraction of runs' original tokenizer and source ranges. Preserve exact
    // punctuation/Unicode and the detector's normalization in both scan paths. — GPT-6.1 Sol
    private static func tokenize(_ text: String) -> Tokenized {
        var ranges: [Range<String.Index>] = []
        var tokens: [String] = []
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let start = text.rangeOfCharacter(from: .alphanumerics, range: cursor..<text.endIndex)?.lowerBound {
            let end = text.rangeOfCharacter(from: .alphanumerics.inverted, range: start..<text.endIndex)?.lowerBound ?? text.endIndex
            // Use the detector's tokenizer, including its lowercase handling.
            for token in PhraseMatcher.words(String(text[start..<end])) {
                tokens.append(token); ranges.append(start..<end)
            }
            cursor = end
        }
        return Tokenized(tokens: tokens, ranges: ranges)
    }
    // Highlighting uses the detector's validated next-command closure for a rewind amount,
    // so “Rewind video twenty play video” is coloured exactly when it can be accepted.
    // Built only for rewind patterns on text changes. REGRESSION RW-02. — Claude Opus 5.5
    //
    // REGRESSION F6/G4 (R12): the sequence now carries the same typed value arguments as the
    // detectors (ValueArgumentEvidence, installed by GateModel), so a unitless rewind closed by a
    // complete typed argument (“Rewind video twenty set volume fifty”, each volume owner, named
    // speed) is coloured in both the cached and uncached render. Without an installed source (a
    // pure test target that does not compile the value parsers) it stays the untyped sequence, as
    // before. The highlight reads no audio timing, so a value split beyond the 2 s phrase limit can
    // still be coloured while admission refuses it: colour means heard, never accepted or run.
    // — Claude Opus 5.5
    static var valueArguments: (String, [PhrasePattern]) -> [DirectCommandSequence.Argument] = { _, _ in [] }
    private final class Sequence {
        private let text: String, patterns: [PhrasePattern]
        private lazy var value = DirectCommandSequence(text: text, patterns: patterns,
            arguments: PhraseHighlights.valueArguments(text, patterns))
        init(text: String, patterns: [PhrasePattern]) { self.text = text; self.patterns = patterns }
        func contains(_ range: Range<Int>) -> Bool { value.contains(range) }
    }
    private static func spans(_ pattern: PhrasePattern, in tokens: [String], startingAt: Int = 0, sequence: Sequence? = nil) -> [Span] {
        let continuation: (Range<Int>) -> Bool = pattern.isRewindArgumentOwner ? { sequence?.contains($0) == true } : { _ in false }
        return pattern.matches(in: tokens, commandContinuation: continuation, startingAt: startingAt).compactMap { match in
            guard let kind = pattern.highlightKind(in: tokens, start: match.start, end: match.end) else { return nil }
            return Span(start: match.start, end: match.end, kind: kind)
        }
    }
    // Extraction of the original overlap/colour policy. Full scans and reused
    // matches share rendering, while tests compare their independently found spans. — GPT-6.1 Sol
    private static func render(_ text: String, source: Tokenized, candidates: [Span], accepted: [Accepted], limit: Int?) -> [Run] {
        let visibleLimit = limit ?? text.count
        guard !text.isEmpty, visibleLimit > 0 else { return [] }
        let visibleStart = text.index(text.endIndex, offsetBy: -min(visibleLimit, text.count))
        let tokens = source.tokens, ranges = source.ranges
        var candidates = candidates.filter { ranges[$0.start].lowerBound >= visibleStart }
        for mark in accepted where tokens.prefix(mark.prefix.count).elementsEqual(mark.prefix) {
            let range = mark.range
            guard ranges[range.lowerBound].lowerBound >= visibleStart else { continue }
            candidates.insert(Span(start: range.lowerBound, end: range.upperBound, kind: .exact), at: 0)
        }
        candidates.sort {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            if $0.end - $0.start != $1.end - $1.start { return $0.end - $0.start > $1.end - $1.start }
            return $0.start < $1.start
        }
        var matches: [Span] = []
        for candidate in candidates where matches.allSatisfy({ $0.end <= candidate.start || candidate.end <= $0.start }) {
            matches.append(candidate)
        }
        matches.sort { $0.start < $1.start }
        var result: [Run] = [], cursor = visibleStart
        for match in matches {
            let range = ranges[match.start].lowerBound..<ranges[match.end - 1].upperBound
            if cursor < range.lowerBound { result.append(Run(text: String(text[cursor..<range.lowerBound]))) }
            result.append(Run(text: String(text[range]), kind: match.kind))
            cursor = range.upperBound
        }
        if cursor < text.endIndex { result.append(Run(text: String(text[cursor...]))) }
        return result
    }
}
