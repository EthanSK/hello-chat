// R9 (GPT-6.2 Astra findings 2 and 3): typed parsed-value ownership through the shared resolver,
// and the full-owner written-sign grammar, exercised through the real value detectors
// (recognition prefixes, dictionary expansion, commands, completeArguments and poll). Synthetic
// text only; every result is an inert value. No device, audio, player, receipt, app or settings
// action exists in this target. UNRUN: written source-only, never compiled or executed here.
// — Claude Opus 5.5
import Foundation

@main enum ValueOwnershipTests {
    static func main() {
        var checks = 0, failed: [String] = []
        func check(_ value: Bool, _ name: String) { if !value { failed.append(name) }; checks += 1 }

        let config = PhraseConfiguration(rows: [.outputVolumePhrase: ["Set volume"], .spotifyVolumePhrase: ["Spotify volume"],
                                                .youtubeVolumePhrase: ["YouTube volume"]])
        let dictionaries = PhraseDictionaries(savedByTrigger: [:], active: config)
        let output = PhrasePattern(slot: .outputVolumePhrase, text: "Set volume", similar: true, dictionaries: dictionaries)
        let spotify = PhrasePattern(slot: .spotifyVolumePhrase, text: "Spotify volume", similar: true, dictionaries: dictionaries)
        let youtube = PhrasePattern(slot: .youtubeVolumePhrase, text: "YouTube volume", similar: true, dictionaries: dictionaries)
        let exactOutput = PhrasePattern(slot: .outputVolumePhrase, text: "Set volume", similar: false, dictionaries: .init())

        // One detector frame on a text-only clock, exactly as GateModel polls it.
        func frame<Value>(_ detector: inout SpokenValuePhrase<Value>, _ text: String, at time: Double, prefixes: [PhrasePattern],
                          sequence: DirectCommandSequence? = nil, decisions: inout [String]) -> [SpokenValuePhrase<Value>.Command] {
            detector.update(text, at: time, timings: nil, commandSequence: sequence)
            var heard: [String] = []   // onDecision is escaping; never capture the inout list itself.
            let result = detector.poll(at: time, prefixes: prefixes) { heard.append($0) }
            decisions += heard
            return result
        }
        func values<Value>(_ initial: SpokenValuePhrase<Value>, _ prefix: PhrasePattern, _ text: String) -> [Value] {
            var detector = initial, decisions: [String] = []
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            return frame(&detector, text, at: 1, prefixes: [prefix], decisions: &decisions).map(\.value)
        }

        // MARK: Finding 2 — typed parsed-value ownership

        do {
            // A synthetic Pause video alias “Set” and the stock “Set volume” on “Set volume 40”.
            let pauseAlias = PhrasePattern(text: "Set", similar: false, slot: .pauseVideoPhrase)
            let text = "Set volume 40"
            let arguments = OutputCommandVolumePhrase().completeArguments(in: text, timings: nil, prefixes: [exactOutput])
            check(arguments == [DirectCommandSequence.Argument(range: 0..<3, trigger: 0..<2, owner: exactOutput.ownerKey, exact: true)],
                  "OWN-R9: the parser reports the full span, its own trigger, owner and exact match kind")
            for order in [[pauseAlias, exactOutput], [exactOutput, pauseAlias]] {
                for typed in [true, false] {
                    let sequence = typed ? DirectCommandSequence(text: text, patterns: order, arguments: arguments)
                        : DirectCommandSequence(text: text, patterns: order, completeArguments: arguments.map(\.range))
                    let label = "\(order.map(\.text)) typed \(typed)"
                    check(sequence.ownership(of: 0..<3, owner: exactOutput.ownerKey) == .owned,
                          "OWN-R9: “Set volume 40” belongs to Set volume in either order (\(label))")
                    check(sequence.ownership(of: 0..<1, owner: pauseAlias.ownerKey) == .elsewhere,
                          "OWN-R9: the shorter same-start alias “Set” never inherits the value (\(label))")
                }
            }
            // The full detector: Set volume runs once with −/+ grammar intact; the alias owns nothing here.
            var detector = OutputCommandVolumePhrase(), decisions: [String] = []
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            let sequence = DirectCommandSequence(text: text, patterns: [pauseAlias, exactOutput], arguments: arguments)
            let result = frame(&detector, text, at: 1, prefixes: [exactOutput], sequence: sequence, decisions: &decisions)
            check(result.map(\.value) == [.absolute(40)] && result.first?.range == 0..<3,
                  "OWN-R9: one Set volume effect with the correct argument")
        }
        do {
            // Match kind: a dictionary spelling is approximate (rank 0) and keeps its registered owner.
            let spelled = OutputCommandVolumePhrase().completeArguments(in: "Set the volume 40", timings: nil, prefixes: [output])
            check(spelled.count == 1 && spelled.first?.owner == output.ownerKey && spelled.first?.exact == false && spelled.first?.range == 0..<4,
                  "OWN-R9: a dictionary spelling keeps the Set volume owner and is never an exact trigger")
            let exact = OutputCommandVolumePhrase().completeArguments(in: "Set volume 40", timings: nil, prefixes: [output])
            check(exact.first?.exact == true, "OWN-R9: the registered wording itself is an exact trigger")
            // An exact registered phrase of another action on the same full span outranks the parsed value.
            let alias = PhrasePattern(text: "Set the volume forty", similar: false, slot: .playVideoPhrase)
            let typed = OutputCommandVolumePhrase().completeArguments(in: "Set the volume forty", timings: nil, prefixes: [output])
            for order in [[alias, output], [output, alias]] {
                let sequence = DirectCommandSequence(text: "Set the volume forty", patterns: order, arguments: typed)
                check(sequence.ownership(of: 0..<4, owner: alias.ownerKey) == .owned
                      && sequence.ownership(of: 0..<4, owner: output.ownerKey) == .elsewhere,
                      "OWN-R9: an exact whole-phrase alias beats an approximate parsed value in either order")
            }
        }
        do {
            // An earlier admitted partial “Set volume” is revised into “Set volume forty”, which is separately
            // registered as another fixed owner. The shared final recheck withdraws the value: no write, no cue.
            let fixed = PhrasePattern(text: "Set volume forty", similar: false, slot: .pauseVideoPhrase)
            var detector = OutputCommandVolumePhrase(), decisions: [String] = []
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            for order in [[fixed, exactOutput], [exactOutput, fixed]] {
                detector.reset(); detector.audio(level: 0.2, seconds: 0.1, at: 0); decisions = []
                let partial = DirectCommandSequence(text: "Set volume", patterns: order,
                    arguments: detector.completeArguments(in: "Set volume", timings: nil, prefixes: [exactOutput]))
                check(frame(&detector, "Set volume", at: 1, prefixes: [exactOutput], sequence: partial, decisions: &decisions).isEmpty,
                      "OWN-R9: the partial prefix alone writes nothing")
                let revisedText = "Set volume forty"
                let revised = DirectCommandSequence(text: revisedText, patterns: order,
                    arguments: detector.completeArguments(in: revisedText, timings: nil, prefixes: [exactOutput]))
                check(revised.ownership(of: 0..<3, owner: fixed.ownerKey) == .owned,
                      "OWN-R9: the registered fixed phrase is the one winner of the complete range (\(order.map(\.text)))")
                let result = frame(&detector, revisedText, at: 2, prefixes: [exactOutput], sequence: revised, decisions: &decisions)
                check(result.isEmpty && decisions.contains(where: { $0 == "rejected_owned" || $0 == "prefix_rejected_owned" }),
                      "OWN-R9: the earlier partial never confers ownership of the later exact action (\(order.map(\.text)))")
            }
            // After an admitted value (a reservation, not proof of a completed write), the revised words
            // are never authority for another effect: the earlier receipt is invalidated (not
            // retargeted), and the fixed owner wins the words.
            detector.reset(); detector.audio(level: 0.2, seconds: 0.1, at: 0); decisions = []
            let first = DirectCommandSequence(text: "Set volume thirty", patterns: [fixed, exactOutput],
                arguments: detector.completeArguments(in: "Set volume thirty", timings: nil, prefixes: [exactOutput]))
            let written = frame(&detector, "Set volume thirty", at: 1, prefixes: [exactOutput], sequence: first, decisions: &decisions)
            check(written.map(\.value) == [.absolute(30)] && written.first?.revised == false, "OWN-R9: the first value is admitted once")
            let second = DirectCommandSequence(text: "Set volume forty", patterns: [fixed, exactOutput],
                arguments: detector.completeArguments(in: "Set volume forty", timings: nil, prefixes: [exactOutput]))
            let withdrawn = frame(&detector, "Set volume forty", at: 2, prefixes: [exactOutput], sequence: second, decisions: &decisions)
            check(withdrawn.count == 1 && withdrawn[0].id == written.first?.id && withdrawn[0].invalid && withdrawn[0].revised
                  && withdrawn[0].value == .absolute(30),
                  "OWN-R9: a written value revised into another owner's phrase is invalidated, never applied as forty")
            check(frame(&detector, "Set volume forty.", at: 3, prefixes: [exactOutput], sequence: second, decisions: &decisions).isEmpty,
                  "OWN-R9: the withdrawn occurrence never replays")
            // Ordinary revision identity is unchanged when no other owner registers the revised words.
            detector.reset(); detector.audio(level: 0.2, seconds: 0.1, at: 0)
            let plainA = DirectCommandSequence(text: "Set volume thirty", patterns: [exactOutput],
                arguments: detector.completeArguments(in: "Set volume thirty", timings: nil, prefixes: [exactOutput]))
            let a = frame(&detector, "Set volume thirty", at: 1, prefixes: [exactOutput], sequence: plainA, decisions: &decisions)
            let plainB = DirectCommandSequence(text: "Set volume forty", patterns: [exactOutput],
                arguments: detector.completeArguments(in: "Set volume forty", timings: nil, prefixes: [exactOutput]))
            let b = frame(&detector, "Set volume forty", at: 2, prefixes: [exactOutput], sequence: plainB, decisions: &decisions)
            check(b.count == 1 && b[0].id == a.first?.id && b[0].revised && !b[0].invalid && b[0].value == .absolute(40),
                  "OWN-R9: an unowned revision keeps one receipt and retargets its value")
            // A truly separate later “Set volume forty” is a new occurrence with its own receipt.
            let laterText = "Set volume forty. Set volume forty"
            let later = DirectCommandSequence(text: laterText, patterns: [exactOutput],
                arguments: detector.completeArguments(in: laterText, timings: nil, prefixes: [exactOutput]))
            let separate = frame(&detector, laterText, at: 3, prefixes: [exactOutput], sequence: later, decisions: &decisions)
            check(separate.count == 1 && separate[0].id != a.first?.id && !separate[0].revised && separate[0].value == .absolute(40)
                  && separate[0].range == 3..<6,
                  "OWN-R9: a separate later value still counts once")
        }
        do {
            // An honest equal conflict: two different actions register the same exact trigger.
            let other = PhrasePattern(text: "Set volume", similar: false, slot: .youtubeVolumePhrase)
            let text = "Set volume 40"
            let typed = OutputCommandVolumePhrase().completeArguments(in: text, timings: nil, prefixes: [exactOutput])
                + VolumeCommandPhrase().completeArguments(in: text, timings: nil, prefixes: [other])
            for order in [[exactOutput, other], [other, exactOutput]] {
                let sequence = DirectCommandSequence(text: text, patterns: order, arguments: typed)
                check(sequence.ownership(of: 0..<3, owner: exactOutput.ownerKey) == .conflict
                      && sequence.ownership(of: 0..<3, owner: other.ownerKey) == .conflict,
                      "OWN-R9: equal owners stay an honest conflict in either order")
                var detector = OutputCommandVolumePhrase(), decisions: [String] = []
                detector.audio(level: 0.2, seconds: 0.1, at: 0)
                // The tie can be reported at the prefix (“prefix_rejected_conflict”) or the value recheck.
                check(frame(&detector, text, at: 1, prefixes: [exactOutput], sequence: sequence, decisions: &decisions).isEmpty
                      && decisions.contains { $0.hasSuffix("rejected_conflict") },
                      "OWN-R9: a conflicted value writes nothing and is logged as a conflict")
            }
        }

        do {
            // OI197 (Astra post-delivery trace): containment-then-rank can form a cycle on one span. In
            // “alpha bravo charlie forty”, A (a saved Pause music spelling, 0..<3, approximate) contains
            // B (an exact Pause video alias, 1..<3) and C (the exact Output trigger, 2..<3); B outranks D
            // (the parsed Output value, 2..<4) where they partly overlap; D outranks A. Every candidate
            // loses, and ownership used to answer “owned” to all of them. No survivor settles any of
            // those losses, so each is an explicit conflict: no admission for any of the three actions, in all six registration
            // orders, through the real PhraseConfiguration and PhraseDictionaries, the real Output
            // parser's completeArguments and the real fixed detectors. Cue, receipt, journal and effect
            // all follow admission, so zero admission is zero of each here; the native runner counts them
            // at the sink. Controls: an unrelated later command accepts once, a clear winner still wins,
            // and an unregistered test-local pattern with no registered overlap stays owned. Synthetic
            // words only; no linguistic filter. UNRUN. — Claude Opus 5.5
            let rows: [PhraseSlot: [String]] = [.pauseMusicPhrase: ["Pause music"], .pauseVideoPhrase: ["Pause video", "bravo charlie"],
                                                .outputVolumePhrase: ["charlie"], .playMusicPhrase: ["Play music"]]
            let configuration = PhraseConfiguration(rows: rows)
            let effective = PhraseDictionaries(savedByTrigger: [PhraseSlot.pauseMusicPhrase.rawValue: ["alpha bravo charlie"]],
                                               active: configuration)
            check(configuration.issues.isEmpty
                  && configuration.phrases(for: .pauseVideoPhrase) == ["Pause video", "bravo charlie"]
                  && configuration.phrases(for: .outputVolumePhrase) == ["charlie"]
                  && effective[PhraseList.key("Pause music")]?.contains("alpha bravo charlie") == true,
                  "OI197 precondition: three distinct enabled triggers and the saved Pause music spelling")
            func registered(_ slot: PhraseSlot, _ text: String) -> PhrasePattern {
                PhrasePattern(slot: slot, text: text, similar: true, dictionaries: effective)
            }
            let music = registered(.pauseMusicPhrase, "Pause music"), video = registered(.pauseVideoPhrase, "bravo charlie")
            let level = registered(.outputVolumePhrase, "charlie"), play = registered(.playMusicPhrase, "Play music")
            let local = PhrasePattern(text: "delta echo", similar: false, slot: .zoomInPhrase)   // never registered
            // One fixed detector, one fresh frame: the word ranges it admits (an inert count, nothing runs).
            func admitted(_ pattern: PhrasePattern, _ text: String, _ sequence: DirectCommandSequence) -> [Range<Int>] {
                var detector = StandaloneWake()
                detector.audio(level: 0.2, seconds: 0.1, at: 1)
                detector.update(text, at: 1, commandSequence: sequence)
                guard detector.poll(at: 1, phrase: pattern.text, similar: pattern.similar, patterns: [pattern],
                                    collectOccurrences: true) else { return [] }
                return detector.occurrences.map(\.words)
            }
            let registry = [music, video, level]
            let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]].map { $0.map { registry[$0] } }
            check(Set(orders.map { $0.map(\.ownerKey) }).count == 6, "OI197: all six registration orders are distinct")
            for order in orders {
                let patterns = order + [play]
                let label = order.map(\.text).description
                for text in ["alpha bravo charlie forty", "alpha bravo charlie forty play music", "alpha bravo charlie forty delta echo"] {
                    let typed = OutputCommandVolumePhrase().completeArguments(in: text, timings: nil, prefixes: [level])
                    check(typed.count == 1 && typed.first?.range == 2..<4 && typed.first?.trigger == 2..<3
                          && typed.first?.owner == level.ownerKey && typed.first?.exact == true,
                          "OI197 precondition: the real parser reports D = charlie forty (\(text), \(label))")
                    let sequence = DirectCommandSequence(text: text, patterns: patterns, arguments: typed)
                    check(sequence.ownership(of: 0..<3, owner: music.ownerKey) == .conflict
                          && sequence.ownership(of: 1..<3, owner: video.ownerKey) == .conflict
                          && sequence.ownership(of: 2..<3, owner: level.ownerKey) == .conflict
                          && sequence.ownership(of: 2..<4, owner: level.ownerKey) == .conflict,
                          "OI197: losses that no survivor settles are a conflict, never owned (\(text), \(label))")
                    check(admitted(music, text, sequence).isEmpty && admitted(video, text, sequence).isEmpty,
                          "OI197: neither fixed action is admitted on the conflicted words (\(text), \(label))")
                    var detector = OutputCommandVolumePhrase(), decisions: [String] = []
                    detector.audio(level: 0.2, seconds: 0.1, at: 0)
                    check(frame(&detector, text, at: 1, prefixes: [level], sequence: sequence, decisions: &decisions).isEmpty
                          && decisions.contains { $0.hasSuffix("rejected_conflict") },
                          "OI197: the parsed value is refused and reported as a conflict (\(text), \(label))")
                    if text.hasSuffix("play music") {
                        check(sequence.ownership(of: 4..<6, owner: play.ownerKey) == .owned && admitted(play, text, sequence) == [4..<6],
                              "OI197 control: an unrelated later command is admitted exactly once (\(label))")
                    }
                    if text.hasSuffix("delta echo") {
                        check(sequence.ownership(of: 4..<6, owner: local.ownerKey) == .owned && admitted(local, text, sequence) == [4..<6],
                              "OI197 control: an unregistered pattern with no registered overlap stays owned (\(label))")
                        check(sequence.ownership(of: 1..<3, owner: local.ownerKey) == .conflict,
                              "OI197 control: unregistered words inside the conflicted component are not owned (\(label))")
                    }
                }
                // Clear winners in the same registry: without the amount A contains B and C; without A's
                // first word B is exact over the parsed value where they partly overlap.
                let whole = "alpha bravo charlie"
                let wholeSequence = DirectCommandSequence(text: whole, patterns: patterns,
                    arguments: OutputCommandVolumePhrase().completeArguments(in: whole, timings: nil, prefixes: [level]))
                check(wholeSequence.ownership(of: 0..<3, owner: music.ownerKey) == .owned
                      && wholeSequence.ownership(of: 1..<3, owner: video.ownerKey) == .elsewhere
                      && admitted(music, whole, wholeSequence) == [0..<3] && admitted(video, whole, wholeSequence).isEmpty,
                      "OI197 control: the longer spelling is the one clear winner (\(label))")
                let tail = "bravo charlie forty"
                let tailTyped = OutputCommandVolumePhrase().completeArguments(in: tail, timings: nil, prefixes: [level])
                let tailSequence = DirectCommandSequence(text: tail, patterns: patterns, arguments: tailTyped)
                var tailDetector = OutputCommandVolumePhrase(), tailDecisions: [String] = []
                tailDetector.audio(level: 0.2, seconds: 0.1, at: 0)
                check(tailTyped.count == 1 && tailSequence.ownership(of: 0..<2, owner: video.ownerKey) == .owned
                      && tailSequence.ownership(of: 1..<3, owner: level.ownerKey) == .elsewhere
                      && admitted(video, tail, tailSequence) == [0..<2]
                      && frame(&tailDetector, tail, at: 1, prefixes: [level], sequence: tailSequence, decisions: &tailDecisions).isEmpty,
                      "OI197 control: an exact alias still beats a partly overlapping parsed value (\(label))")
            }

