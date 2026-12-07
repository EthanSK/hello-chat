// Actual phrase detector and app resolver; no native opening, activation or Voice. — GPT-6.1 Sol
import Foundation
@main enum BambuAppSpellingTests {
    static func main() {
        let id = "com.bambulab.bambu-studio"
        let installed = AppCandidate(id: id, names: ["BambuStudio"], url: URL(fileURLWithPath: "/fixture/BambuStudio.app"), pid: nil)
        let open = ["Open app", "Show app", "Show me", "Show", "Open"].map { PhrasePattern(slot: .openAppPhrase, text: $0, similar: true, dictionaries: .init()) }
        let change = PhrasePattern(slot: .switchAppPhrase, text: "Switch app", similar: true, dictionaries: .init())
        let spellings = AppNameSpellings()
        var checks = 0
        for name in ["Bambu Studio", "Bamboo Studio"] {
            for prefix in ["Show", "Open", "Switch app"] {
                var detector = AppCommandDetector(usesEditableShortForms: true)
                detector.audio(level: 0.2, seconds: 0.1, at: 0)
                detector.update("\(prefix) \(name)", at: 0)
                detector.audio(level: 0, seconds: 1, at: 1)
                let commands = detector.poll(switchPrefixes: [change], openPrefixes: open,
                    immediateSwitchNames: installed.names + spellings.spellings(for: id))
                precondition(commands.count == 1, prefix + name)
                precondition(AppCommandPlanner.decide(commands[0], running: [], installed: [installed], spellings: spellings) == .open(installed), "A recognized spelling must resolve the exact installed bundle: " + prefix + name)
                checks += 2
            }
        }
        for mention in ["I said show Bamboo Studio", "don't show Bamboo Studio"] {
            var detector = AppCommandDetector(usesEditableShortForms: true)
            detector.audio(level: 0.2, seconds: 0.1, at: 0); detector.update(mention, at: 0)
            detector.audio(level: 0, seconds: 1, at: 1)
            let commands = detector.poll(switchPrefixes: [change], openPrefixes: open,
                immediateSwitchNames: installed.names + spellings.spellings(for: id))
            precondition(commands.count == 1 && commands[0].name == "bamboo studio", "A complete reported or negated Bambu phrase remains literal")
            precondition(AppCommandPlanner.decide(commands[0], running: [], installed: [installed], spellings: spellings) == .open(installed),
                         "Literal matching still resolves the exact Bambu bundle rather than guessing a target")
            precondition(detector.poll(switchPrefixes: [change], openPrefixes: open,
                immediateSwitchNames: installed.names + spellings.spellings(for: id)).isEmpty, "The same Bambu occurrence cannot replay")
            checks += 3
        }
        let saved = [id: ["My printer"], "other": ["Another app"]]
        // Look the batch up by marker: later upgrades (such as VeSync) append after it. — Claude Opus 5.5
        let additions = AppNameSpellings.upgrades.first { $0.marker == "appNameSpellingDefaults20261204" }!.additions
        let upgraded = AppNameSpellings.upgraded(saved, adding: additions)
        precondition(upgraded[id] == ["My printer", "Bambu Studio", "Bamboo Studio"])
        precondition(upgraded["other"] == saved["other"])
        precondition(AppNameSpellings.upgraded([id: []], adding: additions)[id] == [])
        checks += 3
        print("Bambu app spelling: \(checks) checks passed; no native action")
    }
}
