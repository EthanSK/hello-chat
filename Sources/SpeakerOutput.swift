// Configurable spoken speaker destinations and the existing microphone-preserving routing helper.
import Foundation
import Darwin

struct SpeakerDestination: Codable, Identifiable, Equatable {
    var id = UUID()
    var names: String
    var output: String
    var command: SpeakerDestinationCommand? = nil
}

// Ethan's per-output custom CLI replaces normal default-output selection. Only
// saved executable/arguments are used; recognized words never enter a shell.
// — GPT-6.1 Sol
struct SpeakerDestinationCommand: Codable, Equatable {
    var executable: String
    var arguments: [String] = []
    var workingDirectory: String? = nil
    var expectedState: String? = nil
    var thenSelectOutput: Bool? = nil
    var enabled: Bool? = nil
    var isEnabled: Bool { enabled != false }

    var issue: String? {
        guard isEnabled else { return nil }
        guard executable.hasPrefix("/"), !executable.contains("\0"), executable.count <= 4096 else {
            return "Enter a full command path starting with /."
        }
        guard arguments.count <= 64, arguments.allSatisfy({ $0.count <= 4096 && !$0.contains("\0") }),
              workingDirectory.map({ $0.hasPrefix("/") && !$0.contains("\0") && $0.count <= 4096 }) != false,
              expectedState.map({ !$0.isEmpty && $0.count <= 128 && !$0.contains("\0") }) != false else {
            return "Check the command arguments, folder and expected state."
        }
        return nil
    }

    // Bounded stdio uses the same native poll/termination pattern as the existing
    // Codex config client. A failed/uncertain script never falls back to routing.
    // — GPT-6.1 Sol
    func run(dispatchBefore: Double? = nil, timeout: TimeInterval = 30) -> SpeakerSwitchOutcome {
        guard isEnabled, issue == nil, FileManager.default.isExecutableFile(atPath: executable) else {
            return .failure("The output command isn't an executable file.", beforeDispatch: true)
        }
        let process = Process(), pipe = Pipe(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in done.signal() }
        let deadline = ProcessInfo.processInfo.systemUptime + max(0.01, min(timeout, 30))
        defer {
            if process.isRunning {
                process.terminate()
                if done.wait(timeout: .now() + 1) != .success, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        do {
            guard dispatchBefore.map({ ProcessInfo.processInfo.systemUptime <= $0 }) != false else {
                return .failure("The output command expired.", beforeDispatch: true)
            }
            try process.run()
        } catch { return .failure("Couldn't start the output command.", beforeDispatch: true) }
        try? pipe.fileHandleForWriting.close()
        let fd = pipe.fileHandleForReading.fileDescriptor
        var data = Data(), bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return .failure("The output command timed out. Its effect is unconfirmed.") }
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&item, 1, Int32(ceil(remaining * 1000)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return .failure("The output command timed out. Its effect is unconfirmed.") }
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { return .failure("Couldn't read the output command result.") }
            if count == 0 { break }
            guard data.count + count <= 65536 else { return .failure("The output command returned too much text. Its effect is unconfirmed.") }
            data.append(contentsOf: bytes.prefix(count))
        }
        guard done.wait(timeout: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime)) == .success,
              process.terminationReason == .exit else {
            return .failure("The output command didn't finish successfully. Its effect is unconfirmed.")
        }
        struct Result: Decodable { let ok: Bool; let state: String?; let message: String? }
        let result = try? JSONDecoder().decode(Result.self, from: data)
        if process.terminationStatus != 0 {
            // A configured relay can explain a permission refusal in its JSON.
            // Keep that bounded display text separate from confirmation; never retry.
            // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            if result?.ok == false, let message = result?.message {
                let readable = message.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
                    .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
                let detail = String(String.UnicodeScalarView(readable)).prefix(240)
                if !detail.isEmpty { return .failure("Output command: \(detail)") }
            }
            return .failure("The output command didn't finish successfully. Its effect is unconfirmed.")
        }
        if let expectedState {
            guard let result, result.ok, result.state == expectedState else {
                return .failure("The output command didn't confirm the expected state.")
            }
        }
        return .init(phase: expectedState == nil ? .submitted : .confirmed,
                     message: expectedState.map { "Output command confirmed: \($0)." } ?? "Output command completed. Audio routing wasn't checked.")
    }
}

