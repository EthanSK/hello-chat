// Ethan's “show chat <approximate name>”: rank verified inventory entries without
// navigating or changing a call. Native/catalogue identity remains with the caller. — GPT-6.1 Sol
import Foundation

enum ChatTitleSearch {
    enum Pin: Equatable { case pinned, unpinned, unknown }
    struct Entry<ID: Hashable>: Equatable {
        let id: ID
        let title: String
        let pin: Pin
    }
    enum Confidence: Equatable { case exact, partial, fuzzy }
    enum Result<ID: Hashable>: Equatable {
        case match(Entry<ID>, Confidence)
        case ambiguous([Entry<ID>])
        case none, unavailable
    }
    private static func words(_ text: String) -> [String] {
        PhraseMatcher.words(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")))
    }
    static func resolve<ID>(_ query: String, among entries: [Entry<ID>], pinnedOnly: Bool = true,
                            valid: () -> Bool = { true }) -> Result<ID> {
        guard query.utf16.count <= 512 else { return .unavailable }
        let targetWords = words(query), target = targetWords.joined()
        guard !target.isEmpty else { return .none }
        // A command can be cancelled or expire during inventory/scoring. Never return a
        // provisional winner from a partly searched inventory. — GPT-6.1 Sol
        guard target.count <= 256, targetWords.count <= 32, valid() else { return .unavailable }
        var seen: [ID: Entry<ID>] = [:], candidates: [(Entry<ID>, [String])] = []
        var exact: [Entry<ID>] = []
        for entry in entries where !pinnedOnly || entry.pin == .pinned {
            guard valid() else { return .unavailable }
            if let previous = seen[entry.id] {
                guard previous == entry else { return .unavailable }
                continue
            }
            seen[entry.id] = entry
            guard entry.title.utf16.count <= 4096 else { return .unavailable }
            let titleWords = words(entry.title)
            guard !titleWords.isEmpty else { continue }
            candidates.append((entry, titleWords))
            if titleWords.joined() == target { exact.append(entry) }
        }
        if exact.count == 1 { return valid() ? .match(exact[0], .exact) : .unavailable }
        if exact.count > 1 { return .ambiguous(exact) }
        var partial: [Entry<ID>] = [], scores: [(Entry<ID>, Double)] = []
        let lengths = Set([max(1, targetWords.count - 1), targetWords.count, targetWords.count + 1])
        for (entry, titleWords) in candidates {
            guard valid() else { return .unavailable }
            var keys: Set<String> = [titleWords.joined()], score = 0.0
            for length in lengths where length <= titleWords.count {
                for start in 0...(titleWords.count - length) {
                    guard valid() else { return .unavailable }
                    let window = Array(titleWords[start..<(start + length)])
                    keys.insert(window.joined())
                    // Short initials are useful within an otherwise specific name: “H Chat”
                    // can match “Hello Chat” without a private alias dictionary. — GPT-6.1 Sol
                    if length == targetWords.count && target.count >= AppResolver.minimumFuzzyLength {
                        let values = zip(targetWords, window).map { spoken, actual in
                            spoken.count == 1 && actual.hasPrefix(spoken) ? 0.92 : similarity(spoken, actual)
                        }
                        if values.allSatisfy({ $0 >= AppResolver.fuzzyThreshold }) {
                            score = max(score, values.reduce(0, +) / Double(values.count))
                        }
                    }
                }
            }
            if keys.contains(target) { partial.append(entry) }
            if target.count >= AppResolver.minimumFuzzyLength {
                for key in keys {
                    guard valid() else { return .unavailable }
                    score = max(score, similarity(target, key))
                }
            }
            scores.append((entry, score))
        }
        guard valid() else { return .unavailable }
        if partial.count == 1 { return .match(partial[0], .partial) }
        if partial.count > 1 { return .ambiguous(partial) }
        scores.sort { $0.1 > $1.1 }
        guard let best = scores.first, best.1 >= AppResolver.fuzzyThreshold else { return .none }
        let rivals = scores.filter { best.1 - $0.1 < AppResolver.fuzzyMargin }
        guard rivals.count == 1 else { return .ambiguous(rivals.prefix(3).map(\.0)) }
        return .match(best.0, .fuzzy)
    }
    private static func similarity(_ a: String, _ b: String) -> Double {
        // Edit distance cannot meet the threshold beyond this length ratio.
        // Bound a single scoring call before entering the shared app matcher.
        let longest = max(a.count, b.count)
        guard longest > 0, Double(min(a.count, b.count)) / Double(longest) >= AppResolver.fuzzyThreshold else { return 0 }
        return AppResolver.similarity(a, b)
    }
}
