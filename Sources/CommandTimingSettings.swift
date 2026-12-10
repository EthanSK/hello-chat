// Ethan's 9 December sentence-timing policy: short gaps before and after commands outside
// actual video playback, with one override in each command's gear. This never restores the
// rejected sentence/opener classifier or extends a dispatch deadline. — GPT-6.1 Sol
import Foundation

struct CommandTimingSettings: Equatable {
    enum Mode: String, CaseIterable { case inherited, literal, timed }
    static let preferenceKey = "commandTimingModes"
    static let enabledPreferenceKey = "commandTimingEnabled"
    static let defaultEnabled = true
    private(set) var overrides: [String: String]
    let loadValid: Bool

    init(defaults: UserDefaults) {
        // Keep unrecognized saved entries verbatim when another command is edited.
        let raw = defaults.object(forKey: Self.preferenceKey)
        let decoded = raw as? [String: String]
        overrides = decoded ?? [:]
        loadValid = raw == nil || decoded != nil
    }
    init(overrides: [String: String] = [:]) { self.overrides = overrides; loadValid = true }
    func mode(for command: String) -> Mode {
        overrides[command].flatMap(Mode.init(rawValue:)) ?? .inherited
    }
    func usesTiming(_ command: String, enabled: Bool = Self.defaultEnabled, videoPlaying: Bool = false) -> Bool {
        guard !videoPlaying else { return false }
        let mode = mode(for: command)
        return mode == .inherited ? enabled : mode == .timed
    }
    @discardableResult mutating func set(_ mode: Mode, for command: String) -> Bool {
        guard loadValid, !command.isEmpty else { return false }
        if mode == .inherited { overrides[command] = nil }
        else { overrides[command] = mode.rawValue }
        return true
    }
    @discardableResult func save(to defaults: UserDefaults) -> Bool {
        guard loadValid else { return false }
        if overrides.isEmpty { defaults.removeObject(forKey: Self.preferenceKey) }
        else { defaults.set(overrides, forKey: Self.preferenceKey) }
        return true
    }
}

// Ethan's per-command “rejection words”: literal adjacent words, separate from
// sentence timing and speaker identity. One saved owner serves Home, MCP and all
// recognition paths. Explicit empty lists override shipped defaults. — GPT-6.1 Sol
struct CommandRejectionWords: Equatable {
    struct Entry: Equatable, Codable {
        var before: [String] = []
        var after: [String] = []
        var isEmpty: Bool { before.isEmpty && after.isEmpty }
    }
    enum Side: String { case before, after }
    struct Match: Equatable { let side: Side; let word: String }
    static let preferenceKey = "commandRejectionWords"
    static let defaults: [String: Entry] = ["backPhrase": Entry(before: ["to"])]
    private(set) var overrides: [String: Entry]
    let loadValid: Bool
    init(overrides: [String: Entry] = [:]) { self.overrides = overrides; loadValid = true }
    init(defaults: UserDefaults) {
        guard let saved = defaults.object(forKey: Self.preferenceKey) else {
            overrides = [:]; loadValid = true; return
        }
        guard let raw = saved as? [String: [String: [String]]], raw.values.allSatisfy({ Set($0.keys) == ["before", "after"] }) else {
            overrides = [:]; loadValid = false; return
        }
        let decoded = raw.mapValues { Entry(before: $0["before"]!, after: $0["after"]!) }
        guard decoded.values.allSatisfy(Self.valid) else { overrides = [:]; loadValid = false; return }
        overrides = decoded; loadValid = true
    }
    func entry(for command: String) -> Entry { overrides[command] ?? Self.defaults[command] ?? Entry() }
    @discardableResult mutating func set(_ entry: Entry, for command: String) -> Bool {
        guard loadValid, !command.isEmpty, Self.valid(entry) else { return false }
        overrides[command] = entry
        return true
    }
    func save(to defaults: UserDefaults) {
        guard loadValid else { return }
        defaults.set(overrides.mapValues { ["before": $0.before, "after": $0.after] }, forKey: Self.preferenceKey)
    }
    enum Failure: LocalizedError {
        case invalid
        var errorDescription: String? { "Use up to 32 single words, separated by commas. Each can have up to 64 characters." }
    }
    private static func valid(_ entry: Entry) -> Bool {
        (try? parse(entry.before.joined(separator: ","))) == entry.before
            && (try? parse(entry.after.joined(separator: ","))) == entry.after
    }
    static func parse(_ text: String) throws -> [String] {
        guard text.utf8.count <= 4096 else { throw Failure.invalid }
        var result: [String] = []
        for part in text.components(separatedBy: CharacterSet(charactersIn: ",\n\r")) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            // One written word may have several recognizer tokens (don't → don, t).
            // Preserve its apostrophe, never accept whitespace-separated phrases. Opus F2.
            let word = trimmed.lowercased().replacingOccurrences(of: "’", with: "'")
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "'")))
            guard word.count <= 64,
                  word.range(of: #"^[\p{L}\p{N}]+(?:'[\p{L}\p{N}]+)*$"#, options: .regularExpression) != nil else { throw Failure.invalid }
            if !result.contains(word) { result.append(word) }
            guard result.count <= 32 else { throw Failure.invalid }
        }
        return result
    }
    func match(_ key: String, words: [String], range: Range<Int>, starts: Set<Int> = []) -> Match? {
        guard range.lowerBound >= 0, !range.isEmpty, range.upperBound <= words.count else { return nil }
        let entry = entry(for: key)
        for word in entry.before {
            let tokens = PhraseMatcher.words(word), lower = range.lowerBound - tokens.count
            if lower >= 0, !tokens.isEmpty,
               !(lower + 1...range.lowerBound).contains(where: starts.contains),
               Array(words[lower..<range.lowerBound]) == tokens { return .init(side: .before, word: word) }
        }
        for word in entry.after {
            let tokens = PhraseMatcher.words(word), upper = range.upperBound + tokens.count
            if upper <= words.count, !tokens.isEmpty,
               !(range.upperBound..<upper).contains(where: starts.contains),
               Array(words[range.upperBound..<upper]) == tokens { return .init(side: .after, word: word) }
        }
        return nil
    }
    // A recognizer may have only the first token of a contraction so far.
    func needsFollowingContext(_ key: String, words: [String], end: Int, starts: Set<Int> = []) -> Bool {
        guard end >= 0, end <= words.count else { return true }
        let following = Array(words.dropFirst(end))
        return entry(for: key).after.contains { word in
            let tokens = PhraseMatcher.words(word)
            return following.count < tokens.count && tokens.starts(with: following)
                && !(end..<words.count).contains(where: starts.contains)
        }
    }

}
