// Exercise the real Mac-input selector and shared microphone choice with inert hardware.
// No microphone, speaker, permission prompt or Voice call is opened. — GPT-6.1 Sol
import Foundation
import CoreAudio

@main enum InputSwitchTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ condition: Bool, _ reason: String) { precondition(condition, reason); checks += 1 }
        let builtIn = MicrophoneInput(id: 1, uid: "test-built-in", name: "Built-in microphone")
        let headset = MicrophoneInput(id: 2, uid: "test-headset", name: "Headset microphone")
        var devices = [builtIn, headset], current: AudioDeviceID = 1, writes = 0
        var writeStatus: OSStatus = noErr, applies = true
        let selector = SystemInputSwitch(hardware: .init(devices: { devices }, current: { current }, select: {
            writes += 1
            if applies && writeStatus == noErr { current = $0 }
            return writeStatus
        }))
        check(selector.select(headset, permitted: { true }) == .confirmed && current == 2 && writes == 1, "One directional write selects the exact microphone")
        check(selector.select(headset, permitted: { true }) == .confirmed && writes == 1, "Already-selected microphone is a verified no-op")
        check(selector.select(builtIn, permitted: { false }) == .expired && writes == 1, "Expired or cancelled requests never write")
        check(selector.select(nil, permitted: { true }) == .unavailable && writes == 1, "Missing destination never guesses")
        devices = [builtIn]
        check(selector.select(headset, permitted: { true }) == .unavailable && writes == 1, "Disconnected destination is preserved, not replaced")
        devices = [builtIn, .init(id: 2, uid: "replacement", name: headset.name)]
        check(selector.select(headset, permitted: { true }) == .unavailable && writes == 1, "Reused device number or same name cannot redirect the command")
        devices = [builtIn, headset]; current = 1; applies = false
        check(selector.select(headset, permitted: { true }) == .unconfirmed && writes == 2, "Successful API return is not successful readback")
        writeStatus = -1
        check(selector.select(headset, permitted: { true }) == .failed && writes == 3, "Failed write never retries")
        writeStatus = noErr; applies = true
        var permits = 0
        check(selector.select(headset, permitted: { permits += 1; return permits == 1 }) == .expired && writes == 3, "Cancellation at final write edge prevents dispatch")
        // Visible finding 5 (GPT-6.2 Astra, 8 December 2026): the spoken owner's write evidence.
        // `wrote` is true exactly when the guarded select was invoked, whatever it returned;
        // the outcome is the same one select() reports. — Claude Opus 5.5
        current = 1; writeStatus = noErr; applies = true
        let selected = selector.attempt(headset, permitted: { true })
        check(selected == (.confirmed, true) && writes == 4 && current == 2, "A guarded select is a write")
        let observed = selector.attempt(headset, permitted: { true })
        check(observed == (.confirmed, false) && writes == 4, "Already selected confirms without a write")
        check(selector.attempt(builtIn, permitted: { false }) == (.expired, false) && writes == 4, "Expired: no write")
        check(selector.attempt(nil, permitted: { true }) == (.unavailable, false), "Missing: no write")
        current = 1; applies = false
        check(selector.attempt(headset, permitted: { true }) == (.unconfirmed, true) && writes == 5, "An unconfirmed select was still sent")
        writeStatus = -1
        check(selector.attempt(headset, permitted: { true }) == (.failed, true) && writes == 6, "A failed select call was still attempted")
        writeStatus = noErr; applies = true

        let suite = "HelloChat.InputSwitchTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let hardware = MicrophoneInputs.Hardware(devices: { devices }, systemDefault: { current })
        let command = MicrophoneInputs(defaults: defaults, hardware: hardware)
        let destination = MicrophoneInputs(defaults: defaults, hardware: hardware, storageKeys: .switchInput)
        check(defaults.object(forKey: SystemInputSwitch.useCommandMicrophoneKey) == nil, "Fresh install inherits command microphone")
        command.selectSingle(uid: headset.uid)
        destination.selectSingle(uid: builtIn.uid)
        check(command.selected == headset && destination.selected == builtIn, "Configuration stores remain independent")
        destination.addToPriority(headset); destination.addToPriority(builtIn); destination.setPriorityEnabled(true)
        check(destination.selected == headset && command.selected == headset, "Same priority resolver chooses first connected destination")
        devices = [builtIn]; command.refresh(); destination.refresh()
        check(destination.selected == builtIn && command.selected == nil, "Disconnected priority moves to next entry without replacing explicit command microphone")
        devices = [builtIn, headset]; destination.refresh()
        check(destination.selected == headset, "Reconnect restores priority order")
        let reloaded = MicrophoneInputs(defaults: defaults, hardware: hardware, storageKeys: .switchInput)
        check(reloaded.priority == destination.priority && reloaded.selectedUID == destination.selectedUID, "Destination persists through restart")
        destination.setPriorityEnabled(false)
        check(destination.selected == builtIn && command.selectedUID == headset.uid, "Turning priority off restores only the destination's own single choice")

        // GateModel runs the named-microphone upgrade before the phrase batches. — Claude Opus 5.5
        check(!SwitchInputNamedMicrophones.upgradeStockHeadsetPhrase(in: defaults), "A fresh install has no old command to upgrade")
        PhraseList.seedDefaults(in: defaults)
        check(SwitchInputNamedMicrophones.load(from: defaults).microphones.isEmpty, "A fresh install has no preconfigured microphone")
        check(PhraseSlot.switchInputPhrase.savedValue(in: defaults) == "Switch input", "The stock phrase is the prefix alone")
        let aliases = PhraseList.decode(defaults.object(forKey: PhraseList.defaultsKey))
        check(aliases[.switchInputPhrase] == nil, "The 3 December batch doesn't duplicate the new stock phrase")
        let configuration = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map {
            ($0, [$0.savedValue(in: defaults)] + (aliases[$0] ?? []))
        }))
        let dictionaries = PhraseDictionaries(savedByTrigger: [:], active: configuration)
        let patterns = PhraseSlot.allCases.flatMap { slot in configuration.phrases(for: slot).map {
            PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: dictionaries)
        } }
        let input = configuration.phrases(for: .switchInputPhrase).map {
            PhrasePattern(slot: .switchInputPhrase, text: $0, similar: true, dictionaries: dictionaries)
        }
        func accepts(_ text: String) -> Bool {
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: patterns))
            let accepted = detector.poll(at: 1, phrase: input[0].text, similar: true, rejectNegated: true,
                patterns: input, directOnly: true, collectOccurrences: true)
            check(!detector.poll(at: 2, phrase: input[0].text, similar: true, rejectNegated: true,
                patterns: input, directOnly: true, collectOccurrences: true), "The same input-prefix occurrence never replays")
            return accepted
        }
        // With no named microphones the bare phrase stays immediate, including the old wording.
        for text in ["Switch input", "Switch the input", "Switch microphone", "Would you kindly switch input",
                     "Go back, switch input, go forward", "Switch input headset"] {
            check(accepts(text), "Direct input command or mixed sequence accepted: " + text)
        }
        // Ethan's literal policy accepts a complete configured input phrase in reports and
        // negation; a different output prefix still cannot choose a microphone. Stale
        // expectations found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for text in ["Don't switch input", "I said switch input", "The phrase switch input"] {
            check(accepts(text), "Surrounding words do not veto the literal input prefix: " + text)
        }
        check(!accepts("Switch audio headset"), "The output prefix never becomes an input command")

        // Named microphones: one spoken list per exact device. — Claude Opus 5.5
        let headsetEntry = SwitchInputMicrophone(names: ["Headset", "Headphones"], uid: headset.uid, deviceName: headset.name)
        let laptopEntry = SwitchInputMicrophone(names: ["MacBook Pro", "Laptop"], uid: builtIn.uid, deviceName: builtIn.name)
        let deskEntry = SwitchInputMicrophone(names: ["Desk"], uid: SwitchInputMicrophone.commandMicrophone)
        let draft = SwitchInputMicrophone(names: ["Scarlett", ""])
        let named = SwitchInputNamedMicrophones(microphones: [headsetEntry, laptopEntry, deskEntry, draft])
        check(SwitchInputNamedMicrophones.prefixForms(input).contains("Switch microphone"), "Alternate prefix spellings extend named commands")
        check(SwitchInputNamedMicrophones.prefixForms(input.map { PhrasePattern(slot: .switchInputPhrase, text: $0.text, similar: false, dictionaries: dictionaries) }) == ["Switch input"],
              "Alternate spellings off leaves the typed prefixes")
        check(named.issue(prefixes: input) == nil, "Distinct names have no issue")
        check(named.hasIncomplete && named.complete.count == 3 && draft.spokenNames == ["Scarlett"], "A draft is kept but excluded")
        let commands = named.commands(prefixes: input)
        check(!commands.isEmpty && !commands.contains { PhraseList.key($0.pattern.text).hasSuffix("scarlett") },
              "A name without a microphone never matches")
        check(commands.allSatisfy { !$0.pattern.similar }, "Complete named phrases are exact")
        func dispatched(_ text: String) -> String? {
            var detector = StandaloneWake(speakerRoute: true)
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1)
            // Same call as StandaloneWake.dispatchSpeaker, which lives outside this test's sources:
            // every accepted occurrence is delivered in spoken order. — Claude Opus 5.5
            guard let first = commands.first,
                  detector.poll(at: 1, phrase: first.pattern.text, similar: false,
                                patterns: commands.map(\.pattern), directOnly: true, collectOccurrences: true) else { return nil }
            return detector.occurrences.compactMap { occurrence in
                occurrence.patternIndex.flatMap { commands.indices.contains($0) ? commands[$0].output : nil }
            }.last
        }
        let headsetID = headsetEntry.id.uuidString, laptopID = laptopEntry.id.uuidString
        check(dispatched("Switch input to headset") == headsetID, "Prefix, connector and name select the entry")
        check(dispatched("Switch input headphones") == headsetID, "Every name of one microphone selects it")
        check(dispatched("Switch microphone to the MacBook Pro") == laptopID, "Prefix spelling, connector and multiword name")
        check(dispatched("Switch input to headset. Switch input to laptop") == laptopID, "Both requests run in order; the last is the final input")
        check(dispatched("Switch input to desk") == deskEntry.id.uuidString, "A name can follow the command microphone")
        check(dispatched("Switch input to Scarlett") == nil, "An unconfigured name doesn't switch")
        check(dispatched("Switch audio to headset") == nil, "Another command's prefix stays separate")
        // LITERAL POLICY (Ethan, 6 December 2026): negation and mention no longer refuse a
        // complete named input request. Formerly negative INPUT-N1. — Claude Opus 5.5
        for text in ["Don't switch input to headset", "I said switch input to headset"] {
            check(dispatched(text) == headsetID, "A literal complete named request counts where it occurs: " + text)
        }

        // Resolution is by exact UID, without a fallback device.
        check(named.target(for: headsetID, commandMicrophone: builtIn, devices: devices) == headset, "Exact UID")
        check(named.target(for: deskEntry.id.uuidString, commandMicrophone: builtIn, devices: devices) == builtIn,
              "The command-microphone entry follows Home's choice")
        check(named.target(for: headsetID, commandMicrophone: builtIn, devices: [builtIn]) == nil, "A disconnected choice isn't replaced")
        check(named.target(for: draft.id.uuidString, commandMicrophone: builtIn, devices: devices) == nil, "A draft never resolves")
        check(named.target(for: UUID().uuidString, commandMicrophone: builtIn, devices: devices) == nil, "A removed entry never resolves")
        let writesBefore = writes
        check(selector.select(named.target(for: headsetID, commandMicrophone: builtIn, devices: [builtIn]), permitted: { true }) == .unavailable
              && writes == writesBefore, "A disconnected named microphone is reported, never written")

        // Names that could fire before their last word are refused for different devices only.
        var clash = named
        clash.microphones.append(SwitchInputMicrophone(names: ["Headset two"], uid: builtIn.uid))
        check(clash.issue(prefixes: input) == SwitchInputNamedMicrophones.distinctNamesMessage && clash.commands(prefixes: input).isEmpty,
              "Nested names for different microphones disable only the named commands")
        var sameDevice = named
        sameDevice.microphones.append(SwitchInputMicrophone(names: ["Headset mic"], uid: headset.uid))
        check(sameDevice.issue(prefixes: input) == nil, "Nested names for one microphone are harmless")

        // A bare phrase is accepted at utterance end only when its name slot, up to the next complete
        // configured command in the shared sequence, is empty (bar please/now) and no overlapping
        // named request owns it. Written stops no longer bound the slot. — Claude Opus 5.5
        func bare(_ text: String) -> [Bool] {
            let words = StandaloneWake.tokenize(text).0
            let sequence = DirectCommandSequence(text: text, patterns: input + commands.map(\.pattern))
            return input[0].matches(in: words).sorted { $0.start < $1.start }.map {
                SwitchInputNamedMicrophones.acceptsBarePhrase(words: words, nextCommand: sequence.after($0.end),
                                                              occurrence: $0.start..<$0.end, named: commands.map(\.pattern))
            }
        }
        check(bare("Switch input") == [true] && bare("Switch input please") == [true], "Bare phrase alone")
        check(bare("Switch input to headset") == [false], "A named request isn't also a bare one")
        check(bare("Switch input to Studio") == [false], "An unknown name never falls back")
        check(bare("Switch input. Okay") == [false], "A written stop no longer closes the name slot; an unknown trailing word never falls back")
        check(bare("Switch input. Headset.") == [false], "A split named request still wins")
        check(bare("Switch input to headset. Switch input") == [false, true], "A later bare request after a named one counts")
        check(bare("Switch input switch input to headset") == [true, false], "A later separate named request cannot erase an earlier bare one")

        namePluralChecks(check, named: named, input: input, owners: patterns, configuration: configuration,
                         headsetID: headsetID, laptopID: laptopID, devices: (headset.uid, builtIn.uid))

        // Saved form: round trip and forward-compatible decoding.
        named.save(to: defaults)
        check(SwitchInputNamedMicrophones.load(from: defaults) == named, "Named microphones persist through restart")
        let partial = try! JSONDecoder().decode(SwitchInputNamedMicrophones.self, from: Data(#"{"microphones":[{"names":["Headset"]}]}"#.utf8))
        check(partial.microphones.count == 1 && partial.microphones[0].uid == nil && !partial.microphones[0].isComplete,
              "Missing fields load as an incomplete draft")
        defaults.removeObject(forKey: SwitchInputNamedMicrophones.defaultsKey)

        upgradeChecks(check)
        print("InputSwitchTests: \(checks) checks passed")
    }

    // Named-microphone plurals (Ethan's missed “Switch audio headsets”, 5 December 2026): Switch
    // input's Plurals choice also hears each saved name with its plural, as Switch audio does.
    // Pure configuration and detection only; nothing is selected. — Claude Opus 5.5
    @MainActor static func namePluralChecks(_ check: (Bool, String) -> Void, named: SwitchInputNamedMicrophones, input: [PhrasePattern],
                                            owners: [PhrasePattern], configuration: PhraseConfiguration,
                                            headsetID: String, laptopID: String, devices: (headset: String, builtIn: String)) {
        func dispatch(_ text: String, _ commands: [(pattern: PhrasePattern, output: String)]) -> String? {
            var detector = StandaloneWake(speakerRoute: true)
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1)
            guard let first = commands.first,
                  detector.poll(at: 1, phrase: first.pattern.text, similar: false, rejectNegated: true,
                                patterns: commands.map(\.pattern), directOnly: true, embeddedCommand: true),
                  let index = detector.acceptedPatternIndex, commands.indices.contains(index) else { return nil }
            check(!detector.poll(at: 2, phrase: first.pattern.text, similar: false, rejectNegated: true,
                                 patterns: commands.map(\.pattern), directOnly: true, embeddedCommand: true),
                  "The same named/plural input occurrence never replays")
            return commands[index].output
        }
        let saved = named
        let plain = named.commands(prefixes: input)
        let plural = named.commands(prefixes: input, plurals: true, owners: owners)
        check(dispatch("Switch input to headsets", plain) == nil, "Before: a plural name wasn't heard")
        check(dispatch("Switch input to headsets", plural) == headsetID, "A plural name selects the same microphone")
        check(dispatch("Switch input headsets", plural) == headsetID && dispatch("Switch input to headset", plural) == headsetID,
              "Without a connector, and the singular still works")
        check(dispatch("Switch microphone to the MacBook Pros", plural) == laptopID, "A multiword name takes the plural of its last word")
        check(dispatch("Switch input to laptops", plural) == laptopID && dispatch("Switch input to desks", plural) != nil,
              "Every complete microphone's names take plurals")
        check(!plural.contains { PhraseList.key($0.pattern.text).hasSuffix("headphoness") || PhraseList.key($0.pattern.text).hasSuffix("scarletts") },
              "A name already ending in s, and a draft, take no plural")
        check(Set(plain.map { PhraseList.key($0.pattern.text) }).isSubset(of: Set(plural.map { PhraseList.key($0.pattern.text) })),
              "Plurals only add phrases")
        check(named == saved && named.microphones[0].names == ["Headset", "Headphones"], "Saved names are never rewritten")
        for text in ["Don't switch input to headsets", "I said switch input to headsets"] {
            check(dispatch(text, plural) == headsetID, "The complete literal plural input phrase selects its exact device: " + text)
        }
        for text in ["Switch audio to headsets", "Headsets are great"] {
            check(dispatch(text, plural) == nil, "A different prefix or a name without its command stays separate: " + text)
        }

        // Prefix plurals come from the prefix pattern's dictionaries; both combine. — Claude Opus 5.5
        let pluralDictionaries = PhraseDictionaries(savedByTrigger: [:], active: configuration, plurals: CommandPlurals())
        let pluralPrefixes = configuration.phrases(for: .switchInputPhrase).map {
            PhrasePattern(slot: .switchInputPhrase, text: $0, similar: true, dictionaries: pluralDictionaries)
        }
        check(dispatch("Switch inputs to headsets", named.commands(prefixes: pluralPrefixes, plurals: true, owners: owners)) == headsetID,
              "A plural prefix and a plural name together")

        // One request, revised from singular to plural, is one occurrence. — Claude Opus 5.5
        var revised = StandaloneWake(speakerRoute: true)
        revised.audio(level: 0.2, seconds: 0.1, at: 0)
        var selections: [String] = []
        for text in ["Switch input to headset", "Switch input to headsets", "Switch input to headsets."] {
            revised.update(text, at: 1)
            if let first = plural.first, revised.poll(at: 1, phrase: first.pattern.text, similar: false, rejectNegated: true,
                                                      patterns: plural.map(\.pattern), directOnly: true, embeddedCommand: true),
               let index = revised.acceptedPatternIndex { selections.append(plural[index].output) }
        }
        check(selections == [headsetID], "A singular-to-plural revision dispatches once")

        // Other owners keep their words: an explicit phrase reaching the plural word withholds it. — Claude Opus 5.5
        let owned = named.commands(prefixes: input, plurals: true, owners: owners + [PhrasePattern(text: "Headsets", similar: false)])
        check(dispatch("Switch input to headsets", owned) == nil && dispatch("Switch input to laptops", owned) == laptopID
              && dispatch("Switch input to headset", owned) == headsetID, "Only the owned plural is withheld")
        check(dispatch("Switch input to headsets", plural) == headsetID, "Owners matching earlier words (Switch, Switch input) don't block")
        let scripted = named.commands(prefixes: input, plurals: true, owners: owners, literalPhrases: ["Switch input to headsets and lights"])
        check(dispatch("Switch input to headsets", scripted) == nil && dispatch("Switch input to laptops", scripted) == laptopID,
              "A custom-script phrase keeps its words")
        check(named.commands(prefixes: input, plurals: true, owners: owners).count == plural.count, "Derivation is stable")

        // Explicit names win, and a plural never makes names ambiguous. — Claude Opus 5.5
        let explicit = SwitchInputNamedMicrophones(microphones: [SwitchInputMicrophone(names: ["Headset", "Headsets"], uid: devices.headset)])
        let explicitCommands = explicit.commands(prefixes: input, plurals: true, owners: owners)
        check(Set(explicitCommands.map { PhraseList.key($0.pattern.text) }).count == explicitCommands.count
              && explicitCommands.count == explicit.commands(prefixes: input).count, "A saved plural isn't generated again")
        let nearly = SwitchInputNamedMicrophones(microphones: [SwitchInputMicrophone(names: ["Study"], uid: devices.headset),
                                                               SwitchInputMicrophone(names: ["Studi"], uid: devices.builtIn),
                                                               SwitchInputMicrophone(names: ["Kitchen"], uid: SwitchInputMicrophone.commandMicrophone)])
        let nearlyCommands = nearly.commands(prefixes: input, plurals: true, owners: owners)
        check(nearly.issue(prefixes: input) == nil && !nearlyCommands.isEmpty
              && !nearlyCommands.contains { PhraseList.key($0.pattern.text).hasSuffix("studies") }
              && nearlyCommands.contains { PhraseList.key($0.pattern.text).hasSuffix("kitchens") },
              "“Studies” would start like “Studi” on another microphone, so only it is left out")
    }

    // The 3 December stock phrase becomes the new prefix plus an unchosen Headset entry. Settings only. — Claude Opus 5.5
    @MainActor static func upgradeChecks(_ check: (Bool, String) -> Void) {
        func fresh() -> (UserDefaults, String) {
            let suite = "HelloChat.InputSwitchUpgrade." + UUID().uuidString
            return (UserDefaults(suiteName: suite)!, suite)
        }
        let slot = PhraseSlot.switchInputPhrase
        let retiredKey = slot.rawValue + ":switchinputheadset"

        // Upgraded from the 3 December build: implicit stock primary, batch alias and saved spellings.
        let (implicit, implicitSuite) = fresh()
        defer { implicit.removePersistentDomain(forName: implicitSuite) }
        implicit.set(true, forKey: "switchInputPhrases20261203")
        implicit.set([slot.rawValue: ["Switch input", "Mic to desk"], "futureSlot": ["Kept"]], forKey: PhraseList.defaultsKey)
        implicit.set([slot.rawValue: ["Switch input to headset"], slot.rawValue + ":switchinput": ["Switch the input"],
                      "wakePhrase": ["Hey Chad"]], forKey: "phraseDictionaries")
        implicit.set(false, forKey: SystemInputSwitch.useCommandMicrophoneKey)
        implicit.set("saved-input", forKey: "switchInputDeviceUID")
        check(SwitchInputNamedMicrophones.upgradeStockHeadsetPhrase(in: implicit), "The stock 3 December command upgrades")
        PhraseList.seedDefaults(in: implicit)
        check(implicit.string(forKey: slot.rawValue) == nil && slot.savedValue(in: implicit) == "Switch input", "Primary becomes the prefix")
        let aliases = implicit.dictionary(forKey: PhraseList.defaultsKey) as? [String: [String]]
        check(aliases?[slot.rawValue] == ["Mic to desk"] && aliases?["futureSlot"] == ["Kept"], "Only the duplicate stock row goes")
        let spellings = implicit.dictionary(forKey: "phraseDictionaries") as? [String: [String]]
        check(spellings?[slot.rawValue] == ["Switch the input"], "The prefix keeps its saved spellings")
        check(spellings?[retiredKey] == ["Switch input to headset"], "The old phrase's spellings stay saved under its own text")
        check(spellings?["wakePhrase"] == ["Hey Chad"], "Other dictionaries are untouched")
        let upgraded = SwitchInputNamedMicrophones.load(from: implicit)
        check(upgraded.microphones.map(\.spokenNames) == [["Headset"]] && upgraded.microphones[0].uid == nil,
              "Headset is listed with no microphone chosen")
        check(implicit.object(forKey: SystemInputSwitch.useCommandMicrophoneKey) as? Bool == false
              && implicit.string(forKey: "switchInputDeviceUID") == "saved-input", "The phrase-alone destination is unchanged")
        check(!SwitchInputNamedMicrophones.upgradeStockHeadsetPhrase(in: implicit)
              && SwitchInputNamedMicrophones.load(from: implicit) == upgraded, "The upgrade runs once")

        // An explicitly saved stock primary from an earlier build.
        let (explicit, explicitSuite) = fresh()
        defer { explicit.removePersistentDomain(forName: explicitSuite) }
        explicit.set("Switch input headset", forKey: slot.rawValue)
        SwitchInputNamedMicrophones(microphones: [.init(names: ["headset"], uid: "keep")]).save(to: explicit)
        check(SwitchInputNamedMicrophones.upgradeStockHeadsetPhrase(in: explicit), "A saved stock primary upgrades")
        check(slot.savedValue(in: explicit) == "Switch input", "Saved stock primary becomes the prefix")
        let existing = SwitchInputNamedMicrophones.load(from: explicit)
        check(existing.microphones.count == 1 && existing.microphones[0].uid == "keep", "An existing Headset entry isn't duplicated or changed")

        // A custom primary is the user's choice.
        let (custom, customSuite) = fresh()
        defer { custom.removePersistentDomain(forName: customSuite) }
        custom.set(true, forKey: "switchInputPhrases20261203")
        custom.set("Mic to headset", forKey: slot.rawValue)
        check(!SwitchInputNamedMicrophones.upgradeStockHeadsetPhrase(in: custom), "A custom primary is left alone")
        check(custom.string(forKey: slot.rawValue) == "Mic to headset" && SwitchInputNamedMicrophones.load(from: custom).microphones.isEmpty,
              "No phrase or entry changes for a custom primary")
    }
}