struct SpeakerOutputSettings: Codable, Equatable {
    static let defaultsKey = "speakerOutputSettings"
    private static let previousPrefixes = "Switch speakers\nSwitch audio\nChange audio"
    private static let singularPrefixes = previousPrefixes + "\nSwitch speaker"
    private static let returnPrefixes = singularPrefixes + "\nSwitch back"
    private static let outputPrimaryPrefixes = "Switch output\n" + returnPrefixes
    static let defaultPrefixes = "Switch audio\nSwitch output\nSwitch speakers\nChange audio\nSwitch speaker\nSwitch back"
    var prefixes = defaultPrefixes
    var destinations: [SpeakerDestination] = []
    var prefixSpellings: [String: [String]]?

    static func builtInSpellings(for prefix: String) -> [String] {
        switch PhraseList.key(prefix) {
        case "switchoutput": return ["Switch the output", "Change output"]
        case "switchspeakers": return ["Switch the speakers", "Change speakers"]
        case "switchspeaker": return ["Switch the speaker", "Change speaker"]
        case "switchaudio": return ["Switch the audio", "Switch output"]
        case "changeaudio": return ["Change the audio", "Change output"]
        case "switchback": return ["Switch back over"]
        default: return []
        }
    }

    func cleaned() -> Self {
        var settings = self
        let rows = Self.lines(prefixes)
        settings.prefixes = rows.joined(separator: "\n")
        let keys = Set(rows.map(PhraseList.key))
        settings.prefixSpellings = prefixSpellings?.filter { keys.contains($0.key) }
        if settings.prefixSpellings?.isEmpty == true { settings.prefixSpellings = nil }
        for index in settings.destinations.indices {
            settings.destinations[index].names = Self.lines(destinations[index].names).joined(separator: "\n")
        }
        return settings
    }

    // A shipped spelling must never switch off previously valid commands.
    // `plurals` (Switch audio's default-on Plurals choice) also adds each prefix's and
    // spelling's PluralForms, such as “Switch outputs”, under the same rule: one at a time,
    // kept only when it adds no ambiguity or conflict. Since 5 December it also adds each
    // speaker name's PluralForms.namePlural (“Headset” → “Headsets”) the same way. The result
    // is a derived copy; saved prefixes, names and spelling lists are never rewritten.
    // — Claude Opus 5.5
    func omittingConflictingBuiltIns(avoiding otherPatterns: [PhrasePattern], plurals: Bool = false, literalPhrases: [String] = []) -> Self {
        var conflicts = SpeakerPhraseConflicts(otherPatterns)
        var settings = self
        let stockPrefixes = Self.lines(prefixes).filter { prefixSpellings?[PhraseList.key($0)] == nil }
        var overrides = prefixSpellings ?? [:]
        for prefix in stockPrefixes { overrides[PhraseList.key(prefix)] = [] }
        settings.prefixSpellings = overrides
        for prefix in stockPrefixes {
            let key = PhraseList.key(prefix)
            for spelling in Self.builtInSpellings(for: prefix) {
                settings.prefixSpellings?[key, default: []].append(spelling)
                if settings.issue != nil || settings.conflictingPhrase(using: &conflicts, alternateSpellings: true) != nil {
                    settings.prefixSpellings?[key]?.removeLast()
                }
            }
        }
        guard plurals else { return settings }
        var known = Set(settings.prefixForms(alternateSpellings: true).map { PhraseList.key($0.text) })
        for prefix in Self.lines(prefixes) {
            let key = PhraseList.key(prefix)
            let listed = settings.prefixSpellings?[key] ?? []
            for plural in ([prefix] + listed).compactMap(PluralForms.plural(of:))
            where known.insert(PhraseList.key(plural)).inserted && !PluralForms.appears(plural, inAny: literalPhrases) {
                settings.prefixSpellings?[key, default: []].append(plural)
                if settings.issue != nil || settings.conflictingPhrase(using: &conflicts, alternateSpellings: true) != nil {
                    settings.prefixSpellings?[key]?.removeLast()
                }
            }
        }
        return settings.addingNamePlurals(conflicts: &conflicts, literalPhrases: literalPhrases)
    }

