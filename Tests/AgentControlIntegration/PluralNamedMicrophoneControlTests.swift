// settings.commandPlurals, settings.namedMicrophones (with per-pairing fallbacks) and the named
// input.selectConfigured refusals through the real catalogue, owners and revision, in the
// disposable control-fixture profile. Every input.selectConfigured request here is refused before
// the selector runs, so no Mac input is changed. No recognition, capture, window or call.
// — Claude Opus 5.5
import Foundation
import XCTest
@testable import HelloChat

@MainActor final class PluralNamedMicrophoneControlTests: XCTestCase {
    private func requireIsolatedHome() throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: home).appendingPathComponent("control-fixture-owner").path)
        else { throw XCTSkip("Use the isolated control fixture") }
    }
    private func send(_ control: HAgentControl, _ operation: String, _ arguments: [String: Any]) async throws -> HControlOutcome {
        let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
            "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments]))
        return try await control.handle(request)
    }
    private func snapshot(_ control: HAgentControl) async throws -> (revision: String, settings: [String: Any]) {
        let outcome = try await send(control, "settings.read", [:])
        let result = try XCTUnwrap(outcome.result as? [String: Any])
        return (try XCTUnwrap(result["revision"] as? String), try XCTUnwrap(result["settings"] as? [String: Any]))
    }

    func testPluralsAppSettingAndExplicitOverrides() async throws {
        try requireIsolatedHome()
        let defaults = UserDefaults.standard
        let saved = [CommandPlurals.preferenceKey, CommandPlurals.defaultKey, CommandPlurals.enabledKey].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        for (key, _) in saved { defaults.removeObject(forKey: key) }
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        let key = HomeCommand.speakerOutput.id
        let first = try await snapshot(control)
        XCTAssertEqual(first.settings["commandPluralsEnabled"] as? Bool, true)
        _ = try await send(control, "settings.commandPlurals", ["command": key, "enabled": true, "revision": first.revision])
        let second = try await snapshot(control)
        XCTAssertEqual((second.settings["pluralOverrides"] as? [String: Bool])?[key], true)
        _ = try await send(control, "settings.commandPluralsEnabled", ["value": false, "revision": second.revision])
        let third = try await snapshot(control)
        XCTAssertTrue(CommandPlurals.load().isEnabled(.speakerOutput))
        XCTAssertFalse(CommandPlurals.load().isEnabled(.switchInputPhrase))
        _ = try await send(control, "settings.inheritCommandPlurals", ["command": key, "revision": third.revision])
        XCTAssertFalse(CommandPlurals.load().isEnabled(.speakerOutput))
        XCTAssertNil(CommandPlurals.load().choice(for: .speakerOutput))
        await model.notificationReplies.shutdown()
    }
    func testCommandPluralsUseTheSharedChoiceAndRevision() async throws {
        try requireIsolatedHome()
        let saved = UserDefaults.standard.object(forKey: CommandPlurals.preferenceKey)
        defer { UserDefaults.standard.set(saved, forKey: CommandPlurals.preferenceKey) }
        UserDefaults.standard.removeObject(forKey: CommandPlurals.preferenceKey)
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        let schema = try XCTUnwrap((control.operations["settings.commandPlurals"]?.schema["arguments"] as? [String: Any])?["properties"] as? [String: Any])
        let commands = try XCTUnwrap((schema["command"] as? [String: Any])?["enum"] as? [String])
        XCTAssertTrue(commands.contains(HomeCommand.speakerOutput.id) && commands.contains(PhraseSlot.switchInputPhrase.rawValue))
        XCTAssertFalse(commands.contains(PhraseSlot.wakePhrase.rawValue) || commands.contains(PhraseSlot.sleepPhrase.rawValue), "Wake and End are not offered")
        let first = try await snapshot(control)
        XCTAssertEqual((first.settings["plurals"] as? [String: Bool])?[HomeCommand.speakerOutput.id], true, "Plurals start on")
        _ = try await send(control, "settings.commandPlurals", ["command": HomeCommand.speakerOutput.id, "enabled": false, "revision": first.revision])
        XCTAssertFalse(model.commandPlurals.isEnabled(.speakerOutput))
        XCTAssertEqual(CommandPlurals.load().isEnabled(.speakerOutput), false, "The choice is saved where the gear reads it")
        let second = try await snapshot(control)
        XCTAssertNotEqual(first.revision, second.revision)
        do { _ = try await send(control, "settings.commandPlurals", ["command": HomeCommand.speakerOutput.id, "enabled": true, "revision": first.revision]); XCTFail("A stale revision applied") }
        catch HControlFailure.conflict {}
        do { _ = try await send(control, "settings.commandPlurals", ["command": PhraseSlot.wakePhrase.rawValue, "enabled": true, "revision": second.revision]); XCTFail("Wake accepted plurals") }
        catch HControlFailure.invalid {}
        XCTAssertFalse(model.commandPlurals.isEnabled(.speakerOutput))
        await model.notificationReplies.shutdown()
    }

    func testNamedMicrophoneFallbacksAreEditedWithoutSelecting() async throws {
        try requireIsolatedHome()
        let key = SwitchInputNamedMicrophones.defaultsKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        let disconnected = SwitchInputMicrophone(names: ["Studio"], uid: "fixture-disconnected-studio", deviceName: "Fixture studio",
                                                 fallbacks: [.init(uid: "fixture-disconnected-laptop", name: "Fixture laptop")])
        model.switchInputNamedMicrophones = .init(microphones: [disconnected])
        let captureUID = model.inputs.selectedUID, capturePriority = model.inputs.priority
        let first = try await snapshot(control)
        let listed = try XCTUnwrap(first.settings["switchInputNamedMicrophones"] as? [[String: Any]])
        XCTAssertEqual(listed.first?["id"] as? String, disconnected.id.uuidString.lowercased())
        XCTAssertEqual((listed.first?["fallbacks"] as? [[String: String]])?.map { $0["uid"] }, ["fixture-disconnected-laptop"])

        // Omitted fallbacks keep the saved order, including disconnected devices; nothing is selected.
        _ = try await send(control, "settings.namedMicrophones", ["revision": first.revision, "microphones": [
            ["id": disconnected.id.uuidString, "names": ["Studio", "Studio mic"], "uid": "fixture-disconnected-studio"]]])
        XCTAssertEqual(model.switchInputNamedMicrophones.microphones.first?.fallbacks, disconnected.fallbacks)
        XCTAssertEqual(model.switchInputNamedMicrophones.microphones.first?.names, ["Studio", "Studio mic"])
        let second = try await snapshot(control)
        XCTAssertNotEqual(first.revision, second.revision)

        // Unknown devices are refused rather than invented.
        do {
            _ = try await send(control, "settings.namedMicrophones", ["revision": second.revision, "microphones": [
                ["id": disconnected.id.uuidString, "names": ["Studio"], "uid": "fixture-disconnected-studio", "fallbacks": ["fixture-never-seen"]]]])
            XCTFail("An unknown fallback was saved")
        } catch HControlFailure.unavailable {}
        do {
            _ = try await send(control, "settings.namedMicrophones", ["revision": second.revision, "microphones": [
                ["names": ["Studio"], "uid": "fixture-disconnected-studio", "fallbacks": ["fixture-a", "fixture-a"]]]])
            XCTFail("Repeated fallbacks were accepted")
        } catch HControlFailure.invalid {}
        // [] clears.
        _ = try await send(control, "settings.namedMicrophones", ["revision": second.revision, "microphones": [
            ["id": disconnected.id.uuidString, "names": ["Studio"], "uid": "fixture-disconnected-studio", "fallbacks": [String]()]]])
        XCTAssertEqual(model.switchInputNamedMicrophones.microphones.first?.fallbacks, [])
        XCTAssertEqual(SwitchInputNamedMicrophones.load(), model.switchInputNamedMicrophones)

        // Named selection refusals happen before the selector: unknown and incomplete pairings.
        do { _ = try await send(control, "input.selectConfigured", ["microphone": UUID().uuidString]); XCTFail("An unknown pairing selected") }
        catch HControlFailure.unavailable {}
        let draft = SwitchInputMicrophone(names: ["Draft"])
        model.switchInputNamedMicrophones.microphones.append(draft)
        do { _ = try await send(control, "input.selectConfigured", ["microphone": draft.id.uuidString]); XCTFail("An unchosen pairing selected") }
        catch HControlFailure.unavailable {}
        XCTAssertEqual(model.inputs.selectedUID, captureUID)
        XCTAssertEqual(model.inputs.priority, capturePriority)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
}
