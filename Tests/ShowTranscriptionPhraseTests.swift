// Actual shared command matcher/defaults only; no window, call, key or audio. — GPT-6.1 Sol
import Foundation
@main enum ShowTranscriptionPhraseTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ label: String) { precondition(value, label); checks += 1 }
        let slot = PhraseSlot.showTranscriptionPhrase
        let stock = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.defaultText]) }))
        let patterns = stock.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: .init()) }
        func accepts(_ text: String, entries: [PhrasePattern] = patterns) -> Bool {
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1)
            guard let first = entries.first else { return false }
            return detector.poll(at: 1, phrase: first.text, similar: first.similar,
                                 rejectNegated: true, patterns: entries, directOnly: true)
        }
        check(stock.issues.isEmpty, "Fresh defaults have no ownership conflict")
        check(HomeCommand.containing(slot)?.title == "Show live transcription", "Discoverable fixed Home/settings title")
        check(accepts("Show live transcription"), "Stock command works without saved phrases or alternatives")
        check(accepts("Please show live transcription"), "Direct polite request")
        for text in ["do not show live transcription", "don't show live transcription", "say show live transcription", "the phrase show live transcription", "add the phrase show live transcription"] {
            check(accepts(text), "A complete transcription phrase follows the literal rule wherever heard: \(text)")
        }
        for text in ["show live", "show voice"] {
            check(!accepts(text), "A partial phrase or another command cannot open transcription: \(text)")
        }
        let customized = PhraseConfiguration(rows: [slot: ["Show my words"]])
        let custom = customized.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: false, dictionaries: .init()) }
        check(accepts("Show my words", entries: custom), "Custom wording uses the same detector")
        check(!accepts("Show live transcription", entries: custom), "A replaced command keeps its user's phrases")
        var once = StandaloneWake()
        once.audio(level: 0.2, seconds: 0.1, at: 0); once.update(slot.defaultText, at: 1)
        check(once.poll(at: 1, phrase: slot.defaultText, similar: false, rejectNegated: true, patterns: patterns, directOnly: true), "Accept once")
        check(!once.poll(at: 2, phrase: slot.defaultText, similar: false, rejectNegated: true, patterns: patterns, directOnly: true), "A repeated hypothesis does not reopen Home")
        // Ethan's first request followed Start in the same recognizer context; no
        // post-keyword silence may be required while playback keeps supplying words.
        // Preserve the production all-configured-pattern sequence path. — GPT-6.1 Sol
        let sequencePatterns = PhraseSlot.allCases.flatMap { row in stock.phrases(for: row).map {
            PhrasePattern(slot: row, text: $0, similar: true, dictionaries: .init())
        } }
        func acceptsSequence(_ text: String, arguments: [DirectCommandSequence.Argument] = []) -> Bool {
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: sequencePatterns, arguments: arguments))
            return detector.poll(at: 1, phrase: slot.defaultText, similar: true,
                rejectNegated: true, patterns: patterns, directOnly: true)
        }
        check(acceptsSequence("Hello chat show live transcription. Hello chat"), "First saved opening accepts the distinct Show command immediately")
        for earlier in ["Hello chat", "Mute chat", "Unmute chat", "Silence voice", "Silence chat", "Unsilence voice", "Codex width half", "Codex wide"] {
            check(acceptsSequence(earlier + " show live transcription"), "A complete fixed command separates the next different command: " + earlier)
        }
        for text in ["I said hello chat show live transcription", "don't hello chat show live transcription",
                     "the phrase hello chat show live transcription",
                     "switch app hello chat show live transcription", "set volume hello chat show live transcription", "codex width half baked show live transcription",
                     "codex wide if show live transcription"] {
            check(acceptsSequence(text), "Unrelated wording or an unfinished earlier argument cannot veto a complete transcription phrase: " + text)
        }
        let titleText = "show chat hello chat show live transcription"
        let titlePrefix = PhrasePattern(slot: .showChatPhrase, text: "Show chat", similar: false, dictionaries: .init())
        let titleArgument = DirectCommandSequence.Argument(range: 0..<PhraseMatcher.words(titleText).count,
            trigger: 0..<2, owner: titlePrefix.ownerKey, exact: true)
        check(!acceptsSequence(titleText, arguments: [titleArgument]),
              "An actual supplied Show chat title owner still keeps embedded command words as title data")
        // Cross-family coverage catches a fixed preset whose own continuation
        // policy accidentally makes it a missing boundary for the next command.
        let fixedSlots = PhraseSlot.allCases.filter {
            ![PhraseSlot.switchAppPhrase, .openAppPhrase, .showChatPhrase, .spotifyVolumePhrase,
              .outputVolumePhrase, .youtubeVolumePhrase, .setSpeedPhrase, .setZoomPhrase, .rewindVideoPhrase,
              .rewindFivePhrase, .rewindTenPhrase, .sleepPhrase].contains($0)
        }
        let exactPatterns = PhraseSlot.allCases.map { PhrasePattern(slot: $0, text: $0.defaultText, similar: false, dictionaries: .init()) }
        for repeated in [false, true] { for left in fixedSlots { for right in fixedSlots {
            let text = left.defaultText + (repeated ? " two times " : " ") + right.defaultText
            let target = PhrasePattern(slot: right, text: right.defaultText, similar: false, dictionaries: .init())
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: exactPatterns))
            if right == .sendAgentFlowPhrase {
                // “Send Agent Flow” needs its own measured recipient window.
                // Leave it in the cross-product and verify that an untimed
                // partial cannot start recording into the wrong conversation.
                check(!detector.poll(at: 1, phrase: target.text, similar: false, rejectNegated: true,
                    patterns: [target], directOnly: true, collectOccurrences: true), "No premature dictation: " + text)
                continue
            }
            check(detector.poll(at: 1, phrase: target.text, similar: false, rejectNegated: true,
                patterns: [target], directOnly: true, collectOccurrences: true), "No quiet gate between fixed commands: " + left.rawValue + " → " + right.rawValue)
        } } }
        for text in ["Go forward zero times show live transcription", "Go forward 101 times show live transcription",
                     "Codex width half two times baked show live transcription"] {
            check(acceptsSequence(text), "Invalid earlier counts and intervening prose cannot veto a separate complete transcription phrase")
        }
        var streaming = StandaloneWake()
        streaming.audio(level: 0.2, seconds: 0.1, at: 0)
        for (index, text) in ["Hello chat show live transcription", "Hello chat show live transcription go forward",
                              "Hello chat show live transcription go forward next track"].enumerated() {
            streaming.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: sequencePatterns))
            let accepted = streaming.poll(at: 1, phrase: slot.defaultText, similar: true, rejectNegated: true,
                patterns: patterns, directOnly: true, collectOccurrences: true)
            check(accepted == (index == 0), "An expanded hypothesis cannot replay the earlier Show request")
        }
        print("Show live transcription: \(checks) shared-matcher/default checks passed; no window or audio action.")
    }
}
