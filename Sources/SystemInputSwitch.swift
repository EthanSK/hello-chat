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
        attempt(target, permitted: permitted).outcome
    }
    // Visible finding 5 (GPT-6.2 Astra, 8 December 2026): “already selected” and “selected it
    // now” both confirm, but only the second is a physical effect. `wrote` is true once the
    // guarded select below was invoked, whatever it returned, so spoken repeats can keep the
    // original first-effect deadline after a readback-only confirmation. The outcome, its
    // UID checks and the Agent Control contract are unchanged; only the spoken owner reads
    // `wrote`. Found by GPT-6.2 Astra. Fixed by Claude Opus 5.5. — Claude Opus 5.5
    func attempt(_ target: MicrophoneInput?, permitted: () -> Bool) -> (outcome: Outcome, wrote: Bool) {
        guard let target, hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return (.unavailable, false) }
        guard permitted() else { return (.expired, false) }
        if hardware.current() == target.id {
            return (hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) ? .confirmed : .unavailable, false)
        }
        guard hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return (.unavailable, false) }
        guard permitted() else { return (.expired, false) }
        guard hardware.select(target.id) == noErr else { return (.failed, true) }
        guard hardware.current() == target.id,
              hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return (.unconfirmed, true) }
        return (.confirmed, true)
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
    // Ethan, 4 December 2026: each device phrase pairing gets “a configurable ordered list of
    // fallback devices”. The chosen microphone stays `uid`, so saved pairings, their IDs and
    // older builds read exactly as before. `fallbacks` are further exact microphones tried in
    // order only when the chosen one isn't connected. They use the Command microphone's
    // MicrophonePriority rows and editing rules, not a second priority system. Nothing falls
    // back to the system default or a similarly named device. — Claude Opus 5.5
    static let fallbackLimit = 10
    var id: UUID
    var names: [String]
    var uid: String?
    // Last known device name, so a disconnected choice is still recognisable. — Claude Opus 5.5
    var deviceName: String
    private(set) var fallbacks: [MicrophonePriority.Entry]

    init(id: UUID = UUID(), names: [String] = [""], uid: String? = nil, deviceName: String = "",
         fallbacks: [MicrophonePriority.Entry] = []) {
        self.id = id; self.names = names; self.uid = uid; self.deviceName = deviceName
        self.fallbacks = Self.cleanFallbacks(fallbacks, chosen: uid)
    }
    private enum CodingKeys: String, CodingKey { case id, names, uid, deviceName, fallbacks }
    private struct StoredFallback: Codable { let uid: String; let name: String? }
    // A later build's missing field must not erase the whole saved list. A pairing saved before
    // fallbacks existed has none; an unreadable fallback list is dropped, not the pairing.
    // — Claude Opus 5.5
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        names = try values.decodeIfPresent([String].self, forKey: .names) ?? []
        uid = try values.decodeIfPresent(String.self, forKey: .uid)
        deviceName = try values.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        let stored = (try? values.decodeIfPresent([StoredFallback].self, forKey: .fallbacks)) ?? nil
        fallbacks = Self.cleanFallbacks((stored ?? []).map { .init(uid: $0.uid, name: $0.name ?? "") }, chosen: uid)
    }
    // The legacy fields keep their names and meaning; `fallbacks` is written only when present.
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(names, forKey: .names)
        try values.encodeIfPresent(uid, forKey: .uid)
        try values.encode(deviceName, forKey: .deviceName)
        if !fallbacks.isEmpty {
            try values.encode(fallbacks.map { StoredFallback(uid: $0.uid, name: $0.name) }, forKey: .fallbacks)
        }
    }
    /// Edits the fallbacks through the Command microphone's MicrophonePriority rules (add,
    /// move, remove, rename). The chosen microphone and repeats are never listed. — Claude Opus 5.5
    mutating func editFallbacks(_ change: (inout MicrophonePriority) -> Void) {
        var list = MicrophonePriority(enabled: true, entries: fallbacks)
        change(&list)
        fallbacks = Self.cleanFallbacks(list.entries, chosen: uid)
    }
    /// Choosing a microphone that was a fallback removes it from the fallbacks.
    mutating func choose(uid: String?, deviceName: String) {
        self.uid = uid; self.deviceName = deviceName
        fallbacks = Self.cleanFallbacks(fallbacks, chosen: uid)
    }
    private static func cleanFallbacks(_ entries: [MicrophonePriority.Entry], chosen: String?) -> [MicrophonePriority.Entry] {
        Array(MicrophonePriority(entries: entries).entries.filter { $0.uid != chosen }.prefix(fallbackLimit))
    }
    /// The chosen microphone if it's connected, otherwise the first connected fallback; nil when
    /// none is, so the selector refuses. The command microphone counts only while it's connected.
    /// — Claude Opus 5.5
    func resolve(commandMicrophone: MicrophoneInput?, devices: [MicrophoneInput]) -> (input: MicrophoneInput, fallback: Bool)? {
        guard isComplete, let uid else { return nil }
        let chosen = uid == Self.commandMicrophone
            ? commandMicrophone.flatMap { command in devices.first { MicrophoneRoute.sameInput($0, command) } }
            : devices.first { $0.uid == uid }
        if let chosen { return (chosen, false) }
        return MicrophoneRoute.firstConnected(fallbacks, devices: devices).map { ($0, true) }
    }
    /// What this pairing selects, in order. Two pairings with the same order are one destination.
    var destination: [String] { (uid.map { [$0] } ?? []) + fallbacks.map(\.uid) }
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
    // Identical or nested names for the same destination are harmless. A destination is the
    // chosen microphone plus its ordered fallbacks. — Claude Opus 5.5
    func issue(prefixes: [PhrasePattern]) -> String? { issue(forms: Self.prefixForms(prefixes)) }
    private func issue(forms: [String]) -> String? {
        var names: [(words: [String], uid: String)] = []
        for entry in complete {
            let uid = entry.destination.joined(separator: "\n")
            for name in entry.spokenNames {
                let words = PhraseMatcher.words(name)
                names.append((words, uid))
            }
        }
        // A trailing space preserves the original word-prefix rule (Mic vs Mic desk),
        // without making Mic a prefix of Microphone. Normalized words contain no spaces.
        if Self.hasConflictingPrefixes(names.map { ($0.words.joined(separator: " ") + " ", $0.uid) }) {
            return Self.distinctNamesMessage
        }
        // Different prefix/name combinations can also produce the same compact command.
        var phrases: [(key: String, uid: String)] = []
        for prefix in forms {
            for connector in Self.connectors {
                for name in names {
                    let key = PhraseList.key("\(prefix)\(connector) " + name.words.joined(separator: " "))
                    phrases.append((key, name.uid))
                }
            }
        }
        return Self.hasConflictingPrefixes(phrases) ? Self.distinctNamesMessage : nil
    }

    // The old all-pairs name/command scans stalled the MainActor at the supported agent limit.
    // Sort once so every longer key follows its prefixes; retain only the active prefix chain.
    // A valid chain has one destination, so its last owner suffices. Each key is pushed/popped
    // once, after O(n log n) sorting. Same conflict rules, no timer, capture or mutable index.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    private static func hasConflictingPrefixes(_ values: [(key: String, uid: String)]) -> Bool {
        var prefixes: [(key: String, uid: String)] = []
        for value in values.sorted(by: { $0.key < $1.key }) {
            while let previous = prefixes.last, !value.key.hasPrefix(previous.key) { prefixes.removeLast() }
            if let previous = prefixes.last, previous.uid != value.uid { return true }
            prefixes.append(value)
        }
        return false
    }

    // The output is the entry's private ID. Neither UIDs nor names reach diagnostics. — Claude Opus 5.5
    // `plurals` (Switch input's Plurals choice with alternate spellings on) also hears each name's
    // PluralForms.namePlural, as Switch audio does; see withNamePlurals. — Claude Opus 5.5
    func commands(prefixes: [PhrasePattern], plurals: Bool = false, owners: [PhrasePattern] = [],
                  literalPhrases: [String] = []) -> [(pattern: PhrasePattern, output: String)] {
        let forms = Self.prefixForms(prefixes)
        guard issue(forms: forms) == nil else { return [] }
        let named = plurals ? withNamePlurals(forms: forms, owners: owners, literalPhrases: literalPhrases) : self
        var result: [(pattern: PhrasePattern, output: String)] = [], seen = Set<String>()
        for prefix in forms {
            for connector in Self.connectors {
                for entry in named.complete {
                    for name in entry.spokenNames {
                        let phrase = "\(prefix)\(connector) \(name)"
                        if seen.insert(PhraseList.key(phrase)).inserted {
                            // OI-196: the spoken name is this command's destination argument.
                            result.append((PhrasePattern(text: phrase, similar: false,
                                targetOwner: "input:" + entry.destination.joined(separator: "\n"))
                                .presentingDestination(prefix: prefix, connector: connector), entry.id.uuidString))
                        }
                    }
                }
            }
        }
        return result
    }

    // A derived copy whose complete pairings also list each name's plural (“Headset” →
    // “Headsets”), for Ethan's “The plural version of any word should trigger it” (5 December
    // 2026). Saved names are never rewritten. A plural is skipped when a saved name already has
    // those words, when a phrase it forms lies inside a custom-script phrase, or when another
    // command (`owners`: the other configured phrases and Switch audio phrases) matches words
    // reaching the plural. Only matches reaching that last word count: one ending earlier also
    // matches the singular phrase, which is existing behavior a plural must not newly block.
    // The plurals are then validated together, falling back to one at a time in saved order, so
    // a plural never makes the names ambiguous or disables them. — Claude Opus 5.5
    private func withNamePlurals(forms: [String], owners: [PhrasePattern], literalPhrases: [String]) -> Self {
        var claimed = Set(complete.flatMap(\.spokenNames).map(PhraseList.key))
        var candidates: [(entry: Int, plural: String)] = []
        for (index, entry) in microphones.enumerated() where entry.isComplete {
            for name in entry.spokenNames {
                if let plural = PluralForms.namePlural(of: name), claimed.insert(PhraseList.key(plural)).inserted {
                    candidates.append((index, plural))
                }
            }
        }
        guard !candidates.isEmpty else { return self }
        // Index the owners' finite spellings once, as Switch audio's conflict check does, so the
        // real matcher runs only for an owner whose spelling equals a phrase's final words. — Claude Opus 5.5
        var ownersBySpelling: [String: [Int]] = [:]
        for (index, owner) in owners.enumerated() {
            let spellings = PhraseMatcher.knownSpellings(for: owner.text, similar: owner.similar, ending: owner.ending, dictionaries: owner.dictionaries)
            for key in Set(spellings.map(PhraseList.key)) { ownersBySpelling[key, default: []].append(index) }
        }
        func ownedElsewhere(_ phrase: String) -> Bool {
            let words = PhraseMatcher.words(phrase)
            var suffix = "", possible = Set<Int>()
            for word in words.reversed() {
                suffix = word + suffix
                possible.formUnion(ownersBySpelling[suffix] ?? [])
            }
            return possible.contains { owners[$0].matches(in: words).contains { $0.end == words.count } }
        }
        let additions = candidates.filter { candidate in
            !forms.contains { form in
                Self.connectors.contains { connector in
                    let phrase = "\(form)\(connector) \(candidate.plural)"
                    return PluralForms.appears(phrase, inAny: literalPhrases) || ownedElsewhere(phrase)
                }
            }
        }
        func adding(_ chosen: ArraySlice<(entry: Int, plural: String)>, to named: Self) -> Self {
            var next = named
            for addition in chosen { next.microphones[addition.entry].names.append(addition.plural) }
            return next
        }
        guard !additions.isEmpty else { return self }
        let all = adding(additions[...], to: self)
        if all.issue(forms: forms) == nil { return all }
        var named = self
        for index in additions.indices {
            let next = adding(additions[index...index], to: named)
            if next.issue(forms: forms) == nil { named = next }
        }
        return named
    }

    // One complete replacement list from Agent Control (settings.namedMicrophones), validated
    // against the devices connected now. A UID must be connected, "" for the command microphone
    // (chosen only), or already saved for that pairing, so a disconnected choice can be kept but
    // never invented. Omitted `fallbacks` keep the pairing's saved order. Names and ambiguity
    // are checked by the caller with the same rule as the editor. — Claude Opus 5.5
    enum AgentEditError: Error, Equatable { case invalid(String), unavailable(String) }
    static func agentEdit(rows: [[String: Any]], saved: Self, devices: [MicrophoneInput]) -> Result<Self, AgentEditError> {
        var entries: [SwitchInputMicrophone] = []
        for row in rows {
            let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
            let names = (row["names"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !PhraseMatcher.words($0).isEmpty }
            guard !names.isEmpty else { return .failure(.invalid("Each microphone needs at least one name with letters or numbers.")) }
            let previous = saved.microphones.first { $0.id == id }
            let uid = row["uid"] as? String
            var deviceName = ""
            if let uid, !uid.isEmpty {
                if let device = devices.first(where: { $0.uid == uid }) { deviceName = device.name }
                else if previous?.uid == uid { deviceName = previous?.deviceName ?? "" }
                else if let kept = previous?.fallbacks.first(where: { $0.uid == uid }) { deviceName = kept.name }
                else { return .failure(.unavailable("Unknown microphone. Read devices for current microphone UIDs.")) }
            }
            var fallbacks = previous?.fallbacks ?? []
            if let requested = row["fallbacks"] as? [String] {
                if let uid, requested.contains(uid) { return .failure(.invalid("A fallback repeats the chosen microphone.")) }
                fallbacks = []
                for fallback in requested {
                    if let device = devices.first(where: { $0.uid == fallback }) { fallbacks.append(.init(uid: device.uid, name: device.name)) }
                    else if let kept = previous?.fallbacks.first(where: { $0.uid == fallback }) { fallbacks.append(kept) }
                    else if previous?.uid == fallback, let previous { fallbacks.append(.init(uid: fallback, name: previous.deviceName)) }
                    else { return .failure(.unavailable("Unknown fallback microphone. Read devices for current microphone UIDs.")) }
                }
            }
            entries.append(SwitchInputMicrophone(id: id, names: names, uid: uid, deviceName: deviceName, fallbacks: fallbacks))
        }
        return .success(Self(microphones: entries))
    }

    func entry(for output: String) -> SwitchInputMicrophone? {
        microphones.first { $0.id.uuidString == output && $0.isComplete }
    }

    // Exact UIDs only: the chosen microphone, then that pairing's own fallbacks in order. With
    // none connected, or a removed pairing, this returns nil and the selector reports it
    // unavailable instead of guessing another microphone. — Claude Opus 5.5
    func target(for output: String, commandMicrophone: MicrophoneInput?, devices: [MicrophoneInput]) -> MicrophoneInput? {
        resolution(for: output, commandMicrophone: commandMicrophone, devices: devices)?.input
    }
    func resolution(for output: String, commandMicrophone: MicrophoneInput?, devices: [MicrophoneInput]) -> (input: MicrophoneInput, fallback: Bool)? {
        entry(for: output)?.resolve(commandMicrophone: commandMicrophone, devices: devices)
    }

    // With named microphones, “Switch input” is also the opening of “Switch input to Headset”.
    // GateModel checks a bare phrase only at the recognizer's existing utterance end, as bare
    // Unmute does; no timer is added. The words after it, up to the next complete configured
    // command (`nextCommand`, from the shared sequence), are its argument slot: anything other
    // than “please”/“now” there is an incomplete or unknown name, such as “Switch input to
    // Studio”, which never falls back to the default. Written punctuation no longer bounds it.
    // Only a complete named request that overlaps it owns its words; a later, separate
    // named request cannot erase an earlier independent bare one. — Claude Opus 5.5
    static func acceptsBarePhrase(words: [String], nextCommand: Int?, occurrence: Range<Int>,
                                  named: [PhrasePattern]) -> Bool {
        guard occurrence.lowerBound >= 0, occurrence.upperBound <= words.count, !occurrence.isEmpty else { return false }
        let stop = min(words.count, max(occurrence.upperBound, nextCommand ?? words.count))
        guard words[occurrence.upperBound..<stop].allSatisfy({ $0 == "please" || $0 == "now" }) else { return false }
        return !named.contains { pattern in pattern.matches(in: words).contains { ($0.start..<$0.end).overlaps(occurrence) } }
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
