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

        PhraseList.seedDefaults(in: defaults)
        let aliases = PhraseList.decode(defaults.object(forKey: PhraseList.defaultsKey))
        let configuration = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map {
            ($0, [$0.savedValue(in: defaults)] + (aliases[$0] ?? []))
        }))
        let patterns = PhraseSlot.allCases.flatMap { slot in configuration.phrases(for: slot).map {
            PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: .init())
        } }
        let input = configuration.phrases(for: .switchInputPhrase).map {
            PhrasePattern(slot: .switchInputPhrase, text: $0, similar: true, dictionaries: .init())
        }
        func accepts(_ text: String) -> Bool {
            var detector = StandaloneWake()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1, commandSequence: DirectCommandSequence(text: text, patterns: patterns))
            return detector.poll(at: 1, phrase: input[0].text, similar: true, rejectNegated: true,
                patterns: input, directOnly: true, collectOccurrences: true)
        }
        for text in ["Switch input headset", "Switch input", "Switch input to headset", "Would you kindly switch input headset", "Go back, switch input headset, go forward"] {
            check(accepts(text), "Direct input command or mixed sequence accepted: " + text)
        }
        for text in ["Don't switch input headset", "I said switch input headset", "The phrase switch input headset", "Switch audio headset"] {
            check(!accepts(text), "Negation, mention and output command remain separate: " + text)
        }
        print("InputSwitchTests: \(checks) checks passed")
    }
}
