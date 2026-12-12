import Foundation

// Ethan distinguishes command variations (other phrases you say) from alternate
// spellings (what the recogniser might hear). Only the former can be added to
// the main phrase hints. Derive them from active rows, never dictionaries,
// generated plurals, device names or arguments. — GPT-6.3 Astra
enum RecognitionWordHints {
    static func phrases(configuration: PhraseConfiguration, enabledSlots: Set<PhraseSlot>,
                        speakerPrefixes: [String], customPhrases: [[String]],
                        notificationPhrases: [String], includeOtherPhrases: Bool,
                        reserved: (String) -> Bool) -> [String] {
        let mainPhrases = PhraseSlot.allCases.compactMap { slot -> String? in
            guard enabledSlots.contains(slot), configuration.issue(slot, row: 0) == nil,
                  let main = configuration.rows[slot]?.first,
                  configuration.phrases(for: slot).contains(main) else { return nil }
            return main
        }
        var candidates = mainPhrases + speakerPrefixes.prefix(1)
        candidates += customPhrases.compactMap(\.first).filter { !reserved($0) }
        candidates += notificationPhrases
        if includeOtherPhrases {
            for slot in PhraseSlot.allCases where enabledSlots.contains(slot) {
                candidates += configuration.phrases(for: slot)
            }
            candidates += speakerPrefixes.dropFirst()
            candidates += customPhrases.flatMap { $0.dropFirst() }.filter { !reserved($0) }
        }
        var seen = Set<String>()
        return candidates.compactMap { phrase in
            let value = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let key = PhraseList.key(value)
            guard !key.isEmpty, seen.insert(key).inserted else { return nil }
            return value
        }
    }
}
