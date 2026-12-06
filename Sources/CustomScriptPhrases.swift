import Foundation
import Darwin

struct CustomScriptPhrases {
    struct Command: Codable, Equatable {
        let name: String
        let phrases: [String]
        let executable: String
        let arguments: [String]?
        let workingDirectory: String?
    }

    static let file = AppPaths.support.appendingPathComponent("CustomPhrases.json")
    private let commands: [String: Command]
    let longestKey: Int
    let entries: [Command]
    var count: Int { entries.count }

    init(data: Data = Data("[]".utf8)) throws {
        try self.init(entries: JSONDecoder().decode([Command].self, from: data))
    }

    init(entries: [Command]) throws {
        var commands: [String: Command] = [:]
        for entry in entries {
            let keys = Set(entry.phrases.map(PhraseList.key))
            guard !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !keys.isEmpty, !keys.contains(""), entry.executable.hasPrefix("/"),
                  entry.workingDirectory?.hasPrefix("/") != false else { throw ConfigError.invalidEntry }
            for key in keys {
                guard commands[key] == nil else { throw ConfigError.duplicatePhrase }
                commands[key] = entry
            }
        }
        self.commands = commands
        longestKey = commands.keys.map(\.count).max() ?? 0
        self.entries = entries
    }

    func containsCompactKey(_ key: String) -> Bool { commands[key] != nil }
    func command(for utterance: String) -> Command? {
        commands[PhraseList.key(utterance)]
    }

    // Ethan can say the same command twice to help recognition. The whole
    // run must consist of exact aliases of one saved command, with no other words.
    func repeatedAttempt(in text: String) -> CustomCommandUtterance? {
        let words = PhraseMatcher.words(text)
        guard words.count >= 2, command(for: text) == nil else { return nil }
        var context = StandaloneWake()
        context.update(text, at: 0)
        let sentenceEnds = context.sentenceStarts

        func prefixes(at start: Int) -> [(end: Int, command: Command)] {
            let stop = sentenceEnds.first(where: { $0 > start }) ?? words.count
            var key = ""
            var found: [(Int, Command)] = []
            for index in start..<stop {
                key += words[index]
                if key.count > longestKey { break }
                if let command = commands[key] { found.append((index + 1, command)) }
            }
            return found
        }

        for first in prefixes(at: 0) where first.end < words.count {
            var reachable: Set<Int> = [first.end]
            for start in first.end..<words.count where reachable.contains(start) {
                for next in prefixes(at: start) where next.command == first.command {
                    if next.end == words.count {
                        return .init(words[start..<next.end].joined(separator: " "), wordRange: start..<next.end)
                    }
                    reachable.insert(next.end)
                }
            }
        }
        return nil
    }

    static func load(from file: URL = file) throws -> Self {
        guard FileManager.default.fileExists(atPath: file.path) else { return try .init() }
        return try .init(data: Data(contentsOf: file))
    }

    // An editor may be open while the JSON file is changed or reloaded elsewhere.
    // Keep the old file intact if its current entries differ or fail to decode.
    func save(replacing expected: [Command], to file: URL = file) throws {
        // Done on an untouched editor preserves hand formatting too. Validate
        // the current file first, so a stale editor cannot silently succeed. — GPT-6.1 Sol
        guard try Self.load(from: file).entries == expected else { throw ConfigError.changed }
        if entries == expected { return }
        let directory = file.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".custom-phrases-\(UUID().uuidString)")
        let manager = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(entries) + Data([0x0a])
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? manager.removeItem(at: temporary) }
        guard try Self.load(from: file).entries == expected else { throw ConfigError.changed }
        guard rename(temporary.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func openableFile() throws -> URL {
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[]\n".utf8).write(to: file, options: .withoutOverwriting)
        }
        return file
    }

    enum ConfigError: LocalizedError {
        case invalidEntry, duplicatePhrase, changed
        var errorDescription: String? {
            switch self {
            case .invalidEntry: return "Give each command a name, a phrase and a full script path starting with /."
            case .duplicatePhrase: return "Two custom commands use the same phrase."
            case .changed: return "Custom commands changed while you were editing. Close this editor and try again."
            }
        }
    }
}

extension CustomScriptPhrases.Command {
    func launch(onExit: @escaping @Sendable (Int32) -> Void) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments ?? []
        process.currentDirectoryURL = workingDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { onExit($0.terminationStatus) }
        try process.run()
        return process
    }
}

