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
        var checks = 0
        func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1 }
        func split(_ first: String, _ second: String, gap: Double = 0.1, claim: Bool = false,
                   active: [PhrasePattern]? = nil, hasClock: Bool = true) -> [SpotifyCommandVolumePhrase.Command] {
            var detector = SpotifyCommandVolumePhrase()
            let old = spans(first, start: 10)
            detector.audio(level: 0.2, seconds: 0.1, at: 10)
            detector.update(first, at: 12, timings: old)
            let initial = detector.poll(at: 12, prefixes: [prefix])
            #if !ORIGINAL_SOURCE
            let pending = detector.captureContinuation(prefixes: [prefix], claimed: claim ? [.init(words: 0..<old.count, audio: nil)] : [],
                capturedAt: hasClock ? 100 : nil, inputAudioTime: old.last!.end)
            #endif
            detector.reset()
            let nextStart = 2.0
            #if !ORIGINAL_SOURCE
            detector.continueAfterRollover(pending, capturedAt: 100 + gap + 0.5, inputAudioTime: nextStart + 0.5)
            #endif
            detector.audio(level: 0.2, seconds: 0.1, at: nextStart)
            detector.update(second, at: 3, timings: spans(second, start: nextStart))
            let result = detector.poll(at: 3, prefixes: active ?? [prefix])
            detector.update(second + ".", at: 3.1, timings: spans(second, start: nextStart))
            check(detector.poll(at: 3.1, prefixes: active ?? [prefix]).isEmpty, "Unchanged punctuation never replays")
            return initial + result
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
            var detector = detector
            detector.audio(level: 0.2, seconds: 0.1, at: 10)
            detector.update(first, at: 12, timings: spans(first, start: 10))
            _ = detector.poll(at: 12, prefixes: [prefix])
            let pending = detector.captureContinuation(prefixes: [prefix], claimed: [], capturedAt: 100, inputAudioTime: 10.2)
            detector.reset(); detector.continueAfterRollover(pending, capturedAt: 100.6, inputAudioTime: 2.5)
            detector.audio(level: 0.2, seconds: 0.1, at: 2)
            detector.update(second, at: 3, timings: spans(second, start: 2))
            return detector.poll(at: 3, prefixes: [prefix]).map(\.value)
        }
        check(shared(OutputCommandVolumePhrase(), "Set", "volume minus ten", prefix: .init(text: "Set volume", similar: false)) == [.relative(-10)],
              "Shared Mac volume parser preserves its exact prefix")
        check(shared(VolumeCommandPhrase(), "Video", "volume plus ten", prefix: .init(text: "Video volume", similar: false)) == [.relative(10)],
              "Shared video volume parser preserves its exact prefix")
        check(shared(ChatSpeedPhrase(), "Set", "speed fast", prefix: .init(text: "Set speed", similar: false)) == [.fast],
              "Shared named-value parser preserves its exact prefix")
        print("Value rollover: \(checks) checks passed")
        #endif
    }
}
