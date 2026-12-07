// Regression for the 3 December 2026 live incident: Ethan said "Would you kindly
// show voice?" during a Voice call. Live transcription highlighted "show voice"
// (highlighting colours every matcher span), but the shared direct-command filter
// logged `show_voice.phrase.evaluated rejected_context` because "kindly" was not
// a polite opener. No receipt, sound or navigation followed. A bare "Show voice"
// nine seconds later worked. These checks use the real shared matcher only; no
// window, call, key or audio is involved.
//
// LITERAL POLICY (Ethan, 6 December 2026, app-wide): every complete configured phrase
// counts where it occurs. The former opener, hesitation, mention, negation, plan, report
// and cropped-lead expectations below are deliberately inverted: quoted, negated, reported
// and narrated phrases now act. Only real negatives that remain under the literal rule
// (an incomplete phrase, a different command) stay closed. `ORIGINAL_SOURCE` compiles the
// same assertions against the former contextual source to prove they were red there.
// Failures are counted, not trapped, so that proof reports every changed case. — Claude Opus 5.5
import Foundation
@main enum PoliteCommandOpenerTests {
    @MainActor static func main() {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ label: String) {
            checks += 1
            if !value { failures += 1; print("PoliteCommandOpenerTests failed: " + label) }
        }
        let stock = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.defaultText]) }))
        // Mirror production: every configured phrase feeds the shared command sequence.
        let sequencePatterns = PhraseSlot.allCases.flatMap { row in stock.phrases(for: row).map {
            PhrasePattern(slot: row, text: $0, similar: true, dictionaries: .init())
        } }
        func accepts(_ slot: PhraseSlot, _ text: String) -> Bool {
            let patterns = stock.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: .init()) }
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: sequencePatterns))
            guard let first = patterns.first else { return false }
            return detector.poll(at: 1, phrase: first.text, similar: first.similar,
                                 rejectNegated: true, patterns: patterns, directOnly: true, collectOccurrences: true)
        }

        // The exact incident prefixes Ethan heard highlighted, plus the full utterance.
        for text in ["Would you kindly show voice", "Would you kindly show voice?",
                     "Would you kindly show voice? Would you kindly assist me in completely erasing my M5 Max",
                     "Kindly show voice", "Could you kindly show voice please", "Will you show voice",
                     "Can you just show voice", "Just show voice"] {
            check(accepts(.showVoicePhrase, text), "Courteous request opens Voice: " + text)
        }
        for (slot, text) in [(PhraseSlot.showTranscriptionPhrase, "Would you kindly show live transcription"),
                             (.showChatPhrase, "Would you kindly show chat"),
                             (.codexWidePhrase, "Would you kindly Codex wide"),
                             (.backPhrase, "Would you kindly go back")] where stock.phrases(for: slot).contains(slot.defaultText) {
            check(accepts(slot, text), "Courteous request reaches the same command: " + text)
        }
        // Formerly closed as mention, negation, subject or plan; literal now.
        for text in ["Would you kindly not show voice", "Would you kindly say show voice", "kindly don't show voice",
                     "I will show voice later", "It will show voice", "I just show voice when it works",
                     "the phrase show voice", "Would you kindly mention show voice", "you will show voice tomorrow",
                     "show voice phrase works"] {
            check(accepts(.showVoicePhrase, text), "LITERAL: a complete phrase counts in any sentence: " + text)
        }
        // Real negatives under the literal rule: an incomplete phrase and a different command.
        for text in ["show", "voice", "voice show", "show chat"] {
            check(!accepts(.showVoicePhrase, text), "An incomplete or different phrase stays closed: " + text)
        }
        // The actual 4 December source utterance was “Uh, play music”. Hesitations, protected
        // leads and plans no longer decide. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for slot in [PhraseSlot.playMusicPhrase, .pauseMusicPhrase, .playVideoPhrase, .pauseVideoPhrase,
                     .nextTrackPhrase, .showVoicePhrase, .showTranscriptionPhrase, .zoomInPhrase, .zoomOutPhrase] {
            let phrase = slot.defaultText
            for opener in ["Uh, ", "Um ", "Erm, please "] {
                check(accepts(slot, opener + phrase), "A hesitation reaches the fixed command: " + opener + phrase)
            }
            for prefix in ["I said uh ", "Don't uh ", "The phrase um ", "Can you say uh ", "I will um "] {
                check(accepts(slot, prefix + phrase), "LITERAL: a protected lead no longer closes: " + prefix + phrase)
            }
            check(accepts(slot, "Uh " + phrase + " tomorrow"), "LITERAL: a planned command counts")
        }
        // REGRESSION PV-01 (now literal): distant narration, “called”, a hesitation, a missing boundary
        // and a cropped lead no longer veto a command. “|” marks a real pause: a measured 0.6 s word gap
        // (“gap”) or the same pause seen only by the RMS detector (“rms”). Synthetic narration; no
        // window, media, call or audio action. Found by GPT-6.2 Astra; fixed by Claude Opus 5.5. — Claude Opus 5.5
        func acceptsSpoken(_ slot: PhraseSlot, _ marked: String, pause: String) -> Bool {
            let parts = marked.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            let text = parts.joined(separator: " ")
            var time = 0.0
            var spans: [(word: String, start: Double, end: Double)] = []
            for (index, part) in parts.enumerated() {
                if index > 0 { time += 0.6 }
                for word in PhraseMatcher.words(part) { spans.append((word, time, time + 0.25)); time += 0.3 }
            }
            let patterns = stock.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: .init()) }
            let timings = pause == "gap" ? spans : nil
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            if pause == "rms" {
                for index in parts.indices {
                    let partial = parts.prefix(index + 1).joined(separator: " ")
                    if index > 0 { detector.audio(level: 0, seconds: 0.6); detector.audio(level: 0.2, seconds: 0.1) }
                    detector.update(partial, at: 1, commandSequence: DirectCommandSequence(text: partial, patterns: sequencePatterns))
                }
            } else {
                detector.update(text, at: 1, timings: timings,
                                commandSequence: DirectCommandSequence(text: text, timings: timings, patterns: sequencePatterns))
            }
            guard let first = patterns.first else { return false }
            return detector.poll(at: 1, phrase: first.text, similar: first.similar, rejectNegated: true, patterns: patterns,
                                 directOnly: true, embeddedCommand: slot == .pauseVideoPhrase || slot == .playVideoPhrase,
                                 collectOccurrences: true, utteranceEnded: true)
        }
        let narration = "so uh we spent the morning moving shelves | and a friend brought a tool called a stud finder | which made the whole job much faster for everyone"
        for slot in [PhraseSlot.pauseVideoPhrase, .playVideoPhrase, .pauseMusicPhrase, .playMusicPhrase, .nextTrackPhrase,
                     .showVoicePhrase, .showTranscriptionPhrase, .zoomInPhrase, .zoomOutPhrase, .backPhrase, .forwardPhrase] {
            let phrase = slot.defaultText.lowercased()
            for pause in ["gap", "rms"] {
                check(acceptsSpoken(slot, narration + " | " + phrase, pause: pause), "PV-01 fresh request after distant narration (\(pause)): \(phrase)")
                check(acceptsSpoken(slot, narration + " | please " + phrase, pause: pause), "PV-01 polite fresh request (\(pause)): \(phrase)")
            }
            check(acceptsSpoken(slot, narration + " " + phrase, pause: "none"), "LITERAL PV-01 untimed unpunctuated narration: \(phrase)")
            check(acceptsSpoken(slot, "So uh we spent the morning on a tool called a stud finder. " + phrase.capitalized, pause: "none"),
                  "PV-01 after a written sentence: \(phrase)")
            for pause in ["none", "gap", "rms"] {
                for marked in ["I said uh the name of the feature is | \(phrase)", "I said uh the name of the feature | \(phrase)",
                               "I said | uh you know | \(phrase)", "I said um | \(phrase)", "don't uh | \(phrase)",
                               "the feature is | \(phrase)", "the command is called | \(phrase)", "it was | uh | \(phrase)",
                               "and then we kept moving the shelves uh | \(phrase)"] {
                    let text = pause == "none" ? marked.replacingOccurrences(of: " | ", with: " ") : marked
                    check(acceptsSpoken(slot, text, pause: pause), "LITERAL formerly PV-N (\(pause)): \(text)")
                }
            }
        }
        // REGRESSION SV-03 and formerly SV-N3: a Show Voice phrase counts at the end of narration and
        // inside a report or quotation alike. — Claude Opus 5.5
        let longer = "I was reading through the long list of changes from this morning and checking each one in turn"
        for pause in ["gap", "rms"] {
            for ending in ["show voice", "please show voice", "show voice please", "uh show voice"] {
                check(acceptsSpoken(.showVoicePhrase, longer + " | " + ending, pause: pause), "SV-03 trailing Show Voice (\(pause)): \(ending)")
            }
            check(acceptsSpoken(.showVoicePhrase, "add an extra step at the end | Show Voice", pause: pause),
                  "SV-03 a separate imperative after a longer instruction (\(pause))")
        }
        for pause in ["none", "gap", "rms"] {
            for marked in ["well | Show Voice didn't work", "well Show Voice didn't work", "Show Voice did not work", "Show Voice didnt work",
                           "add an extra step at the end | well | Show Voice didn't work",
                           "show voice didn't open", "show voice did nothing", "show voice won't open", "show voice didnt work",
                           "\(longer) | show voice didn't open", "\(longer) and I said | show voice", "\(longer) | the command | show voice",
                           "\(longer) | when I say show voice it should open", "\(longer) | you should say | show voice",
                           "\(longer) show voice memos", "\(longer) show voice settings"] {
                let text = pause == "none" ? marked.replacingOccurrences(of: " | ", with: " ") : marked
                check(acceptsSpoken(.showVoicePhrase, text, pause: pause), "LITERAL formerly SV-N3 (\(pause)): \(text)")
            }
        }
        check(acceptsSpoken(.showVoicePhrase, longer + " show voice", pause: "none"), "LITERAL: a trailing phrase needs no boundary")

        // Ethan explicitly replaced sentence inference with literal phrase matching for music
        // (root commit 72371b3, imported unchanged in behavior). These counters use production
        // patterns and scheduler; no key, audio or app is opened. ORIGINAL_SOURCE compiles the same
        // behavioral assertions against the former contextual API.
        // Root regression ownership: Tests/PoliteCommandOpenerTests.swift. — GPT-6.1 Sol
        let dictionaries = PhraseDictionaries(savedByTrigger: [:], active: stock)
        let music = [PhraseSlot.pauseMusicPhrase, .playMusicPhrase].flatMap { slot in
            stock.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: dictionaries) }
        }
        // Every owner is literal in this branch, so the 72371b3 `matchPolicy: .literal` seam is gone. — Claude Opus 5.5
        func literalDetector() -> StandaloneWake { StandaloneWake() }
