// A documented End misrecognition with a stricter admission rule than broad spellings.
// Ethan's “pie chart” is only an entire finalized utterance in active Voice;
// literal chart requests and partial hypotheses never gain End authority. — GPT-6.1 Sol
import Foundation

struct FinalizedEndSpelling {
    static let spelling = "pie chart"
    static func enabled(presence: VoiceCallPresence, hasCallIdentity: Bool, eligible: Bool,
                        alternativesEnabled: Bool, endPatterns: [PhrasePattern]) -> Bool {
        presence == .active && hasCallIdentity && eligible
            && isConfigured(alternativesEnabled: alternativesEnabled, endPatterns: endPatterns)
    }

    // Configuration is reportable without inventing a current call or a final utterance.
    static func isConfigured(alternativesEnabled: Bool, endPatterns: [PhrasePattern]) -> Bool {
        alternativesEnabled
            && endPatterns.contains { PhraseMatcher.words($0.text) == PhraseMatcher.words(PhraseSlot.sleepPhrase.defaultText) }
    }
    static func pattern(in text: String, finalized: Bool, presence: VoiceCallPresence, hasCallIdentity: Bool,
                        eligible: Bool = true, alternativesEnabled: Bool,
                        endPatterns: [PhrasePattern], ownedElsewhere: @autoclosure () -> Bool) -> PhrasePattern? {
        // Use the existing monitor's call evidence. NativeVoice.connected only tracks
        // this helper's own control session and is false after preserving a live call
        // across an H Chat restart. Unknown evidence never grants End. — GPT-6.1 Sol
        guard finalized, enabled(presence: presence, hasCallIdentity: hasCallIdentity, eligible: eligible, alternativesEnabled: alternativesEnabled, endPatterns: endPatterns),
              text.range(of: #"^\s*pie\s+chart[.!?]?\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil,
              !ownedElsewhere() else { return nil }
        // Deliberately absent from PhraseDictionaries / broad phrase search.
        // The existing End detector still checks quotes, timing and consumption.
        return PhrasePattern(text: spelling, similar: false, ending: true, slot: .sleepPhrase)
    }
}
