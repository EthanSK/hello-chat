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
        func actions(_ text: String, similar: Bool, final: Bool = false) -> [PhraseAction] {
            let config = configuration()
            let dictionaries = PhraseDictionaries(savedByTrigger: defaults.dictionary(forKey: "phraseDictionaries") as? [String: [String]] ?? [:], active: config)
            let allPatterns = PhraseAction.allCases.flatMap { action in
                action.slots.flatMap { slot in config.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: similar, dictionaries: dictionaries) } }
            }
            return PhraseAction.allCases.filter { action in
                let patterns = action.slots.flatMap { slot in config.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: similar, dictionaries: dictionaries) } }
                guard let first = patterns.first else { return false }
                var detector = StandaloneWake()
                detector.audio(level: 0.2, seconds: 0.1)
                detector.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: allPatterns))
                return detector.poll(at: 1, phrase: first.text, similar: similar, rejectNegated: true, patterns: patterns, utteranceEnded: final)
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
            check(actions("No shut up", similar: similar) == [.unsilenceSpeakers], "The full alias only restores Voice speakers")
            check(actions("I said no shut up", similar: similar) == [.unsilenceSpeakers], "A reported complete restore alias remains literal and never becomes silence")
            check(actions("Shut up", similar: similar) == (similar ? [.silenceSpeakers] : []), "The original silence spelling retains its existing behavior")
            check(actions("Do not silence voice", similar: similar) == [.silenceSpeakers], "Negation words do not veto a complete configured silence phrase")
            check(actions("The phrase silence voice", similar: similar) == [.silenceSpeakers], "A mentioned complete silence phrase follows the literal rule")
        }
        for text in ["Un-shut up", "Un shut up", "U N shut up", "Please U N shut up now",
                     "D shut up", "De-shut up", "DEE shut up", "D-E shut up", "D E shut up",
                     "de shut-up", "Please deshut up", "D.E. shut up", "dee-shutup", "dshutup"] {
            check(actions(text, similar: true) == [.unsilenceSpeakers], "Split un-prefix restores Voice, never embedded silence: " + text)
            check(actions(text, similar: true, final: true) == [.unsilenceSpeakers], "One final speaker restore: " + text)
        }
        for text in ["D", "D E", "De shut", "Dee shut", "D-E", "Dee", "dee up"] {
            check(actions(text, similar: true, final: true).isEmpty, "An incomplete restore takes no action: " + text)
        }
        check(actions("D mute mic", similar: true) == [.muteMicrophone], "D is specific to the speaker spelling")
        check(actions("Shut up then de shut up", similar: true, final: true) == [.silenceSpeakers, .unsilenceSpeakers],
              "Two independent directions in the same transcript")
        for text in ["I said U N shut up", "Don't un-shut up", "The phrase un shut up", "U N shut up is a spelling"] {
            check(actions(text, similar: true) == [.unsilenceSpeakers], "A complete restore spelling remains literal without firing embedded silence: " + text)
        }
        let voice = PhraseSlot.settingsGroups(PhraseSlot.voiceSlots).compactMap { $0.first?.action }
        check(voice == [.wake, .end, .muteMicrophone, .unmuteMicrophone, .silenceSpeakers, .unsilenceSpeakers, .muteChat, .unmuteChat],
              "The pair is adjacent; other rows retain relative order; OI-187's combined Chat rows follow the four single-channel rows")
        // OI-187: the shipped Chat words own the combined command; mic words stay single-channel;
        // bare Unmute stays the speaker restore. Literal matching, fresh install. — Claude Opus 5.5
        for similar in [false, true] {
            check(actions("Mute Chat", similar: similar) == [.muteChat], "Mute Chat is the combined command")
            check(actions("Unmute Chat", similar: similar) == [.unmuteChat], "Unmute Chat is the combined command and owns the bare Unmute inside it")
            check(actions("Mute mic", similar: similar) == [.muteMicrophone], "Mute mic stays microphone-only")
            check(actions("Unmute mic", similar: similar) == [.unmuteMicrophone], "Unmute mic stays microphone-only")
            check(actions("Unmute", similar: similar).isEmpty, "An unfinished bare Unmute still awaits its optional target")
            check(actions("Unmute", similar: similar, final: true) == [.unsilenceSpeakers], "Final bare Unmute keeps its speaker restore")
            check(actions("Please mute chat now", similar: similar) == [.muteChat], "Literal anywhere")
        }
        check(actions("Muted chad", similar: true) == [.muteChat] && actions("Mute Chatt", similar: true) == [.muteChat],
              "Generated and stock Chat spellings follow the Chat owner")
        check(actions("Mute Mike", similar: true) == [.muteMicrophone] && actions("Unmute the mic", similar: true) == [.unmuteMicrophone],
              "Stock mic spellings stay with the microphone owner")
        check(actions("Un mute chat", similar: true) == [.unmuteChat], "A split un-prefix never runs the embedded Mute Chat")
        check(actions("Mute chat and unmute mic", similar: true) == [.unmuteMicrophone, .muteChat], "Adjacent distinct requests are each detected")
        check(PhraseAction.muteChat.settingsTitle == "Mute Chat (microphone and Voice sound)" && PhraseAction.unmuteChat.settingsTitle == "Unmute Chat (microphone and Voice sound)"
              && PhraseAction.muteMicrophone.settingsTitle == "Mute microphone (Codex Voice)", "Distinct command titles")
        check(VoiceAudioPhrase.allCases.map(\.slots) == [[.mutePhrase], [.unmutePhrase], [.silentPhrase, .silencePhrase], [.unsilencePhrase],
                                                         [.muteChatPhrase], [.unmuteChatPhrase]]
              && VoiceAudioPhrase.muteChat.channel == nil && VoiceAudioPhrase.unmuteChat.channel == nil
              && VoiceAudioPhrase.allCases.filter { $0.channel != nil }.map(\.rawValue) == VoiceAudioAction.allCases.map(\.rawValue),
              "Chat owners never fall through to a single-channel toggle; the four raw keys are unchanged")
        check(HomeCommand.forAction("muteChatPhrase")?.id == "muteChatPhrase" && HomeCommand.forAction("muteMicrophone")?.id == "mutePhrase",
              "Receipt keys map to their own Home commands")
        // A possible Chat key is independent durable channel evidence, not an expiring
        // whole-command flag. These private files never contact the app or Voice. — GPT-6.1 Sol
        let journalDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("HChatChatJournal." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: journalDirectory) }
        var journalTime = 1_000.0
        var journal = SpokenCommandJournal(directory: journalDirectory)
        journal.now = { journalTime }
        if case .run(let earlier) = try! journal.begin("muteChatPhrase", target: "", session: "t:s", at: journalTime) {
            check((try! journal.pendingChatAudio(forVerifiedCall: "t:s")).isEmpty, "Admission without a possible key is not delivery uncertainty")
            try! journal.recordChatAudio(earlier, session: "t:s", channel: "microphone", target: true)
            try! journal.recordChatAudio(earlier, session: "t:s", channel: "speakers", target: true)
            journal.finish(earlier, .unknown)
            journalTime += 600
            for _ in 0..<300 { _ = try! journal.begin("pauseMusicPhrase", target: "", session: nil, at: journalTime) }
            var restarted = SpokenCommandJournal(directory: journalDirectory)
            restarted.now = { journalTime }
            check(try! restarted.pendingChatAudio(forVerifiedCall: "t:s") == ["microphone": true, "speakers": true],
                  "Restart,180-second age and256-entry pressure cannot erase either uncertain channel")
            try! restarted.resolveChatAudio(session: "t:s", channel: "microphone", observed: false)
            check(try! restarted.pendingChatAudio(forVerifiedCall: "t:s")["microphone"] == true,
                  "A contrary label matching an opposite request is not delivery evidence")
            try! restarted.resolveChatAudio(session: "t:s", channel: "microphone", observed: true)
            check(try! restarted.pendingChatAudio(forVerifiedCall: "t:s") == ["speakers": true], "Matching evidence resolves only its own channel")
            if case .run(let next) = try! restarted.begin("unmuteChatPhrase", target: "", session: "t:s", at: journalTime) {
                do { try restarted.recordChatAudio(next, session: "t:s", channel: "speakers", target: false); check(false, "Unresolved speaker forbids an opposite possible post") }
                catch { checks += 1 }
                try! restarted.recordChatAudio(next, session: "t:s", channel: "microphone", target: false)
                check(try! restarted.pendingChatAudio(forVerifiedCall: "t:s") == ["microphone": false, "speakers": true],
                      "The two independent channel expectations retain their exact direction")
            }
            check((try! restarted.pendingChatAudio(forVerifiedCall: "new:call")).isEmpty, "Only a positively verified different active call retires old witnesses")
        } else { check(false, "Journal begins a Chat receipt") }
        // Directional spoken mic (8 December 2026): a mic receipt can reserve ONLY the microphone,
        // in its own direction, on its own verified call; the reservation survives a restart and
        // blocks a later Chat key on that channel. Without this allow-list every real mic change
        // would fail before its key (Fable audit hard blocker). — Claude Opus 5.5
        let micDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("HChatMicJournal." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: micDirectory) }
        var micJournal = SpokenCommandJournal(directory: micDirectory)
        micJournal.now = { journalTime }
        func refusesMic(_ id: UUID, _ session: String, _ channel: String, _ target: Bool, _ label: String) {
            do { try micJournal.recordChatAudio(id, session: session, channel: channel, target: target); check(false, label) }
            catch { checks += 1 }
        }
        if case .run(let mute) = try! micJournal.begin("muteMicrophone", target: "", session: "m:c", at: journalTime),
           case .run(let unmute) = try! micJournal.begin("unmuteMicrophone", target: "", session: "m:c", at: journalTime),
           case .run(let silence) = try! micJournal.begin("silenceSpeakers", target: "", session: "m:c", at: journalTime) {
            refusesMic(mute, "m:c", "speakers", true, "A mic receipt never reserves the speaker channel")
            refusesMic(mute, "m:c", "microphone", false, "Mute mic reserves only the muted direction")
            refusesMic(unmute, "m:c", "microphone", true, "Unmute mic reserves only the unmuted direction")
            refusesMic(mute, "other:call", "microphone", true, "A mic receipt is bound to its verified call")
            refusesMic(silence, "m:c", "speakers", true, "Raw speaker phrases never reserve directional uncertainty")
            try! micJournal.recordChatAudio(mute, session: "m:c", channel: "microphone", target: true)
            refusesMic(unmute, "m:c", "microphone", false, "An unresolved mic key blocks an opposite mic reservation")
            var micRestarted = SpokenCommandJournal(directory: micDirectory)
            micRestarted.now = { journalTime }
            check(try! micRestarted.pendingChatAudio(forVerifiedCall: "m:c") == ["microphone": true],
                  "A possible mic key stays pending across a restart")
            if case .run(let chat) = try! micRestarted.begin("unmuteChatPhrase", target: "", session: "m:c", at: journalTime) {
                do { try micRestarted.recordChatAudio(chat, session: "m:c", channel: "microphone", target: false); check(false, "Mic marker blocks Chat's mic key") }
                catch { checks += 1 }
                try! micRestarted.recordChatAudio(chat, session: "m:c", channel: "speakers", target: false)
                checks += 1
            } else { check(false, "Journal begins a Chat receipt after restart") }
        } else { check(false, "Journal begins mic receipts") }
        let home = HomeCommand.all.compactMap { $0.slots.first?.action }
        check(HomeCommand.all.prefix(3).flatMap(\.slots) == [.wakePhrase, .sleepPhrase, .showVoicePhrase], "Start Voice Phrase is first, then End and Show Voice")
        let homeSlots = HomeCommand.all.flatMap(\.slots)
        let activeSlots = PhraseSlot.allCases.filter { !$0.isRetiredWindowPreset }
        check(homeSlots.count == activeSlots.count && Set(homeSlots) == Set(activeSlots),
              "Display ordering keeps every active command and excludes retired personal presets")
        check(PhraseSlot.wakePhrase.label == "Start Voice Phrase" && PhraseSlot.sleepPhrase.label == "End Voice Phrase", "Only field names change")
        check(PhraseAction.silenceSpeakers.settingsTitle == "Silence Voice" && PhraseAction.unsilenceSpeakers.settingsTitle == "Unsilence Voice", "Shared titles use the exact requested words")
        check(PhraseAction.wake.settingsTitle == "Start Voice Phrase" && PhraseAction.end.settingsTitle == "End Voice Phrase", "Wake/end command titles also use the exact requested words")
        let command = HomeCommand.containing(.playVideoPhrase)!
        let savedRows = PhraseConfiguration(rows: [.playVideoPhrase: ["Play video", "Resume my clip", "Play video"]])
        check(command.title == "Play video" && command.phrases(in: savedRows) == ["Play video", "Resume my clip", "Play video"], "Caption retains the matching first phrase and saved order independently from title")

        reset()
        defaults.set(true, forKey: "speakerUnshushPhrase20261128")
        defaults.set(["unsilencePhrase": ["Unshush", "Restore Voice audio"]], forKey: PhraseList.defaultsKey)
        PhraseList.seedDefaults(in: defaults)
        let upgradedRestore = PhraseList.decode(defaults.object(forKey: PhraseList.defaultsKey))[.unsilencePhrase] ?? []
        check(upgradedRestore.prefix(2) == ["Unshush", "Restore Voice audio"]
            && upgradedRestore.filter { $0 == "No shut up" }.count == 1, "Existing installs gain one editable alias and keep their saved order")
        let saved = defaults.object(forKey: PhraseList.defaultsKey)
        var edited = PhraseList.decode(saved)
        edited[.unsilencePhrase]?.removeAll { $0 == "No shut up" }
        defaults.set(PhraseList.encode(edited, preserving: saved), forKey: PhraseList.defaultsKey)
        PhraseList.seedDefaults(in: defaults)
        let deletedRestore = actions("No shut up", similar: true)
        check(deletedRestore == [.silenceSpeakers],
              "A deleted restore alias no longer owns the words; the remaining configured silence spelling is literal: \(deletedRestore)")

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
        let stockPrefixes = SpeakerOutputSettings.lines(speaker.prefixes)
        check(stockPrefixes == ["Switch audio", "Switch output", "Switch speakers", "Change audio", "Switch speaker", "Switch back"]
            && HomeCommand.speakerOutput.title == "Switch audio", "Audio has the canonical title, prefix and aliases")
        for similar in [false, true] {
            let commands = speaker.commands(alternateSpellings: similar)
            for text in ["Switch audio Kitchen", "Switch audio to Headset", "Switch output to Headset", "Switch speakers Computer",
                         "Change audio Kitchen", "Switch speaker Kitchen", "Switch back to Kitchen"] {
                check(commands.filter { $0.pattern.kind(for: text) != nil }.count == 1, "Stock output forms are unambiguous: " + text)
            }
        }

        let preOutputPrefixes = "Switch speakers\nSwitch audio\nChange audio\nSwitch speaker\nSwitch back"
        let previousOutputPrefixes = "Switch output\n" + preOutputPrefixes
        let previousOutputMigration = "speakerOutputPrimary20261128"
        speaker.prefixes = previousOutputPrefixes
        speaker.prefixSpellings = ["switchaudio": ["My old output words"], "switchoutput": []]
        defaults.set(true, forKey: previousOutputMigration)
        speaker.save(to: defaults)
        let upgraded = speaker.promotingAudioDefault(in: defaults, avoiding: [])!
        check(upgraded.destinations == speaker.destinations && upgraded.prefixSpellings == speaker.prefixSpellings,
            "Audio upgrade preserves devices and custom spellings, including an empty override")
        check(upgraded.prefixes == SpeakerOutputSettings.defaultPrefixes, "Stock upgrade moves audio to the first row")
        check(SpeakerOutputSettings.load(from: defaults) == upgraded, "Stock upgrade persists the complete settings")
        var deleted = upgraded
        deleted.prefixes = stockPrefixes.dropFirst().joined(separator: "\n")
        deleted.save(to: defaults)
        check(deleted.promotingAudioDefault(in: defaults, avoiding: []) == nil
            && SpeakerOutputSettings.load(from: defaults) == deleted, "Audio migration cannot restore a later deletion")

        reset()
        speaker.prefixes = preOutputPrefixes
        check(speaker.promotingAudioDefault(in: defaults, avoiding: [])?.prefixes == SpeakerOutputSettings.defaultPrefixes,
            "Installations that missed the output upgrade get both the new primary and the output alias")
        reset()
        defaults.set(true, forKey: previousOutputMigration)
        speaker.save(to: defaults)
        check(speaker.promotingAudioDefault(in: defaults, avoiding: []) == nil
            && SpeakerOutputSettings.load(from: defaults) == speaker, "A deleted output alias stays deleted")

        reset()
        speaker.prefixes = "Route my audio\n" + previousOutputPrefixes
        speaker.save(to: defaults)
        check(speaker.promotingAudioDefault(in: defaults, avoiding: []) == nil
            && SpeakerOutputSettings.load(from: defaults) == speaker, "Custom priority and aliases remain exact")
        reset()
        speaker.prefixes = preOutputPrefixes
        speaker.save(to: defaults)
        check(speaker.promotingAudioDefault(in: defaults, avoiding: [PhrasePattern(text: "Switch output Kitchen", similar: false)]) == nil
            && SpeakerOutputSettings.load(from: defaults) == speaker, "An existing command keeps ownership of the older output alias")
        print("Command wording: \(checks) checks passed")
    }
}
