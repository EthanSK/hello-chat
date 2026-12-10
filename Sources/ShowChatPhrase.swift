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
    var pendingRequest: Request? { pending }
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
        guard let prefix = Self.prefix(in: words, patterns: patterns, timings: timings, isAppName: isAppName) else { return }
        protectedPrefix = prefix
        guard let title = Self.title(after: prefix, wordCount: words.count) else { return }
        pending = Request(query: words[title].joined(separator: " "),
                          range: prefix.lowerBound..<words.count, prefixEnd: prefix.upperBound)
    }
    // The first heard prefix owns the rest of the recognition text as its title. Shared unchanged
    // by the detector and the transcript's title argument (OI-196). — Claude Opus 5.5
    static func prefix(in words: [String], patterns: [PhrasePattern], timings: [(word: String, start: Double, end: Double)]? = nil,
                       isAppName: (Range<Int>) -> Bool = { _ in false }) -> Range<Int>? {
        var prefixes: [(start: Int, end: Int)] = []
        for pattern in patterns { prefixes.append(contentsOf: pattern.matches(in: words, timings: timings)) }
        prefixes.sort { left, right in left.start == right.start ? left.end > right.end : left.start < right.start }
        return prefixes.first(where: { prefix in
            (prefix.end == words.count
                || PhraseMatcher.closeInTime(start: prefix.start, end: prefix.end + 1, tokens: words, timings: timings))
                && (prefix.start == 0 || !isAppName(prefix.start..<prefix.end))
        }).map { $0.start..<$0.end }
    }
    static func title(after prefix: Range<Int>, wordCount: Int) -> Range<Int>? {
        guard prefix.upperBound < wordCount, wordCount - prefix.upperBound <= maximumTitleWords else { return nil }
        return prefix.upperBound..<wordCount
    }
    // OI-196: the title as the Show Chat prefix's argument, as heard: words only, no timing, and no
    // app catalogue (an accepted app name still owns its words when the transcript is drawn). The
    // whole title is data, so commands spoken inside it are never coloured as commands. A title
    // longer than the detector's limit has no argument colour. — Claude Opus 5.5
    static func presentedTitle(in text: String, patterns: [PhrasePattern], excluding appNames: [Range<Int>] = []) -> CommandArgumentSpan? {
        let words = PhraseMatcher.words(text)
        guard let prefix = Self.prefix(in: words, patterns: patterns, isAppName: { range in
            appNames.contains { $0.overlaps(range) }
        }),
              let title = Self.title(after: prefix, wordCount: words.count) else { return nil }
        return CommandArgumentSpan(trigger: prefix, argument: title)
    }
    mutating func poll(finalized: Bool, at time: Double, words: [String],
                       allows: (Request) -> Bool = { _ in true }) -> Request? {
        guard finalized, let pending, sourceWords == words,
              pending.range.lowerBound >= 0, pending.range.upperBound <= words.count,
              allows(pending) else { return nil }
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