    // Ethan's missed “Switch audio headsets” (5 December 2026, 00:26:17 GMT): the prefix was
    // pluralised but the saved name “Headset” was matched only exactly. A name's plural is
    // skipped when any saved name already has those words, and when any command it would form
    // lies inside a custom-script phrase. The remaining plurals are first validated together:
    // ambiguity and conflicts only grow as phrases are added, so when all of them pass, adding
    // them one at a time would keep every one, and the usual case pays for one validation.
    // Otherwise each is tried in saved order and kept only when it adds no ambiguity or
    // conflict, so a plural can never disable a valid speaker command.
    // Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
    private func addingNamePlurals(conflicts: inout SpeakerPhraseConflicts, literalPhrases: [String]) -> Self {
        var claimed = Set(destinations.flatMap { Self.lines($0.names) }.map(PhraseList.key))
        let forms = prefixForms(alternateSpellings: true)
        var additions: [(destination: Int, plural: String)] = []
        for (index, destination) in destinations.enumerated() {
            for name in Self.lines(destination.names) {
                guard let plural = PluralForms.namePlural(of: name), claimed.insert(PhraseList.key(plural)).inserted,
                      !forms.contains(where: { PluralForms.appears("\($0.text)\($0.connector) \(plural)", inAny: literalPhrases) })
                else { continue }
                additions.append((index, plural))
            }
        }
        func adding(_ chosen: ArraySlice<(destination: Int, plural: String)>, to settings: Self) -> Self {
            var next = settings
            for addition in chosen { next.destinations[addition.destination].names += "\n" + addition.plural }
            return next
        }
        guard !additions.isEmpty else { return self }
        let all = adding(additions[...], to: self)
        if all.issue == nil, all.conflictingPhrase(using: &conflicts, alternateSpellings: true) == nil { return all }
        // An already invalid list can't gain anything; skip the per-name checks. — Claude Opus 5.5
        guard issue == nil, conflictingPhrase(using: &conflicts, alternateSpellings: true) == nil else { return self }
        var settings = self
        for index in additions.indices {
            let next = adding(additions[index...index], to: settings)
            if next.issue == nil, next.conflictingPhrase(using: &conflicts, alternateSpellings: true) == nil { settings = next }
        }
        return settings
    }