// The Home editor's rows as a saved command. A command is its phrases first, then the script
// it runs. Fields left as they were keep their saved text exactly, so opening and saving a
// command never changes its name, script definition, sound identity or JSON. — Claude Opus 5.5
struct CustomCommandDraft: Equatable {
    var name: String
    var phrases: [String] // The first row is the main phrase.
    var executable: String
    var arguments: [String]
    var workingDirectory: String
    let original: CustomScriptPhrases.Command?

    init(_ command: CustomScriptPhrases.Command?) {
        original = command
        name = command?.name ?? ""
        phrases = command?.phrases.isEmpty == false ? command!.phrases : [""]
        executable = command?.executable ?? ""
        arguments = command?.arguments ?? []
        workingDirectory = command?.workingDirectory ?? ""
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    // Nonempty phrases in typed order. A repeat such as “finger bot” beside “Fingerbot” matches the
    // same speech; it is kept, like a repeated phrase on Home, and only marked.
    var cleanedPhrases: [String] { phrases.map(Self.trimmed).filter { !$0.isEmpty } }
    var mainPhrase: String { cleanedPhrases.first ?? "" }

    enum PhraseIssue: Equatable { case wordsNeeded, repeated, usedBy(String) }
    // Per-row issues: a repeat of an earlier row is only noted; punctuation alone or another
    // command's phrase can't be saved.
    func phraseIssues(otherOwners: [String: String]) -> [Int: PhraseIssue] {
        var issues: [Int: PhraseIssue] = [:]
        var seen = Set<String>()
        for (index, phrase) in phrases.enumerated() where !Self.trimmed(phrase).isEmpty {
            let key = PhraseList.key(phrase)
            if key.isEmpty { issues[index] = .wordsNeeded }
            else if let owner = otherOwners[key] { issues[index] = .usedBy(owner) }
            else if !seen.insert(key).inserted { issues[index] = .repeated }
        }
        return issues
    }

    var command: CustomScriptPhrases.Command {
        let finalName: String
        if let original, Self.trimmed(name) == Self.trimmed(original.name) { finalName = original.name }
        else { finalName = Self.trimmed(name).isEmpty ? mainPhrase : Self.trimmed(name) }
        let finalPhrases = original.map(\.phrases) == phrases ? original!.phrases : cleanedPhrases
        let finalExecutable: String
        if let original, Self.trimmed(executable) == Self.trimmed(original.executable) { finalExecutable = original.executable }
        else { finalExecutable = Self.trimmed(executable) }
        // Arguments are literal values: never trimmed, split or expanded. Only rows left empty
        // in a changed list are dropped; an untouched list keeps its saved form, nil or [].
        let finalArguments: [String]?
        if arguments == (original?.arguments ?? []) { finalArguments = original?.arguments }
        else {
            let values = arguments.filter { !$0.isEmpty }
            finalArguments = values.isEmpty ? nil : values
        }
        let finalFolder: String?
        if Self.trimmed(workingDirectory) == Self.trimmed(original?.workingDirectory ?? "") { finalFolder = original?.workingDirectory }
        else { finalFolder = Self.trimmed(workingDirectory).isEmpty ? nil : Self.trimmed(workingDirectory) }
        return .init(name: finalName, phrases: finalPhrases, executable: finalExecutable,
                     arguments: finalArguments, workingDirectory: finalFolder)
    }
}

// Why a saved script path can't run directly, using the same rules as the launcher: an absolute
// path, used literally, with no shell, PATH search or ~ expansion. A script needs execute
// permission and a #! first line; anything else must be a Mac program. — Claude Opus 5.5
struct CustomScriptCheck: Equatable {
    let problem: String?     // Blocks saving: the launch can't work.
    let warning: String?     // Shown with the path; the script may still fail at its first line.
    let interpreter: String? // A script's first line after #!, such as /bin/bash.

    private static let machOMagic: Set<[UInt8]> = [
        [0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf], [0xfe, 0xed, 0xfa, 0xce],
        [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf], [0xbe, 0xba, 0xfe, 0xca], [0xbf, 0xba, 0xfe, 0xca]]

