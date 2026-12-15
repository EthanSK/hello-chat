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
                    let sequence = DirectCommandSequence(text: view.text, timings: view.spans,
                        patterns: [pattern], timing: slot == .sendAgentFlowPhrase ? [slot.rawValue] : [])
                    detector.update(view.text, at: host, timings: view.spans, commandSequence: sequence,
                                    occurrenceTimings: view.occurrenceTimings)
                    if slot == .sendAgentFlowPhrase {
                        precondition(!detector.poll(at: host, phrase: pattern.text, similar: false,
                                                    patterns: [pattern], utteranceEnded: true))
                        detector.audio(level: 0, seconds: 0.7, at: view.commandTime(new.last!.end) + 0.7)
                        if quiet != nil {
                            precondition(!detector.poll(at: host + 0.7, phrase: pattern.text, similar: false,
                                patterns: [pattern], utteranceEnded: true), "Do not join a dictation across a two-second break")
                            checked += 1
                            continue
                        }
                    }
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
        checkNaturalPauses()
        checkCapturePause()
        checkNativeVerificationProvenance()
        #endif
    }

    #if !ORIGINAL_SOURCE
    static func checkNativeVerificationProvenance() {
        var context = CommandRecognitionContext()
        let left: [CommandRecognitionContext.Span] = [("pause", 0.125, 0.25)]
        let right: [CommandRecognitionContext.Span] = [("video", 0.01, 0.15)]
        _ = context.update("Pause", timings: left, capturedAt: 100, inputTime: 0.5, nativeTimings: left)
        precondition(context.nativeWordTimings[0]?.span.start == 0.125)
        let clock = context.nativeWordTimings[0]?.clock
        precondition(context.boundary(rollover: true, quiet: nil, forms: [.init(words: ["pause", "video"], takesArgument: false)]))
        _ = context.update("video", timings: right, capturedAt: 100.4, inputTime: 0.2, nativeTimings: right)
        precondition(context.nativeWordTimings.count == 2 && context.nativeWordTimings[0]?.span.start == 0.125)
        precondition(context.nativeWordTimings[1]?.span.start == 0.01 && context.nativeWordTimings[1]?.clock != clock)
        precondition(context.spans[1].start != 0.01, "Matcher rebasing must not replace the provider's original time")
        var estimated = CommandRecognitionContext()
        _ = estimated.update("Pause video", timings: left + right, capturedAt: 100, inputTime: 0.5)
        precondition(estimated.nativeWordTimings.count == 2 && estimated.nativeWordTimings.allSatisfy { $0 == nil })
        print("Exact native verification provenance: rollover clocks preserved; tracker estimates stay unavailable.")
    }

    static func checkCapturePause() {
        var context = CommandRecognitionContext()
        let words: [CommandRecognitionContext.Span] = [("mute", 0.6, 0.75), ("chat", 0.8, 0.95),
                                                       ("unmute", 1.5, 1.65), ("chat", 1.67, 1.85)]
        for n in 0...10 {
            let t = Double(n) / 10
            context.observeCapture(capturedAt: 100 + t + (n < 2 ? 0 : 2.1), inputTime: 1 + t, seconds: 0.1)
        }
        for revision in 0...1 {
            let offset = Double(revision)
            _ = context.update("mute chat unmute chat", timings: words,
                capturedAt: 103.1 + offset, inputTime: 2 + offset)
            precondition(abs(context.hostEnd(of: 0..<2)! - 99.95) < 1e-6, "Pre-pause words can never be refreshed")
            precondition(abs(context.hostEnd(of: 2..<4)! - 102.95) < 1e-6, "Use the post-pause sample clock exactly once")
        }
        print("Measured voice clock preserves old and new word ages through revisions.")
    }

    static func checkNaturalPauses() {
        var checked = 0
        for slot in PhraseSlot.allCases where !slot.isRetiredWindowPreset {
            let words = PhraseMatcher.words(slot.defaultText)
            guard words.count > 1 else { continue }
            for split in 1..<words.count {
                for gap in [1.0, 1.5, 2.0, 4.1] {
                    for mode in ["same", "rollover", "pause"] {
                        let left = words[..<split].enumerated().map { (word: $0.element, start: 1 + Double($0.offset) * 0.3, end: 1.2 + Double($0.offset) * 0.3) }
                        let right = words[split...].enumerated().map { (word: $0.element, start: 1 + Double($0.offset) * 0.3, end: 1.2 + Double($0.offset) * 0.3) }
                        var view = CommandRecognitionContext()
                        let form = CommandRecognitionContext.Form(words: words, takesArgument: false)
                        _ = view.update(left.map(\.word).joined(separator: " "), timings: left, capturedAt: 10, inputTime: left.last!.end)
                        if mode == "same" {
                            let shifted = right.map { (word: $0.word, start: left.last!.end + gap + $0.start - 1, end: left.last!.end + gap + $0.end - 1) }
                            let all = left + shifted
                            _ = view.update(words.joined(separator: " "), timings: all, capturedAt: 10 + all.last!.end - left.last!.end, inputTime: all.last!.end)
                        } else {
                            _ = view.boundary(rollover: mode == "rollover", quiet: mode == "pause" ? 2 : nil, forms: [form])
                            _ = view.update(right.map(\.word).joined(separator: " "), timings: right,
                                capturedAt: 10 + gap + right.last!.end - right.first!.start, inputTime: right.last!.end)
                        }
                        let matched = PhraseMatcher.matches(in: PhraseMatcher.words(view.text), phrase: slot.defaultText,
                            similar: false, timings: view.spans).contains { $0.start == 0 && $0.end == words.count }
                            && view.permitsNewOccurrence(in: 0..<words.count)
                        precondition(matched == (gap <= 2), "Natural pause: \(slot.rawValue), split\(split), gap\(gap), \(mode)")
                        checked += 1
                    }
                }
            }
        }
        // Long articulation remains invalid; the change only credits the
        // requested silence inside an otherwise timely command.
        let slow = [(word: "show", start: 0.0, end: 2.0), (word: "voice", start: 4.0, end: 6.0)]
        precondition(!PhraseMatcher.closeInTime(start: 0, end: 2, tokens: slow.map(\.word), timings: slow))
        print("Natural one/two-second pauses and long-gap controls: \(checked) passed.")
    }
    #endif
}
