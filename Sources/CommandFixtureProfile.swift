#if DEBUG
import Darwin
import Foundation

// REGRESSION-ISOLATION R10 (GPT-6.2 Astra, next-native-isolation and r10 reviews): the strict
// entry check for a command regression model. It reuses the maintained disposable-profile
// contract (scripts/test-command-regressions.sh and scripts/test-control-integration.sh: a
// private `mktemp -d` profile holding `control-fixture-owner`, named by
// HCHAT_CONTROL_FIXTURE_HOME and CFFIXED_USER_HOME) and adds what a regression model needs
// before ANY preference, singleton or model access, including under a direct XCTest run:
//
//   • HOME, CFFIXED_USER_HOME and HCHAT_CONTROL_FIXTURE_HOME are the same canonical absolute
//     path, CODEX_HOME is that profile's private `.codex`, and the Foundation home
//     (NSHomeDirectory, homeDirectoryForCurrentUser) resolves to it;
//   • the profile is a real directory (not a symlink, no symlinked component), owned by this
//     user, not group- or world-writable, and is neither the account home nor an ancestor of it;
//   • the marker is a regular owned file; an existing `.codex` is an owned private directory;
//   • HCHAT_COMMAND_REGRESSION_RECEIPT names a not-yet-existing file directly in the profile;
//   • (r10 profile-path finding) nothing already inside the profile is a symlink, another user's
//     or group/world-writable, so no planted Library, Preferences, rows, .codex or receipt link
//     can carry a write out of it before the first singleton touches those paths.
//
// validate() reads only the real process environment and file metadata; there is no caller-
// supplied environment and no public memberwise initializer, so a profile value exists only
// after these checks. derivedPathsOutsideProfile() runs after it and before the first model:
// every home-derived singleton path (AppPaths, Diagnostics, the shared command journal, startup
// speech, transcripts, custom phrases, the H Control mailbox, Codex keybindings, the Voice
// database), the preference directory, rows and the receipt must stay physically inside the
// profile (every existing component a real owned directory, never a link). Rows are fresh
// destinations. hasCommandFixtureHome is unchanged, so ordinary listener fixtures keep working.
// Absent from Release. UNRUN. — Claude Opus 5.5
struct CommandFixtureProfile: Equatable {
    static let homeKey = "HCHAT_CONTROL_FIXTURE_HOME"
    static let receiptKey = "HCHAT_COMMAND_REGRESSION_RECEIPT"
    static let markerName = "control-fixture-owner"
    struct Refusal: Error, CustomStringConvertible { let description: String }

    let home: URL
    let codexHome: URL
    let receipt: URL

    private init(home: URL, codexHome: URL, receipt: URL) {
        self.home = home; self.codexHome = codexHome; self.receipt = receipt
    }

