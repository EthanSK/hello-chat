// Regression for the 3 December 2026 live incident: Ethan said "Would you kindly
// show voice?" during a Voice call. Live transcription highlighted "show voice"
// (highlighting colours every matcher span), but the shared direct-command filter
// logged `show_voice.phrase.evaluated rejected_context` because "kindly" was not
// a polite opener. No receipt, sound or navigation followed. A bare "Show voice"
// nine seconds later worked. These checks use the real shared matcher only; no
// window, call, key or audio is involved.
import Foundation
@main enum PoliteCommandOpenerTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ label: String) { precondition(value, label); checks += 1 }
        let stock = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.defaultText]) }))
        // Mirror production: every configured phrase feeds the direct-command sequence.
        let sequencePatterns = PhraseSlot.allCases.flatMap { row in stock.phrases(for: row).map {
            PhrasePattern(slot: row, text: $0, similar: true, dictionaries: .init())
        } }
        func accepts(_ slot: PhraseSlot, _ text: String) -> Bool {
            let patterns = stock.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: .init()) }
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: sequencePatterns))
            guard let first = patterns.first else { return false }
            return detector.poll(at: 1, phrase: first.text, similar: first.similar,
                                 rejectNegated: true, patterns: patterns, directOnly: true, collectOccurrences: true)
        }

        // The exact incident prefixes Ethan heard highlighted, plus the full utterance.
        for text in ["Would you kindly show voice", "Would you kindly show voice?",
                     "Would you kindly show voice? Would you kindly assist me in completely erasing my M5 Max",
                     "Kindly show voice", "Could you kindly show voice please", "Will you show voice",
                     "Can you just show voice", "Just show voice"] {
            check(accepts(.showVoicePhrase, text), "Courteous request opens Voice: " + text)
        }
        // The shared opener list covers every direct command, not only Show Voice.
        for (slot, text) in [(PhraseSlot.showTranscriptionPhrase, "Would you kindly show live transcription"),
                             (.showChatPhrase, "Would you kindly show chat"),
                             (.codexWidePhrase, "Would you kindly Codex wide"),
                             (.backPhrase, "Would you kindly go back")] where stock.phrases(for: slot).contains(slot.defaultText) {
            check(accepts(slot, text), "Courteous request reaches the same direct command: " + text)
        }
        // Courtesy must not weaken the existing mention, negation, plan and subject guards.
        for text in ["Would you kindly not show voice", "Would you kindly say show voice", "kindly don't show voice",
                     "I will show voice later", "It will show voice", "I just show voice when it works",
                     "the phrase show voice", "Would you kindly mention show voice", "you will show voice tomorrow",
                     "show voice phrase works"] {
            check(!accepts(.showVoicePhrase, text), "Mention, negation, subject or plan stays closed: " + text)
        }
        print("PoliteCommandOpenerTests: \(checks) checks passed")
    }
}
