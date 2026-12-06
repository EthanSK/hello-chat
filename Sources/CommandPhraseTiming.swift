// Shared by ordinary speech commands and the notification reply owner.
enum CommandPhraseTiming {
    // Ethan wants one or two seconds between parts of a command. Keep the
    // original articulation budget and remove only the extra measured silence.
    // An existing provider reset can independently earn its measured quiet.
    static let maximumWordGap = 1.5
    static let maximumPhraseWordGap = 2.0
    static func acceptsContinuationGap(_ gap: Double, quiet: Double = 0) -> Bool {
        gap <= max(maximumPhraseWordGap, maximumWordGap + quiet) + 1e-9
    }
    static func silenceAllowance(for gap: Double, quiet: Double = 0) -> Double {
        let natural = acceptsContinuationGap(gap) ? max(0, gap - maximumWordGap) : 0
        return max(natural, min(max(0, gap), quiet))
    }
}