    private static func canonical(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    private static func refuse(_ reason: String) -> Refusal {
        Refusal(description: "Command regression profile refused before any model or preference: " + reason)
    }

    // `requireFreshReceipt` is true for the first check in a process (the receipt must not exist
    // and the whole profile is scanned). GateModel.commandFixture(_:construction:) re-checks the
    // identity with false, because an earlier method of the same run has written its receipt.
    static func validate(requireFreshReceipt: Bool = true) throws -> CommandFixtureProfile {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment[homeKey], path.hasPrefix("/"), path.count > 1, !path.hasSuffix("/") else {
            throw refuse("\(homeKey) is absent, relative or not normalized")
        }
        guard environment["HOME"] == path else { throw refuse("HOME is not the profile") }
        guard environment["CFFIXED_USER_HOME"] == path else { throw refuse("CFFIXED_USER_HOME is not the profile") }
        guard environment["CODEX_HOME"] == path + "/.codex" else { throw refuse("CODEX_HOME is not the profile's private .codex") }
        guard canonical(path) == path else { throw refuse("the profile path is missing or has a symlinked or relative component") }
        var profile = stat()
        guard lstat(path, &profile) == 0, (profile.st_mode & S_IFMT) == S_IFDIR else { throw refuse("the profile is not a real directory") }
        guard profile.st_uid == getuid() else { throw refuse("the profile belongs to another user") }
        guard (profile.st_mode & 0o022) == 0 else { throw refuse("the profile is group- or world-writable (shared)") }
        var marker = stat()
        guard lstat(path + "/" + markerName, &marker) == 0, (marker.st_mode & S_IFMT) == S_IFREG, marker.st_uid == getuid() else {
            throw refuse("the owner marker is absent, not a regular file or not owned (unmarked profile)")
        }
        guard let account = getpwuid(getuid()), let directory = account.pointee.pw_dir else { throw refuse("the account home is unknown") }
        let accountHome = canonical(String(cString: directory)) ?? String(cString: directory)
        guard path != accountHome, !(accountHome + "/").hasPrefix(path + "/") else { throw refuse("the profile is, or contains, the real account home") }
        guard canonical(NSHomeDirectory()) == path,
              canonical(FileManager.default.homeDirectoryForCurrentUser.path) == path else {
            throw refuse("the Foundation home does not resolve to the profile")
        }
        var codex = stat()
        if lstat(path + "/.codex", &codex) == 0 {
            guard (codex.st_mode & S_IFMT) == S_IFDIR, codex.st_uid == getuid(), (codex.st_mode & 0o077) == 0 else {
                throw refuse("the profile's .codex is not a private owned directory")
            }
        }
        guard let receiptPath = environment[receiptKey], receiptPath.hasPrefix("/") else { throw refuse("\(receiptKey) is absent or relative") }
        let receipt = URL(fileURLWithPath: receiptPath)
        guard receipt.deletingLastPathComponent().path == path, !receipt.lastPathComponent.isEmpty,
              receipt.lastPathComponent != markerName, !receipt.lastPathComponent.hasPrefix("."),
              receipt.pathExtension == "json" else {
            throw refuse("the receipt is not a plain .json file name directly inside the profile")
        }
        let value = CommandFixtureProfile(home: URL(fileURLWithPath: path, isDirectory: true),
                                          codexHome: URL(fileURLWithPath: path + "/.codex", isDirectory: true), receipt: receipt)
        if requireFreshReceipt {
            for url in [receipt] + Self.methodNames.map(value.methodReceipt) {
                var existing = stat()
                guard lstat(url.path, &existing) != 0 else { throw refuse("a receipt already exists (stale or planted): \(url.lastPathComponent)") }
            }
            if let problem = value.inheritedProblem() { throw refuse(problem) }
        }
        return value
    }

    // The names of the per-method receipts written beside the inventory receipt.
    static let methodNames = ["reply", "show-chat-title", "voice-audio-batch",
        "speaker-owner-before-selection", "speaker-owner-participants", "speaker-owner-queued-expired",
        "speaker-owner-stale-join", "speaker-owner-failure-before", "speaker-owner-failure-unknown",
        "speaker-owner-later-occurrence", "speaker-owner-construction-action"]
    func methodReceipt(_ name: String) -> URL {
        home.appendingPathComponent(receipt.deletingPathExtension().lastPathComponent + "-" + name + ".json", isDirectory: false)
    }

    // The first check scans what the profile already holds: no symlink, nothing of another user,
    // nothing group- or world-writable anywhere inside it.
    private func inheritedProblem() -> String? {
        guard let walker = FileManager.default.enumerator(atPath: home.path) else { return "the profile cannot be listed" }
        while let relative = walker.nextObject() as? String {
            let path = home.path + "/" + relative
            var info = stat()
            guard lstat(path, &info) == 0 else { return "the profile changed while it was checked" }
            if (info.st_mode & S_IFMT) == S_IFLNK { return "the profile already contains a symlink: \(relative)" }
            if info.st_uid != getuid() { return "the profile already contains another user's \(relative)" }
            if (info.st_mode & 0o022) != 0 { return "the profile already contains a group- or world-writable \(relative)" }
        }
        return nil
    }

    // nil when `url` stays lexically inside the profile and every component that already exists
    // below it is a real, owned, not group/world-writable directory (or, for the last component, a
    // regular file). A component that does not exist yet ends the walk: it will be created fresh
    // below an owned real directory.
    func confinementProblem(_ url: URL) -> String? {
        let root = home.path, path = url.standardizedFileURL.path
        guard path == root || path.hasPrefix(root + "/") else { return "outside the profile" }
        let components = path.dropFirst(root.count).split(separator: "/").map(String.init)
        var current = root
        for (index, component) in components.enumerated() {
            guard component != ".", component != ".." else { return "relative component in \(path)" }
            current += "/" + component
            var info = stat()
            guard lstat(current, &info) == 0 else { return nil }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK { return "symlink at \(current)" }
            guard info.st_uid == getuid() else { return "\(current) belongs to another user" }
            guard (info.st_mode & 0o022) == 0 else { return "\(current) is group- or world-writable" }
            guard kind == S_IFDIR || (index == components.count - 1 && kind == S_IFREG) else {
                return "\(current) is not a plain directory or file"
            }
        }
        return nil
    }

    // Names of home-derived paths that are not physically confined; empty is the only safe answer.
    // First access caches several of them, which is why validate() (with its inherited-file scan)
    // must already have passed.
    func derivedPathsOutsideProfile() -> [String] {
        let derived: [(String, URL)] = [
            ("Library/Preferences", home.appendingPathComponent("Library/Preferences", isDirectory: true)),
            ("rows", home.appendingPathComponent("rows", isDirectory: true)),
            ("receipt", receipt)] + Self.methodNames.map { ("receipt-\($0)", methodReceipt($0)) } + [
            ("AppPaths.support", AppPaths.support), ("Diagnostics.shared", Diagnostics.shared.directory),
            ("SpokenCommandJournal.shared", SpokenCommandJournal.shared.directory),
            ("StartupSpeechFile.directory", StartupSpeechFile.directory), ("TranscriptArchive.directory", TranscriptArchive.directory),
            ("CustomScriptPhrases.file", CustomScriptPhrases.file), ("HControlMailbox.directory", HControlMailbox.directory),
            ("VoiceBridge.bindingsURL", VoiceBridge.bindingsURL), ("VoiceTimeline.databaseURL", VoiceTimeline.databaseURL()),
            ("CODEX_HOME", codexHome)]
        return derived.compactMap { name, url in confinementProblem(url).map { "\(name): \($0)" } }
    }

    // One row's private journal, Reply directory and scratch files: a fresh owned directory inside
    // the profile's real `rows` directory. An existing row directory is refused, never reused.
    func rowDirectory(_ row: String) throws -> URL {
        let safe = row.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }.joined()
        let rows = home.appendingPathComponent("rows", isDirectory: true)
        if let problem = confinementProblem(rows) { throw Self.refuse("rows: \(problem)") }
        var info = stat()
        if lstat(rows.path, &info) != 0 {
            try FileManager.default.createDirectory(at: rows, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let url = rows.appendingPathComponent(safe, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        if let problem = confinementProblem(url) { throw Self.refuse("row \(safe): \(problem)") }
        return url
    }

    func construction(execution: CommandFixtureExecution = .sink,
                      sink: @escaping (String, String, UUID) -> Void) -> CommandFixtureConstruction {
        CommandFixtureConstruction(profile: self, execution: execution, sink: sink)
    }
}

// The only way to arm a GateModel at its first initializer line, through
// GateModel.commandFixture(_:construction:). It is made from a validated profile, so holding one
// means validate() already passed in this process. — Claude Opus 5.5
final class CommandFixtureConstruction {
    let profile: CommandFixtureProfile
    let isolation = CommandFixtureIsolation()
    let sink: (String, String, UUID) -> Void
    let execution: CommandFixtureExecution
    fileprivate init(profile: CommandFixtureProfile, execution: CommandFixtureExecution,
                     sink: @escaping (String, String, UUID) -> Void) {
        self.profile = profile; self.execution = execution; self.sink = sink
    }
}
#endif
