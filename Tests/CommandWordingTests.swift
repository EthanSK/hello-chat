// Verify renamed stock commands, saved phrase order and compatibility without dispatching audio or shortcuts. — GPT-6.1 Sol
import Foundation

@main enum CommandWordingTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1 }
        let suite = "HChatCommandWording." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func reset() { defaults.removePersistentDomain(forName: suite) }
        func configuration() -> PhraseConfiguration {
            let extra = PhraseList.decode(defaults.object(forKey: PhraseList.defaultsKey))
            return .init(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.savedValue(in: defaults)] + (extra[$0] ?? [])) }))
        }
        func actions(_ text: String, similar: Bool) -> [PhraseAction] {
            let config = configuration()
            let dictionaries = PhraseDictionaries(savedByTrigger: defaults.dictionary(forKey: "phraseDictionaries") as? [String: [String]] ?? [:], active: config)
            return PhraseAction.allCases.filter { action in
                let patterns = action.slots.flatMap { slot in config.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: similar, dictionaries: dictionaries) } }
                guard let first = patterns.first else { return false }
                var detector = StandaloneWake()
                detector.audio(level: 0.2, seconds: 0.1); detector.update(text, at: 1)
                return detector.poll(at: 1, phrase: first.text, similar: similar, rejectNegated: true, patterns: patterns)
            }
        }
        PhraseList.seedDefaults(in: defaults)
        check(PhraseSlot.silentPhrase.savedValue(in: defaults) == "Silence Voice", "New stock primary names call playback")
        check(PhraseSlot.unsilencePhrase.savedValue(in: defaults) == "Unsilence Voice", "Restore has the paired primary")
        for similar in [false, true] {
            for text in ["Silence Voice", "Silent Chat", "Silence Chat", "Silence speakers", "Shush"] {
                check(actions(text, similar: similar) == [.silenceSpeakers], "Silence compatibility, including alternate spellings off: " + text)
            }
            for text in ["Unsilence Voice", "Unsilence Chat", "Unsilence speakers", "Unshush"] {
                check(actions(text, similar: similar) == [.unsilenceSpeakers], "Restore compatibility: " + text)
            }
            check(actions("Do not silence voice", similar: similar).isEmpty, "Negated new name cannot mute")
            check(actions("The phrase silence voice", similar: similar).isEmpty, "Mentioned new name cannot mute")
        }
        let voice = PhraseSlot.settingsGroups(PhraseSlot.voiceSlots).compactMap { $0.first?.action }
        check(voice == [.wake, .end, .muteMicrophone, .unmuteMicrophone, .silenceSpeakers, .unsilenceSpeakers], "The pair is adjacent; other rows retain relative order")
        let home = HomeCommand.all.compactMap { $0.slots.first?.action }
        check(Array(home.prefix(3)) == [.wake, .end, .showVoice], "Show Voice follows Start and End near the top of Home")
        check(Array(home.suffix(2)) == [.callDot, .hangUpDot], "Dot's commands appear lower on Home")
        let homeSlots = HomeCommand.all.flatMap(\.slots)
        check(homeSlots.count == PhraseSlot.allCases.count && Set(homeSlots) == Set(PhraseSlot.allCases),
              "Display ordering neither duplicates nor drops a saved command slot")
        check(PhraseSlot.wakePhrase.label == "Start Voice Phrase" && PhraseSlot.sleepPhrase.label == "End Voice Phrase", "Only field names change")
        check(PhraseAction.silenceSpeakers.settingsTitle == "Silence Voice" && PhraseAction.unsilenceSpeakers.settingsTitle == "Unsilence Voice", "Shared titles use the exact requested words")
        check(PhraseAction.wake.settingsTitle == "Start Voice Phrase" && PhraseAction.end.settingsTitle == "End Voice Phrase", "Wake/end command titles also use the exact requested words")
        let command = HomeCommand.containing(.playVideoPhrase)!
        let savedRows = PhraseConfiguration(rows: [.playVideoPhrase: ["Play video", "Resume my clip", "Play video"]])
        check(command.title == "Play video" && command.phrases(in: savedRows) == ["Play video", "Resume my clip", "Play video"], "Caption retains the matching first phrase and saved order independently from title")

        reset()
        defaults.set("Silent Chat", forKey: "silentPhrase")
        defaults.set("Unsilence Chat", forKey: "unsilencePhrase")
        defaults.set(["silentPhrase": ["Quiet please", "Shush"], "futurePhrase": ["Keep me"]], forKey: PhraseList.defaultsKey)
        defaults.set(["silentPhrase": ["Old spelling"], "unsilencePhrase": [], "futurePhrase": ["Future spelling"]], forKey: "phraseDictionaries")
        PhraseList.seedDefaults(in: defaults)
        let aliases = PhraseList.decode(defaults.object(forKey: PhraseList.defaultsKey))
        check(aliases[.silentPhrase]?.prefix(3) == ["Quiet please", "Shush", "Silent Chat"], "Upgrade keeps existing alias order and the former primary")
        check((defaults.dictionary(forKey: "phraseDictionaries")?["silentPhrase:silentchat"] as? [String]) == ["Old spelling"], "Old phrase retains its explicit dictionary")
        check((defaults.dictionary(forKey: "phraseDictionaries")?["unsilencePhrase:unsilencechat"] as? [String]) == [], "An intentionally empty dictionary stays empty")
        check((defaults.dictionary(forKey: PhraseList.defaultsKey)?["futurePhrase"] as? [String]) == ["Keep me"], "Unknown future rows survive")
        check(actions("Old spelling", similar: true) == [.silenceSpeakers], "Saved spelling still belongs to the same command")
        defaults.set("My quiet command", forKey: "silentPhrase")
        defaults.set(["silentPhrase": ["Only this"]], forKey: PhraseList.defaultsKey)
        let before = defaults.dictionaryRepresentation() as NSDictionary
        PhraseList.seedDefaults(in: defaults)
        check(defaults.dictionaryRepresentation() as NSDictionary == before, "Later edits/deletions are not restored on relaunch")

        reset()
        defaults.set("My quiet command", forKey: "silentPhrase")
        defaults.set("", forKey: "unsilencePhrase")
        PhraseList.seedDefaults(in: defaults)
        check(defaults.string(forKey: "silentPhrase") == "My quiet command" && defaults.string(forKey: "unsilencePhrase") == "", "Custom and disabled primary values remain untouched")
        reset()
        defaults.set("Silence Voice", forKey: "zoomInPhrase")
        PhraseList.seedDefaults(in: defaults)
        check(PhraseSlot.silentPhrase.savedValue(in: defaults) == "Silent Chat", "An existing other command keeps the new words")
        reset()
        PhraseList.seedDefaults(in: defaults, conflictsWithSpeaker: { $0.text == "Silence Voice" })
        check(PhraseSlot.silentPhrase.savedValue(in: defaults) == "Silent Chat", "A physical-output command also keeps existing ownership")

        reset()
        var speaker = SpeakerOutputSettings()
        speaker.destinations = [.init(names: "Kitchen", output: "Soundcore"), .init(names: "Headset", output: "JLab"), .init(names: "Computer", output: "Scarlett")]
        check(SpeakerOutputSettings.lines(speaker.prefixes).first == "Switch output" && HomeCommand.speakerOutput.title == "Switch Output", "Output has the canonical title and prefix")
        for similar in [false, true] {
            let commands = speaker.commands(alternateSpellings: similar)
            for text in ["Switch output Kitchen", "Switch output to Headset", "Switch speakers Computer"] {
                check(commands.filter { $0.pattern.kind(for: text) != nil }.count == 1, "New and legacy output forms are unambiguous: " + text)
            }
        }
        speaker.prefixes = "Switch speakers\nSwitch audio\nChange audio\nSwitch speaker\nSwitch back"
        speaker.prefixSpellings = ["switchaudio": ["My old output words"]]
        let upgraded = speaker.addingOutputDefault(in: defaults, avoiding: [])!
        check(upgraded.destinations == speaker.destinations && upgraded.prefixSpellings == speaker.prefixSpellings, "Output upgrade preserves devices, aliases and dictionaries")
        check(upgraded.prefixes == "Switch output\n" + speaker.prefixes, "Stock upgrade adds the primary without reordering older prefixes")
        check(upgraded.addingOutputDefault(in: defaults, avoiding: []) == nil, "Output migration cannot restore a later deletion")
        reset(); speaker.prefixes = "Route my audio"
        check(speaker.addingOutputDefault(in: defaults, avoiding: []) == nil, "Custom prefixes remain exact")
        reset(); speaker.prefixes = "Switch speakers\nSwitch audio\nChange audio\nSwitch speaker\nSwitch back"
        check(speaker.addingOutputDefault(in: defaults, avoiding: [PhrasePattern(text: "Switch output Kitchen", similar: false)]) == nil, "An existing command prevents the stock prefix from taking over")
        print("Command wording: \(checks) checks passed")
    }
}
