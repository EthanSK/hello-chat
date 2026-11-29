// Read-only title ranking. These fixtures have no chat/app/Voice navigation. — GPT-6.1 Sol
import Foundation

@main enum ChatTitleSearchTests {
    static func main() {
        typealias E = ChatTitleSearch.Entry<Int>
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let entries: [E] = [
            .init(id: 1, title: "🔊 Hello Chat", pin: .pinned),
            .init(id: 2, title: "🗣️ Voice | Soundcore and audio", pin: .pinned),
            .init(id: 3, title: "Codex Model Bar", pin: .pinned),
            .init(id: 4, title: "Model Bar", pin: .unpinned),
            .init(id: 5, title: "Microphone research", pin: .unknown),
            .init(id: 6, title: "Café ideas", pin: .pinned)]
        func id(_ query: String, pinned: Bool = true, in values: [E] = entries) -> Int? {
            if case .match(let entry, _) = ChatTitleSearch.resolve(query, among: values, pinnedOnly: pinned) { return entry.id }
            return nil
        }
        check(id("Hello Chat") == 1, "Emoji-free exact title")
        check(id("H Chat") == 1, "A specific abbreviated word works without a private alias")
        check(id("soundcore audio") == 2, "Approximate subject omits the Voice prefix/conjunction")
        check(id("codex model bra") == 3, "Transposed letters use the existing app-name similarity")
        check(id("model bar") == 3, "Pinned-only is the default")
        check(id("model bar", pinned: false) == 4, "Exact full title wins over another title's partial match")
        check(id("microphone research") == nil, "Unknown pin evidence is never assumed pinned")
        check(id("microphone research", pinned: false) == 5, "Wider inventory is an explicit scope choice")
        check(id("cafe ideas") == 6, "Diacritics do not hide an otherwise exact title")
        check(id("unrelated astronomy") == nil, "Low-confidence words never select an arbitrary chat")
        check(ChatTitleSearch.resolve("", among: entries) == .none, "Empty query does nothing")
        let same: [E] = [.init(id: 1, title: "Audio", pin: .pinned), .init(id: 2, title: "Audio", pin: .pinned)]
        if case .ambiguous(let values) = ChatTitleSearch.resolve("Audio", among: same) {
            check(values.count == 2, "Duplicate visible names are ambiguous")
        } else { preconditionFailure("Duplicate title chosen") }
        let close: [E] = [.init(id: 1, title: "Saffari", pin: .pinned), .init(id: 2, title: "Saffaro", pin: .pinned)]
        if case .ambiguous = ChatTitleSearch.resolve("saffar", among: close) { checks += 1 }
        else { preconditionFailure("Nearly tied fuzzy names must not be chosen arbitrarily") }
        check(ChatTitleSearch.resolve("Hello Chat", among: entries, valid: { false }) == .unavailable, "Cancelled work never returns a match")
        var reads = 0
        let cancelled = ChatTitleSearch.resolve("hello chta", among: entries, valid: { reads += 1; return reads < 6 })
        check(cancelled == .unavailable, "A partial inventory is not a best-match proof")
        check(ChatTitleSearch.resolve("Audio", among: same + [.init(id: 1, title: "Changed", pin: .pinned)]) == .unavailable, "Conflicting identities invalidate the inventory")
        check(ChatTitleSearch.resolve("audio", among: [.init(id: 9, title: String(repeating: "x", count: 4097), pin: .pinned)]) == .unavailable, "Oversized metadata is not scored")
        print("Passed \(checks) Show chat search checks; no navigation")
    }
}
