// Switch input selects the Mac's default microphone through Core Audio. The command's
// destination defaults to H Chat's current command microphone; device choices remain private.
// The injected boundary verifies routing without opening audio or changing a live call. — GPT-6.1 Sol
import CoreAudio
import Foundation

struct SystemInputSwitch {
    enum Outcome: Equatable {
        case confirmed, unavailable, expired, failed, unconfirmed
        var message: String {
            switch self {
            case .confirmed: return "Mac microphone selected"
            case .unavailable: return "Selected microphone isn't connected"
            case .expired: return "Input command arrived too late"
            case .failed: return "Couldn't change Mac microphone"
            case .unconfirmed: return "Mac microphone change couldn't be confirmed"
            }
        }
    }
    struct Hardware {
        var devices: () -> [MicrophoneInput]
        var current: () -> AudioDeviceID
        var select: (AudioDeviceID) -> OSStatus
    }
    let hardware: Hardware
    init(hardware: Hardware = .native) { self.hardware = hardware }

    // Ethan's “switch input headset” is directional: the saved microphone or first connected
    // priority entry, never a guessed headset. Do not change speakers or capture configuration.
    // Device numbers may be reused, so the current UID must still match at the write. — GPT-6.1 Sol
    func select(_ target: MicrophoneInput?, permitted: () -> Bool) -> Outcome {
        guard let target, hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return .unavailable }
        guard permitted() else { return .expired }
        if hardware.current() == target.id {
            return hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) ? .confirmed : .unavailable
        }
        guard hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return .unavailable }
        guard permitted() else { return .expired }
        guard hardware.select(target.id) == noErr else { return .failed }
        guard hardware.current() == target.id,
              hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return .unconfirmed }
        return .confirmed
    }

    static let useCommandMicrophoneKey = "switchInputUseCommandMicrophone"
}

// Ethan, 4 December 2026: “an input with all the spellings for all the inputs I use: the headset,
// the Scarlett, the MacBook Pro … I need to be able to configure microphones and inputs and being
// able to switch to them.” The 3 December command sent every phrase to one destination.
// Each entry here is one list of spoken names bound to one exact microphone UID. Switch input's
// own phrase rows stay the spoken prefixes. Nothing infers a device from its name, and no
// device is preconfigured. Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
struct SwitchInputMicrophone: Codable, Identifiable, Equatable {
    // An empty UID follows H Chat's command microphone; nil means not chosen yet. — Claude Opus 5.5
    static let commandMicrophone = ""
    var id: UUID
    var names: [String]
    var uid: String?
    // Last known device name, so a disconnected choice is still recognisable. — Claude Opus 5.5
    var deviceName: String

    init(id: UUID = UUID(), names: [String] = [""], uid: String? = nil, deviceName: String = "") {
        self.id = id; self.names = names; self.uid = uid; self.deviceName = deviceName
    }
    // A later build's missing field must not erase the whole saved list. — Claude Opus 5.5
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        names = try values.decodeIfPresent([String].self, forKey: .names) ?? []
        uid = try values.decodeIfPresent(String.self, forKey: .uid)
        deviceName = try values.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
    }
    // Blank rows stay visible while editing but never match. — Claude Opus 5.5
    var spokenNames: [String] {
        names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !PhraseMatcher.words($0).isEmpty }
    }
    var title: String { spokenNames.first ?? "" }
    var isComplete: Bool { uid != nil && !spokenNames.isEmpty }
    var followsCommandMicrophone: Bool { uid == Self.commandMicrophone }
}

// Saved named destinations for Switch input, compiled into explicit prefix + name phrases.
// This mirrors Switch audio's speaker model: a complete phrase is required, alternate
// spellings come only from the prefix's existing dictionary, and ambiguous names disable
// only these named commands. — Claude Opus 5.5
struct SwitchInputNamedMicrophones: Codable, Equatable {
    static let defaultsKey = "switchInputNamedMicrophones"
    static let distinctNamesMessage = "Names for different microphones must be distinct."
    // “Switch input Headset”, “Switch input to Headset”, “Switch input to the Headset”. — Claude Opus 5.5
    static let connectors = ["", " to", " to the"]
    var microphones: [SwitchInputMicrophone]

