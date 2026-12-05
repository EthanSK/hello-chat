// Compare the same configured fixed-command hypotheses with reset semantics.
// This detector-only executable complements isolated GateModel reservation tests.
import Foundation

@main enum CommandBoundaryInventoryTests {
    static func main() {
        let slots = PhraseSlot.allCases.filter { !$0.isRetiredWindowPreset && !$0.isRewind }
        var checked = 0, missing = 0
        for slot in slots {
            let words = PhraseMatcher.words(slot.defaultText)
            let pattern = PhrasePattern(slot: slot, text: slot.defaultText, similar: false, dictionaries: .init())
            // This check uses the literal prefix. GateModel's integration cases
            // separately require real arguments and verify actual action ownership.
            for at in 1..<words.count {
                for quiet: Double? in [nil, 2] {
                    let left = words[..<at].joined(separator: " "), right = words[at...].joined(separator: " ")
                    func timings(_ words: ArraySlice<String>) -> [(word: String, start: Double, end: Double)] {
                        words.enumerated().map { ($0.element, 1 + Double($0.offset) * 0.3, 1.2 + Double($0.offset) * 0.3) }
                    }
                    let old = timings(words[..<at]), new = timings(words[at...])
                    var detector = StandaloneWake()
                    detector.audio(level: 0.2, seconds: 0.1, at: 1)
                    #if ORIGINAL_SOURCE
                    detector.update(left, at: 10, timings: old)
                    _ = detector.poll(at: 10, phrase: pattern.text, similar: false, patterns: [pattern])
                    detector.reset()
                    detector.audio(level: 0.2, seconds: 0.1, at: 1)
                    detector.update(right, at: 11, timings: new)
                    #else
                    var view = CommandRecognitionContext()
                    _ = view.update(left, timings: old, capturedAt: 10, inputTime: old.last!.end)
                    detector.update(view.text, at: 10, timings: view.spans)
                    _ = detector.poll(at: 10, phrase: pattern.text, similar: false, patterns: [pattern])
                    _ = view.boundary(rollover: quiet == nil, quiet: quiet,
                        forms: [.init(words: words, takesArgument: false)])
                    let host = 10 + (quiet ?? 0) + 0.08 + new.last!.end - new.first!.start
                    _ = view.update(right, timings: new, capturedAt: host, inputTime: new.last!.end)
                    detector.audio(level: 0.2, seconds: 0.1, at: view.commandTime(new.last!.end))
                    detector.update(view.text, at: host, timings: view.spans)
                    #endif
                    let recognized = detector.poll(at: 14, phrase: pattern.text, similar: false, patterns: [pattern], utteranceEnded: true)
                    checked += 1
                    if !recognized { missing += 1 }
                }
            }
        }
        #if ORIGINAL_SOURCE
        precondition(missing > 20, "Older fixed detectors must reproduce the lost prefixes")
        print("Original production detector reset missed \(missing) of \(checked) split fixed-prefix witnesses.")
        #else
        precondition(missing == 0, "Missing \(missing) of \(checked) configured fixed-prefix witnesses")
        print("Common recognition context preserved all \(checked) split fixed-prefix witnesses.")
        #endif
    }
}
