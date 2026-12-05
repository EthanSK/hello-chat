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
