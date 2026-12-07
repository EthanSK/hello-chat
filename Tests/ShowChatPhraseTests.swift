// Actual literal-prefix/title-ownership parser; no app, audio or navigation. — GPT-6.1 Sol
import Foundation

@main enum ShowChatPhraseTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let patterns = [PhrasePattern(slot: .showChatPhrase, text: "Show chat", similar: false, dictionaries: .init())]
        func detector(_ text: String) -> ShowChatPhrase {
            var d = ShowChatPhrase(); d.audio(level: 0.2, seconds: 0.1, at: 1)
            d.update(text, at: 1, patterns: patterns); return d
        }
        var shortened = detector("Show chat kitchen audio")
        check(shortened.poll(finalized: true, at: 2, words: PhraseMatcher.words("Show chat")) == nil,
              "A shorter current transcript cannot index a pending title from another frame")
        var changed = detector("Show chat kitchen audio")
        check(changed.poll(finalized: true, at: 2, words: PhraseMatcher.words("Show chat model bar")) == nil,
              "A different same-length transcript cannot finish the old title")
        check(shortened.poll(finalized: true, at: 2, words: PhraseMatcher.words("Show chat kitchen audio"))?.query == "kitchen audio",
              "A rejected stale callback does not consume the original valid request")
        var stream = detector("Show chat")
        check(stream.protectsCommands, "A direct incomplete prefix owns its possible title")
        check(stream.poll(finalized: true, at: 1, words: PhraseMatcher.words("Show chat")) == nil, "No empty-name action")
        stream.update("Show chat mute chat", at: 2, patterns: patterns)
        check(stream.protectsCommands, "Mute words are title data")
        check(stream.poll(finalized: false, at: 2, words: PhraseMatcher.words("Show chat mute chat")) == nil, "A partial title never navigates")
        let request = stream.poll(finalized: true, at: 3, words: PhraseMatcher.words("Show chat mute chat"))
        check(request?.query == "mute chat" && request?.range == 0..<4 && request?.prefixEnd == 2, "Final full title and receipt range")
        check(stream.poll(finalized: true, at: 4, words: PhraseMatcher.words("Show chat mute chat")) == nil, "Duplicate final never navigates twice")
        // Ethan's literal policy keeps the configured prefix wherever it occurs, while the
        // following title remains data and still needs a final. Stale expectation found and
        // fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for text in ["Don’t show chat Soundcore", "I said show chat Soundcore", "Add show chat Soundcore", "If I say show chat Soundcore"] {
            var d = detector(text)
            let words = PhraseMatcher.words(text)
            let prefix = patterns[0].matches(in: words)[0]
            check(d.protectsCommands && d.poll(finalized: false, at: 2, words: words) == nil,
                  "An embedded literal prefix owns its unfinished title: \(text)")
            let result = d.poll(finalized: true, at: 2, words: words)
            check(result?.query == "soundcore" && result?.range == prefix.start..<words.count && result?.prefixEnd == prefix.end,
                  "Surrounding words do not veto the exact title/range: \(text)")
            check(d.poll(finalized: true, at: 3, words: words) == nil, "The same embedded title never navigates twice")
        }
        var incompleteMention = detector("Tell it to add show chat")
        check(incompleteMention.protectsCommands && incompleteMention.poll(finalized: true, at: 2,
              words: PhraseMatcher.words("Tell it to add show chat")) == nil, "A literal prefix with no title owns data but never navigates")
        for name in ["bye chat", "shut up", "play video", "set volume thirty", "show voice", "model bar three times"] {
            let text = "Please show chat " + name
            var d = detector(text)
            check(d.protectsCommands, "Title owns embedded control: \(name)")
            check(d.poll(finalized: true, at: 2, words: PhraseMatcher.words(text))?.query == name, "Title stays complete: \(name)")
        }
        var custom = ShowChatPhrase(); custom.audio(level: 0.2, seconds: 0.1, at: 1)
        custom.update("Find thread kitchen audio", at: 1, patterns: [.init(text: "Find thread", similar: false)])
        check(custom.poll(finalized: true, at: 2, words: PhraseMatcher.words("Find thread kitchen audio"))?.query == "kitchen audio", "Edited prefix is the only phrase source")
        var oversized = detector("Show chat " + Array(repeating: "word", count: 33).joined(separator: " "))
        check(oversized.protectsCommands && oversized.poll(finalized: true, at: 2, words: PhraseMatcher.words("Show chat " + Array(repeating: "word", count: 33).joined(separator: " "))) == nil, "Oversized title cannot leak ambient controls")
        stream.reset()
        check(!stream.protectsCommands, "Context reset releases title ownership")
        print("Passed \(checks) Show chat phrase checks; no navigation")
    }
}