            // OI197-E (Astra r10 01:32 finding 1): an unrelated exact command on later words must not
            // hide the cycle. “forty delta” is an enabled Next track alias. In “alpha bravo charlie forty
            // delta” E (3..<5, exact) beats D where they partly overlap and survives, so A, B, C and D all
            // share E's overlap component while A and B never touch E. The cycle's own words stay one
            // conflict, E is the one clear winner of its own words, and the losing value never applies.
            // Every registration order of A/B/C, with E registered first and last. UNRUN. — Claude Opus 5.5
            var rowsWithNext = rows
            rowsWithNext[.nextTrackPhrase] = ["Next track", "forty delta"]
            let configurationWithNext = PhraseConfiguration(rows: rowsWithNext)
            let effectiveWithNext = PhraseDictionaries(savedByTrigger: [PhraseSlot.pauseMusicPhrase.rawValue: ["alpha bravo charlie"]],
                                                       active: configurationWithNext)
            check(configurationWithNext.issues.isEmpty
                  && configurationWithNext.phrases(for: .nextTrackPhrase) == ["Next track", "forty delta"]
                  && effectiveWithNext[PhraseList.key("Pause music")]?.contains("alpha bravo charlie") == true,
                  "OI197-E precondition: the Next track alias is enabled beside the saved Pause music spelling")
            func withNext(_ slot: PhraseSlot, _ text: String) -> PhrasePattern {
                PhrasePattern(slot: slot, text: text, similar: true, dictionaries: effectiveWithNext)
            }
            let musicE = withNext(.pauseMusicPhrase, "Pause music"), videoE = withNext(.pauseVideoPhrase, "bravo charlie")
            let levelE = withNext(.outputVolumePhrase, "charlie"), next = withNext(.nextTrackPhrase, "forty delta")
            let registryE = [musicE, videoE, levelE]
            let ordersE = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]].map { $0.map { registryE[$0] } }
            for order in ordersE {
                for patterns in [[next] + order, order + [next]] {
                    let label = patterns.map(\.text).description
                    let text = "alpha bravo charlie forty delta"
                    let typed = OutputCommandVolumePhrase().completeArguments(in: text, timings: nil, prefixes: [levelE])
                    check(typed.count == 1 && typed.first?.range == 2..<4 && typed.first?.trigger == 2..<3
                          && typed.first?.owner == levelE.ownerKey && typed.first?.exact == true,
                          "OI197-E precondition: the real parser still reports D = charlie forty before delta (\(label))")
                    let sequence = DirectCommandSequence(text: text, patterns: patterns, arguments: typed)
                    check(sequence.ownership(of: 0..<3, owner: musicE.ownerKey) == .conflict
                          && sequence.ownership(of: 1..<3, owner: videoE.ownerKey) == .conflict
                          && sequence.ownership(of: 2..<3, owner: levelE.ownerKey) == .conflict,
                          "OI197-E: a survivor reached only through losses never settles the cycle's words (\(label))")
                    check(admitted(musicE, text, sequence).isEmpty && admitted(videoE, text, sequence).isEmpty,
                          "OI197-E: neither Pause music nor Pause video is admitted (\(label))")
                    check(sequence.ownership(of: 3..<5, owner: next.ownerKey) == .owned && admitted(next, text, sequence) == [3..<5]
                          && sequence.ownership(of: 2..<4, owner: levelE.ownerKey) == .elsewhere,
                          "OI197-E: the exact Next track alias is the one clear winner of its own words (\(label))")
                    var detector = OutputCommandVolumePhrase(), decisions: [String] = []
                    detector.audio(level: 0.2, seconds: 0.1, at: 0)
                    check(frame(&detector, text, at: 1, prefixes: [levelE], sequence: sequence, decisions: &decisions).isEmpty
                          && decisions.contains { $0.hasSuffix("rejected_conflict") || $0.hasSuffix("rejected_owned") },
                          "OI197-E: the losing parsed value never applies (\(label))")
                    // Control: without the saved spelling's first word there is no cycle, and the two
                    // unrelated clear winners on either side of the settled loser both still run.
                    let control = "bravo charlie forty delta"
                    let controlSequence = DirectCommandSequence(text: control, patterns: patterns,
                        arguments: OutputCommandVolumePhrase().completeArguments(in: control, timings: nil, prefixes: [levelE]))
                    check(controlSequence.ownership(of: 0..<2, owner: videoE.ownerKey) == .owned
                          && controlSequence.ownership(of: 2..<4, owner: next.ownerKey) == .owned
                          && controlSequence.ownership(of: 1..<3, owner: levelE.ownerKey) == .elsewhere
                          && admitted(videoE, control, controlSequence) == [0..<2] && admitted(next, control, controlSequence) == [2..<4],
                          "OI197-E control: clear winners on both sides of a settled loser both run (\(label))")
                }
            }
        }

        do {
            // R12 G2 (Gemini 4 Neon; reproduced in all six orders by GPT-6.2 Astra's R10 witness): two
            // acyclic shapes that R10 turned into conflicts. Real PhraseConfiguration, PhraseDictionaries
            // and fixed detectors; every registration order. Synthetic words only. UNRUN. — Claude Opus 5.5
            func admitted(_ patterns: [PhrasePattern], _ text: String, _ sequence: DirectCommandSequence) -> [Range<Int>] {
                var detector = StandaloneWake()
                detector.audio(level: 0.2, seconds: 0.1, at: 1)
                detector.update(text, at: 1, commandSequence: sequence)
                guard let first = patterns.first, detector.poll(at: 1, phrase: first.text, similar: first.similar,
                    patterns: patterns, collectOccurrences: true) else { return [] }
                return detector.occurrences.map(\.words)
            }
            let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
            let text = "alpha bravo charlie delta"
            // Acyclic chain: A (a saved Pause music spelling, 0..<3, approximate) contains B (the exact
            // Pause video alias, 0..<2); E (the exact Next track alias, 2..<4) beats A where they partly
            // overlap. B's only defeater has lost to a real winner, and B and E are disjoint.
            let rows: [PhraseSlot: [String]] = [.pauseMusicPhrase: ["Pause music"], .pauseVideoPhrase: ["Pause video", "alpha bravo"],
                                                .nextTrackPhrase: ["Next track", "charlie delta"]]
            let configuration = PhraseConfiguration(rows: rows)
            let effective = PhraseDictionaries(savedByTrigger: [PhraseSlot.pauseMusicPhrase.rawValue: ["alpha bravo charlie"]],
                                               active: configuration)
            check(configuration.issues.isEmpty && effective[PhraseList.key("Pause music")]?.contains("alpha bravo charlie") == true,
                  "G2 precondition: three enabled owners and the saved Pause music spelling, no configuration issue")
            let a = PhrasePattern(slot: .pauseMusicPhrase, text: "Pause music", similar: true, dictionaries: effective)
            let b = PhrasePattern(slot: .pauseVideoPhrase, text: "alpha bravo", similar: false, dictionaries: effective)
            let e = PhrasePattern(slot: .nextTrackPhrase, text: "charlie delta", similar: false, dictionaries: effective)
            for order in orders.map({ $0.map { [a, b, e][$0] } }) {
                let label = order.map(\.text).description
                let sequence = DirectCommandSequence(text: text, patterns: order)
                check(sequence.ownership(of: 0..<2, owner: b.ownerKey) == .owned
                      && sequence.ownership(of: 2..<4, owner: e.ownerKey) == .owned
                      && sequence.ownership(of: 0..<3, owner: a.ownerKey) == .elsewhere,
                      "G2-acyclic: a defeated bridge no longer blocks the uncontested left action (\(label))")
                check(admitted([b], text, sequence) == [0..<2] && admitted([e], text, sequence) == [2..<4]
                      && admitted([a], text, sequence).isEmpty,
                      "G2-acyclic: exactly one action per owned range, the losing spelling never runs (\(label))")
                // Control: with the Next track alias not registered (disabled or deleted) there is no
                // defeater of A, so the longer saved spelling is again the one clear winner.
                let withoutNext = DirectCommandSequence(text: text, patterns: order.filter { $0.ownerKey != e.ownerKey })
                check(withoutNext.ownership(of: 0..<3, owner: a.ownerKey) == .owned
                      && withoutNext.ownership(of: 0..<2, owner: b.ownerKey) == .elsewhere
                      && admitted([b], text, withoutNext).isEmpty,
                      "G2-acyclic control: without the later owner the longer complete spelling still wins (\(label))")
            }
            // Same-owner neighbour: X1 (0..<2) and X2 (1..<3) are one action, Y (2..<4) another. X2 and
            // Y tie on “charlie” (a real equal conflict); X1's own words are uncontested.
            let x1 = PhrasePattern(slot: .pauseMusicPhrase, text: "alpha bravo", similar: false, dictionaries: .init())
            let x2 = PhrasePattern(slot: .pauseMusicPhrase, text: "bravo charlie", similar: false, dictionaries: .init())
            let y = PhrasePattern(slot: .pauseVideoPhrase, text: "charlie delta", similar: false, dictionaries: .init())
            for order in orders.map({ $0.map { [x1, x2, y][$0] } }) {
                let label = order.map(\.text).description
                let sequence = DirectCommandSequence(text: text, patterns: order)
                check(sequence.ownership(of: 0..<2, owner: x1.ownerKey) == .owned,
                      "G2-same-owner: a neighbour's tie on other words no longer conflicts the uncontested action (\(label))")
                check(sequence.ownership(of: 1..<3, owner: x2.ownerKey) == .conflict
                      && sequence.ownership(of: 2..<4, owner: y.ownerKey) == .conflict,
                      "G2-same-owner: the real equal tie on charlie stays an honest conflict (\(label))")
                check(admitted([x1, x2], text, sequence) == [0..<2] && admitted([y], text, sequence).isEmpty,
                      "G2-same-owner: one Pause music occurrence, no Pause video on the tied words (\(label))")
            }
        }

        do {
            // EXACT-R9 (Astra typed-value review): “Change volume” is both a stock dictionary spelling of
            // Set volume and an explicit Output alias. The explicit alias stays an exact trigger in both
            // enumeration orders; first-wins dedupe no longer decides the match kind.
            // The effective configuration has both rows; respectingExactClaims keeps a same-action spelling.
            let effective = PhraseDictionaries(savedByTrigger: [:],
                active: PhraseConfiguration(rows: [.outputVolumePhrase: ["Set volume", "Change volume"]]))
            let output = PhrasePattern(slot: .outputVolumePhrase, text: "Set volume", similar: true, dictionaries: effective)
            let alias = PhrasePattern(slot: .outputVolumePhrase, text: "Change volume", similar: true, dictionaries: effective)
            // The legacy Set volume row now has its own slot-qualified dictionary.
            check(effective[PhraseSlot.outputVolumePhrase.spellingKey(for: "Set volume")]?.contains { PhraseList.key($0) == "changevolume" } == true,
                  "EXACT-R9 precondition: Change volume stays a stock spelling of Set volume beside the explicit row")
            for order in [[output, alias], [alias, output]] {
                let label = order.map(\.text).description
                let typed = OutputCommandVolumePhrase().completeArguments(in: "Change volume 40", timings: nil, prefixes: order)
                check(typed.count == 1 && typed.first?.exact == true && typed.first?.range == 0..<3 && typed.first?.trigger == 0..<2,
                      "EXACT-R9: the explicit Change volume alias is an exact trigger \(label)")
                check(values(OutputCommandVolumePhrase(), order[0], "Change volume 40") == [.absolute(40)],
                      "EXACT-R9: the first prefix alone still reads Change volume 40 \(label)")
                var detector = OutputCommandVolumePhrase(), decisions: [String] = []
                detector.audio(level: 0.2, seconds: 0.1, at: 0)
                let result = frame(&detector, "Change volume 40", at: 1, prefixes: order, decisions: &decisions)
                check(result.count == 1 && result.first?.value == .absolute(40) && result.first?.exactTrigger == true,
                      "EXACT-R9: one value, exact trigger, through the full detector \(label)")
                // The dictionary spelling alone (no explicit alias) is still approximate.
                let spelled = OutputCommandVolumePhrase().completeArguments(in: "Change volume 40", timings: nil, prefixes: [output])
                check(spelled.first?.exact == false, "EXACT-R9: a spelling without an explicit alias stays approximate \(label)")
            }
        }

        do {
            // SPOT-R9 (Ethan's request via root): “Spot a five volume” and “Spot of five volume” are stock
            // spellings of the Spotify volume prefix. Real parser and typed path; “five” is never the level.
            // SPOT-R10: “Support five volume” and “Spot five volume” (recovered recognizer text, authorized
            // via root) follow the same rules; every prior stock form stays. The stock “Spot ify volume”
            // declaration is unchanged; its normalized key equals the trigger's own, so stockSpellings
            // never lists it in the derived dictionary. Its split wording is proved through the effective
            // parser instead (Astra r10 01:32 finding 2). — Claude Opus 5.5
            let spotifyKey = PhraseList.key("Spotify volume")
            let recovered = ["Spot a five volume", "Spot of five volume", "Support five volume", "Spot five volume"]
            let priorStock = ["Spotify volume to", "Set Spotify volume", "Set Spotify volume to"]
            check((recovered + priorStock).allSatisfy { dictionaries[spotifyKey]?.contains($0) == true },
                  "SPOT-R10: all four recovered forms and the three prior distinct stock forms are spellings of the current Spotify volume row")
            check(Set((recovered + priorStock).map(PhraseList.key)).count == recovered.count + priorStock.count
                  && !(recovered + priorStock).map(PhraseList.key).contains(spotifyKey),
                  "SPOT-R10: every listed form is a distinct key, none equal to the trigger's own")
            check(values(SpotifyCommandVolumePhrase(), spotify, "Spot ify volume forty") == [.percent(40)],
                  "SPOT-R10: the split stock wording still reads one Spotify forty through the effective parser")
            for spelling in recovered {
                let words = PhraseMatcher.words(spelling).count
                // “five” inside the trigger is spelling, never the amount: the bare form and a form whose only
                // number is that inner word admit nothing; a stated amount is the only value.
                check(values(SpotifyCommandVolumePhrase(), spotify, spelling).isEmpty
                      && SpotifyCommandVolumePhrase().completeArgumentRanges(in: spelling, timings: nil, prefixes: [spotify]).isEmpty,
                      "SPOT-R10: the inner “five” of \(spelling) is never a level")
                check(values(SpotifyCommandVolumePhrase(), spotify, spelling + " ten") == [.percent(10)],
                      "SPOT-R10: \(spelling) ten sets ten, not five")
                let accepted: [(String, SpotifyVolumeChoice)] = [
                    ("forty", .percent(40)), ("to forty", .percent(40)), ("-5", .relative(-5)), ("− 5", .relative(-5)),
                    ("+5", .relative(5)), ("plus ten", .relative(10)), ("down by ten", .relative(-10)),
                    ("normal", .preset(.normal)), ("lowered", .preset(.lowered))]
                for (suffix, expected) in accepted {
                    let text = spelling + " " + suffix
                    check(values(SpotifyCommandVolumePhrase(), spotify, text) == [expected], "SPOT-R9: \(text)")
                    let typed = SpotifyCommandVolumePhrase().completeArguments(in: text, timings: nil, prefixes: [spotify])
                    check(typed.count == 1 && typed.first?.owner == spotify.ownerKey && typed.first?.exact == false
                          && typed.first?.trigger.lowerBound == 0 && typed.first!.trigger.upperBound >= words,
                          "SPOT-R9: the typed value keeps the Spotify owner and its full spelling trigger: \(text)")
                }
                for suffix in ["", "- plus ten", "+ normal", "five +", "twenty + one"] {
                    let text = suffix.isEmpty ? spelling : spelling + " " + suffix
                    check(values(SpotifyCommandVolumePhrase(), spotify, text).isEmpty, "SPOT-R9: refused or incomplete: \(text)")
                }
                // Partial → revised → punctuation: one receipt, revised once, never replayed.
                var detector = SpotifyCommandVolumePhrase(), decisions: [String] = []
                detector.audio(level: 0.2, seconds: 0.1, at: 0)
                var heard: [SpokenValuePhrase<SpotifyVolumeChoice>.Command] = []
                for (index, text) in [spelling, spelling + " thirty", spelling + " forty", spelling + " forty."].enumerated() {
                    heard += frame(&detector, text, at: Double(index + 1), prefixes: [spotify], decisions: &decisions)
                }
                check(heard.map(\.value) == [.percent(30), .percent(40)] && heard.count == 2 && heard[1].id == heard[0].id && heard[1].revised,
                      "SPOT-R9: partial, revised and finished frames give one receipt revised once (\(spelling))")
                // Disabled matching, a saved dictionary override and a deleted row each keep precedence.
                let disabled = PhrasePattern(slot: .spotifyVolumePhrase, text: "Spotify volume", similar: false, dictionaries: dictionaries)
                check(values(SpotifyCommandVolumePhrase(), disabled, spelling + " forty").isEmpty,
                      "SPOT-R9: disabled matching uses only the literal trigger (\(spelling))")
                let overridden = PhraseDictionaries(savedByTrigger: [PhraseSlot.spotifyVolumePhrase.rawValue: ["Spotify volume to"]], active: config)
                let saved = PhrasePattern(slot: .spotifyVolumePhrase, text: "Spotify volume", similar: true, dictionaries: overridden)
                check(values(SpotifyCommandVolumePhrase(), saved, spelling + " forty").isEmpty
                      && values(SpotifyCommandVolumePhrase(), saved, "Spotify volume to forty") == [.percent(40)],
                      "SPOT-R9: a saved Spotify dictionary replaces the stock spellings (\(spelling))")
                let withoutRow = PhraseDictionaries(savedByTrigger: [:], active: PhraseConfiguration(rows: [.outputVolumePhrase: ["Set volume"]]))
                check(withoutRow[spotifyKey]?.contains(spelling) != true,
                      "SPOT-R9: a deleted Spotify row adds no spelling (\(spelling))")
                // A custom Spotify trigger keeps its own exact wording; the stock spellings never join it.
                let custom = PhrasePattern(slot: .spotifyVolumePhrase, text: "Music level", similar: true, dictionaries: dictionaries)
                check(values(SpotifyCommandVolumePhrase(), custom, "Music level forty") == [.percent(40)]
                      && values(SpotifyCommandVolumePhrase(), custom, spelling + " forty").isEmpty,
                      "SPOT-R9: a custom Spotify trigger is unchanged (\(spelling))")
            }
            // Another action's exact trigger keeps precedence over the stock spelling; only the claimed form is
            // withheld, the other recovered forms stay.
            for spelling in recovered {
                let claimed = PhraseConfiguration(rows: [.spotifyVolumePhrase: ["Spotify volume"], .pauseMusicPhrase: [spelling]])
                let effective = PhraseDictionaries(savedByTrigger: [:], active: claimed)[spotifyKey] ?? []
                check(!effective.contains(spelling) && recovered.filter { $0 != spelling }.allSatisfy(effective.contains),
                      "SPOT-R10: another action's exact \(spelling) withholds only that stock spelling")
            }
            // No bare brand and no amount-free command: neither the brand alone, a brand with a number, nor
            // a recovered form without an amount is a command.
            for text in ["Spotify forty", "Spot forty", "Support forty", "Spot five forty", "Support five forty", "Spotify volume",
                         "Spot five volume", "Support five volume please"] {
                check(values(SpotifyCommandVolumePhrase(), spotify, text).isEmpty, "SPOT-R10: no bare-brand or amount-free command: \(text)")
            }
        }

        do {
            // PRESET-R9 (Astra signed-preset review): a written operator never selects a saved preset.
            for text in ["Spotify volume + normal", "Spotify volume − lowered", "Spotify volume - normal", "Spotify volume normal +",
                         "Spotify volume lowered −", "Spotify volume + to normal", "Spotify volume to + normal"] {
                check(values(SpotifyCommandVolumePhrase(), spotify, text).isEmpty
                      && SpotifyCommandVolumePhrase().completeArgumentRanges(in: text, timings: nil, prefixes: [spotify]).isEmpty,
                      "PRESET-R9: refused: \(text)")
            }
            let presets: [(String, SpotifyVolumePreset)] = [
                ("Spotify volume normal", .normal), ("Spotify volume lowered", .lowered), ("Spotify volume to normal", .normal),
                ("Set Spotify volume to lowered", .lowered), ("Spotify volume normal - play video", .normal)]
            for (text, preset) in presets {
                check(values(SpotifyCommandVolumePhrase(), spotify, text) == [.preset(preset)], "PRESET-R9: kept: \(text)")
            }
            // A written operator between two number words never sums them; the hyphenated word stays valid.
            for (name, pattern) in [("Output", output), ("YouTube", youtube)] {
                let prefix = name == "Output" ? "Set volume" : "YouTube volume"
                check(values(VolumeCommandPhrase(), pattern, prefix + " twenty + one").isEmpty
                      && values(VolumeCommandPhrase(), pattern, prefix + " to twenty + one").isEmpty,
                      "PRESET-R9: \(name) never reads twenty + one as 21")
                check(values(VolumeCommandPhrase(), pattern, prefix + " twenty-one") == [.absolute(21)]
                      && values(VolumeCommandPhrase(), pattern, prefix + " to twenty-one") == [.absolute(21)],
                      "PRESET-R9: \(name) keeps twenty-one")
            }
            check(values(SpotifyCommandVolumePhrase(), spotify, "Spotify volume twenty + one").isEmpty
                  && values(SpotifyCommandVolumePhrase(), spotify, "Set Spotify volume to twenty + one").isEmpty
                  && values(SpotifyCommandVolumePhrase(), spotify, "Spotify volume twenty-one") == [.percent(21)],
                  "PRESET-R9: Spotify never reads twenty + one as 21 and keeps twenty-one")
        }

        do {
            // SCOPE-R9 (Astra operator-scope review): joins inside the trigger's own words are spelling, not
            // a sign. The gap before an expanded optional “to” is still the numeric boundary.
            let studio = PhrasePattern(slot: .outputVolumePhrase, text: "Studio-level volume", similar: false, dictionaries: .init())
            check(values(VolumeCommandPhrase(), studio, "Studio-level volume 40") == [.absolute(40)]
                  && values(VolumeCommandPhrase(), studio, "Studio-level volume -5") == [.relative(-5)],
                  "SCOPE-R9: an edited hyphenated Output trigger keeps working")
            let hyphenDictionary = PhraseDictionaries(["youtubevolume": ["You-Tube volume", "You-Tube volume to"]])
            let hyphenYouTube = PhrasePattern(slot: .youtubeVolumePhrase, text: "YouTube volume", similar: true, dictionaries: hyphenDictionary)
            check(values(VolumeCommandPhrase(), hyphenYouTube, "You-Tube volume 30") == [.absolute(30)]
                  && values(VolumeCommandPhrase(), hyphenYouTube, "You-Tube volume to 30") == [.absolute(30)],
                  "SCOPE-R9: an enabled hyphenated YouTube spelling keeps working")
            // An inert configured prefix whose own spelling ends in the optional “to”.
            let toPrefix = PhrasePattern(slot: .outputVolumePhrase, text: "Level to", similar: false, dictionaries: .init())
            check(values(VolumeCommandPhrase(), toPrefix, "Level to 30") == [.absolute(30)]
                  && values(VolumeCommandPhrase(), toPrefix, "Level to -5") == [.relative(-5)],
                  "SCOPE-R9: a configured “… to” prefix keeps its signed and absolute values")
            check(values(VolumeCommandPhrase(), toPrefix, "Level + to 30").isEmpty
                  && values(VolumeCommandPhrase(), toPrefix, "Level - to 5").isEmpty,
                  "SCOPE-R9: a sign before the configured prefix's own “to” is refused")
            for owner in [("Set volume", output), ("YouTube volume", youtube)] {
                check(values(VolumeCommandPhrase(), owner.1, owner.0 + " + to ten").isEmpty,
                      "SCOPE-R9: \(owner.0) still refuses a sign before the expanded “to”")
            }
        }

        // MARK: Finding 3 — full-owner signed grammar through the real level owners

        let owners: [(name: String, prefix: String, pattern: PhrasePattern)] = [
            ("Output", "Set volume", output), ("Spotify", "Spotify volume", spotify), ("YouTube", "YouTube volume", youtube)]
        func adjustment(_ owner: (name: String, prefix: String, pattern: PhrasePattern), _ text: String) -> [VolumeAdjustment] {
            switch owner.name {
            case "Spotify":
                return values(SpotifyCommandVolumePhrase(), owner.pattern, text).compactMap { choice -> VolumeAdjustment? in
                    switch choice {
                    case .percent(let value): return .absolute(value)
                    case .relative(let value): return .relative(value)
                    case .preset: return nil
                    }
                }
            default: return values(VolumeCommandPhrase(), owner.pattern, text)
            }
        }
        func spans(_ owner: (name: String, prefix: String, pattern: PhrasePattern), _ text: String) -> [Range<Int>] {
            switch owner.name {
            case "Spotify": return SpotifyCommandVolumePhrase().completeArgumentRanges(in: text, timings: nil, prefixes: [owner.pattern])
            default: return VolumeCommandPhrase().completeArgumentRanges(in: text, timings: nil, prefixes: [owner.pattern])
            }
        }
        for owner in owners {
            // Malformed: mixed word-and-symbol, doubled, dangling, or a sign before the optional “to”,
            // including through the longest expanded “… to” dictionary prefix. Never an absolute or default.
            for suffix in ["- plus ten", "+ down by ten", "minus -5", "plus +5", "up - 5", "ten +", "ten -", "ten −",
                           "+ to ten", "- to 5", "to - to 5", "-- 5", "+ - 5", "−− 5", "ten + five", "twenty--five", "twenty−five",
                           "ten - five percent", "ten percent +", "+ ten + five"] {
                let text = owner.prefix + " " + suffix
                check(adjustment(owner, text).isEmpty && spans(owner, text).isEmpty,
                      "SIGN-R9: \(owner.name) refuses malformed written operators: \(text)")
            }
            // Valid: one ASCII plus, hyphen-minus or Unicode minus, attached or spaced, with optional “to”,
            // hyphenated number words, plain whitespace and newlines.
            let valid: [(String, VolumeAdjustment)] = [
                ("-5", .relative(-5)), ("- 5", .relative(-5)), ("+5", .relative(5)), ("+ 5", .relative(5)),
                ("−5", .relative(-5)), ("− 5", .relative(-5)), ("to -5", .relative(-5)), ("to − 5", .relative(-5)),
                ("to +5", .relative(5)), ("twenty-five", .absolute(25)), ("-twenty-five", .relative(-25)),
                ("− twenty-five", .relative(-25)), ("plus ten", .relative(10)), ("down by ten", .relative(-10)),
                ("to forty", .absolute(40)), ("forty", .absolute(40))]
            for (suffix, expected) in valid {
                check(adjustment(owner, owner.prefix + " " + suffix) == [expected], "SIGN-R9: \(owner.name) keeps \(owner.prefix) \(suffix)")
                check(adjustment(owner, owner.prefix + "\n" + suffix) == [expected], "SIGN-R9: \(owner.name) keeps a newline before \(suffix)")
            }
            check(adjustment(owner, owner.prefix + " to\n-5") == [.relative(-5)], "SIGN-R9: \(owner.name) newline after the optional to")
            // A sign scoped to a later independent request is never borrowed by this argument.
            check(adjustment(owner, owner.prefix + " ten - play video") == [.absolute(10)],
                  "SIGN-R9: \(owner.name) leaves a sign before a later independent request to that request")
            check(spans(owner, owner.prefix + " -5 next track").count == 1, "SIGN-R9: \(owner.name) ends its signed value before the next words")
            // R12 G6-sign (Gemini 4 Neon; reproduced by Astra's R10 witness as absolute 20): a written sign
            // after the amount that leads into a spoken direction is one mixed signed amount. Written
            // and spoken, ASCII and Unicode, spaced and attached, “by”/“to”, and a still-pending
            // direction at the end. Never absolute 20. UNRUN. — Claude Opus 5.5
            for suffix in ["20 - minus 5", "20 + plus 5", "20 − minus 5", "20 -minus 5", "20-minus 5", "20 +plus five",
                           "20 - down by 5", "20 + up 5", "twenty - minus five", "20 - plus to 5", "20 - minus", "20 + up"] {
                let text = owner.prefix + " " + suffix
                check(adjustment(owner, text).isEmpty && spans(owner, text).isEmpty,
                      "G6-sign: \(owner.name) refuses a mixed written and spoken signed tail: \(text)")
            }
            // Controls: valid signed amounts, a spoken direction alone, and later independent speech.
            check(adjustment(owner, owner.prefix + " minus five") == [.relative(-5)]
                  && adjustment(owner, owner.prefix + " - 5") == [.relative(-5)]
                  && adjustment(owner, owner.prefix + " 20") == [.absolute(20)]
                  && adjustment(owner, owner.prefix + " 20 - play video") == [.absolute(20)]
                  && adjustment(owner, owner.prefix + " 20 - up next") == [.absolute(20)],
                  "G6-sign: \(owner.name) keeps valid signed and absolute amounts and a sign before later independent words")
            // A revision into the malformed tail withdraws the admitted absolute value; it never stays 20.
            var revisedDecisions: [String] = []
            if owner.name == "Spotify" {
                var revising = SpotifyCommandVolumePhrase()
                revising.audio(level: 0.2, seconds: 0.1, at: 0)
                let first = frame(&revising, owner.prefix + " 20", at: 1, prefixes: [owner.pattern], decisions: &revisedDecisions)
                let second = frame(&revising, owner.prefix + " 20 - minus 5", at: 2, prefixes: [owner.pattern], decisions: &revisedDecisions)
                check(first.map(\.value) == [.percent(20)] && second.count == 1 && second[0].invalid && second[0].revised
                      && second[0].id == first.first?.id,
                      "G6-sign: Spotify withdraws an admitted 20 when the revision adds a mixed signed tail")
            } else {
                var revising = VolumeCommandPhrase()
                revising.audio(level: 0.2, seconds: 0.1, at: 0)
                let first = frame(&revising, owner.prefix + " 20", at: 1, prefixes: [owner.pattern], decisions: &revisedDecisions)
                let second = frame(&revising, owner.prefix + " 20 - minus 5", at: 2, prefixes: [owner.pattern], decisions: &revisedDecisions)
                check(first.map(\.value) == [.absolute(20)] && second.count == 1 && second[0].invalid && second[0].revised
                      && second[0].id == first.first?.id,
                      "G6-sign: \(owner.name) withdraws an admitted 20 when the revision adds a mixed signed tail")
            }
            // Streaming: prefix → sign → amount yields one relative change, and punctuation never replays it.
            var detector = VolumeCommandPhrase(), decisions: [String] = []
            var spotifyDetector = SpotifyCommandVolumePhrase()
            detector.audio(level: 0.2, seconds: 0.1, at: 0); spotifyDetector.audio(level: 0.2, seconds: 0.1, at: 0)
            var levels: [VolumeAdjustment] = [], choices: [SpotifyVolumeChoice] = []
            for (index, text) in [owner.prefix, owner.prefix + " -", owner.prefix + " - 5", owner.prefix + " - 5."].enumerated() {
                let at = Double(index + 1)
                if owner.name == "Spotify" {
                    choices += frame(&spotifyDetector, text, at: at, prefixes: [owner.pattern], decisions: &decisions).map(\.value)
                } else {
                    levels += frame(&detector, text, at: at, prefixes: [owner.pattern], decisions: &decisions).map(\.value)
                }
            }
            check(owner.name == "Spotify" ? choices == [.relative(-5)] : levels == [.relative(-5)],
                  "SIGN-R9: \(owner.name) streaming prefix, sign, amount is exactly one −5")
        }

        do {
            // R12 F6/G4 (Claude Fable 5.2 and Gemini 4 Neon; Astra's R10 witness showed the typed sequence
            // closing the rewind while both renders coloured only “set volume”). The highlighter now reads
            // the same typed value arguments as admission (ValueArgumentEvidence), installed exactly as
            // GateModel does. Every volume owner and named speed; cached and uncached; controls for an
            // incomplete or malformed next value. Colour means heard only. UNRUN. — Claude Opus 5.5
            PhraseHighlights.valueArguments = { text, patterns in ValueArgumentEvidence.arguments(in: text, patterns: patterns) }
            let rewind = PhrasePattern(slot: .rewindVideoPhrase, text: "Rewind video", similar: false, dictionaries: .init())
            let owners: [(prefix: String, argument: String, pattern: PhrasePattern)] = [
                ("set volume", "fifty", exactOutput),
                ("spotify volume", "fifty", PhrasePattern(slot: .spotifyVolumePhrase, text: "Spotify volume", similar: false, dictionaries: .init())),
                ("youtube volume", "fifty", PhrasePattern(slot: .youtubeVolumePhrase, text: "YouTube volume", similar: false, dictionaries: .init())),
                ("set speed", "fast", PhrasePattern(slot: .setSpeedPhrase, text: "Set speed", similar: false, dictionaries: .init()))]
            func coloured(_ text: String, _ patterns: [PhrasePattern]) -> (full: [String], cached: [String]) {
                (PhraseHighlights.runs(in: text, phrase: "", similar: false, patterns: patterns).filter { $0.kind != nil }.map(\.text),
                 PhraseHighlights.Cache().runs(in: text, patterns: patterns).filter { $0.kind != nil }.map(\.text))
            }
            // OI-196 (intentional change): the rewind trigger keeps the command colour and its
            // amount takes the shared argument role, in both renders. — Claude Opus 5.5
            func arguments(_ text: String, _ patterns: [PhrasePattern]) -> (full: [String], cached: [String]) {
                (PhraseHighlights.runs(in: text, phrase: "", similar: false, patterns: patterns).filter(\.argument).map(\.text),
                 PhraseHighlights.Cache().runs(in: text, patterns: patterns).filter(\.argument).map(\.text))
            }
            for owner in owners {
                let patterns = [rewind, owner.pattern]
                let text = "Rewind video twenty " + owner.prefix + " " + owner.argument
                let typed = ValueArgumentEvidence.arguments(in: text, patterns: patterns)
                let sequence = DirectCommandSequence(text: text, patterns: patterns, arguments: typed)
                check(typed.count == 1 && typed[0].range.lowerBound == 3 && typed[0].owner == owner.pattern.ownerKey
                      && sequence.contains(0..<3),
                      "F6/G4 precondition: the real \(owner.prefix) parser closes the unitless rewind (\(text))")
                let result = coloured(text, patterns)
                let amount = arguments(text, patterns)
                check(result.full == ["Rewind video", owner.prefix] && result.cached == result.full
                      && amount.full.first == "twenty" && amount.cached == amount.full,
                      "F6/G4: the typed next command closes the rewind highlight in both renders (\(text)): \(result) \(amount)")
                // Controls: an incomplete or malformed next value is not a completed command.
                for control in ["Rewind video twenty " + owner.prefix, "Rewind video twenty " + owner.prefix + " 20 - minus 5"]
                    where owner.argument != "fast" || control.hasSuffix(owner.prefix) {
                    let other = coloured(control, patterns)
                    check(!other.full.contains("Rewind video") && other.cached == other.full
                          && !arguments(control, patterns).full.contains("twenty"),
                          "F6/G4 control: no closure from an incomplete or malformed value (\(control)): \(other)")
                }
            }
        }

        // F2: actual incremental prefixes must not act before their enabled longer target is
        // known. All evidence comes from the existing registry/word clock; no sentence filter or
        // post-command timer. A genuine final, incompatible next word or disabled longer owner
        // keeps the independent shorter command usable. — GPT-6.1 Sol
        do {
            let short = PhrasePattern(text: "Unmute speaker", similar: false, slot: .unsilencePhrase)
            let spelling = PhrasePattern(text: "Unmute speakers", similar: false, slot: .unsilencePhrase)
            var detector = StandaloneWake(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(short.text, at: 1, commandSequence: .init(text: short.text, patterns: [short, spelling]))
            check(detector.poll(at: 1, phrase: short.text, similar: false, patterns: [short, spelling]),
                  "F2: a longer spelling of the same action never delays its complete alias")
        }
        for (short, longer, frames) in [
            (PhrasePattern(text: "Go back", similar: false, slot: .backPhrase),
             PhrasePattern(text: "Go back five seconds", similar: false, slot: .rewindFivePhrase),
             ["Go back", "Go back five", "Go back five seconds"]),
            (PhrasePattern(text: "Unmute", similar: false, slot: .unsilencePhrase),
             PhrasePattern(text: "Unmute chat", similar: false, slot: .unmutePhrase),
             ["Unmute", "Unmute chat"]),
            (PhrasePattern(text: "Fixture alpha", similar: false, slot: .playVideoPhrase),
             PhrasePattern(text: "Fixture alpha beta", similar: false, slot: .pauseVideoPhrase),
             ["Fixture alpha", "Fixture alpha beta"])
        ] {
            for patterns in [[short, longer], [longer, short]] {
                var detector = StandaloneWake()
                for (index, text) in frames.enumerated() {
                    detector.audio(level: 0.2, seconds: 0.1)
                    detector.update(text, at: Double(index + 1), commandSequence: .init(text: text, patterns: patterns))
                    check(!detector.poll(at: Double(index + 1), phrase: short.text, similar: false, patterns: [short]),
                          "F2: the short prefix waits or belongs to the complete longer owner: \(text)")
                }
                var completed = StandaloneWake(); completed.audio(level: 0.2, seconds: 0.1)
                let text = frames.last!
                completed.update(text, at: 4, commandSequence: .init(text: text, patterns: patterns))
                check(completed.poll(at: 4, phrase: longer.text, similar: false, patterns: [longer]), "F2: one longer complete command: \(text)")
                check(!completed.poll(at: 5, phrase: longer.text, similar: false, patterns: [longer]), "F2: no same-frame replay")
                var final = StandaloneWake(); final.audio(level: 0.2, seconds: 0.1)
                final.update(short.text, at: 1, commandSequence: .init(text: short.text, patterns: patterns))
                check(final.poll(at: 1, phrase: short.text, similar: false, patterns: [short], utteranceEnded: true), "F2: genuine final releases a bare shorter command")
                var disabled = StandaloneWake(); disabled.audio(level: 0.2, seconds: 0.1)
                disabled.update(short.text, at: 1, commandSequence: .init(text: short.text, patterns: [short]))
                check(disabled.poll(at: 1, phrase: short.text, similar: false, patterns: [short]), "F2: an absent/disabled longer owner cannot hold the shorter command")
                var incompatible = StandaloneWake(); incompatible.audio(level: 0.2, seconds: 0.1)
                let changed = short.text + " unrelated"
                incompatible.update(changed, at: 1, commandSequence: .init(text: changed, patterns: patterns))
                check(incompatible.poll(at: 1, phrase: short.text, similar: false, patterns: [short]), "F2: incompatible words do not leave a stale prefix hold")
            }
        }
        // F2 clock coverage uses the real decoder/occurrence APIs, never wall time or a new
        // timer. Native points are explicitly measured; arrival points are not. The root's
        // finalization credit belongs only to the same held occurrence and target. Source-only
        // coverage authored by GPT-6.1 Sol; not executed in this lane. — GPT-6.1 Sol
        typealias F2Span = (word: String, start: Double, end: Double)
        func f2Clock(_ text: String, from start: Double = 10, native: Bool = false, arrival: Bool = false) -> SpeechOccurrenceTimings {
            let spans: [F2Span] = PhraseMatcher.words(text).enumerated().map { index, word in
                let at = start + (arrival ? 0 : Double(index) * 0.2)
                return (word, at, native || arrival ? at : at + 0.1)
            }
            return SpeechOccurrenceTimings(spans: spans, nativePoints: native ? Set(spans.indices) : [])
        }
        func f2Feed(_ detector: inout StandaloneWake, _ text: String, physical: SpeechOccurrenceTimings,
                    credit: Double = 0, decoded: Double, wall: Double = 1, patterns: [PhrasePattern]) {
            let command = physical.spans.map { (word: $0.word, start: $0.start - credit, end: $0.end - credit) }
            detector.audio(level: 0.2, seconds: 0.1, at: decoded)
            detector.update(text, at: wall, timings: command,
                commandSequence: DirectCommandSequence(text: text, timings: command, patterns: patterns), occurrenceTimings: physical)
        }
        let f2Short = PhrasePattern(text: "Fixture alpha", similar: false, slot: .playVideoPhrase)
        let f2Long = PhrasePattern(text: "Fixture alpha beta", similar: false, slot: .pauseVideoPhrase)
        let f2Patterns = [f2Short, f2Long]
        for native in [false, true] {
            let clock = f2Clock(f2Short.text, native: native)
            for credit in [0.0, 1.5] {
                let last = clock.spans.last!.end - credit
                var detector = StandaloneWake()
                f2Feed(&detector, f2Short.text, physical: clock, credit: credit, decoded: last + 0.2, patterns: f2Patterns)
                check(!detector.poll(at: 1, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true),
                      "F2 clock: the enabled different owner holds the shorter phrase (native \(native), credit \(credit))")
                for progress in [0.5, 1.9, 2.0] {
                    detector.audio(level: 0.2, seconds: 0.1, at: last + progress)
                    check(!detector.poll(at: 99_999, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true),
                          "F2 clock: wall time and decoded progress at/below two seconds never release (\(progress), native \(native))")
                    check(detector.finalizationWait(over: 0..<2) == 0, "F2 clock: a held occurrence exposes no accepted wait")
                }
                detector.audio(level: 0.2, seconds: 0.1, at: last + 2.05)
                check(detector.poll(at: 100_000, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                      && detector.occurrences.map(\.words) == [0..<2] && detector.occurrences.first?.timed == true,
                      "F2 clock: genuine decoded progress beyond two seconds releases the measured occurrence")
                check(abs(detector.finalizationWait(over: 0..<2) - 1.85) < 1e-8,
                      "F2 clock: only 1.85 seconds actually held is credited on the command clock")
                check(!detector.poll(at: 100_001, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                      && detector.finalizationWait(over: 0..<2) == 0, "F2 clock: unchanged replay clears accepted wait and runs nothing")
                f2Feed(&detector, f2Short.text + ".", physical: clock, credit: credit, decoded: last + 2.2, wall: 100_002, patterns: f2Patterns)
                check(detector.finalizationWait(over: 0..<2) == 0
                      && !detector.poll(at: 100_002, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true),
                      "F2 clock: an unchanged-audio punctuation revision never replays or borrows old wait")

                var late = StandaloneWake()
                f2Feed(&late, f2Short.text, physical: clock, credit: credit, decoded: last + 2.5, patterns: f2Patterns)
                check(late.poll(at: 200_000, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                      && late.finalizationWait(over: 0..<2) == 0,
                      "F2 clock: a late first poll may close but earns no historical hold credit")
                for finalized in [false, true] {
                    var held = StandaloneWake()
                    f2Feed(&held, f2Short.text, physical: clock, credit: credit, decoded: last + 0.2, patterns: f2Patterns)
                    check(!held.poll(at: 1, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true),
                          "F2 clock: establish the real hold before final/incompatible continuation")
                    if finalized {
                        held.audio(level: 0.2, seconds: 0.1, at: last + 1.2)
                    } else {
                        var changed = clock
                        let end = clock.spans.last!.end + 1.2
                        changed.spans.append(("unrelated", native ? end : end - 0.1, end))
                        if native { changed.nativePoints.insert(2) }
                        f2Feed(&held, f2Short.text + " unrelated", physical: changed, credit: credit,
                               decoded: last + 1.2, wall: 2, patterns: f2Patterns)
                        check(held.finalizationWait(over: 0..<2) == 0, "F2 clock: update clears a previous poll result")
                    }
                    check(held.poll(at: 2, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true, utteranceEnded: finalized)
                          && abs(held.finalizationWait(over: 0..<2) - 1) < 1e-8,
                          "F2 clock: final \(finalized) retains exactly the prior measured one-second hold")
                    check(!held.poll(at: 3, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true, utteranceEnded: finalized),
                          "F2 clock: final/incompatible release is still one occurrence")
                }
            }

            var changed = StandaloneWake()
            let firstLast = clock.spans.last!.end
            f2Feed(&changed, f2Short.text, physical: clock, decoded: firstLast + 0.2, patterns: f2Patterns)
            check(!changed.poll(at: 1, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true), "F2 sibling: first physical occurrence is held")
            let replacement = f2Clock(f2Short.text, from: 20, native: native), replacementLast = replacement.spans.last!.end
            f2Feed(&changed, f2Short.text, physical: replacement, decoded: replacementLast + 2.05, wall: 2, patterns: f2Patterns)
            check(changed.poll(at: 2, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                  && changed.finalizationWait(over: 0..<2) == 0,
                  "F2 sibling: a new measured occurrence at the same word indices cannot inherit the old hold")

            var adjacent = StandaloneWake()
            f2Feed(&adjacent, f2Short.text, physical: clock, decoded: firstLast + 0.2, patterns: f2Patterns)
            check(!adjacent.poll(at: 1, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true), "F2 adjacent: first occurrence is held")
            let next = f2Clock(f2Short.text, from: 11, native: native), nextLast = next.spans.last!.end
            let combined = SpeechOccurrenceTimings(spans: clock.spans + next.spans,
                nativePoints: native ? Set(0..<4) : [])
            let pairText = f2Short.text + " " + f2Short.text
            f2Feed(&adjacent, pairText, physical: combined, decoded: nextLast + 0.2, wall: 2, patterns: f2Patterns)
            check(adjacent.poll(at: 2, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                  && adjacent.occurrences.map(\.words) == [0..<2]
                  && abs(adjacent.finalizationWait(over: 0..<2) - 1) < 1e-8 && adjacent.finalizationWait(over: 2..<4) == 0,
                  "F2 adjacent: incompatible following command releases only the first; the new sibling has no credit")
            adjacent.audio(level: 0.2, seconds: 0.1, at: nextLast + 2.05)
            check(adjacent.poll(at: 3, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                  && adjacent.occurrences.map(\.words) == [2..<4] && abs(adjacent.finalizationWait(over: 2..<4) - 1.85) < 1e-8
                  && adjacent.finalizationWait(over: 0..<2) == 0,
                  "F2 adjacent: the second distinct occurrence earns only its own hold and runs once")
            check(!adjacent.poll(at: 4, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true), "F2 adjacent: neither accepted occurrence replays")

            let same = [PhrasePattern(text: "Switch audio kitchen", similar: false, targetOwner: "speaker:fixture-one"),
                        PhrasePattern(text: "Switch audio kitchen speakers", similar: false, targetOwner: "speaker:fixture-one")]
            var target = StandaloneWake(speakerRoute: true)
            let targetClock = f2Clock(same[0].text, native: native), targetLast = targetClock.spans.last!.end
            f2Feed(&target, same[0].text, physical: targetClock, decoded: targetLast + 0.2, patterns: same)
            check(target.poll(at: 1, phrase: same[0].text, similar: false, patterns: same, collectOccurrences: true)
                  && target.occurrences.map(\.words) == [0..<3] && target.finalizationWait(over: 0..<3) == 0,
                  "F2 target: same-target aliases run immediately without a hold or wait credit")
            let fullClock = f2Clock(same[1].text, native: native)
            f2Feed(&target, same[1].text, physical: fullClock, decoded: fullClock.spans.last!.end + 0.2, wall: 2, patterns: same)
            check(!target.poll(at: 2, phrase: same[0].text, similar: false, patterns: same, collectOccurrences: true),
                  "F2 target: extending the same-target alias over the same audio never reroutes")

            let different = [same[0], PhrasePattern(text: same[1].text, similar: false, targetOwner: "speaker:fixture-two")]
            var distinct = StandaloneWake(speakerRoute: true)
            f2Feed(&distinct, different[0].text, physical: targetClock, decoded: targetLast + 0.2, patterns: different)
            check(!distinct.poll(at: 1, phrase: different[0].text, similar: false, patterns: different, collectOccurrences: true),
                  "F2 target: a genuinely different longer destination holds the short target")
            f2Feed(&distinct, different[1].text, physical: fullClock, decoded: targetLast + 1.2, wall: 2, patterns: different)
            check(distinct.poll(at: 2, phrase: different[0].text, similar: false, patterns: different, collectOccurrences: true)
                  && distinct.occurrences.map(\.words) == [0..<4] && distinct.acceptedPatternIndex == 1
                  && distinct.finalizationWait(over: 0..<4) == 0,
                  "F2 target: the newly completed different destination cannot borrow the shorter target's hold")
            for order in [[same[0], PhrasePattern(text: same[0].text, similar: false, targetOwner: "speaker:fixture-two")],
                          [PhrasePattern(text: same[0].text, similar: false, targetOwner: "speaker:fixture-two"), same[0]]] {
                var conflict = StandaloneWake(speakerRoute: true)
                f2Feed(&conflict, same[0].text, physical: targetClock, decoded: targetLast + 2.05, patterns: order)
                check(!conflict.poll(at: 1, phrase: order[0].text, similar: false, patterns: order, collectOccurrences: true, utteranceEnded: true)
                      && conflict.finalizationWait(over: 0..<3) == 0,
                      "F2 target: equal words owned by different destinations stay a zero-effect conflict in either order")
            }
        }
        do {
            let arrival = f2Clock(f2Short.text, arrival: true), last = 10.0
            var detector = StandaloneWake()
            f2Feed(&detector, f2Short.text, physical: arrival, decoded: last + 0.2, patterns: f2Patterns)
            check(!detector.poll(at: 1, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true), "F2 arrival: fabricated arrival points start held")
            detector.audio(level: 0.2, seconds: 0.1, at: last + 20)
            check(!detector.poll(at: 99_999, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                  && detector.finalizationWait(over: 0..<2) == 0,
                  "F2 arrival: neither wall nor decoder time turns unproven arrival points into measured progress")
            check(detector.poll(at: 100_000, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true, utteranceEnded: true)
                  && detector.occurrences.first?.timed == false && detector.finalizationWait(over: 0..<2) == 0,
                  "F2 arrival: a genuine final may release the short phrase but never invents measured hold credit")
        }
        // F2 provenance transition: an unproven estimated frame cannot carry a measured
        // occurrence's hold into a different recording. The new measured B must start its own
        // clock, for both actual spans and native points. Source-only coverage for the root's
        // independently found transition repair. — GPT-6.1 Sol
        for native in [false, true] {
            for finalized in [false, true] {
                var detector = StandaloneWake()
                let measuredA = f2Clock(f2Short.text, from: 10, native: native)
                let estimated = f2Clock(f2Short.text, from: 15, arrival: true)
                let measuredB = f2Clock(f2Short.text, from: 20, native: native)
                let aLast = measuredA.spans.last!.end, bLast = measuredB.spans.last!.end
                f2Feed(&detector, f2Short.text, physical: measuredA, decoded: aLast + 0.2, patterns: f2Patterns)
                check(!detector.poll(at: 1, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                      && detector.hasPendingLongerPhrase, "F2 provenance: frame A establishes its own measured hold")
                f2Feed(&detector, f2Short.text, physical: estimated, decoded: 15.2, wall: 2, patterns: f2Patterns)
                check(!detector.poll(at: 2, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                      && detector.hasPendingLongerPhrase && detector.finalizationWait(over: 0..<2) == 0,
                      "F2 provenance: estimated same-index frame stays pending without measured credit")
                f2Feed(&detector, f2Short.text, physical: measuredB, decoded: bLast + 0.2, wall: 3, patterns: f2Patterns)
                check(!detector.poll(at: 3, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true)
                      && detector.hasPendingLongerPhrase, "F2 provenance: different physical B starts a new hold")
                detector.audio(level: 0.2, seconds: 0.1, at: bLast + (finalized ? 1.2 : 2.05))
                let expectedWait = finalized ? 1.0 : 1.85
                check(detector.poll(at: 4, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true, utteranceEnded: finalized)
                      && detector.occurrences.map(\.words) == [0..<2]
                      && abs(detector.finalizationWait(over: 0..<2) - expectedWait) < 1e-8,
                      "F2 provenance: B final/progress credits only B's own \(expectedWait) seconds, never A's start")
                check(!detector.poll(at: 5, phrase: f2Short.text, similar: false, patterns: [f2Short], collectOccurrences: true, utteranceEnded: finalized),
                      "F2 provenance: the released B occurrence still executes once")
            }
        }

        // F2 typed repoll: the numeric value is already complete, but its registered longer
        // competing fixed literal is not. A real final or decoded progress can settle that
        // pending trigger without changing the text; an ordinary completed value never gets
        // an unchanged-frame replay. Uses the actual typed completeArguments resolver.
        // Source-only coverage for the root's independently found early-cache repair. — GPT-6.1 Sol
        let heldValueText = "Set volume forty"
        let longerValueOwner = PhrasePattern(text: "Set volume forty lights", similar: false, slot: .pauseVideoPhrase)
        for native in [false, true] {
            let physical = f2Clock(heldValueText, native: native), last = physical.spans.last!.end
            for finalized in [false, true] {
                var detector = OutputCommandVolumePhrase()
                let arguments = detector.completeArguments(in: heldValueText, timings: physical.spans, prefixes: [exactOutput])
                check(arguments.count == 1 && arguments[0].range == 0..<3 && arguments[0].trigger == 0..<2
                      && arguments[0].owner == exactOutput.ownerKey,
                      "F2 typed precondition: actual parser reports the complete forty value and owning trigger")
                let sequence = DirectCommandSequence(text: heldValueText, timings: physical.spans,
                    patterns: [exactOutput, longerValueOwner], arguments: arguments)
                detector.audio(level: 0.2, seconds: 0.1, at: last + 0.2)
                detector.update(heldValueText, at: 1, timings: physical.spans, commandSequence: sequence, occurrenceTimings: physical)
                check(detector.poll(at: 1, prefixes: [exactOutput]).isEmpty,
                      "F2 typed: the competing longer registered literal holds the complete numeric command")
                check(detector.poll(at: 99_999, prefixes: [exactOutput]).isEmpty,
                      "F2 typed: unchanged text and wall time alone cannot release a held value")
                if !finalized {
                    detector.audio(level: 0.2, seconds: 0.1, at: last + 2.0)
                    check(detector.poll(at: 100_000, prefixes: [exactOutput]).isEmpty,
                          "F2 typed: exactly two seconds of measured progress still keeps the longer literal open")
                }
                detector.audio(level: 0.2, seconds: 0.1, at: last + (finalized ? 1.2 : 2.05))
                let released = detector.poll(at: 100_001, prefixes: [exactOutput], utteranceEnded: finalized)
                let expectedWait = finalized ? 1.0 : 1.85
                check(released.count == 1 && released[0].value == .absolute(40) && released[0].range == 0..<3
                      && released[0].trigger == 0..<2 && released[0].owner == exactOutput.ownerKey
                      && released[0].exactTrigger && released[0].count == 1 && !released[0].invalid && !released[0].revised
                      && abs(released[0].finalizationWait - expectedWait) < 1e-8,
                      "F2 typed: same-word final/progress emits exactly forty once with only its own measured hold")
                check(detector.poll(at: 100_002, prefixes: [exactOutput], utteranceEnded: true).isEmpty,
                      "F2 typed: a second unchanged final cannot replay the settled value")
                detector.update(heldValueText + ".", at: 100_003, timings: physical.spans, commandSequence: sequence, occurrenceTimings: physical)
                check(detector.poll(at: 100_003, prefixes: [exactOutput], utteranceEnded: true).isEmpty,
                      "F2 typed: a punctuation revision of the same settled numeric occurrence never replays")
            }
            var ordinary = OutputCommandVolumePhrase()
            let ordinaryArguments = ordinary.completeArguments(in: heldValueText, timings: physical.spans, prefixes: [exactOutput])
            let ordinarySequence = DirectCommandSequence(text: heldValueText, timings: physical.spans, patterns: [exactOutput], arguments: ordinaryArguments)
            ordinary.audio(level: 0.2, seconds: 0.1, at: last + 0.2)
            ordinary.update(heldValueText, at: 1, timings: physical.spans, commandSequence: ordinarySequence, occurrenceTimings: physical)
            let immediate = ordinary.poll(at: 1, prefixes: [exactOutput])
            check(immediate.count == 1 && immediate[0].value == .absolute(40) && immediate[0].finalizationWait == 0,
                  "F2 typed control: no competing longer literal means immediate forty with zero hold")
            ordinary.audio(level: 0.2, seconds: 0.1, at: last + 20)
            check(ordinary.poll(at: 200_000, prefixes: [exactOutput], utteranceEnded: true).isEmpty,
                  "F2 typed control: completed-value early cache still blocks unchanged final/progress replay")
        }
        if !failed.isEmpty { print(failed.joined(separator: "\n")); exit(1) }
        print("Value ownership and sign grammar: \(checks) checks passed; no live action")
    }
}