    static func script(_ path: String, searchPath: String? = ProcessInfo.processInfo.environment["PATH"],
                       files: FileManager = .default) -> Self {
        func problem(_ message: String) -> Self { .init(problem: message, warning: nil, interpreter: nil) }
        if path.isEmpty { return problem("Choose the script to run.") }
        if path.hasPrefix("~") { return problem("Use the full path, starting with /. ~ isn’t expanded.") }
        if path.utf8.count >= Int(PATH_MAX) { return problem("This path is too long. Use Choose… to select the script.") }
        var isDirectory = ObjCBool(false)
        guard path.hasPrefix("/"), files.fileExists(atPath: path, isDirectory: &isDirectory) else {
            if path.hasPrefix("\"") || path.hasPrefix("'") || path.contains("\\ ") {
                return problem("Remove the quotes or backslashes. Spaces in a path work as typed.")
            }
            if !path.hasPrefix("/") { return problem("Use the full path, starting with /. H Chat doesn’t search PATH for it.") }
            // “/usr/bin/say hello” is a program followed by an argument, not one file.
            let programPrefix = path.indices.filter { path[$0] == " " }.contains { space in
                var folder = ObjCBool(false)
                let prefix = String(path[..<space])
                return files.fileExists(atPath: prefix, isDirectory: &folder) && !folder.boolValue && files.isExecutableFile(atPath: prefix)
            }
            return problem(programPrefix ? "No file at this path. Add arguments below, one per row." : "No file at this path.")
        }
        if isDirectory.boolValue {
            return problem(path.hasSuffix(".app") || path.hasSuffix(".app/")
                ? "This is an app. Choose /usr/bin/open as the script, then add this app’s path as an argument."
                : "Choose a file, not a folder.")
        }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let attributes = try? files.attributesOfItem(atPath: resolved.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else {
            return problem("Choose a script or program file.")
        }
        guard files.isExecutableFile(atPath: path) else {
            return problem("This file isn’t executable. Run chmod +x on it, or choose /bin/bash and add this file as the first argument.")
        }
        // A selected path may be a FIFO or change after the first check. Open
        // without waiting, then inspect that exact descriptor before reading.
        // Normal executable symlinks still work. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .init(problem: nil, warning: nil, interpreter: nil) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0,
              opened.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            Darwin.close(descriptor)
            return problem("Choose a script or program file.")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 512)) ?? Data())
        if head.starts(with: [0x23, 0x21]) {
            let line = String(decoding: head.dropFirst(2).prefix { $0 != 0x0a }, as: UTF8.self)
            let interpreter = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            return .init(problem: nil, warning: interpreterWarning(interpreter, searchPath: searchPath, files: files),
                         interpreter: interpreter.isEmpty ? nil : interpreter)
        }
        if head.count >= 4, machOMagic.contains(Array(head.prefix(4))) { return .init(problem: nil, warning: nil, interpreter: nil) }
        return problem("Add a first line such as #!/bin/bash, so macOS knows how to run this script.")
    }

    // The first line runs in H Chat's environment, not Terminal's: env searches H Chat's PATH.
    private static func interpreterWarning(_ line: String, searchPath: String?, files: FileManager) -> String? {
        if line.hasSuffix("\r") { return "Save this script with Unix line endings. Its first line ends with a Windows line break." }
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let program = words.first else { return "Add the program after #!, such as #!/bin/bash." }
        func runnable(_ path: String) -> Bool {
            var folder = ObjCBool(false)
            return files.fileExists(atPath: path, isDirectory: &folder) && !folder.boolValue && files.isExecutableFile(atPath: path)
        }
        guard program == "/usr/bin/env" else {
            if runnable(program) { return nil }
            // macOS splits a #! line at its first space, so a spaced interpreter path can't work.
            return line.contains(" ") && runnable(line) ? "A #! line can’t use a path with spaces. Move this program to a folder without spaces."
                : "Its first line runs \(program), which isn’t on this Mac."
        }
        guard let tool = words.dropFirst().first(where: { !$0.hasPrefix("-") && !$0.contains("=") }) else { return nil }
        if tool.contains("/") { return runnable(tool) ? nil : "Its first line runs \(tool), which isn’t on this Mac." }
        let folders = (searchPath ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        if folders.contains(where: { runnable(($0 as NSString).appendingPathComponent(tool)) }) { return nil }
        return "H Chat’s PATH doesn’t include \(tool). Use its full path in the first line, such as #!/opt/homebrew/bin/\(tool)."
    }

    static func folder(_ path: String, files: FileManager = .default) -> String? {
        if path.isEmpty { return nil }
        if path.hasPrefix("~") { return "Use the full path, starting with /. ~ isn’t expanded." }
        guard path.hasPrefix("/") else { return "Use the full path, starting with /." }
        var isDirectory = ObjCBool(false)
        guard files.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return "No folder at this path." }
        return nil
    }
}

struct CustomSpeechFinals {
    private var lastEnd = -Double.infinity

    // Apple final results may be repeated or revised for the same span. Only a new span can run a script. — GPT-6.2 Sol
    mutating func accept(start: Double, end: Double) -> Bool {
        guard start.isFinite, end.isFinite, end > start, start + 1e-6 >= lastEnd else { return false }
        lastEnd = end
        return true
    }
}