    init(microphones: [SwitchInputMicrophone] = []) { self.microphones = microphones }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        microphones = try values.decodeIfPresent([SwitchInputMicrophone].self, forKey: .microphones) ?? []
    }
    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: defaultsKey), let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }
    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
    // Incomplete rows are visible drafts. They neither match nor disable the others. — Claude Opus 5.5
    var complete: [SwitchInputMicrophone] { microphones.filter(\.isComplete) }
    var hasIncomplete: Bool { microphones.contains { !$0.isComplete } }

    // The configured Switch input rows plus their existing alternate spellings, in order.
    // Alternate spellings off leaves only the typed rows. — Claude Opus 5.5
    static func prefixForms(_ prefixes: [PhrasePattern]) -> [String] {
        var seen = Set<String>()
        return prefixes.flatMap {
            PhraseMatcher.knownSpellings(for: $0.text, similar: $0.similar, ending: false, dictionaries: $0.dictionaries)
        }.filter { form in
            let key = PhraseList.key(form)
            return !key.isEmpty && seen.insert(key).inserted
        }
    }

    // A name that starts another microphone's name could fire before its last word arrives.
    // Identical or nested names for the same destination are harmless. — Claude Opus 5.5
    func issue(prefixes: [PhrasePattern]) -> String? { issue(forms: Self.prefixForms(prefixes)) }
    private func issue(forms: [String]) -> String? {
        var names: [(words: [String], uid: String)] = []
        for entry in complete {
            guard let uid = entry.uid else { continue }
            for name in entry.spokenNames {
                let words = PhraseMatcher.words(name)
                if names.contains(where: { $0.uid != uid && (words.starts(with: $0.words) || $0.words.starts(with: words)) }) {
                    return Self.distinctNamesMessage
                }
                names.append((words, uid))
            }
        }
        // Different prefix/name combinations can also produce the same complete command.
        var phrases: [(key: String, uid: String)] = []
        for prefix in forms {
            for connector in Self.connectors {
                for name in names {
                    let key = PhraseList.key("\(prefix)\(connector) " + name.words.joined(separator: " "))
                    if phrases.contains(where: { $0.uid != name.uid && (key.hasPrefix($0.key) || $0.key.hasPrefix(key)) }) {
                        return Self.distinctNamesMessage
                    }
                    phrases.append((key, name.uid))
                }
            }
        }
        return nil
    }

    // The output is the entry's private ID. Neither UIDs nor names reach diagnostics. — Claude Opus 5.5
    func commands(prefixes: [PhrasePattern]) -> [(pattern: PhrasePattern, output: String)] {
        let forms = Self.prefixForms(prefixes)
        guard issue(forms: forms) == nil else { return [] }
        var result: [(pattern: PhrasePattern, output: String)] = [], seen = Set<String>()
        for prefix in forms {
            for connector in Self.connectors {
                for entry in complete {
                    for name in entry.spokenNames {
                        let phrase = "\(prefix)\(connector) \(name)"
                        if seen.insert(PhraseList.key(phrase)).inserted {
                            result.append((PhrasePattern(text: phrase, similar: false), entry.id.uuidString))
                        }
                    }
                }
            }
        }
        return result
    }

    func entry(for output: String) -> SwitchInputMicrophone? {
        microphones.first { $0.id.uuidString == output && $0.isComplete }
    }

    // An exact UID only. A disconnected or removed choice returns nil, which the selector
    // reports as unavailable instead of falling back to another microphone. — Claude Opus 5.5
    func target(for output: String, commandMicrophone: MicrophoneInput?, devices: [MicrophoneInput]) -> MicrophoneInput? {
        guard let entry = entry(for: output), let uid = entry.uid else { return nil }
        return uid == SwitchInputMicrophone.commandMicrophone ? commandMicrophone : devices.first { $0.uid == uid }
    }

    // With named microphones, “Switch input” is also the opening of “Switch input to Headset”.
    // GateModel checks a bare phrase only at the recognizer's existing utterance end, as bare
    // Unmute does; no timer is added. It must end its sentence (bar “please”/“now”), so an
    // unknown name such as “Switch input to Studio” never falls back to the default. A complete
    // named request at or after it in the same text supersedes it. — Claude Opus 5.5
    static func acceptsBarePhrase(words: [String], sentenceStarts: [Int], occurrence: Range<Int>,
                                  named: [PhrasePattern]) -> Bool {
        guard occurrence.lowerBound >= 0, occurrence.upperBound <= words.count, !occurrence.isEmpty else { return false }
        let stop = sentenceStarts.first { $0 >= occurrence.upperBound } ?? words.count
        guard words[occurrence.upperBound..<max(stop, occurrence.upperBound)].allSatisfy({ $0 == "please" || $0 == "now" }) else { return false }
        return !named.contains { pattern in pattern.matches(in: words).contains { $0.end > occurrence.lowerBound } }
    }

    // Upgrade the 3 December stock phrase once. Its prefix becomes the editable “Switch input”
    // row and its spoken name becomes a Headset entry with no microphone chosen, so Ethan
    // can pick the exact device without H Chat guessing one. Until then the bare prefix
    // keeps the old destination. Custom primaries, other rows, the microphone choice and
    // priority order are untouched. A saved Headset dictionary stays keyed to its old text.
    // Settings only: this never reads or changes the live route.
    // Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
    static let upgradeKey = "switchInputNamedMicrophones20261204"
    static let retiredStockPhrase = "Switch input headset"
    @discardableResult
    static func upgradeStockHeadsetPhrase(in defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: upgradeKey) else { return false }
        defer { defaults.set(true, forKey: upgradeKey) }
        let slot = PhraseSlot.switchInputPhrase
        let oldKey = PhraseList.key(retiredStockPhrase), newKey = PhraseList.key(slot.defaultText)
        let saved = defaults.string(forKey: slot.rawValue)
        // A fresh install has no evidence of the old command; the 3 December batch flag proves it ran.
        let stockInUse = saved.map { PhraseList.key($0) == oldKey } ?? defaults.bool(forKey: "switchInputPhrases20261203")
        guard stockInUse else { return false }
        if saved != nil { defaults.removeObject(forKey: slot.rawValue) }
        let savedAliases = defaults.object(forKey: PhraseList.defaultsKey)
        var aliases = PhraseList.decode(savedAliases)
        if let rows = aliases[slot] {
            aliases[slot] = rows.filter { ![oldKey, newKey].contains(PhraseList.key($0)) }
            defaults.set(PhraseList.encode(aliases, preserving: savedAliases), forKey: PhraseList.defaultsKey)
        }
        if let stored = defaults.dictionary(forKey: "phraseDictionaries") as? [String: [String]] {
            var dictionaries = stored
            let retired = slot.rawValue + ":" + oldKey, promoted = slot.rawValue + ":" + newKey
            if let old = dictionaries[slot.rawValue] {
                if dictionaries[retired] == nil { dictionaries[retired] = old }
                dictionaries[slot.rawValue] = nil
            }
            if let alias = dictionaries.removeValue(forKey: promoted) { dictionaries[slot.rawValue] = alias }
            if dictionaries != stored { defaults.set(dictionaries, forKey: "phraseDictionaries") }
        }
        var named = load(from: defaults)
        if !named.microphones.contains(where: { $0.spokenNames.contains { PhraseList.key($0) == "headset" } }) {
            named.microphones.append(SwitchInputMicrophone(names: ["Headset"]))
            named.save(to: defaults)
        }
        return true
    }
}

extension SystemInputSwitch.Hardware {
    static let native = Self(devices: MicrophoneInputs.available, current: MicrophoneInputs.defaultInputDevice, select: { device in
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = device
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &value)
    })
}
