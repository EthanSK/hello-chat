// Inert canonical-hint derivation checks; this target never recognizes audio or dispatches.
// — GPT-6.1 Sol
import Foundation

@main enum RecognitionWordHintsTests {
    static func main() {
        let rows = Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.defaultText, "Alternate \($0.rawValue)"]) })
        let stock = PhraseConfiguration(rows: rows)
        let enabled = Set(PhraseSlot.allCases)
        func hints(_ configuration: PhraseConfiguration = stock, enabled: Set<PhraseSlot> = enabled,
                   speaker: String? = "Switch audio", custom: [String] = [], notification: [String] = []) -> [String] {
            RecognitionWordHints.phrases(configuration: configuration, enabledSlots: enabled,
                speakerPrefixes: [speaker].compactMap { $0 }, customPhrases: custom.map { [$0] },
                notificationPhrases: notification, includeOtherPhrases: false, reserved: { _ in false })
        }
        if CommandLine.arguments.contains("--stock-hints") {
            let notification = [NotificationReplyCore.Commands.replyPhrase, NotificationReplyCore.Commands.endReplyPhrase,
                NotificationReplyCore.Commands.cancelReplyPhrase, NotificationReplyCore.Commands.stopSpeakingPhrase]
            let stockHints = hints(custom: ["Open Torvane"], notification: notification)
            print(String(data: try! JSONSerialization.data(withJSONObject: stockHints, options: [.sortedKeys]), encoding: .utf8)!)
            return
        }
        let all = hints(custom: ["Open Torvane"], notification: ["Reply", "Cancel reply"])
        precondition(PhraseSlot.allCases.allSatisfy { all.contains($0.defaultText) })
        precondition(!all.contains { $0.hasPrefix("Alternate ") })
        precondition(all.contains("Switch audio") && !all.contains("Switch output") && !all.contains("Switch speakers") && !all.contains("headset"))
        precondition(all.suffix(3) == ["Open Torvane", "Reply", "Cancel reply"])

        var active = enabled
        active.remove(.pauseVideoPhrase); active.remove(.sleepPhrase)
        let disabled = hints(enabled: active, speaker: nil)
        precondition(!disabled.contains("Pause video") && !disabled.contains(PhraseSlot.sleepPhrase.defaultText))
        precondition(!disabled.contains("Switch audio"))

        var conflict = rows
        conflict[.playVideoPhrase] = [PhraseSlot.pauseVideoPhrase.defaultText, "Still an alternate"]
        let conflicted = hints(PhraseConfiguration(rows: conflict))
        precondition(!conflicted.contains("Still an alternate"), "A conflicting main cannot promote its alias into a hint")
        precondition(conflicted.filter { $0 == "Pause video" }.count == 1)

        var edited = rows
        edited[.showTranscriptionPhrase] = ["Show current words", "Show live transcription"]
        let changed = hints(PhraseConfiguration(rows: edited), custom: ["  OPEN   TORVANE  ", "open torvane", "!!!"], notification: ["Show current words"])
        precondition(changed.contains("Show current words") && !changed.contains("Show live transcription"))
        precondition(changed.filter { PhraseList.key($0) == "opentorvane" }.count == 1)
        precondition(!changed.contains("!!!"))
        precondition(changed.filter { $0 == "Show current words" }.count == 1)
        let expanded = RecognitionWordHints.phrases(configuration: PhraseConfiguration(rows: edited),
            enabledSlots: [.showTranscriptionPhrase], speakerPrefixes: ["Switch audio", "Switch output"],
            customPhrases: [["Open Torvane", "Find Torvane", "Reserved"], ["Reserved", "Launch Torvane"]],
            notificationPhrases: ["Reply"], includeOtherPhrases: true, reserved: { $0 == "Reserved" })
        precondition(expanded == ["Show current words", "Switch audio", "Open Torvane", "Reply",
                                  "Show live transcription", "Switch output", "Find Torvane", "Launch Torvane"])
        precondition(stock.rows == rows, "Hint derivation must not change command settings")
        precondition(hints(PhraseConfiguration(rows: [:]), enabled: [], speaker: nil).isEmpty)
        print("Recognition word hints: canonical ownership, enabled state, changes, deduplication and optional command variations passed")
    }
}
