// Generated plural phrases: one rule shared by phrase rows, spellings, highlighting, Switch audio
// and Switch input prefixes. Pure configuration only: no recognition, audio, route or settings
// outside a private defaults suite. — Claude Opus 5.5
import Foundation

@main enum PluralPhraseTests {
    static func main() {
        var checks = 0
        func check(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }

        // The rule itself.
        check(PluralForms.plural(of: "Switch output") == "Switch outputs", "A trailing command noun takes a regular s")
        check(PluralForms.plural(of: "SWITCH OUTPUT") == "SWITCH OUTPUTS", "Upper case stays upper case")
        check(PluralForms.plural(of: "Switch output.") == "Switch outputs.", "Trailing punctuation stays after the s")
        check(PluralForms.plural(of: "Output") == nil, "A one-word phrase is never inflected")
        check(PluralForms.plural(of: "Pause this video") == nil && PluralForms.plural(of: "Open an app") == nil
              && PluralForms.plural(of: "Close every window") == nil, "A singular determiner keeps its noun singular")
        check(PluralForms.plural(of: "Pause music") == nil && PluralForms.plural(of: "Hello Chat") == nil
              && PluralForms.plural(of: "Show chat") == nil, "Only listed countable command nouns are inflected")
        check(PluralForms.plural(of: "Switch outputs") == nil, "An existing plural is not inflected again")
        check(PluralForms.plural(of: "Switch " + String(repeating: "x", count: 120) + " output") == nil, "Generated forms stay within the phrase limit")
        check(PluralForms.appears("Switch inputs", inAny: ["please switch inputs now"]) && !PluralForms.appears("Switch inputs", inAny: ["switch input"]),
              "Literal containment compares whole words in order")

        // Preference storage: only opt-outs are saved, and Wake and End never take plurals.
        let suite = "HChat.PluralTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = HomeCommand.containing(.switchInputPhrase)!, video = HomeCommand.containing(.pauseVideoPhrase)!
        let wake = HomeCommand.containing(.wakePhrase)!, end = HomeCommand.containing(.sleepPhrase)!
        var stored = CommandPlurals.load(from: defaults)
        check(stored.isEnabled(input) && stored.isEnabled(.speakerOutput) && stored.isEnabled(.switchAppPhrase), "Plurals are on by default")
        check(!CommandPlurals.applies(to: wake) && !CommandPlurals.applies(to: end) && !stored.isEnabled(wake) && !stored.isEnabled(.sleepPhrase),
              "Wake and End never take plurals")
        check(!CommandPlurals.eligible.contains(wake) && CommandPlurals.eligible.contains(.speakerOutput), "Eligible commands exclude Wake and End")
        stored.setEnabled(false, for: input); stored.save(to: defaults)
        check(defaults.stringArray(forKey: CommandPlurals.preferenceKey) == [input.id] && !CommandPlurals.load(from: defaults).isEnabled(input),
              "An opt-out persists")
        stored.setEnabled(true, for: input); stored.save(to: defaults)
        check(defaults.object(forKey: CommandPlurals.preferenceKey) == nil, "Turning it back on stores nothing")
        stored.setEnabled(false, for: wake)
        check(stored.disabledIDs.isEmpty, "Wake has no plural choice to store")

        // Stock configuration, exactly as a fresh installation seeds it.
        let stockDefaults = UserDefaults(suiteName: suite + ".stock")!
        defer { stockDefaults.removePersistentDomain(forName: suite + ".stock") }
        PhraseList.seedDefaults(in: stockDefaults)
        let aliases = PhraseList.decode(stockDefaults.object(forKey: PhraseList.defaultsKey))
        let stockRows = Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.defaultText] + (aliases[$0] ?? [])) })
        let stock = PhraseConfiguration(rows: stockRows)
        func dictionaries(_ configuration: PhraseConfiguration = stock, saved: [String: [String]] = [:],
                          plurals: CommandPlurals? = CommandPlurals(), literals: [String] = []) -> PhraseDictionaries {
            PhraseDictionaries(savedByTrigger: saved, active: configuration, plurals: plurals, literalPhrases: literals)
        }
        func pattern(_ slot: PhraseSlot, _ text: String? = nil, _ dictionaries: PhraseDictionaries, similar: Bool = true) -> PhrasePattern {
            PhrasePattern(slot: slot, text: text ?? slot.defaultText, similar: similar, dictionaries: dictionaries)
        }
        let on = dictionaries(), off = dictionaries(plurals: nil)
        for (slot, singular, plural) in [(PhraseSlot.switchInputPhrase, "Switch input", "Switch inputs"), (.pauseVideoPhrase, "Pause video", "Pause videos"),
                                         (.playVideoPhrase, "Play video", "Play videos"), (.nextTrackPhrase, "Next track", "Next tracks"),
                                         (.showTranscriptionPhrase, "Show live transcription", "Show live transcriptions")] {
            check(pattern(slot, nil, on).kind(for: singular) == .exact, "\(singular) still matches exactly")
            check(pattern(slot, nil, on).kind(for: plural) == .dictionary, "\(plural) is recognized as a spelling")
            check(pattern(slot, nil, on).matches(in: PhraseMatcher.words("ok " + plural + " now")).count == 1, "\(plural) matches inside an utterance")
            check(pattern(slot, nil, off).kind(for: plural) == nil, "Without plurals \(plural) is not recognized")
            check(pattern(slot, nil, on, similar: false).kind(for: plural) == nil, "Exact-only mode keeps plurals off like other spellings")
        }
        check(pattern(.mutePhrase, "Mute mic", on).kind(for: "Mute mics") == .dictionary, "A stock alias row takes its plural too")
        // App prefixes already ship their plurals as stock spellings; generation adds no duplicate.
        for (slot, plural) in [(PhraseSlot.openAppPhrase, "Open apps"), (.switchAppPhrase, "Switch apps")] {
            check(pattern(slot, nil, on).kind(for: plural) == .dictionary && pattern(slot, nil, off).kind(for: plural) == .dictionary,
                  "\(plural) stays a stock spelling")
            let forms = (on[PhraseList.key(slot.defaultText)] ?? []).map(PhraseList.key)
            check(Set(forms).count == forms.count && forms.filter { $0 == PhraseList.key(plural) }.count == 1, "\(slot.defaultText) gains no duplicate form")
        }
        check(pattern(.openAppPhrase, "Show app", on).kind(for: "Show apps") == .dictionary, "Show apps remains Open app's stock spelling")

        // Every command family is consistent: no plural is heard by two actions, and Wake and End are unchanged.
        let slots = PhraseSlot.allCases.filter { !$0.isRetiredWindowPreset }
        let patternsOn = Dictionary(uniqueKeysWithValues: slots.map { slot in (slot, stock.phrases(for: slot).map { pattern(slot, $0, on) }) })
        for slot in slots {
            for phrase in stock.phrases(for: slot) {
                let forms = PhraseMatcher.knownSpellings(for: phrase, similar: true, ending: slot.ending, dictionaries: pattern(slot, phrase, on).dictionaries)
                for plural in ([phrase] + forms).compactMap(PluralForms.plural(of:)) where pattern(slot, phrase, on).kind(for: plural) != nil {
                    for other in slots where other.action != slot.action {
                        check(!(patternsOn[other] ?? []).contains { $0.kind(for: plural) != nil }, "\(plural) belongs to one action only")
                    }
                }
            }
        }
        for slot in slots where slot.action == .wake || slot.action == .end {
            for phrase in stock.phrases(for: slot) {
                let with = PhraseMatcher.knownSpellings(for: phrase, similar: true, ending: slot.ending, dictionaries: pattern(slot, phrase, on).dictionaries)
                let without = PhraseMatcher.knownSpellings(for: phrase, similar: true, ending: slot.ending, dictionaries: pattern(slot, phrase, off).dictionaries)
                check(with == without, "Wake and End phrases gain no generated forms: \(phrase)")
            }
        }
        var customWake = stockRows
        customWake[.wakePhrase] = ["Hello video"]
        customWake[.sleepPhrase] = ["Bye video"]
        let customWakeDictionaries = dictionaries(PhraseConfiguration(rows: customWake))
        check(pattern(.wakePhrase, "Hello video", customWakeDictionaries).kind(for: "Hello videos") == nil
              && pattern(.sleepPhrase, "Bye video", customWakeDictionaries).kind(for: "Bye videos") == nil,
              "A custom Wake or End phrase ending in a listed noun still gets no plural")

        // Per-command opt-out.
        let inputOff = dictionaries(plurals: CommandPlurals(disabledIDs: [input.id]))
        check(pattern(.switchInputPhrase, nil, inputOff).kind(for: "Switch inputs") == nil, "A command with Plurals off matches only as saved")
        check(pattern(.pauseVideoPhrase, nil, inputOff).kind(for: "Pause videos") == .dictionary, "Other commands keep their plurals")
        let videoOff = dictionaries(plurals: CommandPlurals(disabledIDs: [video.id]))
        check(video.slots.contains(.playVideoPhrase) ? pattern(.playVideoPhrase, nil, videoOff).kind(for: "Play videos") == nil : true,
              "The opt-out covers every slot of its Home command")

        // Ownership: an existing phrase or spelling keeps its words.
        var claimed = stockRows
        claimed[.playVideoPhrase] = (claimed[.playVideoPhrase] ?? []) + ["Pause videos"]
        let claimedDictionaries = dictionaries(PhraseConfiguration(rows: claimed))
        check(pattern(.pauseVideoPhrase, nil, claimedDictionaries).kind(for: "Pause videos") == nil, "A plural another action already uses is withheld")
        check(pattern(.playVideoPhrase, "Pause videos", claimedDictionaries).kind(for: "Pause videos") == .exact, "The explicit owner keeps it")
        let twoOwners = dictionaries(saved: [PhraseSlot.pauseVideoPhrase.rawValue: ["Stop the video"], PhraseSlot.playVideoPhrase.rawValue: ["Stopthe video"]])
        check(pattern(.pauseVideoPhrase, nil, twoOwners).kind(for: "Stop the videos") == nil
              && pattern(.playVideoPhrase, nil, twoOwners).kind(for: "Stopthe videos") == nil,
              "A plural two actions would generate is withheld from both")

        // Saved spellings, overrides and deletions are preserved; plurals are derived, never saved.
        let overrideKey = PhraseSlot.switchInputPhrase.rawValue
        let saved = [overrideKey: ["Swap input"]]
        let overridden = dictionaries(saved: saved)
        check(saved[overrideKey] == ["Swap input"], "The saved list is not rewritten")
        check(pattern(.switchInputPhrase, nil, overridden).kind(for: "Swap input") == .dictionary
              && pattern(.switchInputPhrase, nil, overridden).kind(for: "Swap inputs") == .dictionary
              && pattern(.switchInputPhrase, nil, overridden).kind(for: "Switch inputs") == .dictionary,
              "A saved spelling and the main phrase both take plurals")
        let stockInputSpellings = PhraseSlot.switchInputPhrase.stockSpellings(for: "Switch input")
        let deleted = dictionaries(saved: [overrideKey: []])
        for spelling in stockInputSpellings {
            check(pattern(.switchInputPhrase, nil, deleted).kind(for: spelling) == nil, "A deleted spelling stays deleted: \(spelling)")
            if let plural = PluralForms.plural(of: spelling), PhraseList.key(plural) != PhraseList.key("Switch inputs") {
                check(pattern(.switchInputPhrase, nil, deleted).kind(for: plural) == nil, "A deleted spelling's plural goes with it: \(plural)")
            }
        }
        check(pattern(.switchInputPhrase, nil, deleted).kind(for: "Switch inputs") == .dictionary, "The main phrase keeps its plural")
        var customRow = stockRows
        customRow[.pauseVideoPhrase] = ["Halt the video"]
        let customRowDictionaries = dictionaries(PhraseConfiguration(rows: customRow))
        check(pattern(.pauseVideoPhrase, "Halt the video", customRowDictionaries).kind(for: "Halt the videos") == .dictionary,
              "A custom phrase row takes its plural")
        check(pattern(.pauseVideoPhrase, "Halt the video", dictionaries(PhraseConfiguration(rows: customRow), plurals: nil)).kind(for: "Halt the videos") == nil,
              "Without plurals the custom row is exact")

        // Custom-script phrases are exact and win.
        let scripted = dictionaries(literals: ["Switch inputs please"])
        check(pattern(.switchInputPhrase, nil, scripted).kind(for: "Switch inputs") == nil, "A plural inside a custom phrase is withheld")
        check(pattern(.pauseVideoPhrase, nil, scripted).kind(for: "Pause videos") == .dictionary, "Unrelated plurals stay")

        // Highlighting uses the same patterns.
        let highlighted = PhraseHighlights.runs(in: "Okay, switch inputs to the studio.", phrase: "", similar: true,
                                                patterns: [pattern(.switchInputPhrase, nil, on)])
        check(highlighted.map(\.text).joined() == "Okay, switch inputs to the studio.", "Highlighting keeps the transcript")
        check(highlighted.filter { $0.kind != nil }.map(\.text) == ["switch inputs"] && highlighted.contains { $0.kind == .dictionary },
              "A recognized plural highlights as a dictionary match")
        check(PhraseHighlights.runs(in: "switch inputs", phrase: "", similar: true, patterns: [pattern(.switchInputPhrase, nil, off)])
            .allSatisfy { $0.kind == nil }, "Without plurals nothing is highlighted")

        // Switch input names use the prefix pattern's known spellings, so plurals reach them too.
        let prefixOn = pattern(.switchInputPhrase, nil, on), prefixOff = pattern(.switchInputPhrase, nil, inputOff)
        let namedOn = PhraseMatcher.knownSpellings(for: prefixOn.text, similar: true, ending: false, dictionaries: prefixOn.dictionaries).map(PhraseList.key)
        let namedOff = PhraseMatcher.knownSpellings(for: prefixOff.text, similar: true, ending: false, dictionaries: prefixOff.dictionaries).map(PhraseList.key)
        check(namedOn.contains("switchinputs") && !namedOff.contains("switchinputs"), "Named-microphone prefixes include the plural only when enabled")

        // Switch audio: prefixes take plurals; destination names never do.
        var speakers = SpeakerOutputSettings()
        speakers.destinations = [SpeakerDestination(names: "kitchen", output: "Fixture kitchen"),
                                 SpeakerDestination(names: "desk", output: "Fixture desk")]
        check(speakers.issue == nil, "Fixture speakers are valid")
        // The same exclusions as GateModel.speakerOutputConflictingPhrases.
        let otherPatterns = slots.filter { $0 != .switchAppPhrase && $0 != .openAppPhrase }.flatMap { slot in stock.phrases(for: slot).map { pattern(slot, $0, on) } }
        let plain = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns)
        let plural = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true)
        func texts(_ settings: SpeakerOutputSettings) -> Set<String> { Set(settings.commands.map { PhraseList.key($0.pattern.text) }) }
        check(texts(plural).contains("switchoutputskitchen") && texts(plural).contains("switchoutputstodesk"), "Switch outputs kitchen is a command")
        check(!texts(plain).contains("switchoutputskitchen"), "Plurals off keeps Switch audio as saved")
        check(!texts(plural).contains("switchoutputkitchens"), "Destination names are never inflected")
        check(plural.issue == nil && plural.conflictingPhrase(with: otherPatterns) == nil, "Speaker plurals add no conflict")
        check(texts(plain).isSubset(of: texts(plural)), "Plurals only add commands")
        check(speakers.prefixSpellings == nil, "The saved speaker settings are untouched")
        func detect(_ text: String, _ settings: SpeakerOutputSettings) -> String? {
            var detector = StandaloneWake(speakerRoute: true)
            detector.audio(level: 0.2, seconds: 0.2)
            let words = PhraseMatcher.words(text)
            let timings = words.enumerated().map { index, word in (word: word, start: Double(index) * 0.15, end: Double(index) * 0.15 + 0.12) }
            detector.update(text, at: 1, timings: timings)
            var selected: String?
            detector.dispatchSpeaker(at: 1, commands: settings.commands) { output, _ in selected = output }
            return selected
        }
        check(detect("switch outputs kitchen", plural) == "Fixture kitchen", "Switch outputs kitchen dispatches")
        check(detect("switch outputs kitchen", plain) == nil, "Without plurals it does not")
        check(detect("switch output kitchen", plural) == "Fixture kitchen", "The singular still dispatches")
        check(detect("the app didn't switch outputs kitchen", plural) == nil, "Mention protection still applies to plurals")
        let blocked = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns + [PhrasePattern(text: "Switch outputs", similar: false)], plurals: true)
        check(!texts(blocked).contains("switchoutputskitchen") && blocked.conflictingPhrase(with: otherPatterns) == nil,
              "A plural another command owns is withheld, without disabling Switch audio")
        let scriptedSpeaker = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true, literalPhrases: ["Switch outputs kitchen lights"])
        check(!texts(scriptedSpeaker).contains("switchoutputskitchen") && texts(scriptedSpeaker).contains("switchoutputkitchen"),
              "A custom-script phrase keeps a speaker plural out")
        var customPrefix = speakers
        customPrefix.prefixes = "Move device"
        check(texts(customPrefix.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true)).contains("movedeviceskitchen"),
              "A custom prefix ending in a listed noun takes its plural")
        // A slot plural never lands inside a saved speaker phrase.
        var speakerRows = stockRows
        speakerRows[.switchInputPhrase] = ["Use input"]
        let speakerReserved = dictionaries(PhraseConfiguration(rows: speakerRows), literals: ["Use inputs kitchen"])
        check(pattern(.switchInputPhrase, "Use input", speakerReserved).kind(for: "Use inputs") == nil, "Saved speaker phrases reserve their words")

        print("PluralPhraseTests: \(checks) checks passed")
    }
}
