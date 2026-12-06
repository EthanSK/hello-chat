// Regression for the 3 December 2026 live incident: Ethan said "Would you kindly
// show voice?" during a Voice call. Live transcription highlighted "show voice"
// (highlighting colours every matcher span), but the shared direct-command filter
// logged `show_voice.phrase.evaluated rejected_context` because "kindly" was not
// a polite opener. No receipt, sound or navigation followed. A bare "Show voice"
// nine seconds later worked. These checks use the real shared matcher only; no
// window, call, key or audio is involved.
import Foundation
@main enum PoliteCommandOpenerTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ value: Bool, _ label: String) { precondition(value, label); checks += 1 }
        let stock = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.defaultText]) }))
        // Mirror production: every configured phrase feeds the direct-command sequence.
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
        // The shared opener list covers every direct command, not only Show Voice.
        for (slot, text) in [(PhraseSlot.showTranscriptionPhrase, "Would you kindly show live transcription"),
                             (.showChatPhrase, "Would you kindly show chat"),
                             (.codexWidePhrase, "Would you kindly Codex wide"),
                             (.backPhrase, "Would you kindly go back")] where stock.phrases(for: slot).contains(slot.defaultText) {
            check(accepts(slot, text), "Courteous request reaches the same direct command: " + text)
        }
        // Courtesy must not weaken the existing mention, negation, plan and subject guards.
        for text in ["Would you kindly not show voice", "Would you kindly say show voice", "kindly don't show voice",
                     "I will show voice later", "It will show voice", "I just show voice when it works",
                     "the phrase show voice", "Would you kindly mention show voice", "you will show voice tomorrow",
                     "show voice phrase works"] {
            check(!accepts(.showVoicePhrase, text), "Mention, negation, subject or plan stays closed: " + text)
        }
        // The actual 4 December source utterance was “Uh, play music”; its rejection
        // happened before the sender. Exercise the shared related controls and their
        // protected context without a media key, window operation or Voice action.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for slot in [PhraseSlot.playMusicPhrase, .pauseMusicPhrase, .playVideoPhrase, .pauseVideoPhrase,
                     .nextTrackPhrase, .showVoicePhrase, .showTranscriptionPhrase, .zoomInPhrase, .zoomOutPhrase] {
            let phrase = slot.defaultText
            for opener in ["Uh, ", "Um ", "Erm, please "] {
                check(accepts(slot, opener + phrase), "A direct hesitation reaches the fixed command: " + opener + phrase)
            }
            for prefix in ["I said uh ", "Don't uh ", "The phrase um ", "Can you say uh ", "I will um "] {
                check(!accepts(slot, prefix + phrase), "A hesitation cannot erase a protected lead: " + prefix + phrase)
            }
            check(!accepts(slot, "Uh " + phrase + " tomorrow"), "A planned command remains closed")
        }
        // Ethan explicitly replaced sentence inference with literal phrase matching for music.
        // These counters use production patterns and scheduler; no key, audio or app is opened.
        // OLD_SOURCE compiles the same behavioral assertions against the former contextual API.
        // Root regression ownership: Tests/PoliteCommandOpenerTests.swift. — GPT-6.1 Sol
        let dictionaries = PhraseDictionaries(savedByTrigger: [:], active: stock)
        let music = [PhraseSlot.pauseMusicPhrase, .playMusicPhrase].flatMap { slot in
            stock.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: dictionaries) }
        }
        func literalDetector() -> StandaloneWake {
#if ORIGINAL_SOURCE
            return StandaloneWake()
#else
            return StandaloneWake(matchPolicy: .literal)
#endif
        }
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
        if literalFailures != 0 { exit(1) }
        print("PoliteCommandOpenerTests: \(checks) existing contextual checks passed")
    }
}
