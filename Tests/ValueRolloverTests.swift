// Reproduce the saved Spotify | volume plus ten split with the real parser and
// translated model clocks; all results are inert values. Found and fixed by
// GPT-6.1 Sol. — GPT-6.1 Sol
import Foundation

@main enum ValueRolloverTests {
    static func main() {
        let prefix = PhrasePattern(slot: .spotifyVolumePhrase, text: "Spotify volume", similar: false, dictionaries: .init())
        func spans(_ text: String, start: Double) -> [(word: String, start: Double, end: Double)] {
            PhraseMatcher.words(text).enumerated().map { ($0.element, start + Double($0.offset) * 0.3, start + Double($0.offset) * 0.3 + 0.2) }
        }
        var checks = 0, failed: [String] = []
        func check(_ value: Bool, _ name: String) { if !value { failed.append(name) }; checks += 1 }
        func exercise<Value>(_ initialDetector: SpokenValuePhrase<Value>, prefix: PhrasePattern, first: String, second: String,
                             gap: Double = 0.1, claim: Bool = false, active: [PhrasePattern]? = nil,
                             hasClock: Bool = true) -> [(value: Value, range: Range<Int>)] {
            var detector = initialDetector
            let old = spans(first, start: 10), fresh = spans(second, start: 2)
            #if ORIGINAL_SOURCE
            detector.audio(level: 0.2, seconds: 0.1, at: 10)
            detector.update(first, at: 12, timings: old)
            let initial = detector.poll(at: 12, prefixes: [prefix])
            detector.reset(); detector.audio(level: 0.2, seconds: 0.1, at: 2)
            detector.update(second, at: 3, timings: fresh)
            return (initial + detector.poll(at: 3, prefixes: active ?? [prefix])).map { ($0.value, $0.range) }
            #else
            var view = CommandRecognitionContext()
            _ = view.update(first, timings: old, capturedAt: hasClock ? 100 : nil, inputTime: old.last!.end)
            detector.audio(level: 0.2, seconds: 0.1, at: view.commandTime(old.last!.end))
            detector.update(view.text, at: 100, timings: view.spans)
            let initial = detector.poll(at: 100, prefixes: [prefix])
            initial.forEach { view.claim($0.range) }
            if claim { view.claim(0..<old.count) }
            let forms: [CommandRecognitionContext.Form] = [.init(words: PhraseMatcher.words(prefix.text), takesArgument: true)]
            if !view.boundary(rollover: true, quiet: nil, forms: forms) { detector.reset() }
            let capture = 100 + gap + fresh.last!.end - fresh.first!.start
            if !view.update(second, timings: fresh, capturedAt: capture, inputTime: fresh.last!.end) { detector.reset() }
            detector.audio(level: 0.2, seconds: 0.1, at: view.commandTime(fresh.last!.end))
            detector.update(view.text, at: capture, timings: view.spans)
            let result = detector.poll(at: capture, prefixes: active ?? [prefix]).filter { !$0.revised && view.permitsNewOccurrence(in: $0.range) }
            result.forEach { view.claim($0.range) }
            _ = view.update(second + ".", timings: fresh, capturedAt: capture, inputTime: fresh.last!.end)
            detector.update(view.text, at: capture, timings: view.spans)
            check(detector.poll(at: capture, prefixes: active ?? [prefix]).isEmpty, "Unchanged punctuation never replays")
            return initial.map { ($0.value, $0.range) } + result.map { ($0.value, view.currentRange($0.range)) }
            #endif
        }
        func split(_ first: String, _ second: String, gap: Double = 0.1, claim: Bool = false,
                   active: [PhrasePattern]? = nil, hasClock: Bool = true) -> [(value: SpotifyVolumeChoice, range: Range<Int>)] {
            exercise(SpotifyCommandVolumePhrase(), prefix: prefix, first: first, second: second,
                     gap: gap, claim: claim, active: active, hasClock: hasClock)
        }
        #if ORIGINAL_SOURCE
        check(split("Spotify", "volume plus ten").isEmpty, "Original resets lose the reported split")
        print("Original-source reproduction confirmed")
        #else
        func afterModelEnd(_ initial: String, suffix: String, gap: Double, hasTiming: Bool = true) -> [SpotifyVolumeChoice] {
            var detector = SpotifyCommandVolumePhrase()
            let before = spans(initial, start: 1)
            let after = spans(suffix, start: before.last!.end + gap)
            let times = before + after
            detector.audio(level: 0.2, seconds: 0.1, at: 1)
            detector.update(initial, at: before.last!.end, timings: hasTiming ? before : nil)
            _ = detector.poll(at: before.last!.end, prefixes: [prefix])
            detector.endUtterance()
            let text = initial + " " + suffix
            detector.update(text, at: times.last!.end, timings: hasTiming ? times : nil)
            let result = detector.poll(at: times.last!.end, prefixes: [prefix], freshWordsFrom: before.count)
            detector.endUtterance()
            detector.update(text + ".", at: times.last!.end, timings: hasTiming ? times : nil)
            check(detector.poll(at: times.last!.end, prefixes: [prefix]).isEmpty, "The final punctuation never replays an amount")
            return result.map(\.value)
        }
        for gap in [1.0, 1.5, 2.0, 2.1, 3.0] {
            check(afterModelEnd("Spotify volume plus", suffix: "ten", gap: gap) == (gap <= 2 ? [.relative(10)] : []),
                  "A genuine model end in an unfinished relative amount follows the measured gap: \(gap)")
        }
        for gap in [1.0, 1.5, 2.0, 2.1, 3.0] {
            var view = CommandRecognitionContext()
            var detector = SpotifyCommandVolumePhrase()
            let before = spans("Spotify volume plus", start: 1), fresh = spans("ten", start: 0.2)
            let form = CommandRecognitionContext.Form(words: ["spotify", "volume"], takesArgument: true)
            _ = view.update("Spotify volume plus", timings: before, capturedAt: 10, inputTime: before.last!.end)
            detector.audio(level: 0.2, seconds: 0.1, at: 10)
            detector.update(view.text, at: 10, timings: view.spans, occurrenceTimings: view.occurrenceTimings)
            _ = detector.poll(at: 10, prefixes: [prefix])
            view.endUtterance()
            detector.endUtterance()
            check(view.boundary(rollover: false, quiet: min(gap, 2), forms: [form]), "Keep the unclaimed unfinished value")
            let capturedAt = 10 + gap + fresh[0].end - fresh[0].start
            _ = view.update("ten", timings: fresh, capturedAt: capturedAt, inputTime: fresh[0].end)
            detector.update(view.text, at: capturedAt, timings: view.spans, occurrenceTimings: view.occurrenceTimings)
            check(detector.poll(at: capturedAt, prefixes: [prefix], freshWordsFrom: view.prefixCount).map(\.value)
                    == (gap <= 2 ? [.relative(10)] : []),
                  "A final prefix uses the physical gap across a measured-pause reset, including its quiet credit: \(gap)")
        }
        check(afterModelEnd("Spotify volume plus.", suffix: "ten", gap: 1).isEmpty, "A finalized sentence remains separate")
        check(afterModelEnd("Spotify volume plus", suffix: "ten", gap: 1, hasTiming: false).isEmpty, "Missing word timing cannot revive an ended value prefix")
        check(afterModelEnd("Spotify volume plus ten", suffix: "three times", gap: 1).isEmpty, "A finalized relative amount cannot reopen")
        let command = split("Spotify", "volume plus ten")
        check(command.map(\.value) == [.relative(10)], "Reported Spotify split yields one relative change")
        check(command.first?.range == 0..<3, "Receipt belongs to new fragment words only")
        check(split("Spotify volume", "plus ten").map(\.value) == [.relative(10)], "Complete prefix may finish in next context")
        check(split("Spotify volume plus", "ten").map(\.value) == [.relative(10)], "Unfinished relative operand may finish in next context")
        check(split("Spot- Spotify", "volume plus ten").map(\.value) == [.relative(10)], "Restarted app name owns one relative action")
        check(split("music", "volume plus ten").isEmpty, "Omitted Spotify cannot be invented")
        check(split("Spotify", "Volume plus ten. Oh my god, it went Spotify on a new line and it didn't trigger just now.").map(\.value) == [.relative(10)],
              "Archived continuation retains the completed command before later discussion")
        check(split("Spotify", "volume fifty").map(\.value) == [.percent(50)], "Absolute amount shares continuation")
        check(split("Spotify", "Spotify volume plus ten").map(\.value) == [.relative(10)], "Fresh complete command wins over an unused prefix")
        for first in ["I said Spotify", "Don't Spotify", "The word Spotify", "We discussed Spotify", "\"Spotify\""] {
            check(split(first, "volume plus ten").isEmpty, "Discussion or negation does not become a command: " + first)
        }
        check(split("Spotify", "volume plus ten", gap: 10).isEmpty, "Stale prefix fails original timing limits")
        check(split("Spotify", "volume plus ten", claim: true).isEmpty, "Already owned words do not carry")
        check(split("Spotify", "volume plus ten", active: []).isEmpty, "Disabled command does not complete")
        check(split("Spotify", "volume plus ten", hasClock: false).isEmpty, "Missing clock does not carry")
        check(split("Spotify volume plus ten", "volume plus ten").map(\.value) == [.relative(10)], "Completed relative command never carries or repeats")
        check(split("Spotify", "volume plus ten tomorrow").isEmpty, "Qualified prose remains rejected")
        check(split("Spotify", "volume plus one hundred five").isEmpty, "Invalid amount remains rejected")
        check(split("Spotify", "unrelated words").isEmpty, "Unrelated next context cannot complete")
        func shared<Value>(_ detector: SpokenValuePhrase<Value>, _ first: String, _ second: String, prefix: PhrasePattern) -> [Value] {
            exercise(detector, prefix: prefix, first: first, second: second).map(\.value)
        }
        check(shared(OutputCommandVolumePhrase(), "Set", "volume minus ten", prefix: .init(text: "Set volume", similar: false)) == [.relative(-10)],
              "Shared Mac volume parser preserves its exact prefix")
        check(shared(VolumeCommandPhrase(), "Video", "volume plus ten", prefix: .init(text: "Video volume", similar: false)) == [.relative(10)],
              "Shared video volume parser preserves its exact prefix")
        check(shared(ChatSpeedPhrase(), "Set", "speed fast", prefix: .init(text: "Set speed", similar: false)) == [.fast],
              "Shared named-value parser preserves its exact prefix")
        if !failed.isEmpty { print(failed.joined(separator: "\n")); exit(1) }
        print("Value rollover: \(checks) checks passed")
        #endif
    }
}