    private func prefixForms(alternateSpellings: Bool) -> [(text: String, connector: String)] {
        Self.lines(prefixes).flatMap { prefix in
            let alternate = prefixSpellings?[PhraseList.key(prefix)] ?? Self.builtInSpellings(for: prefix)
            let forms = alternateSpellings ? [prefix] + alternate : [prefix]
            return forms.flatMap { form in
                Self.connectors(for: prefix).map { (form, $0) }
            }
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: defaultsKey), let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }
    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
    // Upgrade the original editable prefix list once. A custom list or a later deletion wins.
    func upgradingDefaultPrefixes(in defaults: UserDefaults, avoiding otherPatterns: [PhrasePattern]) -> Self? {
        let originalUpgrade = "speakerSingularPrefix20261120"
        let returnUpgrade = "speakerReturnPrefix20261122"
        guard !defaults.bool(forKey: returnUpgrade) else { return nil }
        let isOriginal = !defaults.bool(forKey: originalUpgrade) && prefixes == Self.previousPrefixes
        defer {
            defaults.set(true, forKey: originalUpgrade)
            defaults.set(true, forKey: returnUpgrade)
        }
        guard isOriginal || prefixes == Self.singularPrefixes else { return nil }
        var upgraded = self
        upgraded.prefixes = Self.defaultPrefixes
        let effective = upgraded.omittingConflictingBuiltIns(avoiding: otherPatterns)
        guard effective.issue == nil, effective.conflictingPhrase(with: otherPatterns) == nil else { return nil }
        upgraded.save(to: defaults)
        return upgraded
    }
    // Promote Ethan's “Switch audio” on stock lists while keeping the older phrases usable
    // with alternate spellings off. A previously removed “Switch output” stays removed.
    func promotingAudioDefault(in defaults: UserDefaults, avoiding otherPatterns: [PhrasePattern]) -> Self? {
        let key = "speakerAudioPrimary20261201"
        guard !defaults.bool(forKey: key) else { return nil }
        defer { defaults.set(true, forKey: key) }
        let needsOutputAlias = prefixes == Self.returnPrefixes && !defaults.bool(forKey: "speakerOutputPrimary20261128")
        guard prefixes == Self.outputPrimaryPrefixes || needsOutputAlias else { return nil }
        var next = self
        next.prefixes = Self.defaultPrefixes
        let effective = next.omittingConflictingBuiltIns(avoiding: otherPatterns)
        guard effective.issue == nil, effective.conflictingPhrase(with: otherPatterns) == nil else { return nil }
        next.save(to: defaults)
        return next
    }
    // Ethan wants requested dictionary additions in every build, not only his local settings.
    // Upgrade aliases on the configured headset once, without inserting personal hardware.
    // Other destinations and later deletions win. Found by Gemini 4 Neon.
    // Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func addingHeadsetDefault(in defaults: UserDefaults, avoiding otherPatterns: [PhrasePattern]) -> Self? {
        let key = "speakerHeadsetDefault20261128"
        guard !defaults.bool(forKey: key) else { return nil }
        let output = "JLab GO Work Pop"
        guard let index = destinations.firstIndex(where: { $0.output == output }) else { return nil }
        defer { defaults.set(true, forKey: key) }
        var next = self
        for name in ["Headset", "Headphones", "JLab", output] where !Self.lines(next.destinations[index].names).contains(name) {
            let before = next.destinations[index].names
            next.destinations[index].names = ([before, name].filter { !$0.isEmpty }).joined(separator: "\n")
            if next.issue != nil || next.conflictingPhrase(with: otherPatterns) != nil { next.destinations[index].names = before }
        }
        if next.destinations[index].names.isEmpty { next.destinations.remove(at: index) }
        guard next != self else { return nil }
        next.save(to: defaults)
        return next
    }
    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !PhraseMatcher.words($0).isEmpty }
    }
    // “Switch back now to the kitchen speakers” must still name a configured output.
    // A bare “switch back” never chooses a previous or inferred device.
    private static func connectors(for prefix: String) -> [String] {
        PhraseMatcher.words(prefix) == ["switch", "back"]
            ? [" to", " to the", " now to", " now to the"]
            : ["", " to"]
    }
    // Ambiguous destination names cannot safely choose a device. Identical aliases for one
    // output are harmless; a prefix of another destination could fire before its final word.
    var issue: String? { issue(alternateSpellings: true) }
    private func issue(alternateSpellings: Bool) -> String? {
        var names: [([String], String)] = []
        for destination in destinations {
            let output = destination.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !output.isEmpty, !Self.lines(destination.names).isEmpty else { return "Enter a name and output for each speaker." }
            if let issue = destination.command?.issue { return issue }
            if destinations.contains(where: {
                $0.id != destination.id && $0.output.trimmingCharacters(in: .whitespacesAndNewlines) == output
                    && ($0.command?.isEnabled == true ? $0.command : nil) != (destination.command?.isEnabled == true ? destination.command : nil)
            }) {
                return "Names for the same output must use the same command."
            }
            for name in Self.lines(destination.names) {
                let words = PhraseMatcher.words(name)
                if names.contains(where: { old, device in device != output && (words.starts(with: old) || old.starts(with: words)) }) {
                    return "Speaker names for different outputs must be distinct."
                }
                names.append((words, output))
            }
        }
        // Different prefix/name combinations can also produce the same complete command.
        var phrases: [(String, String)] = []
        for (prefix, connector) in prefixForms(alternateSpellings: alternateSpellings) {
            for (words, output) in names {
                let key = PhraseList.key("\(prefix)\(connector) " + words.joined(separator: " "))
                if phrases.contains(where: { other, device in device != output && (key.hasPrefix(other) || other.hasPrefix(key)) }) {
                    return "Speaker phrases for different outputs must be distinct."
                }
                phrases.append((key, output))
            }
        }
        return nil
    }
    func conflictingPhrase(with otherPatterns: [PhrasePattern], alternateSpellings: Bool = true) -> String? {
        var conflicts = SpeakerPhraseConflicts(otherPatterns)
        return conflictingPhrase(using: &conflicts, alternateSpellings: alternateSpellings)
    }

    private func conflictingPhrase(using conflicts: inout SpeakerPhraseConflicts, alternateSpellings: Bool) -> String? {
        guard !conflicts.isEmpty else { return nil }
        return commands(alternateSpellings: alternateSpellings).first { conflicts.contains($0.pattern.text) }?.pattern.text
    }
    // Both recognition engines identify a speaker by its saved output, even when one heard its alias.
    // With `plurals` (Switch audio's Plurals choice and alternate spellings both on), a name's
    // PluralForms.namePlural names the same output, so Voice's “headsets” finds H Chat's receipt.
    // A plural that two outputs would share stays unresolved. — Claude Opus 5.5
    func receiptTarget(_ spoken: String, plurals: Bool = false) -> String? {
        let words = PhraseList.key(spoken)
        guard !words.isEmpty, issue == nil else { return nil }
        let outputs = Set(destinations.compactMap { destination -> String? in
            let output = destination.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let names = Self.lines(destination.names)
            let forms = names + [output] + (plurals ? names.compactMap(PluralForms.namePlural(of:)) : [])
            return forms.contains(where: { PhraseList.key($0) == words }) ? output.lowercased() : nil
        })
        return outputs.count == 1 ? outputs.first : nil
    }
    var commands: [(pattern: PhrasePattern, output: String)] { commands(alternateSpellings: true) }

    // Reserve multiword speaker prefixes while their destination is arriving. A custom bare
    // “Switch” must not take ownership of every app command. Found by Claude Opus 5.5.
    // Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func commandPrefixes(alternateSpellings: Bool) -> [PhrasePattern] {
        var seen = Set<String>()
        return prefixForms(alternateSpellings: alternateSpellings).compactMap { form, _ in
            guard PhraseMatcher.words(form).count > 1, seen.insert(PhraseList.key(form)).inserted else { return nil }
            return PhrasePattern(text: form, similar: false)
        }
    }

    func commands(alternateSpellings: Bool) -> [(pattern: PhrasePattern, output: String)] {
        guard issue(alternateSpellings: alternateSpellings) == nil else { return [] }
        var result: [(PhrasePattern, String)] = [], seen = Set<String>()
        for (prefix, connector) in prefixForms(alternateSpellings: alternateSpellings) {
            for destination in destinations {
                for name in Self.lines(destination.names) {
                    let phrase = "\(prefix)\(connector) \(name)"
                    if seen.insert(PhraseList.key(phrase)).inserted {
                        let output = destination.output.trimmingCharacters(in: .whitespacesAndNewlines)
                        // OI-196: the spoken name is this command's destination argument.
                        result.append((PhrasePattern(text: phrase, similar: false, targetOwner: "speaker:" + output)
                            .presentingDestination(prefix: prefix, connector: connector), output))
                    }
                }
            }
        }
        return result
    }
}

