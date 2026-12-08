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
        let fake = audio.script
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
        // Destination actions use harmless child processes and an injected route,
        // never the live output helper or CoreAudio. — GPT-6.1 Sol
        let oldJSON = Data("{\"id\":\"00000000-0000-0000-0000-000000000001\",\"names\":\"Headset\",\"output\":\"Fixture\"}".utf8)
        precondition(try! JSONDecoder().decode(SpeakerDestination.self, from: oldJSON).command == nil)
        let start = SpeakerDestinationCommand(executable: "/usr/bin/printf", arguments: ["%s", "{\"ok\":true,\"state\":\"running\"}"], expectedState: "running")
        let stop = SpeakerDestinationCommand(executable: "/usr/bin/printf", arguments: ["%s", "{\"ok\":true,\"state\":\"stopped\"}"], expectedState: "stopped", thenSelectOutput: true)
        var routeCalls = 0
        func route(_ output: String, _ deadline: Double?) -> SpeakerSwitchOutcome { routeCalls += 1; return .init(phase: .confirmed, message: "Fixture route confirmed") }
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
        let completed = SpeakerOutput.select("Fixture", command: delayedPreparation, dispatchBefore: initialDeadline) { _, deadline in
            continuationRoutes += 1
            precondition(ProcessInfo.processInfo.systemUptime > initialDeadline, "Fixture preparation outlasts the initial admission deadline")
            if let deadline, ProcessInfo.processInfo.systemUptime > deadline {
                return .failure("The speaker request expired.", beforeDispatch: true)
            }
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
        print("Speaker output configuration, recognition, helper results and replacement command checks passed")
    }
}
