// Each Switch input device phrase pairing's ordered fallbacks, with the real pairing model,
// MicrophonePriority rules, Agent Control validation and Mac-input selector on inert fixture
// hardware. No microphone, route, permission, window or saved preference outside a private suite.
// — Claude Opus 5.5
import Foundation
import CoreAudio

@main enum NamedMicrophoneFallbackTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ condition: Bool, _ reason: String) { precondition(condition, reason); checks += 1 }
        let builtIn = MicrophoneInput(id: 1, uid: "fixture-built-in", name: "Fixture built-in microphone")
        let studio = MicrophoneInput(id: 2, uid: "fixture-studio-usb", name: "Fixture studio interface")
        let wireless = MicrophoneInput(id: 3, uid: "fixture-headset-bluetooth", name: "Fixture headset")
        let dongle = MicrophoneInput(id: 4, uid: "fixture-headset-usb-dongle", name: "Fixture headset")

        // Legacy pairings read exactly as before, and a pairing without fallbacks writes the same fields.
        let legacyJSON = #"{"microphones":[{"id":"6D0C8F7E-0A51-4F3C-9E55-3D9A3C0F1B01","names":["Headset","Head set"],"uid":"fixture-headset-bluetooth","deviceName":"Fixture headset"},{"id":"6D0C8F7E-0A51-4F3C-9E55-3D9A3C0F1B02","names":["Desk"],"uid":"","deviceName":""},{"id":"6D0C8F7E-0A51-4F3C-9E55-3D9A3C0F1B03","names":["New"],"deviceName":""}]}"#
        let legacy = try! JSONDecoder().decode(SwitchInputNamedMicrophones.self, from: Data(legacyJSON.utf8))
        check(legacy.microphones.map(\.id.uuidString) == ["6D0C8F7E-0A51-4F3C-9E55-3D9A3C0F1B01", "6D0C8F7E-0A51-4F3C-9E55-3D9A3C0F1B02", "6D0C8F7E-0A51-4F3C-9E55-3D9A3C0F1B03"],
              "Saved pairing IDs are preserved")
        check(legacy.microphones[0].names == ["Headset", "Head set"] && legacy.microphones[0].uid == wireless.uid
              && legacy.microphones[0].deviceName == "Fixture headset" && legacy.microphones[0].fallbacks.isEmpty, "A legacy pairing keeps its names and exact device and has no fallbacks")
        check(legacy.microphones[1].followsCommandMicrophone && legacy.microphones[1].isComplete, "The command-microphone choice is preserved")
        check(legacy.microphones[2].uid == nil && !legacy.microphones[2].isComplete, "An unchosen pairing stays unchosen")
        let rewritten = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
        let rows = rewritten["microphones"] as! [[String: Any]]
        check(rows.allSatisfy { $0["fallbacks"] == nil } && rows[0]["uid"] as? String == wireless.uid && rows[2]["uid"] == nil,
              "Without fallbacks the saved representation is unchanged")
        let malformed = #"{"microphones":[{"names":["Headset"],"uid":"fixture-headset-bluetooth","fallbacks":"not a list"}]}"#
        let lenient = try! JSONDecoder().decode(SwitchInputNamedMicrophones.self, from: Data(malformed.utf8))
        check(lenient.microphones.count == 1 && lenient.microphones[0].uid == wireless.uid && lenient.microphones[0].fallbacks.isEmpty,
              "An unreadable fallback list never drops the pairing")

        // Ordered fallbacks through the same MicrophonePriority editing rules.
        var computer = SwitchInputMicrophone(names: ["Computer"], uid: studio.uid, deviceName: studio.name)
        computer.editFallbacks { $0.add(builtIn) }
        computer.editFallbacks { $0.add(builtIn) }
        computer.editFallbacks { $0.add(studio) }
        check(computer.fallbacks.map(\.uid) == [builtIn.uid], "Repeats and the chosen microphone are never listed")
        computer.editFallbacks { $0.add(wireless) }
        computer.editFallbacks { $0.move(uid: wireless.uid, by: -1) }
        check(computer.fallbacks.map(\.uid) == [wireless.uid, builtIn.uid], "Fallbacks reorder")
        computer.editFallbacks { $0.remove(uid: wireless.uid) }
        check(computer.fallbacks.map(\.uid) == [builtIn.uid] && computer.fallbacks[0].name == builtIn.name, "Fallbacks remove and keep their names")
        var promoted = computer
        promoted.choose(uid: builtIn.uid, deviceName: builtIn.name)
        check(promoted.uid == builtIn.uid && promoted.fallbacks.isEmpty, "Choosing a fallback moves it out of the fallbacks")
        var capped = SwitchInputMicrophone(names: ["Many"], uid: studio.uid)
        capped.editFallbacks { list in for index in 0..<20 { list.add(MicrophoneInput(id: AudioDeviceID(100 + index), uid: "fixture-\(index)", name: "Fixture \(index)")) } }
        check(capped.fallbacks.count == SwitchInputMicrophone.fallbackLimit, "Fallbacks are bounded")
        let encoded = try! JSONEncoder().encode(SwitchInputNamedMicrophones(microphones: [computer]))
        check(try! JSONDecoder().decode(SwitchInputNamedMicrophones.self, from: encoded).microphones == [computer], "Fallbacks persist")
        check((try! JSONSerialization.jsonObject(with: encoded) as! [String: Any]).description.contains("fallbacks"), "Fallbacks are written when present")

        // Resolution: the chosen microphone, then fallbacks in order; nothing connected refuses.
        check(computer.resolve(commandMicrophone: nil, devices: [builtIn, studio])! == (studio, false), "The chosen microphone wins while connected")
        check(computer.resolve(commandMicrophone: nil, devices: [builtIn, wireless])! == (builtIn, true), "The first connected fallback replaces a disconnected choice")
        check(computer.resolve(commandMicrophone: builtIn, devices: [wireless]) == nil, "No listed microphone connected: refuse, never another device or the system default")
        let sameName = MicrophoneInput(id: 2, uid: "fixture-other-unit", name: studio.name)
        check(computer.resolve(commandMicrophone: nil, devices: [sameName])  == nil, "A similarly named device with another UID never matches")
        let headset = SwitchInputMicrophone(names: ["Headset"], uid: wireless.uid, deviceName: wireless.name)
        check(headset.resolve(commandMicrophone: nil, devices: [dongle, builtIn]) == nil, "The USB dongle with the same name is not the chosen Bluetooth headset")
        var desk = SwitchInputMicrophone(names: ["Desk"], uid: SwitchInputMicrophone.commandMicrophone)
        desk.editFallbacks { $0.add(builtIn) }
        check(desk.resolve(commandMicrophone: studio, devices: [studio, builtIn])! == (studio, false), "The command microphone is the chosen microphone")
        check(desk.resolve(commandMicrophone: studio, devices: [builtIn])! == (builtIn, true), "A stale command microphone falls to the pairing's own fallback")
        check(desk.resolve(commandMicrophone: nil, devices: [builtIn])! == (builtIn, true), "No command microphone uses the fallback")
        var draft = SwitchInputMicrophone(names: ["Draft"])
        draft.editFallbacks { $0.add(builtIn) }
        check(draft.resolve(commandMicrophone: nil, devices: [builtIn]) == nil, "An unchosen pairing never resolves, even with fallbacks")

        let named = SwitchInputNamedMicrophones(microphones: [computer, headset, desk])
        let id = computer.id.uuidString
        check(named.target(for: id, commandMicrophone: nil, devices: [builtIn]) == builtIn
              && named.resolution(for: id, commandMicrophone: nil, devices: [builtIn])?.fallback == true, "Named targets use fallbacks")
        check(named.target(for: UUID().uuidString, commandMicrophone: nil, devices: [builtIn, studio]) == nil, "A removed pairing never resolves")

        // The real selector: one decision, a guarded write, readback, and refusal without writes.
        var devices = [builtIn, wireless], current: AudioDeviceID = wireless.id, writes = 0
        let selector = SystemInputSwitch(hardware: .init(devices: { devices }, current: { current }, select: { writes += 1; current = $0; return noErr }))
        check(selector.select(named.target(for: id, commandMicrophone: nil, devices: devices), permitted: { true }) == .confirmed
              && current == builtIn.id && writes == 1, "Switching to Computer uses its fallback while the interface is away")
        devices = [wireless]
        check(selector.select(named.target(for: id, commandMicrophone: nil, devices: devices), permitted: { true }) == .unavailable && writes == 1,
              "With nothing listed connected the command refuses without a write")
        devices = [builtIn, studio, wireless]
        check(selector.select(named.target(for: id, commandMicrophone: nil, devices: devices), permitted: { false }) == .expired && writes == 1,
              "An expired request never writes")
        check(selector.select(named.target(for: id, commandMicrophone: nil, devices: devices), permitted: { true }) == .confirmed
              && current == studio.id && writes == 2, "The chosen microphone returns first once it's back")

        // Ambiguity treats the chosen microphone plus its order as one destination.
        let prefixes = [PhrasePattern(slot: .switchInputPhrase, text: "Switch input", similar: false, dictionaries: .init())]
        let sameOrder = SwitchInputNamedMicrophones(microphones: [computer, SwitchInputMicrophone(names: ["Computer mic"], uid: studio.uid, fallbacks: computer.fallbacks)])
        check(sameOrder.issue(prefixes: prefixes) == nil, "Nested names for the same destination and order are harmless")
        let otherOrder = SwitchInputNamedMicrophones(microphones: [computer, SwitchInputMicrophone(names: ["Computer mic"], uid: studio.uid)])
        check(otherOrder.issue(prefixes: prefixes) == SwitchInputNamedMicrophones.distinctNamesMessage && otherOrder.commands(prefixes: prefixes).isEmpty,
              "Nested names with different fallbacks are ambiguous")
        let commands = named.commands(prefixes: prefixes)
        check(commands.contains { PhraseList.key($0.pattern.text) == "switchinputtocomputer" && $0.output == id }
              && commands.contains { PhraseList.key($0.pattern.text) == "switchinputcomputer" && $0.output == id },
              "“Computer” and “to Computer” are connectors plus one name")

        // Agent Control edits: the same owner and validation, never a selection.
        let saved = SwitchInputNamedMicrophones(microphones: [computer, headset])
        func edit(_ rows: [[String: Any]], devices: [MicrophoneInput] = [builtIn, studio, wireless]) -> Result<SwitchInputNamedMicrophones, SwitchInputNamedMicrophones.AgentEditError> {
            SwitchInputNamedMicrophones.agentEdit(rows: rows, saved: saved, devices: devices)
        }
        let computerID = computer.id.uuidString.lowercased(), headsetID = headset.id.uuidString.lowercased()
        if case .success(let kept) = edit([["id": computerID, "names": ["Computer"], "uid": studio.uid], ["id": headsetID, "names": ["Headset"], "uid": wireless.uid]]) {
            check(kept == saved, "Omitted fallbacks keep the saved order")
        } else { check(false, "A valid edit succeeds") }
        if case .success(let cleared) = edit([["id": computerID, "names": ["Computer"], "uid": studio.uid, "fallbacks": [String]()]]) {
            check(cleared.microphones.count == 1 && cleared.microphones[0].fallbacks.isEmpty, "[] clears fallbacks")
        } else { check(false, "Clearing succeeds") }
        if case .success(let ordered) = edit([["id": computerID, "names": ["Computer"], "uid": studio.uid, "fallbacks": [wireless.uid, builtIn.uid]]]) {
            check(ordered.microphones[0].fallbacks.map(\.uid) == [wireless.uid, builtIn.uid] && ordered.microphones[0].fallbacks[0].name == wireless.name,
                  "Fallbacks take the given order and current names")
        } else { check(false, "Ordering succeeds") }
        if case .success(let away) = edit([["id": computerID, "names": ["Computer"], "uid": studio.uid, "fallbacks": [builtIn.uid]]], devices: [wireless]) {
            check(away.microphones[0].fallbacks == computer.fallbacks && away.microphones[0].deviceName == studio.name,
                  "Disconnected saved choices and fallbacks can be kept with their saved names")
        } else { check(false, "Keeping disconnected saved devices succeeds") }
        check(edit([["names": ["Studio"], "uid": studio.uid, "fallbacks": ["fixture-invented"]]]) == .failure(.unavailable("Unknown fallback microphone. Read devices for current microphone UIDs.")),
              "An unknown fallback is refused, not invented")
        check(edit([["names": ["Studio"], "uid": "fixture-invented"]]) == .failure(.unavailable("Unknown microphone. Read devices for current microphone UIDs.")),
              "An unknown chosen microphone is refused")
        check(edit([["names": ["Studio"], "uid": studio.uid, "fallbacks": [studio.uid]]]) == .failure(.invalid("A fallback repeats the chosen microphone.")),
              "A fallback can't repeat the chosen microphone")
        check(edit([["names": ["  ", "!"], "uid": studio.uid]]) == .failure(.invalid("Each microphone needs at least one name with letters or numbers.")),
              "Each pairing needs a spoken name")
        if case .success(let fresh) = edit([["names": ["Desk"], "uid": "", "fallbacks": [builtIn.uid]]]) {
            check(fresh.microphones[0].followsCommandMicrophone && fresh.microphones[0].fallbacks.map(\.uid) == [builtIn.uid],
                  "The command microphone can have device fallbacks")
        } else { check(false, "A command-microphone pairing succeeds") }

        // Original all-pairs validator, retained only as a parity oracle for the sorted scan.
        func previousIssue(_ named: SwitchInputNamedMicrophones, prefixes: [PhrasePattern]) -> String? {
            var names: [(words: [String], uid: String)] = []
            for entry in named.complete {
                let uid = entry.destination.joined(separator: "\n")
                for name in entry.spokenNames {
                    let words = PhraseMatcher.words(name)
                    if names.contains(where: { $0.uid != uid && (words.starts(with: $0.words) || $0.words.starts(with: words)) }) { return SwitchInputNamedMicrophones.distinctNamesMessage }
                    names.append((words, uid))
                }
            }
            var phrases: [(key: String, uid: String)] = []
            for prefix in SwitchInputNamedMicrophones.prefixForms(prefixes) {
                for connector in SwitchInputNamedMicrophones.connectors {
                    for name in names {
                        let key = PhraseList.key("\(prefix)\(connector) " + name.words.joined(separator: " "))
                        if phrases.contains(where: { $0.uid != name.uid && (key.hasPrefix($0.key) || $0.key.hasPrefix(key)) }) { return SwitchInputNamedMicrophones.distinctNamesMessage }
                        phrases.append((key, name.uid))
                    }
                }
            }
            return nil
        }
        let prefixSets = [prefixes, [PhrasePattern(text: "Switch input", similar: false), PhrasePattern(text: "Switch", similar: false)]]
        let namesPool = ["Mic", "Mic desk", "Microphone", "M i c", "Micro phone", "Desk", "Desk mic", "Input desk", "To desk", "Écran", "E\u{301}cran", "Écran mic", "麦克风", "麦克风 二", "A", "AB", "A B"]
        var state: UInt64 = 0x346721
        func next(_ limit: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 32) % UInt64(limit)) }
        for _ in 0..<1000 {
            let entries = (0..<(1 + next(8))).map { _ -> SwitchInputMicrophone in
                let uid = "fixture-\(next(4))"
                let names = (0..<(1 + next(4))).map { _ in namesPool[next(namesPool.count)] }
                return .init(names: names, uid: uid, fallbacks: next(3) == 0 ? [.init(uid: "fallback-\(next(3))", name: "Fixture")] : [])
            }
            let sample = SwitchInputNamedMicrophones(microphones: entries)
            for forms in prefixSets { check(sample.issue(prefixes: forms) == previousIssue(sample, prefixes: forms), "Sorted prefix validation preserves original names, Unicode, nested same-owner and compact command conflicts") }
        }

        // Configuration stays separate from the command microphone and its priority order.
        let suite = "HelloChat.NamedFallbackTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let hardware = MicrophoneInputs.Hardware(devices: { [builtIn, studio] }, systemDefault: { builtIn.id })
        let command = MicrophoneInputs(defaults: defaults, hardware: hardware)
        command.selectSingle(uid: builtIn.uid)
        let before = (command.selectedUID, command.priority)
        SwitchInputNamedMicrophones(microphones: [computer]).save(to: defaults)
        check(SwitchInputNamedMicrophones.load(from: defaults).microphones == [computer], "Saved fallbacks reload")
        check(command.selectedUID == before.0 && command.priority == before.1 && defaults.object(forKey: MicrophonePriority.defaultsKey) == nil,
              "Pairing fallbacks never touch the command microphone or its priority order")

        print("NamedMicrophoneFallbackTests: \(checks) checks passed")
    }
}