// The speaker editor used to run every other command's recognizer against every
// prefix/name combination on redraw. Index the same finite spellings once. The
// real matcher still decides shortlisted collisions, including contextual exclusions.
private struct SpeakerPhraseConflicts {
    let patterns: [PhrasePattern]
    var isEmpty: Bool { patterns.isEmpty }
    private var bySpelling: [String: [Int]] = [:]
    private var exactPrefixes: Set<[String]> = []
    private var results: [String: Bool] = [:]

    init(_ patterns: [PhrasePattern]) {
        self.patterns = patterns
        for (index, pattern) in patterns.enumerated() {
            let words = PhraseMatcher.words(pattern.text)
            for end in words.indices { exactPrefixes.insert(Array(words[...end])) }
            let forms = PhraseMatcher.knownSpellings(for: pattern.text, similar: pattern.similar,
                                                     ending: pattern.ending, dictionaries: pattern.dictionaries)
            for key in Set(forms.map(PhraseList.key)) { bySpelling[key, default: []].append(index) }
        }
    }

    mutating func contains(_ phrase: String) -> Bool {
        if let cached = results[phrase] { return cached }
        let words = PhraseMatcher.words(phrase)
        var candidates = Set<Int>()
        for start in words.indices {
            var compact = ""
            for word in words[start...] {
                compact += word
                if let indices = bySpelling[compact] { candidates.formUnion(indices) }
            }
        }
        // LITERAL POLICY: any configured phrase inside a speaker phrase can fire on the partial
        // hypothesis before the destination arrives, wherever it sits, so any match conflicts.
        // The former direct-prefix exception for a bare Back/Forward alias is removed; stock
        // “Go back” never matches “Switch back to Kitchen”. — Claude Opus 5.5
        let conflict = exactPrefixes.contains(words) || candidates.contains { index in
            !patterns[index].matches(in: words).isEmpty
        }
        results[phrase] = conflict
        return conflict
    }
}

