// Ethan, 7 December 2026: “switch app ... v-sync ... that needs to open my VE sync app”, then
// “And V Sync without the hyphen as well”. This drives the real phrase detector, app resolver,
// spelling upgrade and installed-app scan against a disposable wrapped-app fixture. Nothing is
// opened, activated or switched, and no microphone or Voice call is used. — Claude Opus 5.5
import Foundation

@main enum VeSyncAppSpellingTests {
    static func main() throws {
        var checks = 0
        func check(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        let id = "com.etekcity.vesyncPlatform"
        let installed = AppCandidate(id: id, names: ["VeSync"], url: URL(fileURLWithPath: "/fixture/VeSync.app"), pid: nil)
        let running = AppCandidate(id: id, names: ["VeSync"], url: URL(fileURLWithPath: "/fixture/VeSync.app"), pid: 4242)
        // Default Switch app and Open app rows (GateCore's 21 November prefix upgrades).
        let change = ["Switch app", "Switch up", "Switch to", "Switch"].map {
            PhrasePattern(slot: .switchAppPhrase, text: $0, similar: true, dictionaries: .init()) }
        let open = ["Open app", "Show app", "Show me", "Show", "Open"].map {
            PhrasePattern(slot: .openAppPhrase, text: $0, similar: true, dictionaries: .init()) }
        let spellings = AppNameSpellings()

        // Portable defaults: a fresh install knows VeSync and V-sync without saved settings.
        check(spellings.spellings(for: id) == ["VeSync", "V-sync"], "Fresh installs get the VeSync built-ins")
        // One key for every requested form: case, hyphens and spaces are ignored.
        let forms = ["VeSync", "vesync", "VESYNC", "Ve Sync", "V-sync", "V-Sync", "V Sync", "v sync", "vsync", "Vsync"]
        for form in forms {
            guard case .match(let found, _) = AppResolver.resolve(form, among: [installed], allowFuzzy: false, spellings: spellings) else {
                check(false, "Strict lookup must resolve \(form)"); continue
            }
            check(found.id == id, "\(form) names the VeSync bundle")
        }

        // Spoken prefixes followed by each form reach the exact installed bundle, or the running copy.
        for form in forms {
            for prefix in ["Switch app", "Switch up", "Show app", "Show", "Open app", "Open"] {
                var detector = AppCommandDetector(usesEditableShortForms: true)
                detector.audio(level: 0.2, seconds: 0.1, at: 0)
                detector.update("\(prefix) \(form)", at: 0)
                detector.audio(level: 0, seconds: 1, at: 1)
                let commands = detector.poll(switchPrefixes: change, openPrefixes: open,
                                             immediateSwitchNames: installed.names + spellings.spellings(for: id))
                check(commands.count == 1, "One command for \(prefix) \(form)")
                check(AppCommandPlanner.decide(commands[0], running: [], installed: [installed], spellings: spellings) == .open(installed),
                      "\(prefix) \(form) opens the installed VeSync")
                check(AppCommandPlanner.decide(commands[0], running: [running], installed: [installed], spellings: spellings) == .activate(running),
                      "\(prefix) \(form) brings a running VeSync forward")
            }
        }

        // Safeguards: an unrelated app keeps its own names, and another app's saved V-sync wins
        // over the new built-in instead of both claiming it.
        let videoTool = AppCandidate(id: "test.vsync-tool", names: ["Frame Sync"], url: URL(fileURLWithPath: "/fixture/Frame Sync.app"), pid: nil)
        if case .match(let found, _) = AppResolver.resolve("Frame Sync", among: [installed, videoTool], allowFuzzy: false, spellings: spellings) {
            check(found.id == videoTool.id, "Other apps keep their names")
        } else { check(false, "Frame Sync still resolves") }
        let claimed = AppNameSpellings(overrides: [videoTool.id: ["V sync"]])
        check(!claimed.spellings(for: id).contains("V-sync"), "A spelling another app saved is not taken by the built-in")
        check(claimed.aliases["vsync"] == [videoTool.id], "The saved owner keeps V sync")

        // Saved settings: the one-time upgrade adds only missing spellings to an existing VeSync
        // list, keeps Ethan's already-saved pair unchanged, and keeps an empty list empty.
        let additions = AppNameSpellings.upgrades.first { $0.marker == "appNameSpellingDefaults20261207" }!.additions
        check(AppNameSpellings.upgraded([id: ["VeSync", "V-sync"]], adding: additions)[id] == ["VeSync", "V-sync"],
              "Ethan's saved VeSync and V-sync stay as they are")
        check(AppNameSpellings.upgraded([id: ["Plugs"]], adding: additions)[id] == ["Plugs", "VeSync", "V-sync"],
              "A custom VeSync list gains the new spellings once")
        check(AppNameSpellings.upgraded([id: []], adding: additions)[id] == [], "An app-names-only choice stays empty")
        check(AppNameSpellings.upgraded(["other": ["Thing"]], adding: additions) == ["other": ["Thing"]], "Other saved apps are untouched")

        // iPhone and iPad apps installed on a Mac keep Info.plist inside Wrapper/<Name>.app. The real
        // scan must still list a closed VeSync, and a link that leaves the bundle is never followed.
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("HChatVeSyncTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        func wrapped(_ name: String, id: String, link: String) throws {
            let outer = root.appendingPathComponent("\(name).app"), inner = outer.appendingPathComponent("Wrapper/\(name).app")
            try fileManager.createDirectory(at: inner, withIntermediateDirectories: true)
            let info: NSDictionary = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL", "CFBundleName": name, "CFBundleDisplayName": name]
            try info.write(to: inner.appendingPathComponent("Info.plist"))
            try fileManager.createSymbolicLink(atPath: outer.appendingPathComponent("WrappedBundle").path, withDestinationPath: link)
        }
        try wrapped("VeSync", id: id, link: "Wrapper/VeSync.app")
        let outside = root.appendingPathComponent("Outside.app")
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "test.outside", "CFBundlePackageType": "APPL"] as NSDictionary).write(to: outside.appendingPathComponent("Info.plist"))
        try wrapped("Escape", id: "test.escape", link: outside.path)
        let info = InstalledAppCatalog.readBundle(root.appendingPathComponent("VeSync.app"))
        check(info?.id == id && info?.packageType == "APPL" && info?.names.contains("VeSync") == true, "Wrapped bundle metadata is read")
        check(InstalledAppCatalog.readBundle(root.appendingPathComponent("Escape.app")) == nil, "A WrappedBundle link outside the bundle is refused")
        let scanned = InstalledAppCatalog.scan(roots: [.init(url: root, nested: true)], list: InstalledAppCatalog.listDirectory,
                                               read: InstalledAppCatalog.readBundle)
        check(scanned.map(\.id) == [id], "The scan lists the closed wrapped VeSync only")
        check(scanned.first?.url?.lastPathComponent == "VeSync.app" && scanned.first?.url?.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path,
              "Open targets the outer VeSync.app")
        guard let catalogued = scanned.first else { preconditionFailure("VeSync scanned") }
        var detector = AppCommandDetector(usesEditableShortForms: true)
        detector.audio(level: 0.2, seconds: 0.1, at: 0)
        detector.update("Switch app V Sync", at: 0)
        detector.audio(level: 0, seconds: 1, at: 1)
        let commands = detector.poll(switchPrefixes: change, openPrefixes: open,
                                     immediateSwitchNames: catalogued.names + spellings.spellings(for: id))
        check(commands.count == 1 && AppCommandPlanner.decide(commands[0], running: [], installed: scanned, spellings: spellings) == .open(catalogued),
              "Switch app V Sync opens the scanned, closed VeSync")
        print("VeSync app spelling: \(checks) checks passed; no native action")
    }
}
