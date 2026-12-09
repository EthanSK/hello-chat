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
        // Modelled word spans reproduce a command surrounded by continuous media;
        // these are synthetic timing fixtures, not recovered speaker attribution. — GPT-6.1 Sol
        let surrounded = "numbers are different rewind video twenty narration continues"
        let surroundedWords = PhraseMatcher.words(surrounded)
        let surroundedTimes = surroundedWords.enumerated().map { index, word in
            let shift = (index >= 3 ? 0.5 : 0) + (index >= 6 ? 0.5 : 0)
            return (word: word, start: Double(index) * 0.1 + shift, end: Double(index) * 0.1 + shift + 0.08)
        }
        var bounded = VideoPhraseDetectors(); bounded.audio(level: 0.2, seconds: 0.1)
        bounded.update(surrounded, at: 1, timings: surroundedTimes)
        let boundedCommands = bounded.poll(at: 1, aliases: all, directOnly: true)
        check(boundedCommands.map(\.command) == [.rewind] && boundedCommands.first?.range == 3..<6,
              "A real word-time boundary closes twenty seconds without whole-room silence")
        check(bounded.poll(at: 2, aliases: all, directOnly: true).isEmpty, "The acoustic boundary never replays the relative seek")
        for (text, expected) in [
            ("Rewind video twenty one narration continues", Optional(21)),
            ("Rewind video twenty minutes narration continues", nil),
            // LITERAL POLICY (6 December 2026): quotation and negation no longer refuse; the same real
            // word-time boundary closes the amount as in the surrounded case above. — Claude Opus 5.5
            ("I said rewind video twenty narration continues", Optional(20)),
            ("Do not rewind video twenty narration continues", Optional(20)),
            // LITERAL POLICY (R11, Astra r9 rewind disposition): the real word gap or the unit closes
            // the amount; a later “tomorrow” is no deferred-intent veto and stays outside it.
            ("Rewind video twenty tomorrow", Optional(20)),
            ("Rewind video twenty seconds tomorrow", Optional(20)) ] {
            let words = PhraseMatcher.words(text)
            let rewind = words.firstIndex(of: "rewind")!
            let number = rewind + 2
            let times = words.enumerated().map { index, word in
                let shift = (index >= rewind ? 0.5 : 0) + (index > number ? Double(index - number) * 0.5 : 0)
                return (word: word, start: Double(index) * 0.1 + shift, end: Double(index) * 0.1 + shift + 0.08)
            }
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1, timings: times)
            let commands = detector.poll(at: 1, aliases: all, directOnly: true)
            if let expected, let command = commands.first,
               case .seconds(let seconds, _, _) = all[.rewind]![0].rewindArgument(in: words, range: command.range) {
                check(commands.count == 1 && seconds == expected, "A number continuation remains one complete duration")
                // R11: the exact amount and highlight words, and no replay on unchanged partial or final frames.
                let suffixRanges: [String: Range<Int>] = ["Rewind video twenty tomorrow": 0..<3, "Rewind video twenty seconds tomorrow": 0..<4]
                if let range = suffixRanges[text] {
                    check(command.range == range, "LITERAL: the amount excludes the later word: \(text) \(command.range)")
                    check(detector.poll(at: 2, aliases: all, directOnly: true).isEmpty, "LITERAL: no partial replay: \(text)")
                    check(detector.poll(at: 3, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "LITERAL: no final replay: \(text)")
                }
            } else {
                check(expected == nil && commands.isEmpty, "Acoustic boundaries preserve units, quotations and negation: \(text)")
            }
        }
        var logged = initial("Rewind video twenty")
        var waitingDecisions: [String] = []
        for moment in 1...20 { _ = logged.poll(at: Double(moment), aliases: all, directOnly: true,
            onDecision: { _, decision in waitingDecisions.append(decision) }) }
        check(waitingDecisions == ["waiting_for_pause"], "One unchanged pending decision is logged once, not on every audio frame")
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
            "Rewind video thirty bananas"] {
            var detector = initial(text)
            check(detector.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "Invalid amount does not seek: \(text)")
        }
        // LITERAL POLICY (R11, Astra r9 rewind disposition): the unit closes a well-formed amount;
        // later words are no deferred-intent veto. One 30 s request at words 0..<4, once.
        for text in ["Rewind video thirty seconds tomorrow", "Rewind video thirty seconds when I ask"] {
            var detector = initial(text)
            let accepted = detector.poll(at: 1, aliases: all, directOnly: true)
            check(accepted.map(\.command) == [.rewind] && accepted.first?.range == 0..<4, "LITERAL: one 30 s request: \(text)")
            check(argument(text) == .seconds(30, end: 4, hasUnit: true), "LITERAL: the amount is exactly thirty seconds: \(text)")
            check(detector.poll(at: 2, aliases: all, directOnly: true).isEmpty, "LITERAL: no partial replay: \(text)")
            check(detector.poll(at: 3, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "LITERAL: no final replay: \(text)")
        }
        // LITERAL POLICY: a negated, quoted or embedded complete request now seeks once. — Claude Opus 5.5
        for (text, range) in [("Don't rewind video thirty seconds", 2..<6), ("I said rewind video thirty seconds", 2..<6),
                              ("Add rewind video thirty seconds", 1..<5)] {
            var detector = initial(text)
            let accepted = detector.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true)
            check(accepted.map(\.command) == [.rewind] && accepted.first?.range == range, "LITERAL: a complete rewind seeks: \(text)")
            check(detector.poll(at: 2, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "LITERAL: once: \(text)")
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
        let timedRewind = all[.rewind]![0]
        for phrase in ["rewind video by thirty seconds", "rewind video by twenty five seconds three times"] {
            let words = PhraseMatcher.words(phrase)
            for split in 2..<(words.firstIndex(of: "seconds")! + 1) {
                for gap in [1.0, 1.5, 2.0, 2.1, 3.0] {
                    var previousEnd = 0.0
                    let timings: [SpeechOccurrenceTimings.Span] = words.enumerated().map { position, word in
                        let start = previousEnd + (position == split ? gap : 0.1)
                        previousEnd = start + 0.1
                        return (word, start, previousEnd)
                    }
                    let range = timedRewind.matches(in: words, timings: timings).first
                    check(range?.end == (gap <= 2 ? words.firstIndex(of: "seconds")! + 1 : nil),
                          "The full explicit duration uses the actual gap and excludes the count: \(phrase), split=\(split), gap=\(gap)")
                }
            }
        }
        // REGRESSION RW-N7: a complete rewind beside a still-pending sibling must run once, the
        // pending sibling once at its own completion, and a bare start restated at once by the same
        // command never seeks the saved default. Exact ordered results per poll; 50 unchanged
        // frames; missing, measured and arrival-estimate timings, including a change of provenance
        // between polls. Found by GPT-6.2 Astra; implemented by Claude Opus 5.5. — Claude Opus 5.5
        typealias Spans = [(word: String, start: Double, end: Double)]
        func measured(_ text: String) -> Spans {
            PhraseMatcher.words(text).enumerated().map { (word: $0.element, start: 1 + Double($0.offset) * 0.2, end: 1.15 + Double($0.offset) * 0.2) }
        }
        func estimated(_ text: String) -> Spans { PhraseMatcher.words(text).map { (word: $0, start: 5, end: 5) } }
        func ranges(_ commands: [(command: VideoCommand, range: Range<Int>)]) -> [Range<Int>] {
            check(commands.allSatisfy { $0.command == .rewind }, "RW-N7 only the rewind owner: \(commands)")
            return commands.map(\.range)
        }
        for (text, first, final) in [
            ("Rewind video thirty seconds rewind video", [0..<4], [4..<6]),
            // R11 (Astra r9 rewind disposition): “for me” leaves a bare start with no committed
            // endpoint and no validated command before the next rewind, so it is an uncommitted
            // restart under the literal policy: only the later 4..<8, once, and an empty final. A
            // genuinely closed first request is covered separately below.
            ("Rewind video for me. Rewind video thirty seconds", [4..<8], []),
            ("Rewind video. Rewind video thirty seconds", [2..<6], []),
            ("Rewind video rewind video thirty seconds", [2..<6], []),
            ("Rewind video, sorry, rewind video thirty seconds", [3..<7], []),
            ("Rewind video uh rewind video thirty seconds", [3..<7], []),
            ("Rewind video rewind video rewind video twenty seconds", [4..<8], []),
            ("Rewind video. Rewind video.", [], [2..<4]),
            // LITERAL: the bare start is replaced by the complete request after it (restart by evidence).
            ("I said rewind video rewind video thirty seconds", [4..<8], []),
            ("Don't rewind video rewind video thirty seconds", [4..<8], []),
            ("I said rewind video. Rewind video thirty seconds", [4..<8], []) ] {
            let kinds: [(String, Spans?)] = [("missing", nil), ("measured", measured(text)), ("estimated", estimated(text))]
            for (before, firstTimings) in kinds {
                for (after, laterTimings) in kinds {
                    var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
                    detector.update(text, at: 1, timings: firstTimings)
                    check(ranges(detector.poll(at: 1, aliases: all, directOnly: true)) == first,
                          "RW-N7 first poll runs exactly the complete request: \(text) \(before)")
                    // Arrival estimates never replace native spans for unchanged words in
                    // SpeechTimingTracker, so that one direction is not a real transition.
                    if before == "measured" && after == "estimated" { continue }
                    detector.update(text, at: 2, timings: laterTimings)
                    var repeated = 0
                    for frame in 2...51 { repeated += detector.poll(at: Double(frame), aliases: all, directOnly: true).count }
                    check(repeated == 0, "RW-N7 no re-admission while a sibling waits: \(text) \(before)→\(after) repeats=\(repeated)")
                    check(ranges(detector.poll(at: 52, aliases: all, directOnly: true, utteranceEnded: true)) == final,
                          "RW-N7 the final runs only the genuinely pending sibling: \(text) \(before)→\(after)")
                    check(detector.poll(at: 53, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "RW-N7 nothing replays after the final")
                }
            }
        }
        for timed in [false, true] {
            // The pending sibling extends into its own request, and a genuinely new later request still runs.
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
            var results: [[Range<Int>]] = []
            for (moment, text) in ["Rewind video thirty seconds rewind video", "Rewind video thirty seconds rewind video twenty",
                                   "Rewind video thirty seconds rewind video forty seconds",
                                   "Rewind video thirty seconds rewind video forty seconds rewind video twelve seconds"].enumerated() {
                detector.update(text, at: Double(moment + 1), timings: timed ? measured(text) : nil)
                results.append(ranges(detector.poll(at: Double(moment + 1), aliases: all, directOnly: true)))
                for frame in 0..<20 { check(detector.poll(at: Double(moment + 1) + Double(frame) * 0.01, aliases: all, directOnly: true).isEmpty, "RW-N7 no frame replay") }
            }
            check(results == [[0..<4], [], [4..<8], [8..<12]], "RW-N7 extension and later new request, timed=\(timed): \(results)")
            check(detector.poll(at: 9, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "RW-N7 the final adds nothing")
        }
        do {
            // Cropping earlier words keeps measured identity: the pending sibling completes once.
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
            let text = "Rewind video thirty seconds rewind video", spans = measured(text)
            detector.update(text, at: 1, timings: spans)
            check(ranges(detector.poll(at: 1, aliases: all, directOnly: true)) == [0..<4], "RW-N7 crop: first request")
            let cropped = Array(spans.dropFirst(4))
            detector.update("rewind video", at: 2, timings: cropped)
            check(detector.poll(at: 2, aliases: all, directOnly: true).isEmpty, "RW-N7 crop: no replay")
            detector.update("rewind video forty seconds", at: 3, timings: cropped + [(word: "forty", start: 2.4, end: 2.55), (word: "seconds", start: 2.6, end: 2.75)])
            check(ranges(detector.poll(at: 3, aliases: all, directOnly: true)) == [0..<4], "RW-N7 crop: the pending sibling completes once")
            for frame in 4...20 { check(detector.poll(at: Double(frame), aliases: all, directOnly: true).isEmpty, "RW-N7 crop: no replay") }
        }
        // R11 (Astra r9 rewind disposition): an independent pending bare rewind needs positive
        // evidence. Synthetic text and clocks; no player. UNRUN. — Claude Opus 5.5
        let provenance: (String) -> [(String, Spans?)] = { [("missing", nil), ("measured", measured($0)), ("estimated", estimated($0))] }
        do {
            // A validated middle Play (DirectCommandSequence.after) keeps the first bare request
            // genuinely pending: Play and the explicit 4..<8 on the first poll, in word order, then
            // the saved amount at 0..<2 on the first final only.
            let text = "Rewind video play video rewind video thirty seconds"
            for (before, firstTimings) in provenance(text) {
                for (after, laterTimings) in provenance(text) {
                    var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
                    detector.update(text, at: 1, timings: firstTimings)
                    let first = detector.poll(at: 1, aliases: all, directOnly: true)
                    check(first.map(\.command) == [.play, .rewind] && first.map(\.range) == [2..<4, 4..<8],
                          "Play boundary first poll: \(before) \(first)")
                    if before == "measured" && after == "estimated" { continue }
                    detector.update(text, at: 2, timings: laterTimings)
                    var repeated = 0
                    for frame in 2...51 { repeated += detector.poll(at: Double(frame), aliases: all, directOnly: true).count }
                    check(repeated == 0, "Play boundary: no earlier receipt relaunches: \(before)→\(after) repeats=\(repeated)")
                    let final = detector.poll(at: 52, aliases: all, directOnly: true, utteranceEnded: true)
                    check(final.map(\.command) == [.rewind] && final.map(\.range) == [0..<2],
                          "Play boundary: the genuinely pending saved amount runs on the first final only: \(before)→\(after) \(final)")
                    check(detector.poll(at: 53, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "Play boundary: no second final seek")
                }
            }
        }
        do {
            // A first request finalized on its own is positive evidence of an independent request:
            // the saved amount once, then one 30 s, across timing provenance changes and a crop.
            let opening = "Rewind video for me.", full = "Rewind video for me. Rewind video thirty seconds"
            // Arrival estimates give the extension's new words their own later arrival point.
            let arrivals: Spans = PhraseMatcher.words(full).enumerated().map { index, word in
                (word: word, start: index < 4 ? 5 : 6, end: index < 4 ? 5 : 6)
            }
            let later: [(String, Spans?)] = [("missing", nil), ("measured", measured(full)), ("estimated", arrivals)]
            for (before, firstTimings) in provenance(opening) {
                for (after, laterTimings) in later {
                    if before == "measured" && after == "estimated" { continue }
                    var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
                    detector.update(opening, at: 1, timings: firstTimings)
                    check(ranges(detector.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true)) == [0..<2],
                          "Finalized first: the saved amount once: \(before)")
                    detector.update(full, at: 2, timings: laterTimings)
                    check(ranges(detector.poll(at: 2, aliases: all, directOnly: true)) == [4..<8], "Finalized first: then one 30 s: \(before)→\(after)")
                    var repeated = 0
                    for frame in 3...52 { repeated += detector.poll(at: Double(frame), aliases: all, directOnly: true).count }
                    check(repeated == 0, "Finalized first: no replay: \(before)→\(after)")
                    check(detector.poll(at: 53, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "Finalized first: nothing more at the final")
                }
            }
            var cropped = VideoPhraseDetectors(); cropped.audio(level: 0.2, seconds: 0.1)
            let spans = measured(full)
            cropped.update(opening, at: 1, timings: Array(spans.prefix(4)))
            check(ranges(cropped.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true)) == [0..<2], "Finalized first, crop: saved amount")
            cropped.update("rewind video thirty seconds", at: 2, timings: Array(spans.dropFirst(4)))
            check(ranges(cropped.poll(at: 2, aliases: all, directOnly: true)) == [0..<4], "Finalized first, crop: one 30 s")
            for frame in 3...20 { check(cropped.poll(at: Double(frame), aliases: all, directOnly: true).isEmpty, "Finalized first, crop: no replay") }
        }
        // “now” closes the bare request at its own boundary before a validated next command, so
        // one batched frame and the split delivery give the same ordered result.
        for timed in [false, true] {
            let text = "Rewind video now rewind video thirty seconds", opening = "Rewind video now"
            func label(_ commands: [(command: VideoCommand, range: Range<Int>)], in words: [String]) -> [String] {
                ranges(commands).map { range in
                    guard case .seconds(let value, _, _) = all[.rewind]![0].rewindArgument(in: words, range: range) else { return "rewind(saved)" }
                    return "rewind(\(value))"
                }
            }
            var batched = VideoPhraseDetectors(); batched.audio(level: 0.2, seconds: 0.1)
            batched.update(text, at: 1, timings: timed ? measured(text) : nil)
            let together = label(batched.poll(at: 1, aliases: all, directOnly: true), in: PhraseMatcher.words(text))
            var split = VideoPhraseDetectors(); split.audio(level: 0.2, seconds: 0.1)
            split.update(opening, at: 1, timings: timed ? Array(measured(text).prefix(3)) : nil)
            var apart = label(split.poll(at: 1, aliases: all, directOnly: true), in: PhraseMatcher.words(opening))
            split.update(text, at: 2, timings: timed ? measured(text) : nil)
            apart += label(split.poll(at: 2, aliases: all, directOnly: true), in: PhraseMatcher.words(text))
            check(together == ["rewind(saved)", "rewind(30)"] && apart == together, "Batched and split “now” agree, timed=\(timed): \(together) vs \(apart)")
            for detector in [batched, split] {
                var copy = detector, repeated = 0
                for frame in 3...52 { repeated += copy.poll(at: Double(frame), aliases: all, directOnly: true).count }
                repeated += copy.poll(at: 53, aliases: all, directOnly: true, utteranceEnded: true).count
                check(repeated == 0, "“now”: each request once, timed=\(timed)")
            }
        }
        // REGRESSION RW-NOW2 (R12; GPT-6.2 Astra r11 OI-186): a BARE second rewind after “now”. The
        // first, closed by “now”, seeks its saved amount once in every delivery; the second keeps
        // its own open argument and is judged on its own: saved at the final, or its later amount.
        // Formerly the batched frame consumed the first as an uncommitted restart. UNRUN.
        // — Claude Opus 5.5
        for timed in [false, true] {
            let opening = "Rewind video now"
            func label(_ commands: [(command: VideoCommand, range: Range<Int>)], in words: [String]) -> [String] {
                ranges(commands).map { range in
                    guard case .seconds(let value, _, _) = all[.rewind]![0].rewindArgument(in: words, range: range) else { return "rewind(saved)" }
                    return "rewind(\(value))"
                }
            }
            for (text, later, want) in [("Rewind video now rewind video", nil as String?, ["rewind(saved)", "rewind(saved)"]),
                                        ("Rewind video now rewind video", "Rewind video now rewind video thirty seconds", ["rewind(saved)", "rewind(30)"])] {
                let full = later ?? text
                func run(_ frames: [String]) -> [String] {
                    var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
                    var heard: [String] = []
                    for (index, frame) in frames.enumerated() {
                        let words = PhraseMatcher.words(frame)
                        detector.update(frame, at: Double(index + 1), timings: timed ? Array(measured(full).prefix(words.count)) : nil)
                        heard += label(detector.poll(at: Double(index + 1), aliases: all, directOnly: true), in: words)
                    }
                    let words = PhraseMatcher.words(frames.last!)
                    for frame in 10...12 { heard += label(detector.poll(at: Double(frame), aliases: all, directOnly: true), in: words) }
                    heard += label(detector.poll(at: 13, aliases: all, directOnly: true, utteranceEnded: true), in: words)
                    heard += label(detector.poll(at: 14, aliases: all, directOnly: true, utteranceEnded: true), in: words)
                    return heard
                }
                let whole = run([full]), incremental = run([opening, text] + (later.map { [$0] } ?? []))
                check(whole == want, "RW-NOW2 whole, timed=\(timed): \(full) → \(whole)")
                check(incremental == want, "RW-NOW2 incremental, timed=\(timed): \(full) → \(incremental)")
            }
        }
        // Exact ordered outcomes with each rewind's own parsed value, using GateModel's video
        // configuration (Pause/Play embedded) and a final frame. — Claude Opus 5.5
        func outcomes(_ text: String, final: Bool = true) -> [String] {
            let words = PhraseMatcher.words(text)
            var detector = initial(text)
            var result = detector.poll(at: 1, aliases: all, directOnly: true, embeddedCommands: [.pause, .play])
            if final { result += detector.poll(at: 2, aliases: all, directOnly: true, embeddedCommands: [.pause, .play], utteranceEnded: true) }
            var repeated = 0
            for frame in 3...52 { repeated += detector.poll(at: Double(frame), aliases: all, directOnly: true, embeddedCommands: [.pause, .play], utteranceEnded: final).count }
            check(repeated == 0, "Each closed occurrence runs once across 50 frames: \(text)")
            return result.sorted { $0.range.lowerBound < $1.range.lowerBound }.map { command in
                guard command.command == .rewind else { return command.command.rawValue }
                guard case .seconds(let value, _, _) = all[.rewind]![0].rewindArgument(in: words, range: command.range) else { return "rewind(saved)" }
                return "rewind(\(value))"
            }
        }
        // REGRESSION RW-02/RW-03: a validated following command closes a unitless amount at once
        // (no final needed); ordinary narration, units outside seconds and mentions never seek.
        for (text, expected) in [
            ("Rewind video twenty play video", ["rewind(20)", "play"]),
            ("Rewind video twenty and play video", ["rewind(20)", "play"]),
            ("Rewind video twenty please play video", ["rewind(20)", "play"]),
            ("Rewind video twenty five play video", ["rewind(25)", "play"]),
            ("Rewind video twenty. Rewind video twenty. Play video. Mute chat.", ["rewind(20)", "rewind(20)", "play"]),
            ("Rewind video twenty rewind video thirty seconds", ["rewind(20)", "rewind(30)"]),
            ("Rewind video twenty bananas play video", ["play"]),
            ("Rewind video twenty minutes play video", ["play"]),
            ("Rewind video twenty percent play video", ["play"]),
            // LITERAL POLICY (6 December 2026): the quoted or negated rewind now seeks too. — Claude Opus 5.5
            ("I said rewind video twenty play video", ["rewind(20)", "play"]),
            ("Don't rewind video twenty play video", ["rewind(20)", "play"]) ] {
            let actual = outcomes(text, final: false)
            check(actual == expected, "RW-02 next-command closure: \(text) → \(actual)")
        }
        // REGRESSION RW-06: introducer and compact recognizer forms keep the spoken amount.
        for (text, value) in [("Rewind video for twenty seconds", 20), ("Rewind video 20s", 20), ("Rewind video for 20s", 20),
                              ("Rewind video 45sec", 45), ("Rewind video by 20 secs", 20), ("Rewind video for thirty", 30),
                              ("Rewind video to twenty seconds", 20), ("Rewind video to twenty", 20)] {
            let parsed = argument(text)
            if case .seconds(value, _, _) = parsed { checks += 1 } else { preconditionFailure("RW-06 \(text) parsed as \(String(describing: parsed))") }
            check(outcomes(text) == ["rewind(\(value))"], "RW-06 exact final seek: \(text)")
        }
        check(argument("Rewind video for me") == .bare, "RW-06 an ordinary “for” keeps the bare phrase")
        check(outcomes("Rewind video for me") == ["rewind(saved)"], "RW-06 the bare request keeps the saved amount")
        for text in ["Rewind video to", "Rewind video to bananas", "Rewind video to zero", "Rewind video to 3601 seconds", "Rewind video to minus five"] {
            check(outcomes(text).isEmpty, "An incomplete or invalid to-amount never falls back to the saved distance: " + text)
        }
        // Include the actual shipped spelling dictionary for the article pair. The original
        // minimal `all` fixture intentionally has no dictionaries; it cannot prove alias parity.
        let rewindSlot = PhraseSlot.rewindVideoPhrase
        let configured = PhrasePattern(slot: rewindSlot, text: rewindSlot.defaultText, similar: true,
            dictionaries: PhraseDictionaries([PhraseList.key(rewindSlot.defaultText): rewindSlot.stockSpellings(for: rewindSlot.defaultText)]))
        var withStockSpellings = all; withStockSpellings[.rewind] = [configured]
        for text in ["Rewind video twenty seconds", "Rewind the video twenty seconds",
                     "Rewind video to twenty seconds", "Rewind the video to twenty seconds",
                     "Rewind video to twenty", "Rewind the video to twenty"] {
            var detector = initial(text)
            let commands = detector.poll(at: 1, aliases: withStockSpellings, directOnly: true, utteranceEnded: true)
            check(commands.count == 1 && commands[0].command == .rewind, "Configured article forms share one detector: " + text)
            if let command = commands.first,
               case .seconds(20, _, _) = configured.rewindArgument(in: PhraseMatcher.words(text), range: command.range) { checks += 1 }
            else { preconditionFailure("Configured article form lost its duration: " + text) }
            check(detector.poll(at: 2, aliases: withStockSpellings, directOnly: true, utteranceEnded: true).isEmpty,
                  "Article form cannot replay the same seek: " + text)
        }
        for text in ["Rewind video 20th", "Rewind video 3pm", "Rewind video 0s", "Rewind video 3601s", "Rewind video 20s minutes"] {
            check(outcomes(text).isEmpty, "RW-N1 compact invalid amount: \(text)")
        }
        // REGRESSION RW-N8: a numeric-looking amount is parsed whole or refused. It never seeks the
        // saved default or only its first value, and refusing it never blocks a later Play.
        for (text, expected) in [
            ("Rewind video a thousand", ["rewind(1000)"]), ("Rewind video a thousand seconds", ["rewind(1000)"]),
            ("Rewind video for a hundred", ["rewind(100)"]), ("Rewind video an hundred seconds", ["rewind(100)"]),
            ("Rewind video a hundred and five seconds", ["rewind(105)"]), ("Rewind video twenty-five seconds", ["rewind(25)"]),
            ("Rewind video 20s two times", ["rewind(20)"]), ("Rewind video a thousand play video", ["rewind(1000)", "play"]),
            ("Rewind video for minus five", []), ("Rewind video for minus five seconds", []), ("Rewind video for 20th", []),
            ("Rewind video 20s 30s", []), ("Rewind video -nineteen", []), ("Rewind video -nineteen seconds", []),
            ("Rewind video −eleven seconds", []), ("Rewind video - 5 seconds", []), ("Rewind video by -30 seconds", []),
            ("Rewind video twenty seconds 30s", []), ("Rewind video twenty seconds minus five", []),
            ("Rewind video for minus five. Play video.", ["play"]), ("Rewind video 20s 30s. Play video.", ["play"]) ] {
            let actual = outcomes(text)
            check(actual == expected, "RW-N8 whole or refused: \(text) → \(actual)")
        }
        // REGRESSION RW-N8 across a real word gap: “|” is a measured 1.5 s gap (inside the 2 s
        // phrase limit). The amount keeps a numeric-looking continuation and its introducer, so it
        // is parsed whole or refused; it never seeks the saved default. — Claude Opus 5.5
        for (marked, expected) in [
            ("Rewind video for | 20s", ["rewind(20)"]), ("Rewind video | for twenty seconds", ["rewind(20)"]),
            ("Rewind video by | 30 seconds", ["rewind(30)"]), ("Rewind video | 45sec", ["rewind(45)"]),
            ("Rewind video twenty | five seconds", ["rewind(25)"]),
            ("Rewind video for | 20th", []), ("Rewind video | 20s 30s", []), ("Rewind video for | minus five", []),
            ("Rewind video by | -30 seconds", []), ("Rewind video for | 3601s", []) ] {
            var clock = 1.0
            var spans: [(word: String, start: Double, end: Double)] = []
            for (index, part) in marked.components(separatedBy: "|").enumerated() {
                if index > 0 { clock += 1.5 }
                for word in PhraseMatcher.words(part) { spans.append((word, clock, clock + 0.15)); clock += 0.2 }
            }
            let text = marked.replacingOccurrences(of: " | ", with: " ")
            let words = PhraseMatcher.words(text)
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1, timings: spans)
            var result = detector.poll(at: 1, aliases: all, directOnly: true, embeddedCommands: [.pause, .play])
            result += detector.poll(at: 2, aliases: all, directOnly: true, embeddedCommands: [.pause, .play], utteranceEnded: true)
            let actual = result.map { command -> String in
                guard case .seconds(let value, _, _) = all[.rewind]![0].rewindArgument(in: words, range: command.range) else { return "\(command.command)(saved)" }
                return "\(command.command.rawValue)(\(value))"
            }
            check(actual == expected, "RW-N8 gap-split amount whole or refused: \(marked) → \(actual)")
        }
        // REGRESSION RW-04: decoded model progress, never capture or wall time, closes a
        // trailing amount after more than the 2 s phrase-gap limit; a word at exactly 2 s extends it.
        for (text, finalWords) in [("Rewind video twenty", 3), ("Rewind video", 2)] {
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1, at: 0)
            let words = PhraseMatcher.words(text)
            let spans = words.enumerated().map { (word: $0.element, start: 1 + Double($0.offset) * 0.3, end: 1.2 + Double($0.offset) * 0.3) }
            let last = spans.last!.end
            detector.update(text, at: 1, timings: spans)
            check(detector.poll(at: 1, aliases: all, directOnly: true).isEmpty, "RW-04 pending before decoded progress: \(text)")
            for progress in [0.5, 1.9, 2.0] {
                detector.audio(level: 0.2, seconds: 0.1, at: last + progress)
                check(detector.poll(at: 2, aliases: all, directOnly: true).isEmpty, "RW-04 still pending at \(progress) s: \(text)")
            }
            detector.audio(level: 0.2, seconds: 0.1, at: last + 2.05)
            let closed = detector.poll(at: 3, aliases: all, directOnly: true)
            check(closed.map(\.command) == [.rewind] && closed.first?.range == 0..<finalWords, "RW-04 decoded progress closes: \(text)")
            check(abs(detector.finalizationWait(.rewind, range: 0..<finalWords) - 2.05) < 1e-9, "RW-04 the measured wait is credited: \(text)")
            for frame in 1...20 {
                detector.audio(level: 0.2, seconds: 0.1, at: last + 2.05 + Double(frame) * 0.1)
                check(detector.poll(at: 3 + Double(frame), aliases: all, directOnly: true).isEmpty, "RW-04 no replay after closing: \(text)")
            }
        }
        do {
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1, at: 0)
            let spans = [(word: "rewind", start: 1.0, end: 1.2), (word: "video", start: 1.3, end: 1.5), (word: "twenty", start: 1.6, end: 1.8)]
            detector.update("Rewind video twenty", at: 1, timings: spans)
            detector.audio(level: 0.2, seconds: 0.1, at: 3.8)
            check(detector.poll(at: 2, aliases: all, directOnly: true).isEmpty, "RW-04 exactly 2 s keeps the amount open")
            detector.update("Rewind video twenty five", at: 2, timings: spans + [(word: "five", start: 3.8, end: 4.0)])
            let extended = detector.poll(at: 2, aliases: all, directOnly: true)
            check(extended.isEmpty, "RW-04 a later number word still extends the pending amount")
            detector.audio(level: 0.2, seconds: 0.1, at: 6.1)
            let closed = detector.poll(at: 3, aliases: all, directOnly: true)
            let words = PhraseMatcher.words("Rewind video twenty five")
            if let range = closed.first?.range, case .seconds(25, _, _) = all[.rewind]![0].rewindArgument(in: words, range: range) {
                check(closed.count == 1, "RW-04 one seek of the revised amount")
            } else { preconditionFailure("RW-04 revised amount: \(closed)") }
            var untimed = initial("Rewind video twenty"); untimed.audio(level: 0.2, seconds: 0.1, at: 99)
            check(untimed.poll(at: 4, aliases: all, directOnly: true).isEmpty, "RW-04 untimed words never close from decoded progress")
        }
        // REGRESSION RW-04 credit: the detector's decoded time and word spans share the command
        // clock, which subtracts a rollover credit; the physical clock only proves measurement.
        // Credit is the progress during which the unresolved amount was actually held. — Claude Opus 5.5
        func held(_ text: String, credit: Double = 0, firstAt: Double, closeAt: Double?, ended: Bool = false) -> (commands: [(command: VideoCommand, range: Range<Int>)], wait: Double) {
            let words = PhraseMatcher.words(text)
            let physical = words.enumerated().map { (word: $0.element, start: 10 + Double($0.offset) * 0.3, end: 10.2 + Double($0.offset) * 0.3) }
            let command = physical.map { (word: $0.word, start: $0.start - credit, end: $0.end - credit) }
            let last = command.last!.end
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1, at: last + firstAt)
            detector.update(text, at: 1, timings: command, occurrenceTimings: SpeechOccurrenceTimings(spans: physical))
            var commands = detector.poll(at: 1, aliases: all, directOnly: true)
            if let closeAt, commands.isEmpty {
                detector.audio(level: 0.2, seconds: 0.1, at: last + closeAt)
                commands = detector.poll(at: 2, aliases: all, directOnly: true, utteranceEnded: ended)
            }
            let wait = commands.first.map { detector.finalizationWait($0.command, range: $0.range) } ?? -1
            return (commands, wait)
        }
        for credit in [0.0, 1.5] {
            let closed = held("Rewind video twenty", credit: credit, firstAt: 0.2, closeAt: 2.05)
            check(closed.commands.map(\.range) == [0..<3] && abs(closed.wait - 1.85) < 1e-9,
                  "RW-04 rollover credit \(credit): 2.05 s progress closes; the 1.85 s held is credited (\(closed.wait))")
            check(held("Rewind video twenty", credit: credit, firstAt: 0.2, closeAt: 2.0).commands.isEmpty, "RW-04 exactly 2 s stays open at credit \(credit)")
        }
        let lateFirst = held("Rewind video twenty", firstAt: 2.5, closeAt: nil)
        check(lateFirst.commands.map(\.range) == [0..<3] && lateFirst.wait == 0, "RW-04 a late first hypothesis closes with zero credit")
        let partly = held("Rewind video twenty", firstAt: 1.5, closeAt: 2.05)
        check(partly.commands.map(\.range) == [0..<3] && abs(partly.wait - 0.55) < 1e-9, "RW-04 only the held part is credited (\(partly.wait))")
        let lateFinal = held("Rewind video twenty", firstAt: 0.2, closeAt: 1.0, ended: true)
        check(lateFinal.commands.map(\.range) == [0..<3] && lateFinal.wait == 0, "RW-04 a final keeps its own finalization owner, no extra credit")
        for (text, command) in [("Rewind video five seconds", VideoCommand.rewindFive), ("Rewind video ten seconds", .rewindTen),
                                ("Rewind video thirty seconds", .rewind), ("Pause video", .pause), ("Play video", .play)] {
            for firstAt in [0.2, 2.5, 4.0] {
                let result = held(text, firstAt: firstAt, closeAt: nil)
                check(result.commands.map(\.command) == [command] && result.wait == 0, "RW-04 \(text) at \(firstAt) s keeps zero credit")
            }
        }
        do {
            // A stalled decoder never closes the amount; a superseded context forgets the hold.
            let spans = [(word: "rewind", start: 1.0, end: 1.2), (word: "video", start: 1.3, end: 1.5), (word: "twenty", start: 1.6, end: 1.8)]
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1, at: 2.0)
            detector.update("Rewind video twenty", at: 1, timings: spans)
            for frame in 0..<50 {
                detector.audio(level: 0.2, seconds: 0.1, at: 2.8)
                check(detector.poll(at: 1 + Double(frame), aliases: all, directOnly: true).isEmpty, "RW-04 stalled decoded progress stays pending")
            }
            detector.reset(); detector.audio(level: 0.2, seconds: 0.1, at: 4.5)
            detector.update("Rewind video twenty", at: 60, timings: spans)
            let fresh = detector.poll(at: 60, aliases: all, directOnly: true)
            check(fresh.map(\.range) == [0..<3] && detector.finalizationWait(.rewind, range: 0..<3) == 0,
                  "RW-04 a superseded context keeps no credit from its earlier hold")
        }
        var ended = initial("Rewind video thirty seconds. Bye Chat.")
        ended.cancelPending(aliases: all, endPatterns: [.init(slot: .sleepPhrase, text: "Bye Chat", similar: true, dictionaries: .init())])
        check(ended.poll(at: 1, aliases: all, directOnly: true, utteranceEnded: true).isEmpty, "End still cancels a pending rewind")
        // REGRESSION RW-N7 held-then-End: the bare rewind is first HELD by a waiting poll, then End
        // arrives and GateModel's End branch withdraws every video detector's earlier occurrences.
        // No unchanged or final frame may seek the withdrawn request; a truly later request still
        // runs once. Missing, measured and native zero-length point timings. — Claude Opus 5.5
        let endPattern = PhrasePattern(slot: .sleepPhrase, text: "Bye Chat", similar: true, dictionaries: .init())
        func nativePoints(_ text: String) -> (spans: Spans, clock: SpeechOccurrenceTimings) {
            let spans = PhraseMatcher.words(text).enumerated().map { (word: $0.element, start: 1 + Double($0.offset) * 0.2, end: 1 + Double($0.offset) * 0.2) }
            return (spans, SpeechOccurrenceTimings(spans: spans, nativePoints: Set(spans.indices)))
        }
        for timing in ["missing", "measured", "native points"] {
            func feed(_ detector: inout VideoPhraseDetectors, _ text: String, at time: Double) {
                switch timing {
                case "measured": detector.update(text, at: time, timings: measured(text))
                case "native points": let points = nativePoints(text); detector.update(text, at: time, timings: points.spans, occurrenceTimings: points.clock)
                default: detector.update(text, at: time)
                }
            }
            var held = VideoPhraseDetectors(); held.audio(level: 0.2, seconds: 0.1)
            feed(&held, "Rewind video", at: 1)
            check(held.poll(at: 1, aliases: all, directOnly: true, embeddedCommands: [.pause, .play]).isEmpty, "RW-N7 held: the bare rewind waits (\(timing))")
            feed(&held, "Rewind video. Bye Chat.", at: 2)
            held.cancelPending(aliases: all, endPatterns: [endPattern])
            var withdrawn = 0
            for frame in 2...51 { withdrawn += held.poll(at: Double(frame), aliases: all, directOnly: true, embeddedCommands: [.pause, .play]).count }
            withdrawn += held.poll(at: 52, aliases: all, directOnly: true, embeddedCommands: [.pause, .play], utteranceEnded: true).count
            check(withdrawn == 0, "RW-N7 held-then-End never seeks the withdrawn request (\(timing)): \(withdrawn)")
            feed(&held, "Rewind video. Bye Chat. Rewind video twenty seconds", at: 53)
            check(ranges(held.poll(at: 53, aliases: all, directOnly: true, embeddedCommands: [.pause, .play])) == [4..<8],
                  "RW-N7 a request after End still runs once (\(timing))")
            for frame in 54...70 { check(held.poll(at: Double(frame), aliases: all, directOnly: true, embeddedCommands: [.pause, .play], utteranceEnded: true).isEmpty, "RW-N7 no replay after End (\(timing))") }
        }
        do {
            // Explicitly supplied native zero-length points are measured identities, unlike arrival estimates.
            let text = "Rewind video thirty seconds rewind video", points = nativePoints(text)
            var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1, timings: points.spans, occurrenceTimings: points.clock)
            check(ranges(detector.poll(at: 1, aliases: all, directOnly: true)) == [0..<4], "RW-N7 native points: the complete request runs")
            var repeated = 0
            for frame in 2...51 { repeated += detector.poll(at: Double(frame), aliases: all, directOnly: true).count }
            check(repeated == 0, "RW-N7 native points: no replay while the sibling waits")
            check(ranges(detector.poll(at: 52, aliases: all, directOnly: true, utteranceEnded: true)) == [4..<6], "RW-N7 native points: the sibling completes once")
        }
        print("Passed \(checks) rewind duration/occurrence checks; no live browser or audio")
    }
}
