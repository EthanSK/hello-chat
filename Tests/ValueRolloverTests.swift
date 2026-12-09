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
        // LITERAL POLICY (R8 endUtterance change, recorded R9): a written stop no longer refuses a value that a
        // real later word completes inside the measured gap; the recording endpoint still decides. UNRUN. — Claude Opus 5.5
        check(afterModelEnd("Spotify volume plus.", suffix: "ten", gap: 1) == [.relative(10)],
              "Literal policy: a written stop at an incomplete final no longer vetoes its measured completion")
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
        // LITERAL POLICY: the complete enabled phrase counts where it occurs, including after a mention,
        // negation or quotation; only timing, grammar, claims and finalization decide. UNRUN. — Claude Opus 5.5
        for first in ["I said Spotify", "Don't Spotify", "The word Spotify", "We discussed Spotify", "\"Spotify\""] {
            check(split(first, "volume plus ten").map(\.value) == [.relative(10)], "Literal policy: a phrase after other words still counts: " + first)
        }
        check(split("Spotify", "volume plus ten", gap: 10).isEmpty, "Stale prefix fails original timing limits")
        check(split("Spotify", "volume plus ten", claim: true).isEmpty, "Already owned words do not carry")
        check(split("Spotify", "volume plus ten", active: []).isEmpty, "Disabled command does not complete")
        check(split("Spotify", "volume plus ten", hasClock: false).isEmpty, "Missing clock does not carry")
        check(split("Spotify volume plus ten", "volume plus ten").map(\.value) == [.relative(10)], "Completed relative command never carries or repeats")
        // LITERAL POLICY: no sentence qualifier vetoes a complete value; “tomorrow” is not volume grammar, so
        // the value ends before it. Expectation derived from source reading only, UNRUN. — Claude Opus 5.5
        check(split("Spotify", "volume plus ten tomorrow").map(\.value) == [.relative(10)], "Literal policy: a later qualifier does not veto")
        check(split("Spotify", "volume plus one hundred five").isEmpty, "Invalid amount remains rejected")
        check(split("Spotify", "unrelated words").isEmpty, "Unrelated next context cannot complete")
        // REGRESSION CTX-R9 (Astra finding 1, R9): an older malformed value prefix must not displace a later
        // real owner at an actual soft reset or finalized rollover. The search selects the eligible owner while
        // it searches, using the value owner's own parser (ValueArgumentContinuation, the same predicate
        // GateModel installs); invalid earlier candidates are passed over. Synthetic words and measured synthetic
        // clocks only; no detector effect, device, audio or app. UNRUN. — Claude Opus 5.5
        do {
            typealias Form = CommandRecognitionContext.Form
            let setVolume = Form(words: ["set", "volume"], takesArgument: true,
                                 argument: ValueArgumentContinuation.predicate(for: .outputVolumePhrase))
            let untypedVolume = Form(words: ["set", "volume"], takesArgument: true)
            let showChat = Form(words: ["show", "chat"], takesArgument: true, acceptsCommandWordsAsArgument: true)
            let pauseVideo = Form(words: ["pause", "video"], takesArgument: false)
            let byeChat = Form(words: ["bye", "chat"], takesArgument: false)
            let devices = [Form(words: ["switch", "audio", "computer"], takesArgument: false, preservesDevicePause: true),
                           Form(words: ["switch", "audio", "kitchen"], takesArgument: false, preservesDevicePause: true)]
            let forms = [setVolume, showChat, pauseVideo, byeChat] + devices
            // One measured context: words every 0.3 s from host 1.0 (decoder clock == host clock, anchor 0).
            func heard(_ text: String) -> CommandRecognitionContext {
                var view = CommandRecognitionContext()
                let timed = spans(text, start: 1)
                _ = view.update(text, timings: timed, capturedAt: timed.last!.end, inputTime: timed.last!.end)
                return view
            }
            // The next fragment, `gap` seconds after the last frozen word, on a fresh decoder clock.
            func resume(_ view: inout CommandRecognitionContext, _ text: String, lastEnd: Double, gap: Double) -> Bool {
                let fresh = spans(text, start: 0.2)
                return view.update(text, timings: fresh, capturedAt: lastEnd + gap + fresh.last!.end - fresh.first!.start,
                                   inputTime: fresh.last!.end)
            }
            for title in ["Set volume nonsense. Show chat", "Set volume nonsense show chat"] {
                let lastEnd = spans(title, start: 1).last!.end
                for (next, label) in [("Pause video", "a command-like title"), ("Bye chat notes", "an End-like title")] {
                    // Quiet soft reset (measured pause) and finalized provider rollover.
                    for rollover in [false, true] {
                        var view = heard(title)
                        if rollover { view.endUtterance() }
                        let kept = view.boundary(rollover: rollover, quiet: rollover ? nil : 0.8, forms: forms, titlePrefix: 3..<5)
                        check(kept, "CTX-R9: the real Show chat title owner survives an older malformed value prefix (\(title), rollover \(rollover))")
                        let joined = resume(&view, next, lastEnd: lastEnd, gap: 0.4)
                        check(joined && view.prefixCount == 5 && view.text.hasSuffix("chat " + next),
                              "CTX-R9: \(label) continues the protected title across the boundary (\(title), rollover \(rollover))")
                    }
                }
                // The title rule is applied during the search itself: even a value form with no argument
                // grammar cannot be chosen first and then filtered away.
                var plain = heard(title)
                check(plain.boundary(rollover: false, quiet: 0.8, forms: [untypedVolume, showChat], titlePrefix: 3..<5),
                      "CTX-R9: the title start is found past an earlier candidate during the search (\(title))")
                // Words newly claimed by an owner and a true discontinuity still reset.
                var claimed = heard(title)
                claimed.claim(3..<5)
                check(!claimed.boundary(rollover: false, quiet: 0.8, forms: forms, titlePrefix: 3..<5),
                      "CTX-R9: claimed title words are never carried (\(title))")
                var discontinuity = heard(title)
                check(!discontinuity.boundary(rollover: false, quiet: nil, forms: forms, titlePrefix: 3..<5),
                      "CTX-R9: a true discontinuity still discards the view (\(title))")
            }
            // An invalid older value cannot erase a later named-device suffix, its device-pause join, or the
            // required handoff deferral. Gap 5.0 s: only the device-pause allowance (quiet + phrase budget)
            // accepts it; an ordinary continuation does not, so a stale value owner would have dropped it.
            for text in ["Set volume nonsense. Switch audio", "Set volume nonsense switch audio"] {
                let lastEnd = spans(text, start: 1).last!.end
                var protected = heard(text)
                check(protected.protectsHandoff(at: lastEnd + 4, forms: forms, pause: 2),
                      "CTX-R9: a later device suffix keeps the installer handoff deferral (\(text))")
                check(!protected.protectsHandoff(at: lastEnd + 30, forms: forms, pause: 2),
                      "CTX-R9: the deferral still expires on the unchanged phrase budget (\(text))")
                check(protected.boundary(rollover: false, quiet: 2, forms: forms),
                      "CTX-R9: the device suffix is the selected unfinished owner (\(text))")
                check(resume(&protected, "Computer", lastEnd: lastEnd, gap: 5.0) && protected.prefixCount == 5,
                      "CTX-R9: “Computer” after a 5 s device pause joins the later device owner (\(text))")
                // Without the value grammar the stale value prefix is still the first candidate; this shows
                // what the argument predicate changes (no device-pause join).
                var stale = heard(text)
                _ = stale.boundary(rollover: false, quiet: 2, forms: [untypedVolume] + devices)
                check(!resume(&stale, "Computer", lastEnd: lastEnd, gap: 5.0),
                      "CTX-R9 control: an ungrammatical value form taken first loses the device-pause join (\(text))")
            }
            // The value owner's own continuation grammar: streaming and complete values stay unfinished.
            let volumeArgument = ValueArgumentContinuation.predicate(for: .outputVolumePhrase)!
            for tail in [[], ["to"], ["minus"], ["down", "by"], ["twenty"], ["twenty", "five"], ["ten", "percent"],
                         ["ten", "per"], ["ten", "three", "times"], ["forty", "please"]] as [[String]] {
                check(volumeArgument(tail[...]), "CTX-R9: a possible value stays an unfinished owner: \(tail)")
            }
            for tail in [["nonsense"], ["nonsense", "show", "chat"], ["ten", "show", "chat"], ["to", "kitchen"]] as [[String]] {
                check(!volumeArgument(tail[...]), "CTX-R9: words that cannot be this value end the value owner: \(tail)")
            }
            let speedArgument = ValueArgumentContinuation.predicate(for: .setSpeedPhrase)!
            check(speedArgument(["to"][...]) && speedArgument(["ultra"][...]) && !speedArgument(["ten"][...]) && !speedArgument(["nonsense", "show"][...]),
                  "CTX-R9: Set speed uses its own named-choice grammar")
            // OI-178/OI-186: Set zoom stays unfinished through a streaming amount, unit and count,
            // but “in”/“out” after a bare “Zoom” is never an unfinished Set zoom. — Claude Opus 5.5
            let zoomArgument = ValueArgumentContinuation.predicate(for: .setZoomPhrase)!
            for tail in [[], ["to"], ["one", "hundred"], ["a", "hundred", "and"], ["150", "per"], ["150", "percent", "three", "times"]] as [[String]] {
                check(zoomArgument(tail[...]), "CTX-R9: a possible zoom amount stays an unfinished owner: \(tail)")
            }
            for tail in [["in"], ["out"], ["nonsense", "show", "chat"]] as [[String]] {
                check(!zoomArgument(tail[...]), "CTX-R9: words that cannot be a zoom amount end the Set zoom owner: \(tail)")
            }
            check(ValueArgumentContinuation.predicate(for: .showChatPhrase) == nil && ValueArgumentContinuation.predicate(for: .switchAppPhrase) == nil,
                  "CTX-R9: titles and app names keep accepting any words")
            // OWN-R9 (Astra finding 2 and the typed-value review): words already claimed across a value owner
            // are never authority for a different owner's effect (GateModel.reserveSpeech refuses it); the
            // claiming owner keeps its own revision path. A claim is admission evidence, not a proven write.
            let output = PhraseSlot.outputVolumePhrase.rawValue, video = PhraseSlot.pauseVideoPhrase.rawValue
            var claimedValue = heard("Set volume thirty")
            claimedValue.claim(0..<3, action: output)
            check(claimedValue.claimedAcrossCommandOwner(0..<3, action: video)
                  && claimedValue.claimedAcrossCommandOwner(0..<1, action: video),
                  "OWN-R9: value → fixed: another action cannot reserve words a value owner claimed")
            check(!claimedValue.claimedAcrossCommandOwner(0..<3, action: output),
                  "OWN-R9: the claiming value owner keeps its own revision path")
            var claimedFixed = heard("Set volume forty")
            claimedFixed.claim(0..<3, action: video)
            check(claimedFixed.claimedAcrossCommandOwner(0..<3, action: output),
                  "OWN-R9: fixed → value: a value cannot reserve words a fixed action already claimed")
            var independent = heard("Set volume thirty pause video")
            independent.claim(0..<3, action: output)
            check(!independent.claimedAcrossCommandOwner(3..<5, action: video),
                  "OWN-R9: truly later independent words stay eligible")
            var ordinary = heard("Pause video next track")
            ordinary.claim(0..<2, action: video)
            check(ordinary.claimedAcrossCommandOwner(0..<2, action: PhraseSlot.nextTrackPhrase.rawValue)
                  && !ordinary.claimedAcrossCommandOwner(2..<4, action: PhraseSlot.nextTrackPhrase.rawValue),
                  "F2: a fixed owner's same audio cannot become another effect; disjoint commands stay eligible")
            check(!claimedValue.claimedAcrossCommandOwner(0..<3, action: "sleepPhrase")
                  && !claimedValue.claimedAcrossCommandOwner(0..<3, action: "customScript"),
                  "OWN-R9: End keeps its priority and custom scripts keep their own owner rules")
            // Mixed provenance: an unclocked first claim (no measured audio) revised with measured spans, and the
            // converse (a measured claim revised with an unmeasured point). Both fall back to the claimed words,
            // as claimed() does, without promoting a point to timing.
            var unclocked = CommandRecognitionContext()
            _ = unclocked.update("Set volume thirty", timings: spans("Set volume thirty", start: 1), capturedAt: nil, inputTime: nil)
            unclocked.claim(0..<3, action: output)
            let measuredRevision = spans("Set volume forty", start: 1)
            _ = unclocked.update("Set volume forty", timings: measuredRevision, capturedAt: measuredRevision.last!.end,
                                 inputTime: measuredRevision.last!.end)
            check(unclocked.claimedAcrossCommandOwner(0..<3, action: video),
                  "OWN-R9: an unclocked value claim still guards its measured revision")
            var measuredFirst = heard("Set volume thirty")
            measuredFirst.claim(0..<3, action: output)
            let pointRevision: [(word: String, start: Double, end: Double)] = [("set", 1.0, 1.2), ("volume", 1.3, 1.5), ("forty", 1.6, 1.6)]
            _ = measuredFirst.update("Set volume forty", timings: pointRevision, capturedAt: 1.6, inputTime: 1.6)
            check(measuredFirst.claimedAcrossCommandOwner(0..<3, action: video),
                  "OWN-R9: a measured value claim still guards an unmeasured revision")
        }
        func shared<Value>(_ detector: SpokenValuePhrase<Value>, _ first: String, _ second: String, prefix: PhrasePattern) -> [Value] {
            exercise(detector, prefix: prefix, first: first, second: second).map(\.value)
        }
        check(shared(OutputCommandVolumePhrase(), "Set", "volume minus ten", prefix: .init(text: "Set volume", similar: false)) == [.relative(-10)],
              "Shared Mac volume parser preserves its exact prefix")
        check(shared(VolumeCommandPhrase(), "Video", "volume plus ten", prefix: .init(text: "Video volume", similar: false)) == [.relative(10)],
              "Shared video volume parser preserves its exact prefix")
        check(shared(ChatSpeedPhrase(), "Set", "speed fast", prefix: .init(text: "Set speed", similar: false)) == [.fast],
              "Shared named-value parser preserves its exact prefix")
        // A discarded target can refuse only its adjacent continuation, never authorise
        // a joined effect. Exercise the actual context and shared ownership resolver.
        do {
            typealias Form = CommandRecognitionContext.Form
            let output = PhrasePattern(slot: .outputVolumePhrase, text: "Volume", similar: false, dictionaries: .init())
            func form(_ phrase: String, _ slot: PhraseSlot) -> Form {
                let pattern = PhrasePattern(slot: slot, text: phrase, similar: false, dictionaries: .init())
                return Form(words: PhraseMatcher.words(phrase), takesArgument: true,
                    argument: ValueArgumentContinuation.predicate(for: slot), slot: slot, owner: pattern.ownerKey)
            }
            let forms = [form("Spotify volume", .spotifyVolumePhrase), form("Volume", .outputVolumePhrase)]
            func discarded(_ text: String, native: Bool, forms: [Form], continuous: Bool = true) -> CommandRecognitionContext {
                var view = CommandRecognitionContext()
                let words = native ? spans(text, start: 1) : PhraseMatcher.words(text).map { (word: $0, start: 1.0, end: 1.0) }
                _ = view.update(text, timings: words, capturedAt: 100, inputTime: words.last!.end, nativePoints: native, forms: forms)
                return view.discardedBoundaryContext(forms: forms, continuous: continuous, quiet: nil)
            }
            func outputRun(_ view: inout CommandRecognitionContext, capture: Double = 100.9,
                           native: Bool = true, text: String = "Volume plus ten", start: Double = 1, forms: [Form]) -> [VolumeAdjustment] {
                let words = native ? spans(text, start: start) : PhraseMatcher.words(text).map { (word: $0, start: 1.0, end: 1.0) }
                _ = view.update(text, timings: words, capturedAt: capture, inputTime: words.last!.end, nativePoints: native, forms: forms)
                let arguments = ValueArgumentEvidence.arguments(in: view.text, timings: view.spans, patterns: [output])
                let refused = view.contestedVolumeArguments(arguments)
                let sequence = DirectCommandSequence(text: view.text, timings: view.spans, patterns: [output], arguments: arguments, refusing: refused)
                for argument in refused { check(sequence.ownership(of: argument.range, owner: output.ownerKey) == .conflict, "Contested Output reports conflict") }
                var parser = OutputCommandVolumePhrase()
                parser.audio(level: 0.2, seconds: 0.1, at: 0)
                parser.update(view.text, at: capture, timings: view.spans, commandSequence: sequence)
                return parser.poll(at: capture, prefixes: [output], freshWordsFrom: view.prefixCount, utteranceEnded: true).map(\.value)
            }
            for continuous in [false, true] {
                for native in [false, true] {
                    var view = discarded("Spotify", native: native, forms: forms, continuous: continuous)
                    check(outputRun(&view, native: native, forms: forms).isEmpty, "An adjacent discarded Spotify head cannot change Output")
                    check(outputRun(&view, capture: 110, native: native, text: "Volume plus twenty.", forms: forms).isEmpty,
                        "A late same-group revision cannot reopen the contested occurrence")
                }
            }
            for oldNative in [false, true] {
                for newNative in [false, true] {
                    var view = discarded("Spotify", native: oldNative, forms: forms)
                    check(outputRun(&view, native: oldNative, forms: forms).isEmpty, "Acquire first contested occurrence")
                    view = view.discardedBoundaryContext(forms: forms, continuous: true, quiet: nil)
                    check(outputRun(&view, capture: 110, native: newNative, forms: forms) == [.relative(10)],
                        "A new group outside the ORIGINAL gap stays independent (\(oldNative),\(newNative))")
                }
            }
            for head in ["Weather", "Wrong", "Spotify unrelated"] {
                var view = discarded(head, native: false, forms: forms)
                check(outputRun(&view, forms: forms) == [.relative(10)], "Unrelated history never vetoes Output: " + head)
            }
            var stale = discarded("Spotify", native: false, forms: forms)
            check(outputRun(&stale, capture: 103, forms: forms) == [.relative(10)], "Outside the existing continuation gap is independent")
            var disabled = discarded("Spotify", native: false, forms: [forms[1]])
            check(outputRun(&disabled, forms: [forms[1]]) == [.relative(10)], "Disabled media owner leaves no contention")
            var restarted = CommandRecognitionContext()
            check(outputRun(&restarted, forms: forms) == [.relative(10)], "True capture restart has no old contention")
            for (head, phrase, slot) in [("YouTube", "YouTube volume", PhraseSlot.youtubeVolumePhrase),
                                         ("Video", "Video volume", .youtubeVolumePhrase),
                                         ("Spot a five", "Spot a five volume", .spotifyVolumePhrase),
                                         ("Player", "Player volume", .spotifyVolumePhrase)] {
                let active = [form(phrase, slot), forms[1]]
                var view = discarded(head, native: false, forms: active)
                check(outputRun(&view, forms: active).isEmpty, "Registered media/spelling owner keeps its tail: " + phrase)
            }
            // A measured head may keep waiting while the provider publishes an untimed
            // first word. Its first arrival bounds refusal, even if the revision is later.
            func retainedHead() -> CommandRecognitionContext {
                var view = CommandRecognitionContext()
                let old = spans("Spotify", start: 1)
                _ = view.update("Spotify", timings: old, capturedAt: 100, inputTime: old.last!.end, forms: forms)
                let refusal = view.discardedBoundaryContext(forms: forms, continuous: true, quiet: nil)
                check(view.boundary(rollover: true, quiet: nil, forms: forms), "Retain the measured Spotify head")
                view.retainBoundaryRefusals(from: refusal)
                return view
            }
            for alignLater in [false, true] {
                var view = retainedHead()
                check(outputRun(&view, capture: 101.9, native: false, text: "Volume", forms: forms).isEmpty,
                    "First untimed related arrival never authorises Output")
                check(view.needsFreshWords && view.text == "Spotify", "Untimed arrival does not join recognized text")
                check(outputRun(&view, capture: 102.1, native: false, forms: forms).isEmpty,
                    "The same untimed revision after the old-head gap stays refused")
                if alignLater {
                    _ = outputRun(&view, capture: 102.7, forms: forms)
                    // The untimed revision has already refused continuity; measured clocks
                    // arriving afterwards cannot fabricate the discarded old head.
                    check(view.text == "Volume plus ten", "A refused join cannot later invent old words")
                }
            }
            var measuredRevision = retainedHead()
            _ = outputRun(&measuredRevision, capture: 101.9, native: false, text: "Volume", forms: forms)
            check(outputRun(&measuredRevision, capture: 102.7, forms: forms).isEmpty,
                "A genuinely aligned later revision still cannot run Output")
            check(measuredRevision.text == "Spotify Volume plus ten", "Native alignment keeps the original Spotify owner")
            var spotifyParser = SpotifyCommandVolumePhrase()
            spotifyParser.audio(level: 0.2, seconds: 0.1, at: measuredRevision.commandTime(1.8))
            spotifyParser.update(measuredRevision.text, at: 102.7, timings: measuredRevision.spans)
            check(spotifyParser.poll(at: 102.7, prefixes: [prefix], freshWordsFrom: measuredRevision.prefixCount,
                utteranceEnded: true).map(\.value) == [.relative(10)], "Only native alignment may complete Spotify")
            var firstLate = retainedHead()
            check(outputRun(&firstLate, capture: 103, native: false, forms: forms) == [.relative(10)],
                "The FIRST fresh arrival outside the head gap is independent Output")
            for head in ["Show chat Spotify", "Open app Spotify"] {
                var view = CommandRecognitionContext()
                let words = PhraseMatcher.words(head).map { (word: $0, start: 1.0, end: 1.0) }
                _ = view.update(head, timings: words, capturedAt: 100, inputTime: 1, forms: forms)
                view = view.discardedBoundaryContext(forms: forms, continuous: true, quiet: nil,
                    protectedTitle: head.hasPrefix("Show") ? 0..<2 : nil,
                    pendingAppName: head.hasPrefix("Open") ? 0..<3 : nil)
                check(outputRun(&view, forms: forms) == [.relative(10)],
                    "A protected title/app-name suffix never seeds a media refusal: " + head)
            }
            // Inert review witness: these are revisions of one recognition hypothesis,
            // with no second listener boundary. Host arrival can refuse, never join.
            for intermediate in [false, true] {
                var sameHypothesis = retainedHead()
                _ = outputRun(&sameHypothesis, capture: 101.9, native: false, text: "Volume", forms: forms)
                if intermediate {
                    _ = outputRun(&sameHypothesis, capture: 102.5, native: false, text: "Volume plus", forms: forms)
                }
                check(outputRun(&sameHypothesis, capture: 104, native: false, forms: forms).isEmpty,
                    "WITNESS: late same-hypothesis completion stays refused, intermediate=\(intermediate)")
            }
            var realBoundary = retainedHead()
            _ = outputRun(&realBoundary, capture: 101.9, native: false, text: "Volume", forms: forms)
            let evidence = realBoundary.discardedBoundaryContext(forms: forms, continuous: true, quiet: nil)
            if realBoundary.boundary(rollover: true, quiet: nil, forms: forms) {
                realBoundary.retainBoundaryRefusals(from: evidence)
            } else { realBoundary = evidence }
            check(outputRun(&realBoundary, capture: 104, native: false, forms: forms) == [.relative(10)],
                "WITNESS: a real new listener boundary outside the original gap releases a fresh occurrence")
            var measuredIndependent = discarded("Spotify", native: false, forms: forms)
            check(outputRun(&measuredIndependent, forms: forms).isEmpty, "WITNESS: first measured argument acquired contention")
            check(outputRun(&measuredIndependent, capture: 104, start: 4.1, forms: forms) == [.relative(10)],
                "WITNESS: nonoverlapping measured occurrence in one stream remains independent")
            // Detached claims preserve the exact old physical recording for ALL owners,
            // while adjacent half-open intervals and genuinely later words remain fresh.
            let whole = spans("Spotify volume plus ten", start: 1)
            var completed = CommandRecognitionContext()
            _ = completed.update("Spotify volume plus ten", timings: whole, capturedAt: 100, inputTime: whole.last!.end, forms: forms)
            completed.claim(0..<whole.count, action: PhraseSlot.spotifyVolumePhrase.rawValue)
            completed.endUtterance()
            for tail in [false, true] {
                var replay = completed.discardedBoundaryContext(forms: forms, continuous: true, quiet: nil)
                let words = tail ? Array(whole.dropFirst()) : whole
                let text = tail ? "Volume plus ten" : "Spotify volume plus ten"
                _ = replay.update(text, timings: words, capturedAt: 100, inputTime: whole.last!.end, forms: forms)
                check(!replay.permitsNewOccurrence(in: 0..<words.count), "Same recorded full/suffix audio never replays")
            }
            for delay in [whole.last!.end - whole.first!.start, 10] {
                var fresh = completed.discardedBoundaryContext(forms: forms, continuous: true, quiet: nil)
                _ = fresh.update("Spotify volume plus ten", timings: whole, capturedAt: 100 + delay, inputTime: whole.last!.end, forms: forms)
                check(fresh.permitsNewOccurrence(in: 0..<whole.count), "Adjacent or later distinct measured speech remains eligible")
            }
        }
        if !failed.isEmpty { print(failed.joined(separator: "\n")); exit(1) }
        print("Value rollover: \(checks) checks passed")
        #endif
    }
}
