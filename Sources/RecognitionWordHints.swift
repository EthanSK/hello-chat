import Foundation

// Ethan's “word hints” are the main words passed into recognition, before command
// matching. Alternate phrases and phonetic dictionaries stay downstream. This
// derives from the existing editable owners; it grants no command permission.
// — GPT-6.1 Sol
enum RecognitionWordHints {
    static func phrases(configuration: PhraseConfiguration, enabledSlots: Set<PhraseSlot>,
                        speakerPrefix: String?, customMainPhrases: [String],
                        notificationPhrases: [String]) -> [String] {
        let mainPhrases = PhraseSlot.allCases.compactMap { slot -> String? in
            guard enabledSlots.contains(slot), configuration.issue(slot, row: 0) == nil,
                  let main = configuration.rows[slot]?.first,
                  configuration.phrases(for: slot).contains(main) else { return nil }
            return main
        }
        var seen = Set<String>()
        return (mainPhrases + [speakerPrefix].compactMap { $0 } + customMainPhrases + notificationPhrases)
            .compactMap { phrase in
                let value = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let key = PhraseList.key(value)
                guard !key.isEmpty, seen.insert(key).inserted else { return nil }
                return value
            }
    }
}