extension StandaloneWake {
    /// A physical output command owns its words even while Voice is collecting its opening.
    /// Deliver the selected output and its word range together so the app and receipt use the same match.
    /// LITERAL POLICY: every genuine non-overlapping request in one hypothesis is delivered in
    /// spoken order, so a later unrelated name never erases an earlier one; the serialized
    /// output queue still settles on the most recent destination. Nested names at one start
    /// keep one owner (the longest). `directOnly` only builds this family's own sequence
    /// when no shared one was supplied. — Claude Opus 5.5
    mutating func dispatchSpeaker(at time: Double, commands: [(pattern: PhrasePattern, output: String)], utteranceEnded: Bool = false,
                                  onDecision: ((String, Double, Double) -> Void)? = nil,
                                  dispatch: (String, Range<Int>) -> Void) {
        guard let first = commands.first,
              poll(at: time, phrase: first.pattern.text, similar: false,
                   patterns: commands.map(\.pattern), directOnly: true, collectOccurrences: true, utteranceEnded: utteranceEnded, onDecision: onDecision)
        else { return }
        for occurrence in occurrences {
            guard let index = occurrence.patternIndex, commands.indices.contains(index) else { continue }
            dispatch(commands[index].output, occurrence.words)
        }
    }
}

// Bluetooth selection can take seconds. Serialize physical output changes and keep the
// most recent requested destination. Equivalent requests share the same verified result.
struct SpeakerOutputQueue {
    struct Request {
        let output: String
        let command: SpeakerDestinationCommand?
        var receipts: [UUID]
    }
    private(set) var active: Request?
    private var pending: Request?
    private var selecting = false

    // “Switch audio” can arrive while a matching selection is already awaiting its result.
    // Only a live participant joins that result. Before selection, even a matching receipt
    // waits for its own transfer check. Found and fixed by GPT-6.2 Astra.
    func joinsSelection(_ output: String, command: SpeakerDestinationCommand? = nil) -> Bool {
        selecting && active?.output == output && active?.command == command
    }

    mutating func beginSelection(participants: [UUID]) {
        active?.receipts = participants
        selecting = !participants.isEmpty
    }

    mutating func enqueue(_ output: String, command: SpeakerDestinationCommand? = nil, receipt: UUID) -> [UUID] {
        let request = Request(output: output, command: command, receipts: [receipt])
        guard active != nil else { active = request; return [] }
        if pending?.output == output && pending?.command == command { pending?.receipts.append(receipt); return [] }
        let superseded = pending?.receipts ?? []
        if active?.output == output && active?.command == command {
            pending = nil
            active?.receipts.append(receipt)
        } else {
            pending = request
        }
        return superseded
    }

