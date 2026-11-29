// Production streaming matcher: arbitrary durations, legacy ownership and no live seek. — GPT-6.1 Sol
import Foundation

@main enum RewindCommandTests {
    static func main() {
        var checks = 0
        func check(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        let all = Dictionary(uniqueKeysWithValues: VideoCommand.allCases.map {
            ($0, [PhrasePattern(slot: $0.slot, text: $0.slot.defaultText, similar: true, dictionaries: .init())])
        })
        func initial(_ text: String) -> VideoPhraseDetectors {
            var value = VideoPhraseDetectors(); value.audio(level: 0.2, seconds: 0.1)
            value.update(text, at: 1); return value
        }
        func argument(_ text: String) -> RewindDuration.Argument? {
            let words = PhraseMatcher.words(text), pattern = all[.rewind]![0]
            guard let range = pattern.matches(in: words).first else { return nil }
            return pattern.rewindArgument(in: words, range: range.start..<range.end)
        }
        for value in 1...3600 {
            let text = "Rewind video by \(value) seconds"
            var detector = initial(text)
            let matched = detector.poll(at: 1, aliases: all, directOnly: true)
            check(matched.count == 1, "Every supported numeric duration has exactly one owner: \(value)")
            check(argument(text) == .seconds(value, end: 5, hasUnit: true), "Argument retained: \(value)")
            check(detector.poll(at: 2, aliases: all, directOnly: true).isEmpty, "No repeated seek from identical recognition")
        }
        for (spoken, value) in [("one", 1), ("thirty two", 32), ("ninety nine", 99), ("one hundred", 100),
            ("one hundred and five", 105), ("two hundred and five", 205), ("nine hundred ninety nine", 999), ("one thousand", 1000),
            ("two thousand and thirty", 2030), ("three thousand six hundred", 3600)] {
            if case .seconds(let actual, _, true) = argument("Rewind video \(spoken) seconds") {
                check(actual == value, "Spoken duration: \(spoken)")
            } else { preconditionFailure("Spoken duration absent: \(spoken)") }
        }
        var streaming = initial("Rewind video")
        check(streaming.poll(at: 1, aliases: all, directOnly: true).isEmpty, "Partial prefix cannot seek the default before the argument")
        streaming.update("Rewind video thirty", at: 2)
        check(streaming.poll(at: 2, aliases: all, directOnly: true).isEmpty, "Partial number can still extend")
        streaming.update("Rewind video thirty two seconds", at: 3)
        check(streaming.poll(at: 3, aliases: all, directOnly: true).map(\.command) == [.rewind], "Complete unit is immediate, with no added timer")
        streaming.update("Rewind video thirty three seconds", at: 4)
        check(streaming.poll(at: 4, aliases: all, directOnly: true).isEmpty, "Revised duration cannot seek again")
        var bare = initial("Rewind video")
        check(bare.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true).map(\.command) == [.rewind], "Final bare phrase retains the saved default")
        var now = initial("Rewind video now")
        check(now.poll(at: 1, aliases: all, directOnly: true).map(\.command) == [.rewind], "Explicit now completes the saved amount without a finalization wait")
        var unitless = initial("Rewind video 32")
        check(unitless.poll(at: 1, aliases: all, directOnly: true).isEmpty, "Unitless number remains pending")
        check(unitless.poll(at: 2, aliases: all, directOnly: true, utteranceEnded: true).map(\.command) == [.rewind], "Final unitless seconds work")
        for (text, command) in [("Rewind video five seconds", VideoCommand.rewindFive), ("Rewind video ten seconds", .rewindTen)] {
            var fixed = initial(text)
            check(fixed.poll(at: 1, aliases: all, directOnly: true).map(\.command) == [command], "Exact legacy owner and cue stay unique")
        }
        for text in ["Rewind video zero seconds", "Rewind video 3601 seconds", "Rewind video four thousand seconds",
            "Rewind video 999999999999999999999999999999 seconds", "Rewind video -30 seconds", "Rewind video −30 seconds",
            "Rewind video +30 seconds", "Rewind video -5 seconds", "Rewind video -10 seconds", "Rewind video -thirty seconds",
            "Rewind video 3.5 seconds", "Rewind video thirty point five seconds",
            "Rewind video 30 minutes", "Rewind video 30 percent", "Rewind video by", "Rewind video minus five seconds",
            "Don't rewind video thirty seconds", "I said rewind video thirty seconds", "Add rewind video thirty seconds",
            "Rewind video thirty seconds tomorrow", "Rewind video thirty seconds when I ask", "Rewind video thirty bananas"] {
            var detector = initial(text)
            check(detector.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "Invalid/mention does not seek: \(text)")
        }
        let custom = PhrasePattern(slot: .rewindVideoPhrase, text: "Back up clip", similar: false, dictionaries: .init())
        var edited = initial("Back up clip forty seconds")
        check(edited.poll(at: 1, aliases: [.rewind: [custom]], directOnly: true).map(\.command) == [.rewind], "Saved custom main phrase accepts the argument")
        let guarded = all[.rewind]![0].reservingCustomRewinds(["Rewind video thirty seconds", "Rewind video forty seconds and snapshot"])
        var owned = initial("Rewind video thirty seconds")
        check(owned.poll(at: 1, aliases: [.rewind: [guarded]], directOnly: true, utteranceEnded: true).isEmpty, "An exact saved custom command keeps ownership")
        var continuation = initial("Rewind video forty seconds")
        check(continuation.poll(at: 1, aliases: [.rewind: [guarded]], directOnly: true).isEmpty, "A longer saved custom command can still complete")
        continuation.update("Rewind video forty seconds and snapshot", at: 2)
        check(continuation.poll(at: 2, aliases: [.rewind: [guarded]], directOnly: true, utteranceEnded: true).isEmpty, "A complete saved custom command never also seeks")
        var requested = initial("Rewind video forty seconds")
        check(requested.poll(at: 1, aliases: [.rewind: [guarded]], directOnly: true, utteranceEnded: true).map(\.command) == [.rewind], "A final shorter built-in remains available")
        var unrelated = initial("Rewind video forty one seconds")
        check(unrelated.poll(at: 1, aliases: [.rewind: [guarded]], directOnly: true).map(\.command) == [.rewind], "Other values keep immediate complete-unit dispatch")
        var repeats = initial("Rewind video thirty seconds three times")
        let commands = repeats.poll(at: 1, aliases: all, directOnly: true)
        check(commands.count == 1 && commands[0].range == 0..<4, "Duration is inside the receipt, repeat suffix outside")
        check(CommandRepetition.count(in: PhraseMatcher.words("Rewind video thirty seconds three times"), after: commands[0].range.upperBound) == .value(3, words: 2), "Explicit repeat stays a total, not a duration")
        var ended = initial("Rewind video thirty seconds. Bye Chat.")
        ended.cancelPending(aliases: all, endPatterns: [.init(slot: .sleepPhrase, text: "Bye Chat", similar: true, dictionaries: .init())])
        check(ended.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "End still cancels a pending rewind")
        print("Passed \(checks) rewind duration/occurrence checks; no live browser or audio")
    }
}