struct CustomCommandUtterance: Equatable {
    let text: String
    let wordRange: Range<Int>

    init(_ text: String, wordRange: Range<Int>? = nil) {
        self.text = text
        self.wordRange = wordRange ?? 0..<PhraseMatcher.words(text).count
    }
}

struct TimedCustomSpeech {
    // Nemotron emits word spans on an encoder clock. Live-style fixtures put
    // up to 640 ms between the two words of one command. Punctuation can still
    // close the sentence when it shares a frame with the first following word.
    private static let groupGap = 0.72
    private struct Segment {
        let utterance: CustomCommandUtterance?
        let start: Double
        let end: Double
    }

    private var pending: [Segment] = []
    private var finals = CustomSpeechFinals()
    private var hasTimings = false
    private var usedFallback = false
    private var emittedMatch = false
    // Words of this recognition context already covered by an emitted command, plus the
    // latest aligned timings, so a quiet final's later command can be named and checked
    // against the same audio identity as timed groups. — Claude Opus 5.5
    private var emittedWords = 0
    private var alignedTimings: [(word: String, start: Double, end: Double)] = []

    // Nemotron's token clock can identify a pause when room noise prevents the
    // microphone from going quiet. Keep the same standalone pause and require real spans. — GPT-6.2 Sol
    mutating func update(_ text: String, timings: [(word: String, start: Double, end: Double)]?,
                         matches: (String) -> Bool = { _ in false },
                         repeats: (String) -> CustomCommandUtterance? = { _ in nil }, registry: CustomScriptPhrases? = nil) {
        let words = PhraseMatcher.words(text)
        let range = words.indices
        guard let timings, timings.map(\.word) == words,
              DesktopSpeechBoundaries.hasAudioSpans(timings, in: range) else {
            pending.removeAll()
            alignedTimings = []
            return
        }
        hasTimings = true
        alignedTimings = timings
        if let attempt = repeats(text) {
            // Reserve the full acoustic span, even though only the last alias is highlighted.
            pending = [Segment(utterance: attempt, start: timings[0].start, end: timings.map(\.end).max()!)]
            return
        }
        var context = StandaloneWake()
        context.update(text, at: 0, timings: timings)
        // Preserve the existing short pause between separate commands. Inside
        // one exact saved phrase the speaker can pause between required words.
        let audioBoundaries = matches(text) ? [] : DesktopSpeechBoundaries.indices(words: words, timings: timings, gap: Self.groupGap)
        let separate = audioBoundaries.filter { !CommandPhraseTiming.acceptsContinuationGap(timings[$0].start - timings[$0 - 1].end) }
        let hard = Set(context.sentenceStarts + separate)
        let boundaries = Set([0, words.count] + audioBoundaries + hard).sorted()
        var segmentEnds = [0], index = 0
        while index + 1 < boundaries.count {
            let start = boundaries[index]
            var chosen = index + 1
            // Only join complete acoustic groups that actually spell one saved
            // literal. Its compact key bounds the search even in a long transcript.
            if !audioBoundaries.isEmpty, start >= emittedWords, let registry, registry.longestKey > 0 {
                var key = words[start..<boundaries[chosen]].joined()
                var length = key.count
                if length < registry.longestKey, !registry.containsCompactKey(key) {
                    search: for next in (index + 2)..<boundaries.count {
                        let last = boundaries[next - 1], end = boundaries[next]
                        if hard.contains(last) { break }
                        for word in words[last..<end] {
                            length += word.count
                            if length > registry.longestKey { break search }
                            key += word
                        }
                        if registry.containsCompactKey(key),
                           PhraseMatcher.closeInTime(start: start, end: end, tokens: words, timings: timings) {
                            chosen = next
                            break
                        }
                    }
                }
            }
            index = chosen
            segmentEnds.append(boundaries[index])
        }
        pending = zip(segmentEnds, segmentEnds.dropFirst()).map { start, end in
            let spans = timings[start..<end]
            let lead = words.prefix(start)
            let negated = lead.last.map(["no", "not", "never", "dont"].contains) == true
                || lead.suffix(2).elementsEqual(["don", "t"])
            // A hesitation in a reference is shorter than a new utterance.
            let leftReference = start > 0 && timings[start].start - timings[start - 1].end < SpeechOnset.pauseSeconds
                && ["say", "said", "saying", "called", "named", "mention", "mentioned",
                    "example", "phrase", "word", "words", "spelling", "the", "your", "my"].contains(words[start - 1])
            let rightReference = end < words.count && timings[end].start - timings[end - 1].end < SpeechOnset.pauseSeconds
                && (["phrase", "command", "spelling", "is", "was", "works", "worked", "should"].contains(words[end])
                    || words[end - 1] == "but"
                    || (words[end - 1] == "both" && words[end] == "times"))
            let direct = context.permitsDirectCommand(in: start..<end)
                && !negated && !leftReference && !rightReference
                && !DesktopSpeechBoundaries.introducesQuotation(words: words, before: start, sentences: [])
            let utterance = direct ? CustomCommandUtterance(words[start..<end].joined(separator: " "), wordRange: start..<end) : nil
            return Segment(utterance: utterance,
                           start: spans.first!.start, end: spans.map(\.end).max()!)
        }
    }

