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
        check(PluralForms.plural(of: "Unmute") == "Unmutes", "A single-word command takes a regular s")
        check(PluralForms.plural(of: "Pause this video") == nil && PluralForms.plural(of: "Open an app") == nil
              && PluralForms.plural(of: "Close every window") == nil, "A singular determiner keeps its noun singular")
        check(PluralForms.plural(of: "Pause music") == nil && PluralForms.plural(of: "Hello Chat") == nil
              && PluralForms.plural(of: "Show chat") == nil, "Only listed countable command nouns are inflected")
        check(PluralForms.plural(of: "Switch outputs") == nil, "An existing plural is not inflected again")
        check(PluralForms.plural(of: "Switch " + String(repeating: "x", count: 120) + " output") == nil, "Generated forms stay within the phrase limit")
        check(PluralForms.appears("Switch inputs", inAny: ["please switch inputs now"]) && !PluralForms.appears("Switch inputs", inAny: ["switch input"]),
              "Literal containment compares whole words in order")

        // Preference storage: inherited choices stay unset, and Wake and End never take plurals.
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
        check(defaults.object(forKey: CommandPlurals.preferenceKey) == nil, "Turning it back on clears the old opt-out")
        stored.defaultEnabled = false
        stored.save(to: defaults)
        stored = .load(from: defaults)
        check(stored.isEnabled(input) && !stored.isEnabled(video), "Explicit on survives a Home change")
        var available = CommandAvailability.load(from: defaults)
        available.setEnabled(false, for: input)
        available.save(to: defaults)
        check(CommandPlurals.load(from: defaults) == stored, "Disabling a command cannot overwrite plural choices")
        stored.setEnabled(nil, for: input)
        stored.setEnabled(false, for: video)
        stored.defaultEnabled = true
        stored.save(to: defaults)
        stored = .load(from: defaults)
        check(stored.choice(for: input) == nil && stored.isEnabled(input) && !stored.isEnabled(video), "Home inheritance and saved off")
        stored.setEnabled(nil, for: video)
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
        check(pattern(.unsilencePhrase, "Unmute", on).kind(for: "Unmutes") == .dictionary, "Unmutes restores speaker sound")
        check(pattern(.unsilencePhrase, "Unmute", off).kind(for: "Unmutes") == nil, "Opting out removes generated forms")
        check(pattern(.unmuteChatPhrase, "Unmute Chat", on).kind(for: "Unmutes Chat") == .dictionary, "Unmutes chat is a combined action")
        check(pattern(.unsilencePhrase, "Unmute", dictionaries(literals: ["unmutes"])).kind(for: "unmutes") == nil, "Custom phrase reserves unmutes")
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
                for plural in ([phrase] + forms).flatMap(PluralForms.variants(of:)) where pattern(slot, phrase, on).kind(for: plural) != nil {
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

        // Switch audio: prefixes take plurals, and since 5 December so do speaker names. — Claude Opus 5.5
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
        check(texts(plural).contains("switchoutputkitchens") && !texts(plain).contains("switchoutputkitchens"),
              "Speaker names take plurals only with Plurals on")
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
        check(detect("the app didn't switch outputs kitchen", plural) == "Fixture kitchen", "A complete plural speaker phrase remains literal inside a report")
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

        namePluralChecks(check, otherPatterns: otherPatterns, on: on, off: off)
        exactScanParityChecks(check)
        print("PluralPhraseTests: \(checks) checks passed")
    }

    // Ethan's missed “Switch audio headsets” (5 December 2026, 00:26:17 GMT): H Chat heard the
    // plural, but the saved speaker name “Headset” matched only exactly. Portable names and
    // fixture outputs only; no personal device is configured. — Claude Opus 5.5
    static func namePluralChecks(_ check: (Bool, String) -> Void, otherPatterns: [PhrasePattern],
                                 on: PhraseDictionaries, off: PhraseDictionaries) {
        // The name rule: the last word's regular plural, only where it is clearly a word. — Claude Opus 5.5
        for (name, plural) in [("Headset", "Headsets"), ("HEADSET", "HEADSETS"), ("Headset.", "Headsets."), ("JLab", "JLabs"),
                               ("Head search", "Head searches"), ("Box", "Boxes"), ("Study", "Studies"), ("Day", "Days"),
                               ("MacBook Pro", "MacBook Pros"), ("Kitchen", "Kitchens")] {
            check(PluralForms.namePlural(of: name) == plural, "\(name) → \(plural)")
        }
        for name in ["Headphones", "Kitchen speakers", "EPOS", "This computer", "Scarlett 18i8", "Scarlet eighteen I eight", "I", "Room 2", ""] {
            check(PluralForms.namePlural(of: name) == nil, "\(name.debugDescription) stays as saved")
        }
        check(PluralForms.plural(of: "Switch input headset") == "Switch input headsets",
              "Device nouns are command nouns")
        check(PluralForms.plural(of: "Headset") == "Headsets" && PluralForms.plural(of: "Mute Chat") == nil && PluralForms.plural(of: "Go back") == nil,
              "One-word forms do not loosen multiword noun limits")
        func pattern(_ slot: PhraseSlot, _ text: String, _ dictionaries: PhraseDictionaries) -> PhrasePattern {
            PhrasePattern(slot: slot, text: text, similar: true, dictionaries: dictionaries)
        }

        // Speaker names, as in the incident: the prefix is heard, then the name with an “s”. — Claude Opus 5.5
        var speakers = SpeakerOutputSettings()
        speakers.destinations = [SpeakerDestination(names: "Kitchen\nKitchen speakers", output: "Fixture kitchen"),
                                 SpeakerDestination(names: "Computer\nThis computer", output: "Fixture computer"),
                                 SpeakerDestination(names: "Headset\nHeadphones", output: "Fixture headset"),
                                 SpeakerDestination(names: "Desk monitor", output: "Fixture desk")]
        let saved = speakers
        let plain = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns)
        let plural = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true)
        check(plural.issue == nil && plural.conflictingPhrase(with: otherPatterns) == nil, "Speaker name plurals add no conflict")
        check(speakers == saved, "Saved speaker names are never rewritten")
        func texts(_ settings: SpeakerOutputSettings) -> Set<String> { Set(settings.commands.map { PhraseList.key($0.pattern.text) }) }
        check(texts(plain).isSubset(of: texts(plural)), "Plurals only add speaker commands")
        func detect(_ steps: [String], _ settings: SpeakerOutputSettings, timed: Bool = true) -> [String] {
            var detector = StandaloneWake(speakerRoute: true)
            detector.audio(level: 0.2, seconds: 0.2)
            var selected: [String] = []
            for text in steps {
                let words = PhraseMatcher.words(text)
                let timings = words.enumerated().map { index, word in (word: word, start: Double(index) * 0.15, end: Double(index) * 0.15 + 0.12) }
                detector.update(text, at: 1, timings: timed ? timings : nil)
                detector.dispatchSpeaker(at: 1, commands: settings.commands) { output, _ in selected.append(output) }
            }
            return selected
        }
        check(detect(["Switch audio headsets"], plain) == [], "Before: the archived plural matched nothing")
        check(detect(["Switch audio headsets"], plural) == ["Fixture headset"], "The archived plural now selects the headset")
        check(detect(["switch K tell it to uh make sure it gets down to look at the log anyway switch audio headset"], plural) == ["Fixture headset"],
              "The later archived singular still works mid-sentence")
        check(detect(["Switch audio computer"], plural) == ["Fixture computer"] && detect(["Switch audio to computers"], plural) == ["Fixture computer"],
              "Singular and plural for another speaker")
        check(detect(["Switch outputs to headsets"], plural) == ["Fixture headset"], "A plural prefix and a plural name together")
        check(detect(["Switch audio to desk monitors"], plural) == ["Fixture desk"], "A multiword name takes the plural of its last word")
        check(!texts(plural).contains { $0.hasSuffix("speakerss") || $0.hasSuffix("headphoness") } && detect(["Switch audio to this computers"], plural) == [],
              "Plural names and singular-determiner names stay as saved")
        for text in ["Don't switch audio headsets", "the app didn't switch audio headsets", "I said switch audio headsets"] {
            check(detect([text], plural) == ["Fixture headset"], "A complete plural destination phrase follows the literal rule: " + text)
        }
        check(detect(["Headsets are great"], plural) == [], "A destination name without a configured prefix is not a speaker command")
        // One request revised between singular and plural is one dispatch, with and without word times. — Claude Opus 5.5
        for timed in [true, false] {
            check(detect(["Switch audio headset", "Switch audio headsets", "Switch audio headsets."], plural, timed: timed) == ["Fixture headset"],
                  "Singular then plural dispatches once (timed: \(timed))")
            check(detect(["Switch audio headsets", "Switch audio headset"], plural, timed: timed) == ["Fixture headset"],
                  "Plural then singular dispatches once (timed: \(timed))")
        }

        // Ownership: explicit names, other commands and custom scripts keep their words. — Claude Opus 5.5
        var explicit = speakers
        explicit.destinations[2].names = "Headset\nHeadsets\nHeadphones"
        let explicitNames = SpeakerOutputSettings.lines(explicit.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true).destinations[2].names)
        check(explicitNames.filter { PhraseList.key($0) == "headsets" }.count == 1, "A saved plural isn't generated again")
        let owned = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns + [PhrasePattern(text: "Switch audio headsets", similar: false)], plurals: true)
        check(!texts(owned).contains("switchaudioheadsets") && texts(owned).contains("switchaudiokitchens")
              && owned.conflictingPhrase(with: otherPatterns) == nil && texts(owned).contains("switchaudioheadset"),
              "A plural another command owns is withheld, without disabling Switch audio or other plurals")
        let scripted = speakers.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true, literalPhrases: ["Switch audio to headsets and dim lights"])
        check(!texts(scripted).contains("switchaudiotoheadsets") && !texts(scripted).contains("switchaudioheadsets")
              && texts(scripted).contains("switchaudiotocomputers"), "A custom-script phrase keeps a name plural out, for that name only")
        var nearly = SpeakerOutputSettings()
        nearly.destinations = [SpeakerDestination(names: "Study", output: "Fixture study"), SpeakerDestination(names: "Studi", output: "Fixture other"),
                               SpeakerDestination(names: "Kitchen", output: "Fixture kitchen")]
        let nearlyPlural = nearly.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true)
        check(nearly.issue == nil && nearlyPlural.issue == nil && !texts(nearlyPlural).contains("switchaudiostudies")
              && texts(nearlyPlural).contains("switchaudiokitchens"), "“Studies” would start like “Studi”, so only it is left out")
        var invalid = speakers
        invalid.destinations.append(SpeakerDestination(names: "Kitchen", output: "Fixture other"))
        check(invalid.omittingConflictingBuiltIns(avoiding: otherPatterns, plurals: true).commands.isEmpty, "An ambiguous list gains nothing")

        // Receipts: Voice's spoken name maps to the output only with plurals on. — Claude Opus 5.5
        check(speakers.receiptTarget("Headsets") == nil && speakers.receiptTarget("Headsets", plurals: true) == "fixture headset"
              && speakers.receiptTarget("headset", plurals: true) == "fixture headset" && speakers.receiptTarget("This computers", plurals: true) == nil,
              "Receipt names follow the same rule")

        // Highlighting uses the same compiled phrases. — Claude Opus 5.5
        let runs = PhraseHighlights.runs(in: "Okay, switch audio headsets.", phrase: "", similar: false, patterns: plural.commands.map(\.pattern))
        // OI-196 (intentional change): the builder's prefix keeps the command colour and the
        // spoken destination name takes the shared argument role. — Claude Opus 5.5
        check(runs.filter { $0.kind != nil }.map(\.text) == ["switch audio"] && runs.filter(\.argument).map(\.text) == ["headsets"]
              && runs.map(\.text).joined() == "Okay, switch audio headsets.", "The plural is highlighted as heard")
        check(PhraseHighlights.runs(in: "switch audio headsets", phrase: "", similar: false, patterns: plain.commands.map(\.pattern)).allSatisfy { $0.kind == nil },
              "Without plurals nothing is highlighted")
    }

    // PhraseMatcher stops growing an ASCII candidate for an exact-mode phrase once it is no longer
    // a prefix of the phrase. This oracle is the full scan as it was before (each start grows to
    // the phrase's span; only an exact compact match counts; a split “un” is skipped for control
    // and video phrases), run on a seeded corpus with ASCII, accented and combining-mark words,
    // with and without word times. Ranges must be identical. — Claude Opus 5.5
    static func exactScanParityChecks(_ check: (Bool, String) -> Void) {
        func fullScan(_ tokens: [String], _ phrase: String, timings: [(word: String, start: Double, end: Double)]?) -> [(start: Int, end: Int)] {
            let expected = PhraseMatcher.words(phrase), compact = expected.joined(), spoken = expected.joined(separator: " ")
            let span = PhraseMatcher.maximumMatchSpan(expected: expected, similar: false, ending: false, dictionaries: .init())
            var result: [(start: Int, end: Int)] = [], start = 0
            while start < tokens.count {
                let splitUn = start > 0 && tokens[start - 1] == "un" || start > 1 && tokens[start - 2] == "u" && tokens[start - 1] == "n"
                if splitUn, PhraseMatcher.controlPhrases.contains(spoken) || PhraseMatcher.videoPhrases.contains(spoken),
                   expected.first?.hasPrefix("un") == false { start += 1; continue }
                var candidate = "", end: Int?
                for length in 1...min(span, tokens.count - start) {
                    candidate += tokens[start + length - 1]
                    if candidate == compact { end = start + length; break }
                }
                if let end, PhraseMatcher.closeInTime(start: start, end: end, tokens: tokens, timings: timings) {
                    result.append((start, end)); start = end
                } else { start += 1 }
            }
            return result
        }
        let phrases = ["Switch audio to Headset", "Switch audio Headsets", "Switch outputs to Desk monitors", "Switch input to the MacBook Pros",
                       "Change audio to Kitchen", "Switch back now to the Bose", "Switch audio to Café", "Switch audio to cafe\u{301}",
                       "Switch audio to JLab GO Work Pops", "Mute Chat", "Switch audio to switch audio"]
        let vocabulary = ["switch", "audio", "to", "headset", "headsets", "outputs", "desk", "monitors", "input", "the", "macbook", "pros",
                          "change", "kitchen", "back", "now", "bose", "café", "cafe\u{301}", "cafe", "\u{301}", "switchaudio", "s", "un", "u", "n",
                          "mute", "chat", "pause", "video", "jlab", "go", "work", "pops", "please", "don", "t"]
        var seed: UInt64 = 0x5EED_2026_1205
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        var compared = 0, mismatches = 0
        for round in 0..<4000 {
            var tokens = (0..<next(14)).map { _ in vocabulary[next(vocabulary.count)] }
            if round % 3 == 0 {
                let phrase = phrases[next(phrases.count)]
                tokens.insert(contentsOf: PhraseMatcher.words(phrase), at: next(tokens.count + 1))
            }
            let timed = round % 2 == 0
            let timings = timed ? tokens.enumerated().map { (word: $0.element, start: Double($0.offset) * (round % 4 == 0 ? 1.7 : 0.2),
                                                             end: Double($0.offset) * (round % 4 == 0 ? 1.7 : 0.2) + 0.15) } : nil
            for phrase in phrases {
                let fast = PhraseMatcher.matches(in: tokens, phrase: phrase, similar: false, timings: timings)
                let full = fullScan(tokens, phrase, timings: timings)
                compared += 1
                if fast.map({ [$0.start, $0.end] }) != full.map({ [$0.start, $0.end] }) { mismatches += 1 }
            }
        }
        check(mismatches == 0, "The exact-phrase early stop matches the full scan (\(mismatches) of \(compared) differ)")
        // A prepared pattern must never outlive its own settings snapshot or
        // lose an initial introduced by an optional spelling. — GPT-6.3 Astra
        let custom = PhrasePattern(text: "Pause video", similar: true,
                                   dictionaries: .init(["pausevideo": ["freeze screen", "Zzz", "écran"]]))
        let empty = PhrasePattern(text: "Pause video", similar: true, dictionaries: .init(["pausevideo": []]))
        let same = ["ignore", "freeze", "screen", "zzz", "e\u{301}cran", "pause", "video"]
        check(custom.matches(in: same).map { $0.start..<$0.end } == [1..<3, 3..<4, 4..<5, 5..<7]
              && custom.matches(in: same, startingAt: 3).map(\.start) == [3, 4, 5],
              "Distinct, non-ASCII and revised starting words remain visible")
        check(empty.matches(in: same).map(\.start) == [5] && empty.matches(in: ["paws", "video"]).isEmpty,
              "An emptied dictionary keeps its exact phrase and has no stock fallthrough")
        let spoken = PhrasePattern(text: "Pause video", similar: true)
        check(!spoken.matches(in: ["paws", "video"]).isEmpty && spoken.matches(in: ["un", "pause", "video"]).isEmpty,
              "Stock spellings still work and the split inverse cannot fire")
        let earlier = PhrasePattern(text: "Play video", similar: true, dictionaries: .init(["playvideo": ["play"]]))
        let timed = [("play", 0.0, 0.1), ("video", 10.0, 10.1)]
        check(earlier.matches(in: ["play", "video"], timings: timed).isEmpty,
              "A late exact phrase cannot revive its shorter alternative")
        let joined = ["switch", "audio", "to", "cafe", "\u{301}"]
        check(PhraseMatcher.matches(in: joined, phrase: "Switch audio to Café", similar: false).count == 1
              && fullScan(joined, "Switch audio to Café", timings: nil).count == 1,
              "A combining mark after a separator keeps the full scan's canonical match")
        check(PhraseMatcher.matches(in: ["pause", "the", "video"], phrase: "Pause video", similar: false).count == 1,
              "Exact mode's natural video variants keep the full scan")
    }
}
