// Exercise speaker command configuration and recognition without changing system audio.
import Foundation

@main struct SpeakerOutputTests {
    static func main() {
        var settings = SpeakerOutputSettings()
        settings.destinations = [SpeakerDestination(names: "kitchen\nkitchen speakers", output: "Soundcore"),
                                 SpeakerDestination(names: "computer\nthis computer", output: "Scarlett"),
                                 SpeakerDestination(names: "Bose", output: "Bose")]
        precondition(settings.issue == nil)
        let defaults = PhraseSlot.allCases.filter { $0 != .switchAppPhrase && $0 != .openAppPhrase }
            .map { PhrasePattern(slot: $0, text: $0.defaultText, similar: true, dictionaries: .init()) }
        precondition(settings.conflictingPhrase(with: defaults) == nil, "Default speaker commands coexist with built-in Voice and media commands")
        let commands = settings.commands
        func detect(_ text: String, pauseBefore prefix: String? = nil) -> String? {
            var detector = StandaloneWake(speakerRoute: true)
            detector.audio(level: 0.2, seconds: 0.2)
            let words = PhraseMatcher.words(text)
            let pause = prefix.flatMap { words.firstIndex(of: $0) } ?? words.endIndex
            let timings = words.enumerated().map { index, word in
                let time = Double(index) * 0.15 + (index >= pause ? 0.65 : 0)
                return (word: word, start: time, end: time + 0.12)
            }
            detector.update(text, at: 1, timings: timings)
            var selected: String?
            detector.dispatchSpeaker(at: 1, commands: commands) { output, _ in selected = output }
            detector.dispatchSpeaker(at: 2, commands: commands) { _, _ in preconditionFailure("An occurrence must not replay") }
            return selected
        }
        precondition(detect("switch speakers") == nil, "A missing target must not change the output")
        precondition(detect("switch speakers computer") == "Scarlett")
        // LITERAL POLICY (Ethan, 6 December 2026): a complete speaker phrase switches the output in a
        // report, quotation, negation or plan too. Formerly negatives SPK-N1/SPK2-N1/SPKR-N1. — Claude Opus 5.5
        for text in ["because switch speakers kitchen didn't work", "the command switch speakers kitchen",
                     "nothing happened switch speakers kitchen never works", "how come switch speakers kitchen",
                     "typing switch speakers kitchen", "music didn't switch speakers kitchen",
                     "the app won't switch speakers kitchen", "Ethan didn't switch speakers kitchen"] {
            precondition(detect(text) == "Soundcore", "LITERAL: " + text)
        }
        precondition(detect("of an intersection switch speakers kitchen all over") == "Soundcore",
                     "The recorded mixed-narration command dispatches without a silence gap")
        precondition(detect("double starting it now switch speakers computer", pauseBefore: "switch") == "Scarlett")
        for text in ["switch speakers kitchen", "switch speaker, kitchen", "switch audio kitchen",
                     "include vegetables also switch speaker kitchen check recent orders but switch audio kitchen",
                     "check recent orders but switch audio kitchen",
                     "switch back now to the kitchen speakers, I didn't ask for that",
                     "switch back to kitchen", "can you switch back to the kitchen speakers"] {
            precondition(detect(text) == "Soundcore", text)
        }
        for text in ["just recognize switch audio kitchen and it didn't switch", "I should be able to say switch speakers kitchen",
                     "I might also switch speaker kitchen", "don't also switch audio kitchen", "anything but switch speaker kitchen",
                     "also switch audio kitchen later", "I said also switch speakers kitchen",
                     "anything except switch speaker kitchen", "avoid switch speaker kitchen",
                     "instead switch speakers kitchen later", "I want to switch speakers kitchen",
                     "the phrase switch speakers kitchen", "say switch speakers kitchen"] {
            precondition(detect(text) == "Soundcore", "LITERAL: " + text)
        }
        precondition(detect("it wouldnt switch speakers kitchen") == "Soundcore", "LITERAL: a report still switches")
        precondition(detect("kitchen") == nil, "A name without its prefix never switches")
        // Ethan's observed SOS spelling belongs to the output destination, never a
        // standalone command. Apostrophes reuse the normal name normalization.
        var kitchenSpellings = settings
        kitchenSpellings.destinations[0].names += "\nSonos\nSOS"
        precondition(kitchenSpellings.issue == nil)
        precondition(kitchenSpellings.receiptTarget("Sono's") == "soundcore")
        precondition(kitchenSpellings.receiptTarget("Sono’s") == "soundcore")
        for text in ["switch output SOS", "switch audio SOS", "switch output Sono's", "switch output Sono’s", "switch speakers Sonos"] {
            let words = PhraseMatcher.words(text)
            let outputs = Set(kitchenSpellings.commands.filter { !$0.pattern.matches(in: words).isEmpty }.map(\.output))
            precondition(outputs == ["Soundcore"], "Observed Kitchen spelling resolves uniquely: " + text)
        }
        for text in ["SOS", "Sono's", "I heard SOS", "switch. Sono's"] {
            precondition(kitchenSpellings.commands.allSatisfy { $0.pattern.matches(in: PhraseMatcher.words(text)).isEmpty },
                         "A name still requires a configured output prefix: " + text)
        }
        for prefix in ["don't switch speakers", "I should be able to say switch speakers", "the app won't switch speakers"] {
            var paused = StandaloneWake(speakerRoute: true)
            paused.audio(level: 0.2, seconds: 0.2)
            paused.update(prefix, at: 1)
            paused.audio(level: 0, seconds: 0.6)
            paused.audio(level: 0.2, seconds: 0.1)
            paused.update(prefix + " kitchen", at: 2)
            var outputs: [String] = []
            paused.dispatchSpeaker(at: 2, commands: commands) { output, _ in outputs.append(output) }
            precondition(outputs == ["Soundcore"], "LITERAL: a paused complete request switches once: " + prefix)
        }
        var timingFlip = StandaloneWake(speakerRoute: true)
        timingFlip.audio(level: 0.2, seconds: 0.2)
        var flipCalls = 0
        timingFlip.update("switch speakers kitchen", at: 3, timings: [("switch",3,3),("speakers",3,3),("kitchen",3,3)])
        timingFlip.dispatchSpeaker(at: 3, commands: commands) { _, _ in flipCalls += 1 }
        timingFlip.update("switch speakers kitchen now", at: 4, timings: [("switch",0,0.2),("speakers",0.2,0.4),("kitchen",0.4,0.6),("now",0.6,0.8)])
        timingFlip.dispatchSpeaker(at: 4, commands: commands) { _, _ in flipCalls += 1 }
        precondition(flipCalls == 1, "Replacing arrival estimates with audio spans cannot replay a speaker switch")
        var musicFlip = StandaloneWake()
        musicFlip.audio(level: 0.2, seconds: 0.2)
        let music = [PhrasePattern(text: "pause music", similar: false), PhrasePattern(text: "play music", similar: false)]
        musicFlip.update("pause music", at: 3, timings: [("pause",3,3),("music",3,3)])
        precondition(musicFlip.poll(at: 3, phrase: "pause music", similar: false, patterns: music, directOnly: true))
        musicFlip.update("play music now", at: 4, timings: [("play",0,0.2),("music",0.2,0.4),("now",0.4,0.6)])
        precondition(!musicFlip.poll(at: 4, phrase: "pause music", similar: false, patterns: music, directOnly: true), "A revised toggle phrase cannot toggle again")
        enum Playback: CaseIterable { case pause, play }
        var revisedAction = CommandPhraseDetectors<Playback>()
        let playbackPatterns: [Playback: [PhrasePattern]] = [.pause: [.init(text: "pause video", similar: false)], .play: [.init(text: "play video", similar: false)]]
        revisedAction.audio(level: 0.2, seconds: 0.2)
        revisedAction.update("pause video", at: 3, timings: [("pause",3,3),("video",3,3)])
        precondition(revisedAction.poll(at: 3, aliases: playbackPatterns).count == 1)
        revisedAction.update("play video now", at: 4, timings: [("play",0,0.2),("video",0.2,0.4),("now",0.4,0.6)])
        precondition(revisedAction.poll(at: 4, aliases: playbackPatterns).isEmpty, "Changing action and timing together still represents one utterance")
        // In the observed microphone transcript, discussion ran into an actual saved phrase. Under the
        // literal policy the complete saved phrase now acts even inside that quotation. — Claude Opus 5.5
        for (text, output) in [("it's a separate case where switch speakers kitchen didn't", "Soundcore"),
                               ("kitchen speakers I didn't ask for that oh it's cause you said it and it picked up L switch speakers computer", "Scarlett"),
                               ("you said switch speakers computer", "Scarlett")] {
            precondition(detect(text, pauseBefore: "switch") == output, "LITERAL: " + text)
        }
        for text in ["we fixed the previous issue switch speakers kitchen",
                     "that's what you said. Switch speakers kitchen"] {
            precondition(detect(text, pauseBefore: "switch") == "Soundcore", text)
        }
        for text in ["whoa it just switched back now to the kitchen speakers", "switch back",
                     "switch back to the unknown speaker"] {
            precondition(detect(text) == nil, "A different word, a missing name or an unknown name never switches: " + text)
        }
        precondition(detect("don't switch back to the kitchen") == "Soundcore", "LITERAL: a negated complete request switches")
        // Replay the incident in the real opening buffer, speech detector, dispatch callback and
        // cross-process receipt format. Use a fixture for the only hardware-facing operation.
        let call = "01a2045e-2c3c-7663-8973-fb711cbff3b1:1798449c-9a4d-4f56-9e8b-53011287690c"
        let frame = UUID(uuidString: "01a2045e-5606-7e71-8388-60b4d9ab122b")!
        let stamp = 1795369620.998
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let helper = fixture.appendingPathComponent("route.py")
        try! "import json,sys\nprint(json.dumps({'status':'ok','output':sys.argv[-1],'input':'original mic','system':'original alerts','errors':[],'warnings':[]}))".write(to: helper, atomically: true, encoding: .utf8)
        let journal = SpokenCommandJournal(directory: fixture, now: { stamp + 2 })
        var capture = StartupSpeechBuffer(id: UUID(), text: "", wakeRange: nil, phrase: "Hello Chat", similar: true)
        _ = capture.markVoiceOpened()
        var opening = StandaloneWake(speakerRoute: true)
        var calls = 0
        func receipt(claim: Bool) -> String {
            try! journal.decide(action: "speakerOutput", target: "soundcore", session: call, frame: frame,
                                from: stamp - 5, through: stamp + 2, allowFallback: claim)
        }
        for text in ["Can you switch", "Can you switch speaker's kitchen", "Can you switch speakers kitchen"] {
            capture.observe(text)
            opening.audio(level: 0.2, seconds: 0.1)
            opening.update(text, at: 1)
            opening.dispatchSpeaker(at: 1, commands: commands) { output, _ in
                precondition(output == "Soundcore")
                guard case .run(let id) = try! journal.begin("speakerOutput", target: output.lowercased(), session: call, at: stamp - 3.5) else { fatalError() }
                precondition(receipt(claim: true) == "attempted")
                calls += 1
                let outcome = SpeakerOutput.run(output, helper: AudioOutputHelper(script: helper, config: fixture.appendingPathComponent("audio-output.json")))
                journal.finish(id, outcome.verified ? .confirmed : .unknown)
            }
        }
        precondition(capture.voiceOpened && capture.hasOpeningWords && calls == 1)
        precondition(receipt(claim: true) == "confirmed")
        precondition(detect("switch speakers kitchen. switch speakers computer") == "Scarlett")
        precondition(settings.receiptTarget("KITCHEN") == "soundcore")
        precondition(settings.receiptTarget("Soundcore") == "soundcore")
        precondition(settings.receiptTarget("unknown") == nil)
        var queue = SpeakerOutputQueue()
        let ids = (0..<5).map { _ in UUID() }
        precondition(queue.enqueue("A", receipt: ids[0]).isEmpty)
        precondition(queue.enqueue("B", receipt: ids[1]).isEmpty)
        precondition(queue.enqueue("B", receipt: ids[2]).isEmpty)
        precondition(queue.enqueue("C", receipt: ids[3]) == [ids[1], ids[2]])
        precondition(queue.active?.output == "A" && queue.finished() == [ids[0]])
        precondition(queue.active?.output == "C")
        precondition(queue.enqueue("C", receipt: ids[4]).isEmpty)
        precondition(queue.finished() == [ids[3], ids[4]] && queue.active == nil)
        // A fake suspended selection. The expired sibling never inherits a result, and
        // a matching late participant joins the same selection, once. — GPT-6.2 Astra
        do {
            var coalesced = SpeakerOutputQueue()
            let expired = UUID(), ready = UUID(), joined = UUID(), replaced = UUID(), later = UUID()
            let command = SpeakerDestinationCommand(executable: "/fixture/never-run", arguments: ["start"])
            let other = SpeakerDestinationCommand(executable: "/fixture/never-run", arguments: ["stop"])
            precondition(coalesced.enqueue("A", command: command, receipt: expired).isEmpty)
            precondition(coalesced.enqueue("A", command: command, receipt: ready).isEmpty)
            precondition(!coalesced.joinsSelection("A", command: command))
            let participants = coalesced.active!.receipts.filter { $0 != expired }
            coalesced.beginSelection(participants: participants)
            precondition(coalesced.active?.receipts == [ready])
            precondition(!coalesced.joinsSelection("A", command: other))
            precondition(coalesced.enqueue("A", command: other, receipt: replaced).isEmpty)
            precondition(coalesced.joinsSelection("A", command: command))
            precondition(coalesced.enqueue("A", command: command, receipt: joined) == [replaced])
            precondition(coalesced.enqueue("B", receipt: later).isEmpty)
            precondition(coalesced.finished() == [ready, joined])
            precondition(coalesced.active?.output == "B" && !coalesced.joinsSelection("B"))
            coalesced.beginSelection(participants: [])
            precondition(coalesced.finished().isEmpty && coalesced.active == nil)
        }
        var streaming = StandaloneWake(speakerRoute: true)
        streaming.audio(level: 0.2, seconds: 0.2)
        func observe(_ text: String, at time: Double) -> Bool {
            streaming.update(text, at: time)
            return streaming.poll(at: time, phrase: commands[0].pattern.text, similar: false, rejectNegated: true,
                                  patterns: commands.map(\.pattern), directOnly: true)
        }
        precondition(observe("switch audio kitchen", at: 1))
        precondition(!observe("switch audio kitchen speakers", at: 2), "Extending a destination name must not dispatch it twice")
        precondition(observe("switch audio kitchen speakers. Switch audio computer", at: 3))
        precondition(detect("switch speakers to kitchen") == "Soundcore")
        precondition(detect("change audio computer") == "Scarlett")
        precondition(detect("switch audio to Bose") == "Bose")
        // Ethan's literal policy also covers connector forms and ordinary words following a
        // complete destination. The existing detect fixture verifies no replay. Stale
        // expectations found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for text in ["don't switch speakers to kitchen", "I said switch speakers to kitchen", "switch speakers to kitchen settings"] {
            precondition(detect(text) == "Soundcore", "The complete literal destination keeps its exact output: " + text)
        }
        let conflicting = [PhrasePattern(text: "switch audio to Bose", similar: false)]
        precondition(settings.conflictingPhrase(with: conflicting) != nil, "Existing commands keep ownership")
        let contained = [PhrasePattern(text: "audio to Bose", similar: false)]
        precondition(settings.conflictingPhrase(with: contained) != nil, "Contained commands must not fire alongside a speaker switch")
        var overlap = SpeakerOutputSettings(prefixes: "Switch\nSwitch audio", destinations: [
            SpeakerDestination(names: "audio", output: "First"), SpeakerDestination(names: "bose", output: "Second")])
        precondition(overlap.issue != nil, "A complete speaker phrase cannot prefix a different destination")
        overlap.destinations[0].names = "desk"
        precondition(overlap.issue == nil)
        settings.prefixes = "Route sound"
        precondition(settings.commands.contains { $0.pattern.text == "Route sound to kitchen" })
        settings.destinations.append(SpeakerDestination(names: "kitchen speaker", output: "Other"))
        precondition(settings.issue != nil && settings.commands.isEmpty, "Overlapping names must not choose different outputs")
        let suiteName = "HelloChatSpeakerTests." + UUID().uuidString
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }
        var original = SpeakerOutputSettings(prefixes: "Switch speakers\nSwitch audio\nChange audio", destinations: settings.destinations.dropLast().map { $0 })
        let migrated = original.upgradingDefaultPrefixes(in: isolatedDefaults, avoiding: defaults)
        precondition(migrated?.prefixes == SpeakerOutputSettings.defaultPrefixes)
        precondition(migrated?.destinations == original.destinations)
        precondition(original.upgradingDefaultPrefixes(in: isolatedDefaults, avoiding: defaults) == nil, "A removed prefix stays removed")
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        let oldPrefixes = original.prefixes
        isolatedDefaults.set(true, forKey: "speakerSingularPrefix20261120")
        precondition(original.upgradingDefaultPrefixes(in: isolatedDefaults, avoiding: defaults) == nil, "Preserve a deleted singular prefix")
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        isolatedDefaults.set(true, forKey: "speakerSingularPrefix20261120")
        original.prefixes = oldPrefixes + "\nSwitch speaker"
        precondition(original.upgradingDefaultPrefixes(in: isolatedDefaults, avoiding: defaults)?.prefixes == SpeakerOutputSettings.defaultPrefixes)
        precondition(original.upgradingDefaultPrefixes(in: isolatedDefaults, avoiding: defaults) == nil, "Deleting Switch back after migration sticks")
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        original.prefixes = "Move audio"
        precondition(original.upgradingDefaultPrefixes(in: isolatedDefaults, avoiding: defaults) == nil, "Keep custom prefixes")
        settings.save(to: isolatedDefaults)
        precondition(SpeakerOutputSettings.load(from: isolatedDefaults) == settings)
        // Switch Audio Output owner (7 December 2026): favourites come from its private settings
        // file, read without running the helper. The fake helper raises if it is ever executed,
        // and every check uses a disposable Codex home with synthetic names. — Claude Opus 5.5
        let audioHome = FileManager.default.temporaryDirectory.appendingPathComponent("HChatAudioHelper-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: audioHome) }
        let audio = AudioOutputHelper.resolve(environment: ["CODEX_HOME": audioHome.path], home: URL(fileURLWithPath: "/nonexistent-home"))
        precondition(audio.script.path == audioHome.path + "/skills/switch-audio-output/scripts/switch-output.py"
                     && audio.config.path == audioHome.path + "/state/switch-audio-output/audio-output.json", "An absolute CODEX_HOME owns both helper paths")
        let homeOnly = URL(fileURLWithPath: "/fixture-home", isDirectory: true)
        for environment in [[:], ["CODEX_HOME": ""], ["CODEX_HOME": "relative/codex"]] {
            precondition(AudioOutputHelper.resolve(environment: environment, home: homeOnly).script.path
                         == "/fixture-home/.codex/skills/switch-audio-output/scripts/switch-output.py", "A missing or relative CODEX_HOME uses ~/.codex")
        }
        precondition(!audio.installed && !audio.script.path.contains("live-voice-mode"), "The old Live Voice forwarder is no longer the helper")
        precondition(SpeakerOutput.available(helper: audio, connected: { ["Computer"] }) == ["Computer"], "Without the helper only connected outputs are listed")
        try! FileManager.default.createDirectory(at: audio.script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: audio.config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let marker = audioHome.appendingPathComponent("executed")
        try! "open(\(String(reflecting: marker.path)), 'w').write('ran')\nraise Exception('must not execute')\n".write(to: audio.script, atomically: true, encoding: .utf8)
        func favourites(_ json: String?, connected: [String] = []) -> [String] {
            try? FileManager.default.removeItem(at: audio.config)
            if let json { try! json.write(to: audio.config, atomically: true, encoding: .utf8) }
            return SpeakerOutput.available(helper: audio, connected: { connected })
        }
        let valid = #"{"devices":{"default":"Computer","sonos":"Kitchen"},"bluetooth_addresses":{"Kitchen":"02:00:00:00:00:01","Bose":"02-00-00-00-00-02"}}"#
        precondition(favourites(valid) == ["Bose", "Computer", "Kitchen"], "Default output and verified Bluetooth outputs are reconnectable favourites")
        precondition(favourites(valid, connected: ["Computer", "Mac Speakers", "Duplicate", "Duplicate"]) == ["Bose", "Computer", "Kitchen", "Mac Speakers"],
                     "Connected outputs and favourites merge once, excluding duplicate connected names")
        precondition(favourites(valid, connected: ["Kitchen", "Kitchen"]) == ["Bose", "Computer"], "A favourite whose name is connected twice stays ambiguous and unlisted")
        precondition(favourites(#"{"devices":{"sonos":"Kitchen"}}"#) == [], "A role without a Bluetooth address or default isn't reconnectable")
        precondition(favourites(#"{"bluetooth_addresses":{"Kitchen":"02:00:00:00:00:01"}}"#) == ["Kitchen"], "A missing devices section adds no placeholder default")
        precondition(favourites(nil, connected: ["Computer"]) == ["Computer"], "A missing settings file lists connected outputs only")
        for malformed in ["", "not json", "[]", #"{"devices":[]}"#, #"{"devices":null}"#, #"{"bluetooth_addresses":"Kitchen"}"#,
                          #"{"devices":{"kitchen":"Kitchen"}}"#, #"{"devices":{"default":"  "}}"#, #"{"devices":{"default":7}}"#,
                          #"{"bluetooth_addresses":{"Kitchen":"not-an-address"}}"#, #"{"bluetooth_addresses":{"Kitchen":"02:00:00:00:00"}}"#,
                          #"{"devices":{"default":"Computer"},"bluetooth_addresses":{"Kitchen":"02:00:00:00:00:01","Bad":"zz:00:00:00:00:01"}}"#] {
            precondition(favourites(malformed, connected: ["Mac Speakers"]) == ["Mac Speakers"], "A file the helper would refuse offers nothing from it: " + malformed)
        }
        precondition(favourites(String(repeating: " ", count: 70_000) + valid) == [], "An oversized settings file is ignored")
        precondition(!FileManager.default.fileExists(atPath: marker.path), "Listing never executed the helper")
        // Admission uses one injected inventory and never invokes hardware or a live helper.
        try! valid.write(to: audio.config, atomically: true, encoding: .utf8)
        let absent = SpeakerOutput.switchTo("Unknown", helper: audio, connected: { [] })
        precondition(absent.phase == .failedBeforeDispatch && absent.message == SpeakerSwitchText.unavailable)
        var inventories = 0
        let ambiguous = SpeakerOutput.switchTo("Kitchen", helper: audio, connected: { inventories += 1; return ["Kitchen", "Kitchen"] })
        precondition(ambiguous.phase == .failedBeforeDispatch && ambiguous.message == SpeakerSwitchText.duplicate && inventories == 1)
        precondition(!FileManager.default.fileExists(atPath: marker.path), "Missing or duplicate outputs must never launch the helper")
        let fake = audio.script
        try! "import json,sys\nprint(json.dumps({'status':'ok','output':sys.argv[-1]}))\n".write(to: fake, atomically: true, encoding: .utf8)
        precondition(SpeakerOutput.switchTo("Bose", helper: audio, connected: { [] }).verified,
                     "A unique known disconnected favourite reaches its safe reconnect helper")
        try? FileManager.default.removeItem(at: audio.config)
        var edited = SpeakerOutputSettings(prefixes: "Switch audio\n", destinations: [.init(names: "Kitchen\n", output: "Device")],
                                           prefixSpellings: ["deletedphrase": ["Retired"]])
        edited = edited.cleaned()
        precondition(edited.prefixes == "Switch audio" && edited.destinations.first?.names == "Kitchen" && edited.prefixSpellings == nil)
        let collision = PhrasePattern(text: "Switch output Kitchen", similar: false)
        // Compare the index with the original exhaustive recognizer in both prefix directions.
        for pattern in [collision, PhrasePattern(text: "Kitchen", similar: false),
                        PhrasePattern(text: "Switch output kitchen lights", similar: true),
                        PhrasePattern(text: "Switch outputs", similar: false), PhrasePattern(text: "Zoom in", similar: true)] {
            for alternate in [false, true] {
                let reference = edited.commands(alternateSpellings: alternate).first { command in
                    let words = PhraseMatcher.words(command.pattern.text)
                    return !pattern.matches(in: words).isEmpty || PhraseMatcher.words(pattern.text).starts(with: words)
                }?.pattern.text
                precondition(edited.conflictingPhrase(with: [pattern], alternateSpellings: alternate) == reference)
            }
        }
        let safe = edited.omittingConflictingBuiltIns(avoiding: [collision])
        let allowed = safe.commands.map { PhraseList.key($0.pattern.text) }
        precondition(!allowed.contains("switchoutputkitchen") && allowed.contains("switchaudiokitchen") && allowed.contains("switchtheaudiokitchen"))
        precondition(!safe.commands(alternateSpellings: false).contains { PhraseList.key($0.pattern.text) == "switchtheaudiokitchen" })


        try! "import json,sys\nprint(json.dumps({'status':'ok','output':sys.argv[-1], 'warnings':['Input kept']}))\n".write(to: fake, atomically: true, encoding: .utf8)
        let success = SpeakerOutput.run("Example device", helper: audio)
        precondition(success.verified && success.message == "Switched speakers to Example device. Input kept")
        try! "import json,sys\nsys.stderr.write('diagnostic' * 131072)\nprint(json.dumps({'status':'ok','output':sys.argv[-1]}))\n".write(to: fake, atomically: true, encoding: .utf8)
        precondition(SpeakerOutput.run("Example device", helper: audio).verified, "Verbose helper diagnostics must not block completion")
        try! "import json\nprint(json.dumps({'status':'ok','output':'Wrong device'}))\n".write(to: fake, atomically: true, encoding: .utf8)
        precondition(SpeakerOutput.run("Example device", helper: audio).phase == .unknown)
        precondition(SpeakerSwitchOutcome.failure("Missing helper", beforeDispatch: true).phase == .failedBeforeDispatch)
        try! "import json,sys\nprint(json.dumps({'status':'failed','errors':['Output unavailable']})); sys.exit(1)\n".write(to: fake, atomically: true, encoding: .utf8)
        let failure = SpeakerOutput.run("Example device", helper: audio)
        precondition(!failure.verified && failure.message == "Output unavailable")
        try! "import json\nprint(json.dumps({'status':'failed','errors':[]}))\n".write(to: fake, atomically: true, encoding: .utf8)
        precondition(SpeakerOutput.run("Example device", helper: audio).message == "Couldn't switch audio.")
        for flag in ["true", "false", "null"] {
            try! ("import json\nprint(json.dumps({'status':'failed','connection_attempted':" + ["true":"True", "false":"False", "null":"None"][flag]! + ", 'errors':['Output verification failed']}))\n").write(to: fake, atomically: true, encoding: .utf8)
            let result = SpeakerOutput.run("Example device", helper: audio)
            precondition(result.phase == .unknown && result.message == (flag == "true" ? "Reconnect attempted. Output verification failed" : "Output verification failed"),
                         "Only a true dispatch receipt names a reconnect attempt; later routing failure stays honest")
        }
        for invalid in ["1", "\"true\""] {
            let data = Data(("{\"status\":\"failed\",\"connection_attempted\":" + invalid + "}").utf8)
            precondition((try? JSONDecoder().decode(SpeakerOutputResult.self, from: data)) == nil, "The optional receipt is strictly Boolean")
        }
        // Destination actions use harmless child processes and an injected route,
        // never the live output helper or CoreAudio. — GPT-6.1 Sol
        let oldJSON = Data("{\"id\":\"00000000-0000-0000-0000-000000000001\",\"names\":\"Headset\",\"output\":\"Fixture\"}".utf8)
        precondition(try! JSONDecoder().decode(SpeakerDestination.self, from: oldJSON).command == nil)
        let start = SpeakerDestinationCommand(executable: "/usr/bin/printf", arguments: ["%s", "{\"ok\":true,\"state\":\"running\"}"], expectedState: "running")
        let stop = SpeakerDestinationCommand(executable: "/usr/bin/printf", arguments: ["%s", "{\"ok\":true,\"state\":\"stopped\"}"], expectedState: "stopped", thenSelectOutput: true)
        var routeCalls = 0
        // Fake routes admit their gate at the simulated write, exactly like the real router.
        func route(_ output: String, _ gate: SpeakerLaunchGate) -> SpeakerSwitchOutcome {
            guard fakeWrite(gate) else { return .failure("The speaker request expired.", beforeDispatch: true) }
            routeCalls += 1; return .init(phase: .confirmed, message: "Fixture route confirmed")
        }
        precondition(SpeakerOutput.select("Fixture", command: start, route: route).verified && routeCalls == 0,
                     "A replacement command never changes the native output")
        precondition(SpeakerOutput.select("Fixture", command: stop, route: route).verified && routeCalls == 1,
                     "An explicit stop-before-selection runs the configured native route once")
        var rejected = stop; rejected.expectedState = "running"
        precondition(!SpeakerOutput.select("Fixture", command: rejected, route: route).verified && routeCalls == 1,
                     "State mismatch never routes or retries")
        rejected = stop; rejected.executable = "/usr/bin/false"
        precondition(!SpeakerOutput.select("Fixture", command: rejected, route: route).verified && routeCalls == 1,
                     "Nonzero exit never routes")
        rejected = stop; rejected.arguments = ["%s", "{\"ok\":false,\"state\":\"stopped\"}"]
        precondition(!SpeakerOutput.select("Fixture", command: rejected, route: route).verified && routeCalls == 1)
        rejected.arguments = ["%s", "not JSON"]
        precondition(!SpeakerOutput.select("Fixture", command: rejected, route: route).verified && routeCalls == 1)
        precondition(start.run(dispatchBefore: 0).phase == .failedBeforeDispatch, "Expired action never launches")
        precondition(SpeakerDestinationCommand(executable: "/bin/sleep", arguments: ["2"]).run(timeout: 0.03).phase == .unknown,
                     "A stuck child is bounded without claiming a known effect")
        let literal = "$(false); not a shell"
        let exact = SpeakerDestinationCommand(executable: "/usr/bin/printf", arguments: ["%s", literal])
        precondition(exact.run().phase == .submitted, "Shell-looking arguments remain literal; exit-only success does not claim routing")
        var disabled = start; disabled.enabled = false
        precondition(SpeakerOutput.select("Fixture", command: disabled, route: route).verified && routeCalls == 2,
                     "A disabled action keeps its definition but uses ordinary routing")
        precondition(disabled.arguments == start.arguments && disabled.run().phase == .failedBeforeDispatch)
        var exitThenRoute = exact; exitThenRoute.thenSelectOutput = true
        precondition(SpeakerOutput.select("Fixture", command: exitThenRoute, route: route).verified && routeCalls == 3,
                     "Exit-only preparation can precede an independently verified route")
        let delayedPreparation = SpeakerDestinationCommand(executable: "/bin/sleep", arguments: ["0.6"], thenSelectOutput: true)
        let initialDeadline = ProcessInfo.processInfo.systemUptime + 0.5
        var continuationRoutes = 0
        let completed = SpeakerOutput.select("Fixture", command: delayedPreparation, dispatchBefore: initialDeadline) { _, gate in
            continuationRoutes += 1
            precondition(ProcessInfo.processInfo.systemUptime > initialDeadline, "Fixture preparation outlasts the initial admission deadline")
            guard fakeWrite(gate) else { return .failure("The speaker request expired.", beforeDispatch: true) }
            return .init(phase: .confirmed, message: "Fixture continuation confirmed")
        }
        precondition(completed.verified && continuationRoutes == 1,
                     "An admitted command finishes its explicit route after the initial speech deadline")
        precondition(SpeakerOutput.select("Fixture", command: delayedPreparation, dispatchBefore: 0) { _, _ in
            preconditionFailure("An initially expired request must not reach its route")
        }.phase == .failedBeforeDispatch, "The first effect still requires fresh admission")
        let permissionRefusal = SpeakerDestinationCommand(executable: "/usr/bin/python3", arguments: ["-c", "import sys; print('{\"ok\":false,\"state\":\"permission_required\",\"message\":\"Input access needed.\"}'); sys.exit(1)"], expectedState: "running", thenSelectOutput: true)
        let permissionOutcome = SpeakerOutput.select("Fixture", command: permissionRefusal) { _, _ in
            preconditionFailure("A permission refusal never selects a device")
        }
        precondition(permissionOutcome.phase == .unknown && permissionOutcome.message == "Output command: Input access needed.",
                     "A bounded permission explanation remains a failed, once-only command")
        var scripted = SpeakerOutputSettings(destinations: [.init(names: "Headset", output: "Fixture", command: start)])
        precondition(scripted.issue == nil)
        let roundTrip = try! JSONDecoder().decode(SpeakerOutputSettings.self, from: JSONEncoder().encode(scripted))
        precondition(roundTrip == scripted, "Configured executable and exact args survive persistence")
        scripted.destinations.append(.init(names: "Other name", output: "Fixture", command: stop))
        precondition(scripted.issue != nil, "Aliases of one output cannot select conflicting actions")
        var scriptedQueue = SpeakerOutputQueue()
        let first = UUID(), second = UUID(), third = UUID()
        _ = scriptedQueue.enqueue("Fixture", command: start, receipt: first)
        _ = scriptedQueue.enqueue("Fixture", command: start, receipt: second)
        _ = scriptedQueue.enqueue("Fixture", command: stop, receipt: third)
        precondition(scriptedQueue.active?.command == start && scriptedQueue.finished() == [first, second])
        precondition(scriptedQueue.active?.command == stop && scriptedQueue.finished() == [third], "Different saved action is not coalesced into an earlier script")
        headsetModeDepartureChecks()
        print("Speaker output configuration, recognition, helper results and replacement command checks passed")
    }

    // HEADSET MODE DEPARTURE (Ethan's natural test, 8 December 2026): Headset → Computer reported
    // Confirmed twice while the relay still ran and held the monitor mute, because Scarlett was
    // already the Mac output. Every check here uses an injected transport or harmless fixture
    // scripts in a private folder: no relay, CoreAudio route, microphone or Voice is touched.
    // — Claude Opus 5.5
    static func headsetModeDepartureChecks() {
        let running = #"{"ok":true,"state":"running","running":true,"busy":false,"ownsMonitorMute":true,"muteMonitors":true}"#
        let stopped = #"{"ok":true,"state":"stopped","running":false,"busy":false,"ownsMonitorMute":false}"#
        let relayStart = SpeakerDestinationCommand(executable: "/fixture/relayctl", arguments: ["start", "--prepare-source", "--mute-monitors"],
                                                   expectedState: "running", thenSelectOutput: false, provider: "scarlettRelayV1")
        // Ethan's actual layout: only Headset has a command; Kitchen, Computer and Bose have none.
        var settings = SpeakerOutputSettings(destinations: [
            .init(names: "Headset\nEPOS", output: "EPOS fixture", command: relayStart),
            .init(names: "Computer\nScarlett", output: "Scarlett fixture"),
            .init(names: "Kitchen\nSonos", output: "Kitchen fixture"),
            .init(names: "Bose", output: "Bose fixture")])
        precondition(settings.issue == nil)
        let modes = settings.modeEndpoints
        precondition(modes.count == 1 && modes[0].provider == .scarlettRelayV1 && modes[0].executable == "/fixture/relayctl",
                     "Only the explicitly bound Headset command is a mode; ordinary rows have no command")
        precondition(settings.destinations.dropFirst().allSatisfy { $0.command == nil }, "Ordinary rows stay command-free")

        // A recording transport. `answers` is consumed per call; running out is a test failure.
        final class Recorder {
            var calls: [[String]] = []
            var deadlines: [Double?] = []
            var answers: [BoundedCommand.Result]
            init(_ answers: [BoundedCommand.Result]) { self.answers = answers }
            var transport: SpeakerModeTransport {
                SpeakerModeTransport { _, arguments, gate, _ in
                    // Like the real runner: last check at launch, nothing recorded when refused.
                    guard gate.admit() else { return .expired }
                    self.calls.append(arguments); self.deadlines.append(gate.deadline); gate.started()
                    precondition(!self.answers.isEmpty, "Unexpected provider call: \(arguments)")
                    return self.answers.removeFirst()
                }
            }
        }
        func json(_ text: String, status: Int32 = 0) -> BoundedCommand.Result { .exited(status: status, output: Data(text.utf8)) }
        // Real selection order, fake output inventory, helper and relay. No audio.
        let liveRelay = #"{"ok":true,"state":"running","running":true,"busy":false,"ownsMonitorMute":true,"muteMonitors":true,"sourceUID":"source","destinationUID":"usb"}"#
        let clean = #"{"ok":true,"state":"stopped","running":false,"busy":false,"ownsMonitorMute":false,"targetOutputUID":"usb"}"#
        let check = SpeakerDestinationCommand(executable: "/fixture/speaker", arguments: ["preflight"], expectedState: "reachable", thenSelectOutput: true)
        let back = SpeakerDestinationCommand(executable: "/fixture/speaker", arguments: ["restore"], expectedState: "restored", thenSelectOutput: false)
        let source = NativeOutputRouting.Identity(id: 1, uid: "source")
        let remote = NativeOutputRouting.Identity(id: 2, uid: "remote")
        let bedroom = NativeOutputRouting.Device(id: 2, uid: "remote", name: "Bedroom")
        let baseDevices: [NativeOutputRouting.Device] = [.init(id: 1, uid: "source", name: "Computer"), .init(id: 3, uid: "usb", name: "EPOS")]
        let resume = ["start", "--mute-monitors"]
        for scenario in ["missing", "offline", "duplicate", "vanished", "late", "lateNewOutput", "lateNoUSB", "lateChangedRelay",
                         "previous", "manual", "previousMissing", "plain", "sameSource", "stopFailed", "wrongRestore", "differentHelper", "startFailed"] {
            var devices = baseDevices
            if scenario != "missing" { devices.append(bedroom) }
            if scenario == "duplicate" { devices.append(bedroom) }
            var selected = source, current = true
            var steps: [String] = []
            var answers: [BoundedCommand.Result] = [json(liveRelay), json(stopped)]
            if scenario == "plain" { answers = [json(stopped)] }
            if scenario == "stopFailed" { answers[1] = .timedOut }
            if scenario == "late" { answers += [json(clean), json(liveRelay)] }
            if scenario == "lateChangedRelay" { answers += [json(stopped)] }
            if ["previous", "manual", "plain", "wrongRestore", "differentHelper", "startFailed"].contains(scenario) {
                answers += [json(stopped)]
                if scenario == "previous" || scenario == "startFailed" {
                    answers += [json(clean), scenario == "startFailed" ? .timedOut : json(liveRelay)]
                }
            }
            let port = Recorder(answers)
            let hardware = NativeOutputRouting.Hardware(devices: { devices }, snapshot: {
                .init(output: selected, input: nil, alerts: nil)
            }, setOutput: { _ in fatalError("No direct route writes") })
            let handoff = SpeakerRouteHandoff(hardware: hardware, favourite: { _ in false }, watch: { { current } }, run: { command, gate in
                precondition(gate.admit()); gate.started()
                steps.append(command.arguments[0])
                if command.arguments == ["restore"] {
                    selected = scenario == "wrongRestore" ? .init(id: 4, uid: "other") : source
                } else {
                    precondition(port.calls.isEmpty, "Preflight must precede Stop")
                    if scenario == "offline" { return .failure("Offline") }
                    if scenario == "vanished" { devices = baseDevices }
                }
                return .init(phase: .confirmed, message: "Checked")
            })
            func selectFixture(_ output: String, _ command: SpeakerDestinationCommand?) -> SpeakerSwitchOutcome {
                handoff.select(output, command: command, leaving: modes, authority: .init(deadline: nil), transport: port.transport) { name, gate in
                    precondition(gate.admit()); gate.started()
                    precondition(scenario == "plain" || port.calls.last == ["stop"])
                    steps.append(name)
                    if scenario.hasPrefix("late") {
                        if scenario == "lateNewOutput" { selected = .init(id: 4, uid: "other") }
                        if scenario == "lateNoUSB" { devices.removeAll { $0.uid == "usb" } }
                        return .failure("Device vanished")
                    }
                    if name == "Bedroom" { selected = remote }
                    return .init(phase: .confirmed, message: "Selected")
                }
            }
            let result = scenario == "sameSource" ? selectFixture("Computer", nil) : selectFixture("Bedroom", check)
            switch scenario {
            case "missing", "duplicate":
                precondition(!result.verified && steps.isEmpty && port.calls.isEmpty)
            case "offline", "vanished":
                precondition(!result.verified && steps == ["preflight"] && !port.calls.contains(["stop"]))
            case "late":
                precondition(!result.verified && result.message.contains("Restored Headset") && port.calls == [["status"], ["stop"], ["status"], resume])
            case "lateNewOutput", "lateNoUSB", "lateChangedRelay":
                precondition(!result.verified && !port.calls.contains(resume))
            case "sameSource":
                precondition(result.verified && port.calls == [["status"], ["stop"]] && steps == ["Computer"])
            case "stopFailed":
                precondition(!result.verified && steps == ["preflight"] && port.calls == [["status"], ["stop"]])
            default:
                precondition(result.verified && selected == remote && steps == ["preflight", "Bedroom"])
                if scenario == "previousMissing" {
                    devices.removeAll { $0.uid == "usb" }
                    let missing = selectFixture("Previous", back)
                    precondition(!missing.verified && selected == remote && !steps.contains("restore"))
                    continue
                }
                if scenario == "manual" { current = false }
                var restore = back
                if scenario == "differentHelper" { restore.executable = "/fixture/other" }
                let returned = selectFixture("Previous", restore)
                precondition(steps == ["preflight", "Bedroom", "restore"])
                precondition(returned.verified == !["wrongRestore", "startFailed"].contains(scenario))
                precondition(port.calls.filter { $0 == resume }.count == (["previous", "startFailed"].contains(scenario) ? 1 : 0))
                precondition(port.answers.isEmpty)
            }
        }
        print("Speaker handoff checks passed")

        var routed: [String] = []
        func route(_ output: String, _ gate: SpeakerLaunchGate) -> SpeakerSwitchOutcome {
            guard fakeWrite(gate) else { return .failure("The speaker request expired.", beforeDispatch: true) }
            routed.append(output); return .init(phase: .confirmed, message: "Switched speakers to \(output)")
        }

        // 1. Headset running → Computer, already the Mac output: status, one Stop, then one ordinary route.
        var recorder = Recorder([json(running), json(stopped)])
        var outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, transport: recorder.transport, route: route)
        precondition(recorder.calls == [["status"], ["stop"]] && routed == ["Scarlett fixture"], "Stop before the one ordinary selection")
        precondition(outcome.verified && outcome.message == "Stopped Scarlett to Headset Relay. Switched speakers to Scarlett fixture")
        // 2. Running → Kitchen and → Bose clean up the same way before their selection.
        for output in ["Kitchen fixture", "Bose fixture"] {
            routed = []; recorder = Recorder([json(running), json(stopped)])
            outcome = SpeakerOutput.select(output, command: nil, leaving: modes, transport: recorder.transport, route: route)
            precondition(recorder.calls == [["status"], ["stop"]] && routed == [output] && outcome.verified, "Cleanup before " + output)
        }
        // 3. Already cleanly stopped: ordinary selection with no unnecessary Stop.
        routed = []; recorder = Recorder([json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, transport: recorder.transport, route: route)
        precondition(recorder.calls == [["status"]] && routed == ["Scarlett fixture"] && outcome.verified
                     && outcome.message == "Switched speakers to Scarlett fixture", "Stopped relay: no Stop, ordinary result")
        // 4. No configured mode: no provider CLI at all, exactly the previous path.
        routed = []; recorder = Recorder([])
        precondition(SpeakerOutput.select("Scarlett fixture", command: nil, transport: recorder.transport, route: route).verified
                     && recorder.calls.isEmpty && routed == ["Scarlett fixture"], "Unconfigured selection runs no CLI")
        // 5. Selecting the Headset itself keeps its own relay: no status/Stop, its Start runs once.
        routed = []; recorder = Recorder([])
        let printfStart = SpeakerDestinationCommand(executable: "/usr/bin/printf", arguments: ["%s", running], expectedState: "running",
                                                    provider: "scarlettRelayV1")
        let ownModes = [SpeakerModeEndpoint(printfStart)!]
        outcome = SpeakerOutput.select("EPOS fixture", command: printfStart, leaving: ownModes, transport: recorder.transport, route: route)
        precondition(outcome.verified && recorder.calls.isEmpty && routed.isEmpty, "Same Headset Start never stops itself first")

        // 6. Refusals before any change: no route, never Confirmed, never a Stop.
        let refusals: [(String, BoundedCommand.Result)] = [
            ("busy", json(#"{"ok":true,"state":"running","running":true,"busy":true,"ownsMonitorMute":true}"#)),
            ("stopping", json(#"{"ok":true,"state":"stopping","running":true,"busy":false,"ownsMonitorMute":true}"#)),
            ("restoration", json(#"{"ok":true,"state":"restoration_required","running":false,"busy":false,"ownsMonitorMute":true}"#)),
            ("stopped but owns mute", json(#"{"ok":true,"state":"stopped","running":false,"busy":false,"ownsMonitorMute":true}"#)),
            ("app absent (reduced)", json(#"{"ok":true,"state":"stopped","running":false,"message":"App is not running; no relay streams are open"}"#)),
            ("missing busy", json(#"{"ok":true,"state":"running","running":true,"ownsMonitorMute":true}"#)),
            ("missing owned mute", json(#"{"ok":true,"state":"running","running":true,"busy":false}"#)),
            ("string boolean", json(#"{"ok":true,"state":"stopped","running":"false","busy":false,"ownsMonitorMute":false}"#)),
            ("number boolean", json(#"{"ok":true,"state":"stopped","running":0,"busy":false,"ownsMonitorMute":false}"#)),
            ("inconsistent", json(#"{"ok":true,"state":"running","running":false,"busy":false,"ownsMonitorMute":false}"#)),
            ("unknown", json(#"{"ok":true,"state":"unknown","running":false,"busy":false,"ownsMonitorMute":false}"#)),
            ("unknown failure", json(#"{"ok":false,"state":"unknown","message":"Unconfirmed transport"}"#, status: 1)),
            // Review r3 (F1): only a fully known idle error may be stopped (section 16). Every
            // uncertain, busy or mute-owning error stays refused.
            ("error owns mute", json(#"{"ok":true,"state":"error","running":false,"busy":false,"ownsMonitorMute":true}"#)),
            ("error busy", json(#"{"ok":true,"state":"error","running":false,"busy":true,"ownsMonitorMute":false}"#)),
            ("error running", json(#"{"ok":true,"state":"error","running":true,"busy":false,"ownsMonitorMute":false}"#)),
            ("error missing owned mute", json(#"{"ok":true,"state":"error","running":false,"busy":false}"#)),
            ("error missing busy", json(#"{"ok":true,"state":"error","running":false,"ownsMonitorMute":false}"#)),
            ("error number boolean", json(#"{"ok":true,"state":"error","running":0,"busy":false,"ownsMonitorMute":false}"#)),
            ("error not ok", json(#"{"ok":false,"state":"error","running":false,"busy":false,"ownsMonitorMute":false}"#)),
            ("error nonzero exit", json(#"{"ok":true,"state":"error","running":false,"busy":false,"ownsMonitorMute":false}"#, status: 1)),
            ("permission owns mute", json(#"{"ok":true,"state":"permission_required","running":false,"busy":false,"ownsMonitorMute":true}"#)),
            ("permission missing owned mute", json(#"{"ok":true,"state":"permission_required","running":false,"busy":false}"#)),
            ("error state, wrong case", json(#"{"ok":true,"state":"Error","running":false,"busy":false,"ownsMonitorMute":false}"#)),
            ("not JSON", json("relay")), ("empty", json("")),
            ("timed out", .timedOut), ("too large", .tooLarge), ("abnormal", .abnormalExit), ("missing", .notExecutable),
        ]
        for (name, answer) in refusals {
            routed = []; recorder = Recorder([answer])
            outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, transport: recorder.transport, route: route)
            precondition(recorder.calls == [["status"]] && routed.isEmpty && !outcome.verified
                         && outcome.phase == .failedBeforeDispatch && outcome.message.hasSuffix("Audio wasn't switched."),
                         "Refused before any change: " + name + " → " + outcome.message)
        }
        recorder = Recorder([json(#"{"ok":true,"state":"stopped","running":false,"message":"App is not running; no relay streams are open"}"#)])
        precondition(SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, transport: recorder.transport, route: route).message
                     == "Scarlett to Headset Relay: App is not running; no relay streams are open. Audio wasn't switched.",
                     "The reduced answer is explained, never filled in")
        // 7. A failed, unconfirmed or timed-out Stop is never retried and never routes.
        let stopFailures: [(String, BoundedCommand.Result)] = [
            ("timed out", .timedOut), ("abnormal", .abnormalExit), ("unreadable", .unreadable),
            ("busy", json(#"{"ok":false,"state":"busy","message":"Relay is busy"}"#, status: 1)),
            ("restoration", json(#"{"ok":false,"state":"restoration_required","running":false,"busy":false,"ownsMonitorMute":true,"message":"Monitor mute restore failed"}"#, status: 1)),
            ("still owns mute", json(#"{"ok":true,"state":"stopped","running":false,"busy":false,"ownsMonitorMute":true}"#)),
            ("reduced stop", json(#"{"ok":true,"state":"stopped","running":false,"message":"App is not running; no relay streams are open"}"#)),
            ("still running", json(running)), ("not JSON", json("done")),
        ]
        for (name, answer) in stopFailures {
            routed = []; recorder = Recorder([json(running), answer])
            outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, transport: recorder.transport, route: route)
            precondition(recorder.calls == [["status"], ["stop"]] && routed.isEmpty && outcome.phase == .unknown,
                         "One unconfirmed Stop, no retry, no route: " + name + " → " + outcome.message)
        }
        // 8. Admission through the request's live permission (review r2). A test clock drives
        //    expiry. An expired request starts nothing, not even status. Status and Stop carry the
        //    admission deadline; the Stop's launch retires capture age (its existing didDispatch),
        //    so the route after it has none.
        final class TestClock: @unchecked Sendable { var now = 0.0 }
        let clock = TestClock()
        func permission(_ expires: Double?) -> SpokenDispatchPermission { SpokenDispatchPermission(expires: expires, clock: { clock.now }) }
        func authority(_ members: (UUID, SpokenDispatchPermission)...) -> SpeakerDispatchAuthority { SpeakerDispatchAuthority(members) }
        clock.now = 50; routed = []; recorder = Recorder([])
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: authority((UUID(), permission(42))),
                                       transport: recorder.transport, route: route)
        precondition(outcome.phase == .failedBeforeDispatch && outcome.message == SpeakerSwitchText.expired
                     && recorder.calls.isEmpty && routed.isEmpty, "An expired request launches nothing")
        clock.now = 0
        let admittedStop = permission(42)
        recorder = Recorder([json(running), json(stopped)])
        var routeDeadlines: [Double?] = []
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: authority((UUID(), admittedStop)),
                                       transport: recorder.transport) { output, gate in
            routeDeadlines.append(gate.deadline); _ = fakeWrite(gate); return .init(phase: .confirmed, message: "Switched speakers to \(output)")
        }
        precondition(recorder.deadlines == [42, 42] && routeDeadlines == [nil] && outcome.verified && admittedStop.deadline == nil,
                     "Status and Stop share the request's admission; the Stop's launch retires its age")
        let admittedRoute = permission(42)
        recorder = Recorder([json(stopped)]); routeDeadlines = []
        _ = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: authority((UUID(), admittedRoute)),
                                 transport: recorder.transport) { _, gate in
            routeDeadlines.append(gate.deadline); _ = fakeWrite(gate); return .init(phase: .confirmed, message: "ok")
        }
        precondition(routeDeadlines == [42] && admittedRoute.deadline == nil,
                     "Without a Stop the ordinary route keeps the original admission and is the first effect")
        // A plain deadline (the Agent Control path) still works: a passed numeric deadline refuses.
        recorder = Recorder([])
        precondition(SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, dispatchBefore: 1, transport: recorder.transport,
                                          route: route).phase == .failedBeforeDispatch && recorder.calls.isEmpty)
        // A failed route after a successful Stop is not "before dispatch": audio already changed.
        recorder = Recorder([json(running), json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, transport: recorder.transport) { _, _ in
            .failure("Output is unavailable or has a duplicate name.", beforeDispatch: true)
        }
        precondition(outcome.phase == .unknown && outcome.message.hasPrefix("Stopped Scarlett to Headset Relay."))

        // 9. Arbitrary commands without a provider, and disabled bindings, are never probed.
        var generic = settings
        generic.destinations[1].command = SpeakerDestinationCommand(executable: "/fixture/other", arguments: ["status"], expectedState: "stopped")
        generic.destinations[0].command?.enabled = false
        precondition(generic.issue == nil && generic.modeEndpoints.isEmpty, "No provider, no probe; disabled binding uses ordinary routing")
        // Two rows sharing one relay executable are one endpoint (one status call).
        var shared = settings
        shared.destinations.append(.init(names: "Headphones", output: "Other fixture", command: relayStart))
        precondition(shared.issue == nil && shared.modeEndpoints.count == 1)
        // Headset follows the relay's one saved choice. A transport name
        // comes first so a streaming prefix can't select ordinary Headset.
        var connections = settings
        for (label, key) in [("USB", "usb"), ("Bluetooth", "bluetooth")] {
            var choose = relayStart
            choose.arguments += ["--destination", key]
            connections.destinations.append(.init(names: "\(label) headset\n\(label) headphones",
                                                   output: "Headset \(label)", command: choose))
        }
        precondition(connections.issue == nil && connections.modeEndpoints.count == 1)
        for (name, expected) in [("Headset", "EPOS fixture"), ("EPOS", "EPOS fixture"),
                                 ("USB headset", "Headset USB"), ("Bluetooth headset", "Headset Bluetooth"),
                                 ("USB headphones", "Headset USB"), ("Bluetooth headphones", "Headset Bluetooth")] {
            var detect = StandaloneWake()
            var outputs: [String] = []
            for phrase in ["Switch audio", "Switch audio " + name, "Switch audio " + name] {
                detect.audio(level: 0.1, seconds: 0.1)
                detect.update(phrase, at: 1)
                detect.dispatchSpeaker(at: 1, commands: connections.commands, utteranceEnded: true) { output, _ in outputs.append(output) }
            }
            precondition(outputs == [expected])
        }
        var premature = connections
        premature.destinations[4].names = "Headset USB"
        precondition(premature.issue != nil)
        var twice = settings
        twice.destinations[1].command = SpeakerDestinationCommand(executable: "/fixture/../fixture/relayctl", arguments: ["start"], provider: "scarlettRelayV1")
        precondition(twice.modeEndpoints.count == 1, "The same standardized endpoint is consulted once")
        routed = []; recorder = Recorder([json(stopped)])
        _ = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: modes + modes, transport: recorder.transport, route: route)
        precondition(recorder.calls.count == 1)

        // 10. Persistence and validation: provider round-trips, old data stays provider-free,
        //     unknown providers are refused without breaking the saved list.
        let saved = try! JSONDecoder().decode(SpeakerOutputSettings.self, from: JSONEncoder().encode(settings))
        precondition(saved == settings && saved.destinations[0].command?.modeProvider == .scarlettRelayV1)
        let legacy = try! JSONEncoder().encode(SpeakerDestinationCommand(executable: "/fixture/relayctl", arguments: ["stop"]))
        precondition(!String(decoding: legacy, as: UTF8.self).contains("provider"), "Unbound commands encode exactly as before")
        let future = Data(#"{"executable":"/fixture/relayctl","arguments":["start"],"provider":"someRelayV9"}"#.utf8)
        let unknown = try! JSONDecoder().decode(SpeakerDestinationCommand.self, from: future)
        precondition(unknown.modeProvider == nil && unknown.issue != nil && SpeakerModeEndpoint(unknown) == nil,
                     "An unknown provider decodes, is refused and is never consulted")

        // 11. Queue: the frozen plan (output, command AND ordered modes with provider, standardized
        //     path and working folder) is the identity of every comparison (review r1). A request
        //     admitted before the Headset was bound never answers one that must stop the relay.
        var queue = SpeakerOutputQueue()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        _ = queue.enqueue("Scarlett fixture", modes: modes, receipt: a)
        queue.beginSelection(participants: [a])
        precondition(queue.joinsSelection("Scarlett fixture", modes: modes), "Same plan joins the in-flight result")
        precondition(!queue.joinsSelection("Scarlett fixture", modes: []), "A changed active plan never joins")
        precondition(queue.enqueue("Scarlett fixture", modes: modes, receipt: b).isEmpty && queue.active?.receipts == [a, b])
        precondition(queue.enqueue("Scarlett fixture", modes: [], receipt: c).isEmpty && queue.active?.receipts == [a, b],
                     "An unbound plan waits instead of sharing the bound result")
        precondition(queue.enqueue("Scarlett fixture", modes: [], receipt: d).isEmpty, "Same pending plan joins the pending request")
        var moved = settings
        moved.destinations[0].command?.workingDirectory = "/fixture/other/"
        let movedModes = moved.modeEndpoints
        precondition(movedModes.count == 1 && movedModes != modes && movedModes[0].key != modes[0].key
                     && movedModes[0].workingDirectory == "/fixture/other", "A different working folder is a different endpoint")
        precondition(queue.enqueue("Scarlett fixture", modes: movedModes, receipt: e) == [c, d],
                     "A changed pending plan supersedes the old one; it is never relabelled")
        precondition(queue.finished() == [a, b] && queue.active?.modes == movedModes && queue.finished() == [e] && queue.active == nil)
        // Turning the binding off or removing it changes the plan the same way.
        var unbound = settings; unbound.destinations[0].command?.enabled = false
        var removedBinding = settings; removedBinding.destinations[0].command = nil
        precondition(unbound.modeEndpoints.isEmpty && removedBinding.modeEndpoints.isEmpty)
        var relabel = SpeakerOutputQueue()
        _ = relabel.enqueue("Scarlett fixture", modes: [], receipt: a)
        relabel.beginSelection(participants: [a])
        precondition(!relabel.joinsSelection("Scarlett fixture", modes: modes) && relabel.enqueue("Scarlett fixture", modes: modes, receipt: b).isEmpty
                     && relabel.active?.receipts == [a] && relabel.finished() == [a] && relabel.active?.modes == modes,
                     "A request admitted before binding cannot cover a later bound one")
        precondition(SpeakerOutputSettings(destinations: [
            .init(names: "One", output: "One fixture", command: relayStart),
            .init(names: "Two", output: "Two fixture", command: moved.destinations[0].command)]).modeEndpoints.count == 2,
                     "Two working folders are two endpoints, each read separately")

        // 14. Cancellation through the live permission (review r2). The recording transport fires a
        //     hook at a chosen call, like End or turning the command off while that step runs.
        final class Hooked: @unchecked Sendable {
            var calls: [[String]] = []
            var answers: [BoundedCommand.Result]
            var hooks: [Int: () -> Void] = [:]
            init(_ answers: [BoundedCommand.Result]) { self.answers = answers }
            var transport: SpeakerModeTransport {
                SpeakerModeTransport { _, arguments, gate, _ in
                    guard gate.admit() else { return .expired }
                    self.calls.append(arguments); gate.started()
                    self.hooks[self.calls.count]?() // Fires while this step runs, after its launch.
                    precondition(!self.answers.isEmpty, "Unexpected provider call: \(arguments)")
                    return self.answers.removeFirst()
                }
            }
        }
        clock.now = 0
        // a. Cancelled during the status read: zero effects whatever status says.
        for answer in [running, stopped] {
            let only = permission(600), hooked = Hooked([json(answer)])
            hooked.hooks[1] = { only.invalidate() }
            routed = []
            outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: authority((UUID(), only)),
                                           transport: hooked.transport, route: route)
            precondition(hooked.calls == [["status"]] && routed.isEmpty && outcome.phase == .failedBeforeDispatch
                         && outcome.message == SpeakerSwitchText.ended, "Cancelled during status: no Stop and no route")
        }
        // b. One cancelled and one expiring participant; a third stays live: the effect proceeds for
        //    the live one only. The others never carry it and their age is not resurrected.
        let cancelled = permission(600), expiring = permission(10), live = permission(100)
        let cancelledID = UUID(), expiringID = UUID(), liveID = UUID()
        let sharedAuthority = authority((cancelledID, cancelled), (expiringID, expiring), (liveID, live))
        var hooked = Hooked([json(running), json(stopped)])
        hooked.hooks[1] = { cancelled.invalidate(); clock.now = 50 }
        routed = []
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: sharedAuthority, transport: hooked.transport, route: route)
        precondition(outcome.verified && hooked.calls == [["status"], ["stop"]] && routed == ["Scarlett fixture"])
        precondition(sharedAuthority.owns(liveID) && !sharedAuthority.owns(cancelledID) && !sharedAuthority.owns(expiringID)
                     && live.deadline == nil && expiring.deadline == 10 && !expiring.permits(),
                     "Only participants live at the first effect carry it; expired ones stay expired")
        clock.now = 0
        // c. Cancelled while the Stop runs: the relay is stopped, nothing routes, and the result says so.
        let afterStop = permission(600)
        hooked = Hooked([json(running), json(stopped)])
        hooked.hooks[2] = { afterStop.invalidate() }
        routed = []
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: authority((UUID(), afterStop)),
                                       transport: hooked.transport, route: route)
        precondition(routed.isEmpty && hooked.calls == [["status"], ["stop"]] && outcome.phase == .unknown
                     && outcome.message == SpeakerSwitchText.endedAfterStop(["Scarlett to Headset Relay"]), "Truthful partial result")
        // d. In-flight join: the original contributor expires during status, a matching request
        //    that joined meanwhile is live, so the Stop and route run for it alone.
        let original = permission(10), joiner = permission(100), originalID = UUID(), joinerID = UUID()
        let joined = authority((originalID, original))
        hooked = Hooked([json(running), json(stopped)])
        hooked.hooks[1] = { clock.now = 50; joined.join(joinerID, joiner) }
        routed = []
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: joined, transport: hooked.transport, route: route)
        precondition(outcome.verified && routed == ["Scarlett fixture"] && hooked.calls == [["status"], ["stop"]]
                     && joined.owns(joinerID) && !joined.owns(originalID) && joiner.deadline == nil && original.deadline == 10)
        clock.now = 0
        // e. Joining after the effect began shares it (age retired); a cancelled joiner doesn't.
        let lateLive = permission(100), lateCancelled = permission(100), lateLiveID = UUID(), lateCancelledID = UUID()
        lateCancelled.invalidate()
        joined.join(lateLiveID, lateLive); joined.join(lateCancelledID, lateCancelled)
        precondition(joined.owns(lateLiveID) && lateLive.deadline == nil && !joined.owns(lateCancelledID))
        // e2. Joining while the first step is running (after its live check, before it returns)
        //     joins that step: it carries the result. (Caught by the existing owner fixtures.)
        let duringRoute = authority((UUID(), permission(600)))
        let midJoin = permission(600), midJoinID = UUID()
        routed = []; recorder = Recorder([])
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, authority: duringRoute, transport: recorder.transport) { output, gate in
            guard fakeWrite(gate) else { return .failure("The speaker request expired.", beforeDispatch: true) }
            duringRoute.join(midJoinID, midJoin); routed.append(output)
            return .init(phase: .confirmed, message: "Switched speakers to \(output)")
        }
        precondition(outcome.verified && duringRoute.owns(midJoinID) && midJoin.deadline == nil, "A join during the launch carries it")
        // f. Cancelled while the destination's own command runs: no route, and the result says the
        //    command ran. A real harmless sleep stands in for the command.
        let midCommand = permission(nil) // A real child checks real uptime; only cancellation matters here.
        let slowPreparation = SpeakerDestinationCommand(executable: "/bin/sleep", arguments: ["0.6"], thenSelectOutput: true)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { midCommand.invalidate() }
        routed = []
        outcome = SpeakerOutput.select("Fixture", command: slowPreparation, authority: authority((UUID(), midCommand)), route: route)
        precondition(routed.isEmpty && outcome.phase == .unknown && outcome.message == SpeakerSwitchText.endedAfterCommand, "Cancelled mid-command: \(routed) \(outcome.phase) \(outcome.message)")
        // g. Before any effect every participant shares the nothing-happened result.
        let untouched = authority((cancelledID, cancelled))
        precondition(untouched.ticket() == nil && untouched.owns(cancelledID) && !untouched.expired, "Cancelled, not expired")

        // 15. Last-moment checks at the actual write (review r2 follow-up, GPT-6.2 Astra). The real
        //     CoreAudio router runs against injected hardware; the participant is cancelled during its
        //     device reads, after the owner's early check. Nothing may be written.
        final class FakeAudio: @unchecked Sendable {
            var writes = 0, snapshots = 0, deviceReads = 0
            var alreadySelected = false
            var onSnapshot: [Int: () -> Void] = [:], onDevices: [Int: () -> Void] = [:]
            let current = NativeOutputRouting.Device(id: 1, uid: "fixture-current", name: "Current fixture")
            let speaker = NativeOutputRouting.Device(id: 2, uid: "fixture-speaker", name: "Scarlett fixture")
            var router: NativeOutputRouting {
                NativeOutputRouting(hardware: .init(devices: {
                    self.deviceReads += 1; self.onDevices[self.deviceReads]?(); return [self.current, self.speaker]
                }, snapshot: {
                    self.snapshots += 1; self.onSnapshot[self.snapshots]?()
                    let output = self.alreadySelected || self.writes > 0 ? self.speaker : self.current
                    return .init(output: .init(id: output.id, uid: output.uid), input: nil, alerts: nil)
                }, setOutput: { _ in self.writes += 1 }), now: { 0 })
            }
        }
        clock.now = 0
        // a. No earlier Stop: cancelled in the second snapshot read → zero writes, nothing changed.
        var audio = FakeAudio(); let atWrite = permission(600)
        audio.onSnapshot[2] = { atWrite.invalidate() }
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: [], authority: authority((UUID(), atWrite)),
                                       transport: Recorder([]).transport) { audio.router.switchTo($0, gate: $1) }
        precondition(audio.writes == 0 && audio.snapshots == 2 && outcome.phase == .failedBeforeDispatch
                     && outcome.message == SpeakerSwitchText.ended, "Cancelled during device reads: no write")
        // b. After a confirmed Stop (its age retired, so no number is left): same cancellation, still no
        //    write, one Stop only, and the truthful partial result.
        audio = FakeAudio(); let afterStopAtWrite = permission(600)
        audio.onSnapshot[2] = { afterStopAtWrite.invalidate() }
        recorder = Recorder([json(running), json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: authority((UUID(), afterStopAtWrite)),
                                       transport: recorder.transport) { audio.router.switchTo($0, gate: $1) }
        precondition(audio.writes == 0 && recorder.calls == [["status"], ["stop"]] && outcome.phase == .unknown
                     && outcome.message == SpeakerSwitchText.endedAfterStop(["Scarlett to Headset Relay"]),
                     "After Stop, cancellation at the write: no write, one Stop, partial result")
        // c. Ethan's case: the output is already selected. Cancelled during the device read → never
        //    reported Confirmed.
        audio = FakeAudio(); audio.alreadySelected = true; let alreadyThere = permission(600)
        audio.onDevices[1] = { alreadyThere.invalidate() }
        recorder = Recorder([json(running), json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: authority((UUID(), alreadyThere)),
                                       transport: recorder.transport) { audio.router.switchTo($0, gate: $1) }
        precondition(audio.writes == 0 && outcome.phase == .unknown && !outcome.verified, "Already selected but cancelled: not Confirmed")
        // d. Uncancelled control: the same router writes once and confirms.
        audio = FakeAudio()
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: [], authority: authority((UUID(), permission(600))),
                                       transport: Recorder([]).transport) { audio.router.switchTo($0, gate: $1) }
        precondition(audio.writes == 1 && outcome.verified, "A live request writes once")
        // e. Two participants: the earlier one expires during preflight, the later one is still live.
        //    The write proceeds for the live one only; the expired one never owns a Confirmed result.
        audio = FakeAudio()
        let early = permission(10), late = permission(100), earlyID = UUID(), lateID = UUID()
        let pair = authority((earlyID, early), (lateID, late))
        audio.onSnapshot[2] = { clock.now = 50 }
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: [], authority: pair,
                                       transport: Recorder([]).transport) { audio.router.switchTo($0, gate: $1) }
        precondition(outcome.verified && audio.writes == 1 && pair.owns(lateID) && !pair.owns(earlyID)
                     && late.deadline == nil && early.deadline == 10 && !early.permits(),
                     "Only the participant live at the write carries it")
        clock.now = 0
        // f. A live join admitted during a long Stop shares it, even though its own age runs out
        //    while H Chat waits for the Stop's answer. (r2 recorded the launch only after the answer.)
        let first = permission(600), firstID = UUID(), slowJoiner = permission(700), slowJoinerID = UUID()
        let long = authority((firstID, first))
        hooked = Hooked([json(running), json(stopped)])
        hooked.hooks[2] = { clock.now = 650; long.join(slowJoinerID, slowJoiner); clock.now = 800 }
        routed = []
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: long, transport: hooked.transport, route: route)
        precondition(outcome.verified && routed == ["Scarlett fixture"] && long.owns(firstID) && long.owns(slowJoinerID)
                     && slowJoiner.deadline == nil, "A join during a long Stop shares it")
        clock.now = 0
        // g. Cancelled after the early check but before launch (during process setup): the real
        //    runner and the real helper launch nothing. A marker file proves no child ran.
        let launchFolder = FileManager.default.temporaryDirectory.appendingPathComponent("HChatLaunchGate-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: launchFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: launchFolder) }
        let marker = launchFolder.appendingPathComponent("ran")
        let prelaunch = permission(nil), prelaunchAuthority = authority((UUID(), prelaunch))
        let commandGate = prelaunchAuthority.gate(effect: true)!
        prelaunch.invalidate()
        let touch = SpeakerDestinationCommand(executable: "/usr/bin/touch", arguments: [marker.path])
        precondition(touch.run(gate: commandGate).phase == .failedBeforeDispatch && commandGate.refused
                     && !FileManager.default.fileExists(atPath: marker.path) && !prelaunchAuthority.hasLaunched,
                     "Cancelled during process setup: the command never starts")
        let helperScript = launchFolder.appendingPathComponent("switch-output.py")
        try! "import pathlib\npathlib.Path(__file__).with_name('ran').touch()\n".write(to: helperScript, atomically: true, encoding: .utf8)
        let fakeHelper = AudioOutputHelper(script: helperScript, config: launchFolder.appendingPathComponent("audio-output.json"))
        let helperPermission = permission(nil), helperAuthority = authority((UUID(), helperPermission))
        let helperGate = helperAuthority.gate(effect: true)!
        helperPermission.invalidate()
        precondition(SpeakerOutput.run("Scarlett fixture", helper: fakeHelper, gate: helperGate).phase == .failedBeforeDispatch
                     && helperGate.refused && !FileManager.default.fileExists(atPath: marker.path) && !helperAuthority.hasLaunched,
                     "Cancelled before the helper launch: the helper never starts")
        // The same live command does start, and records the launch the moment it starts.
        let liveCommand = permission(600), liveCommandAuthority = authority((UUID(), liveCommand))
        precondition(touch.run(gate: liveCommandAuthority.gate(effect: true)!).phase == .submitted
                     && FileManager.default.fileExists(atPath: marker.path) && liveCommandAuthority.hasLaunched && liveCommand.deadline == nil)
        // Invalidated permissions stay invalid throughout.
        precondition(!atWrite.permits() && !afterStopAtWrite.permits() && !alreadyThere.permits() && !prelaunch.permits() && !helperPermission.permits())

        // 16. Failed-Start recovery (review r3, F1). After a failed Headset Start the relay reports
        //     a fully known idle "error" or "permission_required". Leaving it for any ordinary
        //     speaker takes the same single gated Stop and needs the same complete stopped
        //     acknowledgement before the route. Section 6 keeps every uncertain variant refused.
        let failedStarts = [
            #"{"ok":true,"state":"error","running":false,"busy":false,"ownsMonitorMute":false,"message":"EPOS output did not start sending audio"}"#,
            #"{"ok":true,"state":"permission_required","running":false,"busy":false,"ownsMonitorMute":false,"message":"Microphone access is required"}"#,
        ]
        for idle in failedStarts {
            for output in ["Scarlett fixture", "Kitchen fixture", "Bose fixture"] {
                routed = []; recorder = Recorder([json(idle), json(stopped)])
                outcome = SpeakerOutput.select(output, command: nil, leaving: modes, transport: recorder.transport, route: route)
                precondition(recorder.calls == [["status"], ["stop"]] && routed == [output] && outcome.verified
                             && outcome.message == "Stopped Scarlett to Headset Relay. Switched speakers to \(output)",
                             "Failed Start, then " + output + ": one Stop, then the route → " + outcome.message)
            }
            // Every incomplete or failing Stop answer: never retried, never routed, never Confirmed.
            let failedStops: [(String, BoundedCommand.Result)] = stopFailures + [
                ("still error", json(idle)),
                ("stopped, missing owned mute", json(#"{"ok":true,"state":"stopped","running":false,"busy":false}"#)),
                ("stopped, busy", json(#"{"ok":true,"state":"stopped","running":false,"busy":true,"ownsMonitorMute":false}"#)),
                ("stopped, nonzero exit", json(stopped, status: 1)),
                ("too large", .tooLarge)]
            for (name, answer) in failedStops {
                routed = []; recorder = Recorder([json(idle), answer])
                outcome = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: modes, transport: recorder.transport, route: route)
                precondition(recorder.calls == [["status"], ["stop"]] && routed.isEmpty && outcome.phase == .unknown
                             && outcome.message.hasSuffix("Audio wasn't switched."),
                             "Failed Start, then an incomplete Stop: " + name + " → " + outcome.message)
            }
            routed = []; recorder = Recorder([json(idle), .notExecutable])
            outcome = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: modes, transport: recorder.transport, route: route)
            precondition(routed.isEmpty && outcome.phase == .failedBeforeDispatch
                         && outcome.message == SpeakerSwitchText.couldNotStart("Scarlett to Headset Relay"))
            // Cancelled or expired during that status read: no Stop, no route.
            let idleCancelled = permission(600), idleExpiring = permission(10)
            for (member, expired) in [(idleCancelled, false), (idleExpiring, true)] {
                let hooked = Hooked([json(idle)])
                hooked.hooks[1] = { if expired { clock.now = 50 } else { member.invalidate() } }
                routed = []
                outcome = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: modes, authority: authority((UUID(), member)),
                                               transport: hooked.transport, route: route)
                precondition(hooked.calls == [["status"]] && routed.isEmpty && outcome.phase == .failedBeforeDispatch
                             && outcome.message == (expired ? SpeakerSwitchText.expired : SpeakerSwitchText.ended),
                             "Failed Start, then the request ended during status: nothing stopped")
                clock.now = 0
            }
        }
        // The Headset itself after a failed Start: its own Start runs; it never stops itself first.
        routed = []; recorder = Recorder([])
        precondition(SpeakerOutput.select("EPOS fixture", command: printfStart, leaving: ownModes, transport: recorder.transport, route: route).verified
                     && recorder.calls.isEmpty)
        // A clean stopped status still takes no Stop at all (also section 3).
        routed = []; recorder = Recorder([json(stopped)])
        precondition(SpeakerOutput.select("Bose fixture", command: nil, leaving: modes, transport: recorder.transport, route: route).verified
                     && recorder.calls == [["status"]] && routed == ["Bose fixture"])

        // 17. A success with no launch belongs only to the participants live at its final check
        //     (review r3, F2). Reads never retire age; no-effect failures keep their old ownership.
        clock.now = 0
        // a. Already selected (no write): the earlier participant expires during the device read.
        audio = FakeAudio(); audio.alreadySelected = true
        let readExpiring = permission(10), readLive = permission(100), readExpiringID = UUID(), readLiveID = UUID()
        let readPair = authority((readExpiringID, readExpiring), (readLiveID, readLive))
        audio.onDevices[1] = { clock.now = 50 }
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: [], authority: readPair,
                                       transport: Recorder([]).transport) { audio.router.switchTo($0, gate: $1) }
        precondition(outcome.verified && outcome.message == "Mac output already uses Scarlett fixture." && audio.writes == 0
                     && readPair.owns(readLiveID) && !readPair.owns(readExpiringID) && !readPair.hasLaunched
                     && readLive.deadline == 100 && readExpiring.deadline == 10,
                     "Already selected: only the live participant owns Confirmed, and no age is retired")
        // A matching request that joins after that observation is never lent the earlier result.
        let afterObservation = UUID()
        readPair.join(afterObservation, permission(100))
        precondition(!readPair.owns(afterObservation), "A late join does not own a result observed before it joined")
        clock.now = 0
        // b. Both expire, or the only one is cancelled, during the read: nothing Confirmed, and the
        //    nothing-happened failure still belongs to everyone (unchanged).
        audio = FakeAudio(); audio.alreadySelected = true
        let bothA = permission(10), bothB = permission(20), bothAID = UUID(), bothBID = UUID()
        let bothExpire = authority((bothAID, bothA), (bothBID, bothB))
        audio.onDevices[1] = { clock.now = 50 }
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: [], authority: bothExpire,
                                       transport: Recorder([]).transport) { audio.router.switchTo($0, gate: $1) }
        precondition(outcome.phase == .failedBeforeDispatch && outcome.message == SpeakerSwitchText.expired && audio.writes == 0
                     && bothExpire.owns(bothAID) && bothExpire.owns(bothBID))
        clock.now = 0
        // c. Typed Stop row without a follow-up, relay already cleanly stopped: no Stop, no route.
        //    One participant expires during the status read; only the live one owns Confirmed.
        let typedOnly = SpeakerDestinationCommand(executable: "/fixture/relayctl", arguments: ["stop"], expectedState: "stopped",
                                                  thenSelectOutput: false, provider: "scarlettRelayV1")
        var typedOnlySettings = settings
        typedOnlySettings.destinations[1].command = typedOnly
        let typedModes = typedOnlySettings.modeEndpoints
        precondition(typedOnlySettings.issue == nil && typedModes.count == 1)
        let statusExpiring = permission(10), statusLive = permission(100), statusExpiringID = UUID(), statusLiveID = UUID()
        let statusPair = authority((statusExpiringID, statusExpiring), (statusLiveID, statusLive))
        hooked = Hooked([json(stopped)])
        hooked.hooks[1] = { clock.now = 50 }
        routed = []
        outcome = SpeakerOutput.select("Scarlett fixture", command: typedOnly, leaving: typedModes, authority: statusPair,
                                       transport: hooked.transport, route: route)
        precondition(outcome.verified && outcome.message == "Scarlett to Headset Relay is already stopped." && hooked.calls == [["status"]]
                     && routed.isEmpty && statusPair.owns(statusLiveID) && !statusPair.owns(statusExpiringID)
                     && !statusPair.hasLaunched && statusLive.deadline == 100 && statusExpiring.deadline == 10,
                     "Typed Stop, clean status: only the participant live after the read owns Confirmed")
        clock.now = 0
        // d. Every participant expires, or is cancelled, during that status read: never Confirmed.
        for expire in [true, false] {
            let one = permission(10), two = permission(20)
            hooked = Hooked([json(stopped)])
            hooked.hooks[1] = { if expire { clock.now = 50 } else { one.invalidate(); two.invalidate() } }
            routed = []
            outcome = SpeakerOutput.select("Scarlett fixture", command: typedOnly, leaving: typedModes,
                                           authority: authority((UUID(), one), (UUID(), two)), transport: hooked.transport, route: route)
            precondition(!outcome.verified && outcome.phase == .failedBeforeDispatch && hooked.calls == [["status"]] && routed.isEmpty
                         && outcome.message == (expire ? SpeakerSwitchText.expired : SpeakerSwitchText.ended),
                         "Typed Stop, nobody live after the read: not Confirmed → " + outcome.message)
            clock.now = 0
        }
        // e. After a real Stop the carriers own the typed Stop row's result, as before.
        let stopCarrier = permission(100), stopCarrierID = UUID(), stopLate = permission(10), stopLateID = UUID()
        let stopPair = authority((stopLateID, stopLate), (stopCarrierID, stopCarrier))
        hooked = Hooked([json(running), json(stopped)])
        hooked.hooks[1] = { clock.now = 50 }
        outcome = SpeakerOutput.select("Scarlett fixture", command: typedOnly, leaving: typedModes, authority: stopPair,
                                       transport: hooked.transport, route: route)
        precondition(outcome.verified && hooked.calls == [["status"], ["stop"]] && stopPair.owns(stopCarrierID) && !stopPair.owns(stopLateID)
                     && stopCarrier.deadline == nil)
        clock.now = 0
        // f. A no-effect FAILURE after one participant expired still belongs to every participant.
        let failExpiring = permission(10), failLive = permission(100), failExpiringID = UUID(), failLiveID = UUID()
        let failPair = authority((failExpiringID, failExpiring), (failLiveID, failLive))
        hooked = Hooked([json("relay")])
        hooked.hooks[1] = { clock.now = 50 }
        outcome = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: modes, authority: failPair, transport: hooked.transport, route: route)
        precondition(outcome.phase == .failedBeforeDispatch && failPair.owns(failExpiringID) && failPair.owns(failLiveID))
        clock.now = 0

        // 18. Two bound relays in different working folders (review r3, F3). After the first one's
        //     verified Stop, every refusal for the second keeps "Stopped …" and is unknown. Only
        //     provider titles appear, never a saved path. Nothing routes, and the first relay is
        //     never stopped twice.
        final class ByEndpoint: @unchecked Sendable {
            var calls: [(folder: String?, arguments: [String])] = []
            var answers: [BoundedCommand.Result]
            var hooks: [Int: () -> Void] = [:]
            init(_ answers: [BoundedCommand.Result]) { self.answers = answers }
            var transport: SpeakerModeTransport {
                SpeakerModeTransport { endpoint, arguments, gate, _ in
                    guard gate.admit() else { return .expired }
                    self.calls.append((endpoint.workingDirectory, arguments)); gate.started()
                    self.hooks[self.calls.count]?()
                    precondition(!self.answers.isEmpty, "Unexpected provider call: \(arguments)")
                    return self.answers.removeFirst()
                }
            }
        }
        var pairSettings = settings
        pairSettings.destinations[0].command?.workingDirectory = "/fixture/first"
        pairSettings.destinations.append(.init(names: "Desk", output: "Desk fixture", command: moved.destinations[0].command))
        let twoModes = pairSettings.modeEndpoints
        precondition(twoModes.count == 2 && twoModes[0].workingDirectory == "/fixture/first" && twoModes[1].workingDirectory == "/fixture/other")
        let title = "Scarlett to Headset Relay", prefix = "Stopped Scarlett to Headset Relay. "
        let secondFailures: [(String, [BoundedCommand.Result], [[String]], String)] = [
            ("second status unreadable", [json(running), json(stopped), json("relay")], [["status"], ["stop"], ["status"]],
             SpeakerSwitchText.unreadable(title)),
            ("second status busy", [json(running), json(stopped), json(#"{"ok":true,"state":"running","running":true,"busy":true,"ownsMonitorMute":true}"#)],
             [["status"], ["stop"], ["status"]], SpeakerSwitchText.busy(title)),
            ("second status timed out", [json(running), json(stopped), .timedOut], [["status"], ["stop"], ["status"]],
             SpeakerSwitchText.unreadable(title)),
            ("second Stop timed out", [json(running), json(stopped), json(running), .timedOut],
             [["status"], ["stop"], ["status"], ["stop"]], SpeakerSwitchText.stopUnconfirmed(title)),
            ("second Stop malformed", [json(running), json(stopped), json(running), json("done")],
             [["status"], ["stop"], ["status"], ["stop"]], SpeakerSwitchText.stopUnconfirmed(title)),
            ("second Stop explains", [json(running), json(stopped), json(running),
                                      json(#"{"ok":false,"state":"busy","message":"Relay is busy"}"#, status: 1)],
             [["status"], ["stop"], ["status"], ["stop"]], SpeakerSwitchText.relayDetail(title, "Relay is busy")),
            ("second Stop could not start", [json(running), json(stopped), json(running), .notExecutable],
             [["status"], ["stop"], ["status"], ["stop"]], SpeakerSwitchText.couldNotStart(title)),
        ]
        for (name, answers, expectedCalls, reason) in secondFailures {
            let byEndpoint = ByEndpoint(answers)
            routed = []
            outcome = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: twoModes, transport: byEndpoint.transport, route: route)
            let firstStops = byEndpoint.calls.filter { $0.folder == "/fixture/first" && $0.arguments == ["stop"] }.count
            precondition(byEndpoint.calls.map(\.arguments) == expectedCalls && firstStops == 1 && routed.isEmpty
                         && outcome.phase == .unknown && outcome.message == prefix + reason && !outcome.message.contains("/fixture"),
                         "Second relay fails after the first stopped: " + name + " → " + outcome.message)
        }
        // Cancelled during the second relay's status: the existing partial result (unchanged).
        let secondCancelled = permission(600), cancelOnSecond = ByEndpoint([json(running), json(stopped), json(running)])
        cancelOnSecond.hooks[3] = { secondCancelled.invalidate() }
        routed = []
        outcome = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: twoModes, authority: authority((UUID(), secondCancelled)),
                                       transport: cancelOnSecond.transport, route: route)
        precondition(cancelOnSecond.calls.map(\.arguments) == [["status"], ["stop"], ["status"]] && routed.isEmpty
                     && outcome.phase == .unknown && outcome.message == SpeakerSwitchText.endedAfterStop([title]))
        // A first-relay refusal (nothing stopped yet) is unchanged: before dispatch, no prefix.
        let firstRefused = ByEndpoint([json("relay")])
        outcome = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: twoModes, transport: firstRefused.transport, route: route)
        precondition(outcome.phase == .failedBeforeDispatch && outcome.message == SpeakerSwitchText.unreadable(title)
                     && firstRefused.calls.count == 1)
        // Both relays stop cleanly: both are named, then the route.
        let bothStop = ByEndpoint([json(running), json(stopped), json(running), json(stopped)])
        routed = []
        outcome = SpeakerOutput.select("Kitchen fixture", command: nil, leaving: twoModes, transport: bothStop.transport, route: route)
        precondition(outcome.verified && routed == ["Kitchen fixture"]
                     && outcome.message == prefix + prefix + "Switched speakers to Kitchen fixture")

        // 19. An enabled command whose relay can't be resolved (review r3, F4). Spoken commands and
        //     receipts are off for the list, and GateModel refuses typed selection on this flag.
        //     Disabled and legacy rows keep working; an unrelated naming conflict doesn't trip it.
        var unresolved = settings
        unresolved.destinations[0].command?.provider = "someRelayV9"
        precondition(unresolved.hasUnresolvedModeProvider && unresolved.issue != nil && unresolved.modeEndpoints.isEmpty
                     && unresolved.commands.isEmpty && unresolved.receiptTarget("Computer") == nil,
                     "Unknown enabled provider: everything spoken is off and the flag is set")
        let reloaded = try! JSONDecoder().decode(SpeakerOutputSettings.self, from: JSONEncoder().encode(unresolved))
        precondition(reloaded == unresolved && reloaded.destinations[0].command?.provider == "someRelayV9" && reloaded.hasUnresolvedModeProvider,
                     "The saved list round-trips unchanged, so it can be corrected")
        var disabledUnknown = unresolved
        disabledUnknown.destinations[0].command?.enabled = false
        precondition(!disabledUnknown.hasUnresolvedModeProvider && disabledUnknown.issue == nil && disabledUnknown.modeEndpoints.isEmpty
                     && disabledUnknown.receiptTarget("Computer") == "scarlett fixture", "A disabled row is kept and unused")
        var legacyRows = settings
        legacyRows.destinations[0].command?.provider = nil
        precondition(!legacyRows.hasUnresolvedModeProvider && legacyRows.issue == nil && !settings.hasUnresolvedModeProvider)
        var invalidBound = settings
        invalidBound.destinations[0].command?.executable = "fixture/relayctl"
        precondition(invalidBound.hasUnresolvedModeProvider, "A provider on an invalid command can't be consulted either")
        var spellingConflict = legacyRows
        spellingConflict.destinations.append(.init(names: "Computer", output: "Other fixture"))
        precondition(spellingConflict.issue != nil && !spellingConflict.hasUnresolvedModeProvider,
                     "An unrelated naming conflict never blocks typed selection")

        // 13. Root's live-config handoff (8 December 2026). Until the verified handoff, Ethan's
        //     working config has an UNTYPED Scarlett row command `relayctl stop` and an unbound
        //     Headset Start. The new build must keep that working unchanged; the clean handoff
        //     is one atomic settings write that binds the Headset and removes that Stop (section 1).
        let printfStopped = SpeakerDestinationCommand(executable: "/usr/bin/printf", arguments: ["%s", stopped],
                                                      expectedState: "stopped", thenSelectOutput: true)
        var current = settings
        current.destinations[0].command?.provider = nil
        current.destinations[1].command = printfStopped
        precondition(current.issue == nil && current.modeEndpoints.isEmpty, "The current config has no typed mode yet")
        routed = []; recorder = Recorder([])
        outcome = SpeakerOutput.select("Scarlett fixture", command: printfStopped, leaving: current.modeEndpoints,
                                       transport: recorder.transport, route: route)
        precondition(outcome.verified && recorder.calls.isEmpty && routed == ["Scarlett fixture"],
                     "Before the handoff the saved Scarlett Stop runs exactly as today")
        // Non-atomic coexistence (bound Headset + untyped Stop): the untyped command is never matched
        // by its text, so it still runs as saved after the strict departure. This is why the
        // handoff removes it in the same write.
        var coexisting = current
        coexisting.destinations[0].command?.provider = "scarlettRelayV1"
        routed = []; recorder = Recorder([json(running), json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: printfStopped, leaving: coexisting.modeEndpoints,
                                       transport: recorder.transport, route: route)
        precondition(outcome.verified && recorder.calls == [["status"], ["stop"]] && routed == ["Scarlett fixture"])
        // A TYPED Stop row on the same relay is satisfied by the strict acknowledgement: one Stop at
        // most, never a second one from the row's own command.
        let typedStop = SpeakerDestinationCommand(executable: "/fixture/relayctl", arguments: ["stop"], expectedState: "stopped",
                                                  thenSelectOutput: true, provider: "scarlettRelayV1")
        var typed = settings
        typed.destinations[1].command = typedStop
        precondition(typed.issue == nil && typed.modeEndpoints.count == 1, "Headset Start and typed Stop are one endpoint")
        routed = []; recorder = Recorder([json(running), json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: typedStop, leaving: typed.modeEndpoints, transport: recorder.transport, route: route)
        precondition(outcome.verified && recorder.calls == [["status"], ["stop"]] && routed == ["Scarlett fixture"]
                     && outcome.message == "Stopped Scarlett to Headset Relay. Switched speakers to Scarlett fixture", "Typed Stop: one Stop")
        routed = []; recorder = Recorder([json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: typedStop, leaving: [], transport: recorder.transport, route: route)
        precondition(outcome.verified && recorder.calls == [["status"]] && routed == ["Scarlett fixture"]
                     && outcome.message.hasPrefix("Scarlett to Headset Relay is already stopped."),
                     "Typed Stop is always checked strictly, even when the snapshot omitted it")
        routed = []; recorder = Recorder([json(#"{"ok":true,"state":"stopped","running":false,"busy":false,"ownsMonitorMute":true}"#)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: typedStop, leaving: typed.modeEndpoints, transport: recorder.transport, route: route)
        precondition(!outcome.verified && recorder.calls == [["status"]] && routed.isEmpty, "Typed Stop refuses an owned mute")
        var noRoute = typedStop; noRoute.thenSelectOutput = false
        routed = []; recorder = Recorder([json(running), json(stopped)])
        outcome = SpeakerOutput.select("Scarlett fixture", command: noRoute, leaving: typed.modeEndpoints, transport: recorder.transport, route: route)
        precondition(outcome.verified && recorder.calls == [["status"], ["stop"]] && routed.isEmpty)

        // 12. End to end through the real bounded runner with harmless fixture scripts. The fake
        //     relay records its argv and flips to stopped only on `stop`. Repeated and revised
        //     requests: the second Computer sees stopped and sends no second Stop.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HChatRelayMode-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("relayctl")
        try! """
        #!/bin/sh
        dir=$(cd "$(dirname "$0")" && pwd)
        echo "$*" >> "$dir/calls"
        case "$1" in
          status) cat "$dir/state.json" ;;
          stop) if [ -f "$dir/stop-hangs" ]; then sleep 5; fi
                printf '%s' '\(stopped)' > "$dir/state.json"; cat "$dir/state.json" ;;
          *) exit 64 ;;
        esac
        """.write(to: script, atomically: true, encoding: .utf8)
        precondition(chmod(script.path, 0o700) == 0)
        func set(_ text: String) { try! text.write(to: folder.appendingPathComponent("state.json"), atomically: true, encoding: .utf8) }
        func calls() -> [String] {
            ((try? String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        var real = settings
        real.destinations[0].command?.executable = script.path
        let realModes = real.modeEndpoints
        set(running); routed = []
        precondition(SpeakerOutput.select("Scarlett fixture", command: nil, leaving: realModes, route: route).verified)
        precondition(SpeakerOutput.select("Scarlett fixture", command: nil, leaving: realModes, route: route).verified)
        precondition(calls() == ["status", "stop", "status"] && routed == ["Scarlett fixture", "Scarlett fixture"],
                     "Repeat request: one Stop, then a plain status read")
        // Headset again through the real runner: its own Start args are passed exactly, no status/stop.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("calls"))
        let ownStart = real.destinations[0].command!
        precondition(!SpeakerOutput.select("EPOS fixture", command: ownStart, leaving: realModes, route: route).verified)
        precondition(calls() == ["start --prepare-source --mute-monitors"], "Start argv is never rewritten or preceded by stop")
        // A hanging Stop is bounded, reported unknown and never retried.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("calls"))
        set(running); routed = []
        try! "".write(to: folder.appendingPathComponent("stop-hangs"), atomically: true, encoding: .utf8)
        let hanging = SpeakerOutput.select("Scarlett fixture", command: nil, leaving: realModes, transport: SpeakerModeTransport { endpoint, arguments, gate, _ in
            SpeakerModeTransport.process.run(endpoint, arguments, gate, arguments == ["stop"] ? 0.2 : 5)
        }, route: route)
        precondition(hanging.phase == .unknown && routed.isEmpty && calls() == ["status", "stop"], "Timed-out Stop: no retry, no route")
        print("Headset mode departure checks passed")
    }
}

// A fake final write for the tests: admits the gate at the simulated write and records the
// launch, exactly as the real runner and router do. False means the request ended first.
func fakeWrite(_ gate: SpeakerLaunchGate) -> Bool {
    guard gate.admit() else { return false }
    gate.started()
    return true
}
