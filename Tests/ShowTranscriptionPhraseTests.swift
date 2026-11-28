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
        for text in ["do not show live transcription", "don't show live transcription", "say show live transcription", "the phrase show live transcription", "add the phrase show live transcription", "show live", "show voice"] {
            check(!accepts(text), "Mention/negation/partial/other command stays closed: \(text)")
        }
        let customized = PhraseConfiguration(rows: [slot: ["Show my words"]])
        let custom = customized.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: false, dictionaries: .init()) }
        check(accepts("Show my words", entries: custom), "Custom wording uses the same detector")
        check(!accepts("Show live transcription", entries: custom), "A replaced command keeps its user's phrases")
        var once = StandaloneWake()
        once.audio(level: 0.2, seconds: 0.1, at: 0); once.update(slot.defaultText, at: 1)
        check(once.poll(at: 1, phrase: slot.defaultText, similar: false, rejectNegated: true, patterns: patterns, directOnly: true), "Accept once")
        check(!once.poll(at: 2, phrase: slot.defaultText, similar: false, rejectNegated: true, patterns: patterns, directOnly: true), "A repeated hypothesis does not reopen Home")
        print("Show live transcription: \(checks) shared-matcher/default checks passed; no window or audio action.")
    }
}
