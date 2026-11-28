// A documented End misrecognition with a stricter admission rule than broad spellings.
// Ethan's “pie chart” is only an entire finalized utterance in active Voice;
// literal chart requests and partial hypotheses never gain End authority. — GPT-6.1 Sol
import Foundation

struct FinalizedEndSpelling {
    static func pattern(in text: String, finalized: Bool, active: Bool, alternativesEnabled: Bool,
                        endPatterns: [PhrasePattern], ownedElsewhere: @autoclosure () -> Bool) -> PhrasePattern? {
        guard finalized, active, alternativesEnabled,
              text.range(of: #"^\s*pie\s+chart[.!?]?\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil,
              endPatterns.contains(where: { PhraseMatcher.words($0.text) == PhraseMatcher.words(PhraseSlot.sleepPhrase.defaultText) }), !ownedElsewhere() else { return nil }
        // Deliberately absent from PhraseDictionaries / broad phrase search.
        // The existing End detector still checks quotes, timing and consumption.
        return PhrasePattern(text: "pie chart", similar: false, ending: true)
    }
}
