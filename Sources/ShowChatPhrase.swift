// Ethan's “show chat <approximate title>” owns its title as data, including any
// words that are also other commands. Reuse the common occurrence rules; never
// navigate from an incomplete title. — GPT-6.1 Sol
// LITERAL POLICY (6 December 2026): the registered prefix and its title are claimed
// wherever they occur. No direct-address/mention vote and no punctuation split decides
// it; real timing into the title, the 32-word limit, an enclosing app name and the
// recognizer final still do. — Claude Opus 5.5
import Foundation

struct ShowChatPhrase {
    static let maximumTitleWords = 32
    struct Request: Equatable {
        let query: String
        let range: Range<Int>
        let prefixEnd: Int
    }
    private var detector = StandaloneWake()
    private var pending: Request?
    private var sourceWords: [String] = []
    private(set) var protectedPrefix: Range<Int>?
    var protectsCommands: Bool { protectedPrefix != nil }
    mutating func reset() { self = Self() }
    mutating func audio(level: Double, seconds: Double, at time: Double?) {
        detector.audio(level: level, seconds: seconds, at: time)
    }
    mutating func update(_ text: String, at time: Double,
                         patterns: [PhrasePattern], timings: [(word: String, start: Double, end: Double)]? = nil,
                         isAppName: (Range<Int>) -> Bool = { _ in false }) {
        detector.update(text, at: time, timings: timings)
        pending = nil; protectedPrefix = nil
        let words = PhraseMatcher.words(text)
        sourceWords = words
        var prefixes: [(start: Int, end: Int)] = []
        for pattern in patterns { prefixes.append(contentsOf: pattern.matches(in: words, timings: timings)) }
        prefixes.sort { left, right in left.start == right.start ? left.end > right.end : left.start < right.start }
        guard let prefix = prefixes.first(where: { prefix in
            (prefix.end == words.count
                || PhraseMatcher.closeInTime(start: prefix.start, end: prefix.end + 1, tokens: words, timings: timings))
                && (prefix.start == 0 || !isAppName(prefix.start..<prefix.end))
        }) else { return }
        protectedPrefix = prefix.start..<prefix.end
        guard prefix.end < words.count, words.count - prefix.end <= Self.maximumTitleWords else { return }
        pending = Request(query: words[prefix.end...].joined(separator: " "),
                          range: prefix.start..<words.count, prefixEnd: prefix.end)
    }
    mutating func poll(finalized: Bool, at time: Double, words: [String]) -> Request? {
        guard finalized, let pending, sourceWords == words,
              pending.range.lowerBound >= 0, pending.range.upperBound <= words.count else { return nil }
        let complete = PhrasePattern(text: words[pending.range].joined(separator: " "), similar: false)
        guard detector.poll(at: time, phrase: complete.text, similar: false,
                            patterns: [complete], utteranceEnded: true) else { return nil }
        return pending
    }
}

// Defaults are local preferences, independent of the user's phrase and alias store.
// Missing means pinned-only, including on an existing profile. — GPT-6.1 Sol
struct ShowChatSettings {
    static let pinnedOnlyKey = "showChatPinnedOnly"
    var pinnedOnly: Bool
    init(defaults: UserDefaults = .standard) {
        pinnedOnly = defaults.object(forKey: Self.pinnedOnlyKey) as? Bool ?? true
    }
}