    mutating func completed(through decodedTime: Double, quietFinals: [CustomCommandUtterance],
                            matches: (String) -> Bool = { _ in true },
                            repeats: (String) -> CustomCommandUtterance? = { _ in nil }) -> [CustomCommandUtterance] {
        guard !usedFallback else { return [] }
        // The recognizer's quiet final can contain one exact command even when the
        // token clock split its words. Never re-run a previously emitted
        // matching group from the same recognition context.
        // Ethan's 4 December “Codex height full codex height tall” context: Full ran, but
        // Tall never started. Any emitted command used to disable this fallback for the
        // rest of the context, and a fallback disabled every later command in it. Only words
        // after an emitted command are eligible now, and the same audio identity as timed
        // groups refuses replays. Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
        let unheard = quietFinals.compactMap { unemitted($0) }
        if let exact = unheard.first(where: { matches($0.utterance.text) }) {
            var context = StandaloneWake()
            context.update(exact.utterance.text, at: 0)
            let wordCount = PhraseMatcher.words(exact.utterance.text).count
            if !context.sentenceStarts.contains(where: { $0 > 0 && $0 < wordCount }) {
                return emitFallback(exact.utterance, covering: exact.utterance.wordRange, finalWords: exact.finalWords)
            }
        }
        for final in unheard {
            guard let repeated = repeats(final.utterance.text) else { continue }
            let offset = final.utterance.wordRange.lowerBound
            let attempt = offset == 0 ? repeated : CustomCommandUtterance(repeated.text,
                wordRange: (repeated.wordRange.lowerBound + offset)..<(repeated.wordRange.upperBound + offset))
            // Reserve the whole repeated run, as the timed path does.
            return emitFallback(attempt, covering: final.utterance.wordRange, finalWords: final.finalWords)
        }
        if !hasTimings {
            usedFallback = !quietFinals.isEmpty
            return []
        }
        var outputs: [CustomCommandUtterance] = []
        while let first = pending.first,
              !quietFinals.isEmpty || decodedTime - first.end + 1e-9 >= SpeechOnset.pauseSeconds {
            pending.removeFirst()
            if let utterance = first.utterance, matches(utterance.text),
               finals.accept(start: first.start, end: first.end) {
                emittedMatch = true
                emittedWords = max(emittedWords, utterance.wordRange.upperBound)
                outputs.append(utterance)
            }
        }
        return outputs
    }

    // A quiet final's words not yet covered by an emitted command. Before any command it is
    // the whole final, as before. Afterwards it is only the words after that command, and
    // only for a whole-context final, which is what Nemotron reports. — Claude Opus 5.5
    private func unemitted(_ final: CustomCommandUtterance) -> (utterance: CustomCommandUtterance, finalWords: [String])? {
        let words = PhraseMatcher.words(final.text)
        guard emittedMatch else { return (final, words) }
        guard final.wordRange.lowerBound == 0, emittedWords > 0, emittedWords < words.count else { return nil }
        return (CustomCommandUtterance(words[emittedWords...].joined(separator: " "), wordRange: emittedWords..<words.count), words)
    }

    // Record a fallback's audio span with the same identity rule as timed groups, so neither
    // path can replay it while later groups in this context still run. Without aligned spans
    // for the same words, keep the previous rule: one fallback ends this context's custom
    // commands. — Claude Opus 5.5
    private mutating func emitFallback(_ utterance: CustomCommandUtterance, covering span: Range<Int>,
                                       finalWords: [String]) -> [CustomCommandUtterance] {
        guard alignedTimings.map(\.word) == finalWords, span.lowerBound >= 0, span.upperBound <= alignedTimings.count,
              DesktopSpeechBoundaries.hasAudioSpans(alignedTimings, in: span) else {
            usedFallback = true
            return [utterance]
        }
        let spans = alignedTimings[span]
        guard finals.accept(start: spans.first!.start, end: spans.map(\.end).max()!) else { return [] }
        emittedMatch = true
        emittedWords = max(emittedWords, span.upperBound)
        return [utterance]
    }
}
