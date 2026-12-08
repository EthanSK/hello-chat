// Ethan’s “Well, zoom in” was heard and rejected. Exercise the real direct-command
// sequence and repeat scheduler together, with no keys, live speech or app actions.
import Foundation

@main enum ZoomRepeatTests {
    enum Direction: CaseIterable { case inward, outward }
    @MainActor static func main() {
        let rows: [Direction: PhrasePattern] = [
            .inward: .init(slot: .zoomInPhrase, text: "Zoom in", similar: true, dictionaries: .init()),
            .outward: .init(slot: .zoomOutPhrase, text: "Zoom out", similar: true, dictionaries: .init())]
        let patterns = PhraseSlot.allCases.map { PhrasePattern(slot: $0, text: $0.defaultText, similar: true, dictionaries: .init()) }
        var checks = 0, failures = 0
        // OI-178/OI-186 (Percentage Zoom): the harness mirrors GateModel.requestZoom. A percentage
        // after the phrase (ZoomPercent, read by the scheduler's own boundary) goes to the
        // percentage owner and is recorded in `percents`, never as steps; “N times” stays a
        // repeat. `outcome` is the root's final published scheduler outcome. — Claude Opus 5.5
        func check(_ raw: String, _ inward: Int, _ outward: Int = 0, revise: Bool = false, first: String = "Zoom in",
                   percents expectedPercents: [Int] = [], outcome expectedOutcome: RepeatedCommands.Outcome? = nil) {
            var detectors = CommandPhraseDetectors<Direction>()
            detectors.audio(level: 0.2, seconds: 0.1)
            let engine = RepeatedCommands()
            var effects: [Direction] = []
            var percents: [Int] = []
            var outcome: RepeatedCommands.Outcome?
            engine.onProgress = { if let value = $0.outcome { outcome = value } }
            // The zoom owner's native route (GateModel.reviseZoom): an amount or invalid number
            // heard after a sent step stops the root as unknown; a count keeps native rules.
            engine.argumentOwner = { _, spoken in
                switch spoken {
                case .percent, .invalid: return .stop
                case .bare, .times: return .declined
                }
            }
            for frame in revise ? [first, raw] : [raw] {
                let text = frame.replacingOccurrences(of: " | ", with: " ")
                let tokens = CommandRepetition.tokens(text)
                let parts = frame.components(separatedBy: " | ")
                let gap = parts.count == 2 ? PhraseMatcher.words(parts[0]).count : Int.max
                let root = tokens.words.firstIndex(of: "zoom") ?? 0
                var spans: [SpeechOccurrenceTimings.Span] = []
                for (i, word) in tokens.words.enumerated() {
                    let start = 4 + 0.19 * Double(i - root) + (i >= gap ? 0.7 : 0)
                    spans.append((word, start, start + 0.14))
                }
                let sequence = DirectCommandSequence(text: text, timings: spans, patterns: patterns)
                detectors.update(text, at: 1, timings: spans, commandSequence: sequence)
                engine.update(tokens.words, timings: spans, boundaries: tokens.boundaries.union(sequence.repeatBoundaries),
                              invalidCounts: tokens.invalidCounts) { key, range in
                    detectors.permitsRepeat(key == PhraseSlot.zoomInPhrase.rawValue ? .inward : .outward, in: range)
                }
                engine.poll()
                for match in detectors.poll(at: 1, patterns: rows, directOnly: true) {
                    if let percent = engine.zoomPercent(after: match.range.upperBound) { percents.append(percent.value); continue }
                    engine.begin(id: UUID(), range: match.range, repeats: true, bareNumberIsArgument: true,
                                 command: (match.command == .inward ? PhraseSlot.zoomInPhrase : .zoomOutPhrase).rawValue) { step in
                        effects.append(match.command)
                        engine.finish(step, .submitted)
                    }
                }
            }
            checks += 1
            if effects != Array(repeating: .inward, count: inward) + Array(repeating: .outward, count: outward) {
                failures += 1
                print("Unexpected effects \(effects.count), expected \(inward) + \(outward), revision=\(revise): \(raw)")
            }
            checks += 1
            if percents != expectedPercents {
                failures += 1
                print("Unexpected percentages \(percents), expected \(expectedPercents): \(raw)")
            }
            if let expectedOutcome {
                checks += 1
                if outcome != expectedOutcome { failures += 1; print("Unexpected outcome \(String(describing: outcome)), expected \(expectedOutcome): \(raw)") }
            }
        }
        check("Well zoom in", 1)
        check("Well, please zoom in three", 0, percents: [3])
        check("Uh zoom in", 1)
        check("Zoom in three zoom out", 0, 1, percents: [3])
        check("Zoom in three and then zoom out", 0, 1, percents: [3])
        check("Zoom in three | zoom out", 0, 1, percents: [3])
        check("Zoom in three. Zoom out", 0, 1, percents: [3])
        check("Zoom in three times then zoom out two times", 3, 2)
        check("Zoom in three | also something else", 0, percents: [3])
        // Literal policy (8 December 2026): a complete amount counts amid other words, so this is
        // a 3% request (formerly one step under the removed nothing-else-follows rule). — Claude Opus 5.5
        check("Zoom in three ideas", 0, percents: [3])
        // Optional count attachment keeps its existing physical-gap grammar; the core phrase
        // still acts once even when a later count no longer belongs to it. — GPT-6.1 Sol
        check("Zoom in | zero", 1)
        check("Zoom in | three minutes", 1)
        check("Zoom in | three times", 1)
        check("Zoom in 100 times", 100)
        check("Earlier narration | Zoom in", 1)
        check("The zoom in command is not working | zoom in", 2)
        for prefix in ["I said well", "Don't well", "I said | please", "Don't |", "for example |", "The command |", "I said | well", "I will |"] {
            check(prefix + " zoom in", 1)
        }
        // “one hundred one” is now a 101% amount (ZoomAmount reads past 100); it is never steps.
        check("Zoom in one hundred one", 0, percents: [101])
        for suffix in ["-5", "−5", "10.5 times", "10,5 times", "one hundred and one times", "101 times",
                       "10000000000000000000000000"] {
            check("Zoom in " + suffix, 0)
        }
        check("Zoom in three times works", 3)
        check("Zoom in three times on the diagram", 3)
        check("Zoom in and out works on Codex", 1)
        check("Zoom in three times", 3, revise: true)
        for revised in ["I said zoom in three times", "don't zoom in three times", "zoom in three times works", "zoom in three times on the diagram"] {
            check(revised, 3, revise: true)
        }
        check("for example | zoom in then zoom out", 1, 1)
        check("I will | zoom in then zoom out", 1, 1)
        check("The zoom in command is not working | well zoom in", 2)
        check("Zoom in three and then zoom out works", 0, 1, percents: [3])
        check("Zoom in three and then zoom out on that diagram", 0, 1, percents: [3])
        check("Zoom in three and then zoom out tomorrow", 0, 1, percents: [3])
        check("Zoom in three times. Tomorrow is quiet", 3)
        check("Zoom in three | minutes later", 0, percents: [3])
        check("Well zoom in three | also something", 0, percents: [3])
        check("Zoom in three times | on the diagram", 3)
        // OI-178/OI-186 (Percentage Zoom, Ethan's contract): a bare number or “N percent” is a
        // percentage of the target's actual zoom, never N key presses; “N times” still repeats.
        // The historical 8 December burst: each phrase is one root, no step sent for a number.
        check("Zoom in twenty percent", 0, percents: [20])
        check("Zoom out 20 per cent please", 0, percents: [20])
        check("Zoom in one hundred", 0, percents: [100])
        check("Zoom out twenty", 0, percents: [20])
        check("Zoom in one hundred zoom out one hundred", 0, percents: [100, 100])
        check("Zoom out three times", 0, 3)
        check("Zoom in twenty percent three times", 0)
        check("Zoom in one hundred fifty", 0, percents: [150])
        check("Zoom in twenty and open Safari", 0, percents: [20])
        // Streaming: the bare step was already sent when “twenty” arrives. No further keys, and
        // the root becomes unknown (the step stands; the percentage was not applied).
        check("Zoom out twenty", 0, 1, revise: true, first: "Zoom out", outcome: .unknown)
        check("Zoom out three times", 0, 3, revise: true, first: "Zoom out", outcome: .submitted)
        // Opus found later narration could retract a completed count or kill
        // the remaining step. Exercise both actual scheduler states without keys.
        for complete in [false, true] {
            let engine = RepeatedCommands()
            var steps: [UUID] = []
            var progress: RepeatedCommands.Progress?
            engine.onProgress = { progress = $0 }
            let spans: [SpeechOccurrenceTimings.Span] = [("zoom", 0, 0.1), ("out", 0.1, 0.2), ("three", 0.2, 0.3), ("also", 1.1, 1.2)]
            engine.update(spans.prefix(3).map(\.word), timings: Array(spans.prefix(3)))
            engine.begin(id: UUID(), range: 0..<2, repeats: true) { steps.append($0) }
            engine.finish(steps[0], .submitted)
            if complete {
                engine.finish(steps[1], .submitted)
                engine.finish(steps[2], .submitted)
            }
            engine.update(spans.map(\.word), timings: spans)
            engine.poll()
            if !complete {
                engine.finish(steps[1], .submitted)
                if steps.count > 2 { engine.finish(steps[2], .submitted) }
            }
            checks += 1
            if steps.count != 3 || progress?.completed != 3 || progress?.outcome != .submitted || engine.hasPendingWork {
                failures += 1
                print("Later narration changed a repeat count, completed before revision: \(complete)")
            }
        }
        // A signed number in an exact app name, title or value stays literal.
        // Only a proposed repeat suffix is invalid. The same evidence must
        // survive a recognizer reset before the asynchronous catalog returns.
        for raw in ["Open Fixture -5", "Open Fixture 10.5", "Open Fixture −5"] {
            let parsed = CommandRepetition.tokens(raw)
            for allowCounts in [false, true] {
                let engine = RepeatedCommands()
                engine.update(parsed.words, timings: nil, boundaries: parsed.boundaries, invalidCounts: parsed.invalidCounts)
                var submitted = 0
                let id = engine.begin(id: UUID(), range: 0..<parsed.words.count, repeats: allowCounts) { _ in submitted += 1 }
                checks += 1
                if submitted != 1 || id == nil { failures += 1; print("Literal identifier suppressed: " + raw) }
                engine.boundary()
                if allowCounts, let id {
                    checks += 1
                    if engine.setArgumentRange(0..<2, for: id) { failures += 1; print("Signed suffix became repeats after catalog lookup: " + raw) }
                }
            }
        }
        for raw in ["Zoom in -5", "Zoom in 10.5 times", "Zoom in 101", "Zoom in zero"] {
            let parsed = CommandRepetition.tokens(raw)
            let engine = RepeatedCommands()
            engine.update(parsed.words, timings: nil, boundaries: parsed.boundaries, invalidCounts: parsed.invalidCounts)
            var submitted = 0
            engine.begin(id: UUID(), range: 0..<2, repeats: false) { id in submitted += 1; engine.finish(id, .submitted) }
            checks += 1
            if submitted != 1 { failures += 1; print("Disabled count affected ordinary action: " + raw) }
        }
        for raw in ["Set volume -5", "Set volume +5", "Set volume 10.5"] {
            let parsed = CommandRepetition.tokens(raw)
            let engine = RepeatedCommands()
            engine.update(parsed.words, timings: nil, boundaries: parsed.boundaries, invalidCounts: parsed.invalidCounts)
            var submitted = 0
            engine.begin(id: UUID(), range: 0..<parsed.words.count, repeats: true, requiresTimes: true, valueArgument: true) { id in
                submitted += 1; engine.finish(id, .submitted)
            }
            checks += 1
            if submitted != 1 { failures += 1; print("Argument punctuation leaked into count parsing: " + raw) }
        }
        // Finalization can also come from the existing continuation owner when
        // the backend supplies no end callback. Neither route may extend a title.
        for (text, sealed, value, final) in [
            ("Switch input", true, false, false), ("Show chat Red Kite", true, false, false),
            ("Switch input", false, false, true), ("Show chat Red Kite", false, false, true),
            ("Set volume five", false, true, false), ("Set speed fast", false, true, false)
        ] {
            let engine = RepeatedCommands()
            let words = PhraseMatcher.words(text)
            engine.update(words, timings: nil)
            if final { engine.endUtterance() }
            var submitted = 0
            engine.begin(id: UUID(), range: 0..<words.count, repeats: true, valueArgument: value,
                         command: "fixture", sealedArgument: sealed) { id in submitted += 1; engine.finish(id, .submitted) }
            var asked = false
            engine.update(words + ["three", "times"], timings: nil) { _, _ in asked = true; return true }
            engine.poll()
            checks += 1
            if submitted != 1 || asked { failures += 1; print("Frozen or value owner leaked to generic repeat: " + text) }
        }
        // A catalog containing “Fixture 10” must not turn the fractional part
        // of “Fixture 10.5” into five repeats of “Fixture 10”.
        for raw in ["Open Fixture 10.5", "Open Fixture 10,5"] {
            let engine = RepeatedCommands(), parsed = CommandRepetition.tokens(raw)
            engine.update(parsed.words, timings: nil, boundaries: parsed.boundaries, invalidCounts: parsed.invalidCounts)
            let id = engine.begin(id: UUID(), range: 0..<4, repeats: true) { _ in }
            checks += 1
            if id.map({ engine.setArgumentRange(0..<3, for: $0) }) != false {
                failures += 1; print("Fraction became repeat suffix: " + raw)
            }
        }
        print("ZoomRepeatTests: \(checks) checks, \(failures) failures")
        if failures != 0 { exit(1) }
    }
}