    mutating func finished() -> [UUID] {
        let receipts = active?.receipts ?? []
        active = pending
        pending = nil
        selecting = false
        return receipts
    }
}

struct SpeakerOutputResult: Decodable {
    let status: String
    let output: String?
    let warnings: [String]?
    let errors: [String]?
}

struct SpeakerSwitchOutcome {
    let phase: SpokenCommandJournal.Phase
    let message: String
    var verified: Bool { phase == .confirmed }
    static func failure(_ message: String, beforeDispatch: Bool = false) -> Self {
        Self(phase: beforeDispatch ? .failedBeforeDispatch : .unknown, message: message)
    }
}

enum SpeakerOutput {
    static func select(_ output: String, command: SpeakerDestinationCommand?, dispatchBefore: Double? = nil,
                       route: (String, Double?) -> SpeakerSwitchOutcome = { switchTo($0, dispatchBefore: $1) }) -> SpeakerSwitchOutcome {
        if let command, command.isEnabled {
            let result = command.run(dispatchBefore: dispatchBefore)
            guard result.phase == .confirmed || result.phase == .submitted else { return result }
            guard command.thenSelectOutput == true else { return result }
            // The saved command admitted and began this transaction. Like a
            // dispatched repeated command, finish its explicit follow-up under
            // the route's own bound rather than expiring between effects.
            // Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            let routed = route(output, nil)
            // The command has already run, even when route admission now fails.
            return routed.verified ? routed : .failure(routed.message)
        }
        return route(output, dispatchBefore)
    }
    // Ethan, 7 December 2026: speaker routing belongs to the Switch Audio Output skill, not Live
    // Voice. Its helper and private per-machine settings now live there (see
    // AudioOutputHelper). The old Live Voice script is only a temporary forwarder for older
    // H Chat builds, so this build no longer looks at it. — Claude Opus 5.5
    static var helper: AudioOutputHelper { .resolve() }
    static var helperInstalled: Bool { helper.installed }
    // CoreAudio's connected inventory works on a fresh install. An installed
    // helper additionally supplies its reconnectable favourites, read from its
    // settings file. Listing never runs the helper or any audio operation. — GPT-6.1 Sol
    static func available(helper: AudioOutputHelper = Self.helper, connected: () -> [String] = connectedOutputs) -> [String] {
        let devices = Dictionary(grouping: connected(), by: { $0 })
        let favourites = helper.installed ? helper.favourites() : []
        let names = Set(devices.keys).union(favourites)
        return names.filter { devices[$0, default: []].count < 2 }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    static func connectedOutputs() -> [String] {
        (try? NativeOutputRouting.Hardware.native.devices().map(\.name)) ?? []
    }
    // Preserve the shared helper's proven Bluetooth reconnect/input policy.
    // Only its absence selects the connected-only native path: an uncertain
    // helper result is never retried through another transport. — GPT-6.1 Sol
    static func switchTo(_ output: String, dispatchBefore: Double? = nil, helper: AudioOutputHelper = Self.helper,
                         native: NativeOutputRouting = .init()) -> SpeakerSwitchOutcome {
        guard helper.installed else {
            return native.switchTo(output, dispatchBefore: dispatchBefore)
        }
        guard available(helper: helper).contains(output) else { return .failure("Output is unavailable or has a duplicate name.", beforeDispatch: true) }
        return run(output, helper: helper, dispatchBefore: dispatchBefore)
    }
    static func run(_ output: String, helper: AudioOutputHelper, dispatchBefore: Double? = nil) -> SpeakerSwitchOutcome {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        // `--config` names the same settings file H Chat listed favourites from. The helper
        // would otherwise resolve it from its own CODEX_HOME, which a Finder-launched app
        // may not share. Options go before `--`, so a device name can't become an option.
        process.arguments = [helper.script.path, "--config", helper.config.path, "--", output]
        process.standardOutput = pipe
        // The helper returns structured errors on stdout. An unread stderr pipe can fill
        // and block both the helper and H Chat's completion receipt. Found and fixed by GPT-6.1 Sol.
        process.standardError = FileHandle.nullDevice
        do {
            guard dispatchBefore.map({ ProcessInfo.processInfo.systemUptime <= $0 }) != false else {
                return .failure("The speaker request expired.", beforeDispatch: true)
            }
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let result = try? JSONDecoder().decode(SpeakerOutputResult.self, from: data) else { return .failure("Couldn't read audio switch result.") }
            if result.status == "ok", (result.errors ?? []).isEmpty, process.terminationStatus == 0 {
                guard result.output == output else { return .failure("The selected output didn't match the requested speaker.") }
                let message = (["Switched speakers to \(output)"] + (result.warnings ?? [])).joined(separator: ". ")
                return SpeakerSwitchOutcome(phase: .confirmed, message: message)
            }
            let errors = (result.errors ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return .failure(errors.isEmpty ? "Couldn't switch audio." : errors.joined(separator: " "))
        } catch { return .failure("Couldn't start audio switch: \(error.localizedDescription)", beforeDispatch: true) }
    }
}

// Where H Chat finds the optional Switch Audio Output skill, which owns microphone-preserving
// speaker switching and Bluetooth reconnection. Its contract is
// ~/.codex/skills/switch-audio-output/references/audio-configuration.md:
//   - helper: <Codex home>/skills/switch-audio-output/scripts/switch-output.py
//   - settings: <Codex home>/state/switch-audio-output/audio-output.json, private to this Mac
//     and never in Git. `devices` maps soundcore/sonos/default/bose to exact output names;
//     `bluetooth_addresses` maps exact output names to verified addresses.
// <Codex home> is CODEX_HOME when it's an absolute path, otherwise ~/.codex, as in
// VoiceStartupContract.installBundled. Command fixtures set CODEX_HOME to their private
// profile, so tests never reach Ethan's real helper. — Claude Opus 5.5
struct AudioOutputHelper: Equatable {
    let script: URL
    let config: URL

    static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        let codexHome = environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        return Self(script: codexHome.appendingPathComponent("skills/switch-audio-output/scripts/switch-output.py"),
                    config: codexHome.appendingPathComponent("state/switch-audio-output/audio-output.json"))
    }

    // Presence of the helper script decides the route, exactly as the old Live Voice path did.
    // The settings file is optional: without it the helper still switches connected outputs.
    var installed: Bool { FileManager.default.isReadableFile(atPath: script.path) }

    // Reconnectable favourites shown in Speaker settings even while disconnected: the configured
    // default output plus every output with a verified Bluetooth address. This matches the old
    // DEFAULT + BLUETOOTH_ADDRESSES constants, which are now placeholders in the helper itself.
    //
    // Read in Swift, never by running Python: opening settings must not run helper code or
    // touch audio. Validation mirrors the helper's load_local_configuration. When the helper
    // would refuse the file ("Invalid local audio configuration; no routing attempted"),
    // nothing is offered from it, so H Chat never lists a device the helper won't route. A
    // missing file or missing section simply adds nothing; placeholder names are never listed.
    // Values are never logged. — Claude Opus 5.5
    func favourites() -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: config) else { return [] }
        defer { try? handle.close() }
        // Bound the read: this is a tiny hand-edited file, so anything larger isn't it.
        guard let data = try? handle.read(upToCount: 65_537), data.count <= 65_536,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let devices = root["devices"] ?? [String: Any]()
        let addresses = root["bluetooth_addresses"] ?? [String: Any]()
        guard let names = devices as? [String: Any], let verified = addresses as? [String: Any] else { return [] }
        let roles: Set<String> = ["soundcore", "sonos", "default", "bose"]
        guard Set(names.keys).isSubset(of: roles),
              names.values.allSatisfy({ ($0 as? String).map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true })
        else { return [] }
        // The helper's own pattern: six hex pairs separated by colons or hyphens.
        let address = #"^(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$"#
        guard verified.values.allSatisfy({ ($0 as? String)?.range(of: address, options: .regularExpression) != nil })
        else { return [] }
        let defaultOutput = names["default"] as? String
        return ([defaultOutput].compactMap { $0 } + verified.keys)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