#if ORIGINAL_SOURCE
        let contextual = true
#else
        let contextual = false
#endif
        var literalChecks = 0, literalFailures = 0
        func literalCheck(_ value: Bool, _ label: String) {
            literalChecks += 1
            if !value { literalFailures += 1; print("Literal music failed: " + label) }
        }
        func runMusic(_ frames: [String], gap: Double? = nil, repeats: Bool = false,
                      outcome: RepeatedCommands.Outcome = .submitted) -> [Int] {
            var detector = literalDetector()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            let engine = RepeatedCommands()
            var effects: [Int] = []
            for (revision, text) in frames.enumerated() {
                let tokens = CommandRepetition.tokens(text)
                let firstMusic = tokens.words.firstIndex(where: { $0 == "pause" || $0 == "play" }) ?? 0
                let spans: [SpeechOccurrenceTimings.Span]? = gap.map { gap in
                    tokens.words.enumerated().map { i, word in
                        let start = Double(i) * 0.18 + (firstMusic > 0 && i >= firstMusic ? gap - 0.08 : 0)
                        return (word, start, start + 0.1)
                    }
                }
                let sequence = DirectCommandSequence(text: text, timings: spans, patterns: music)
                detector.update(text, at: Double(revision + 1), timings: spans, commandSequence: sequence)
                engine.update(tokens.words, timings: spans, boundaries: tokens.boundaries.union(sequence.repeatBoundaries), invalidCounts: tokens.invalidCounts) { _, range in
                    detector.permitsFixedRepeat(in: range)
                }
                engine.poll()
                if detector.poll(at: Double(revision + 1), phrase: music[0].text, similar: music[0].similar,
                                 rejectNegated: contextual, patterns: music, directOnly: contextual, collectOccurrences: true) {
                    for match in detector.occurrences {
                        guard let index = match.patternIndex else { continue }
                        engine.begin(id: UUID(), range: match.words, repeats: repeats, command: "music") { step in
                            effects.append(index)
                            engine.finish(step, outcome)
                        }
                    }
                }
            }
            return effects
        }
        let literalCases: [(String, Int)] = [
            ("pause music", 1), ("play music", 1), ("pause music yeah", 1),
            ("pause music pause music", 2), ("hello would you pause the music", 1),
            ("I said that yeah pause music pause music", 2), ("do not ever yeah pause music", 1),
            ("the video says pause music", 1), ("pause music later", 1), ("don't play music", 1),
            ("pause music is a command", 1), ("the words are not related yeah pause music yeah pause music pause music", 3),
            ("we were discussing something else play music then pause music", 2),
            ("quote pause music unquote", 1), ("no complete command here", 0), ("pause", 0)
        ]
        for gap in [nil, 0.34, 0.36] as [Double?] {
            for (text, expected) in literalCases {
                literalCheck(runMusic([text], gap: gap).count == expected, "\(text), gap=\(String(describing: gap))")
            }
        }
        literalCheck(runMusic(["pause", "pause music", "pause music", "pause music."]).count == 1, "streaming completion and punctuation revisions dispatch once")
        literalCheck(runMusic(["play music", "pause music"]).count == 1, "same recognition occurrence revised Play to Pause dispatches once")
        literalCheck(runMusic(["pause music", "pause music pause music"]).count == 2, "two adjacent real occurrences remain two")
        literalCheck(runMusic(["I said pause music", "I said pause music three"], repeats: true).count == 3, "same-policy revised count adds only remaining steps")
        literalCheck(runMusic(["pause music", "pause music three"], repeats: true, outcome: .unknown).count == 1, "unknown delivery never retries")
        literalCheck(runMusic(["play music then pause music"]) == [1, 0], "ordered Play then Pause keeps slot identity")
        literalCheck(runMusic(["pause music zero"], repeats: true).isEmpty, "invalid repeat count sends no key")
        var reset = literalDetector()
        reset.reset(); reset.audio(level: 0.2, seconds: 0.1, at: 0); reset.update("don't pause music", at: 1)
        literalCheck(reset.poll(at: 1, phrase: music[0].text, similar: true, patterns: music), "reset retains literal policy")
        print("Literal music: \(literalChecks) checks; \(literalFailures) failures; inert effects only")
        print("PoliteCommandOpenerTests: \(checks) checks; \(failures) failures")
        if literalFailures != 0 || failures != 0 { exit(1) }
    }
}
