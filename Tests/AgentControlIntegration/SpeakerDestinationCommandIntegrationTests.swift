// Actual catalogue/settings/action path with harmless printf, no output device,
// microphone, Voice session, shell or live relay. — GPT-6.1 Sol
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class SpeakerDestinationCommandIntegrationTests: XCTestCase {
    func testSavedReplacementCommandRunsWithoutAConnectedOutputAndKeepsRevisionAuthority() async throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs the isolated control fixture profile.") }
        let old = UserDefaults.standard.object(forKey: SpeakerOutputSettings.defaultsKey)
        defer { UserDefaults.standard.set(old, forKey: SpeakerOutputSettings.defaultsKey) }
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func send(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1,
                "id": UUID().uuidString, "expiresAt": Date().timeIntervalSince1970 + 20,
                "operation": operation, "arguments": arguments])))
        }
        let firstOutcome = try await send("settings.read")
        let first = try XCTUnwrap(firstOutcome.result as? [String: Any])
        let revision = try XCTUnwrap(first["revision"] as? String)
        let command = SpeakerDestinationCommand(executable: "/usr/bin/printf",
            arguments: ["%s", "{\"ok\":true,\"state\":\"running\"}"], expectedState: "running")
        let settings = SpeakerOutputSettings(destinations: [.init(names: "Fixture headset", output: "No such physical output", command: command)])
        let json = try HControlField.json(settings)
        XCTAssertTrue(HControlField.speakerSettings.accepts(json))
        let saved = try await send("settings.speakerDestinations", ["revision": revision, "settings": json])
        XCTAssertEqual(saved.state, .confirmed)
        XCTAssertEqual(SpeakerOutputSettings.load(), settings)
        let result = try await send("output.switch", ["output": "No such physical output"])
        XCTAssertEqual(result.state, .confirmed)
        XCTAssertEqual(result.message, "Output command confirmed: running.")
        XCTAssertFalse(model.switchingSpeakerOutput)
        do {
            _ = try await send("settings.speakerDestinations", ["revision": revision, "settings": json])
            XCTFail("Stale revision replaced settings")
        } catch HControlFailure.conflict {}
        var invalid = json as! [String: Any]
        var rows = invalid["destinations"] as! [[String: Any]]
        var script = rows[0]["command"] as! [String: Any]
        script["shell"] = "never allowed"; rows[0]["command"] = script; invalid["destinations"] = rows
        XCTAssertFalse(HControlField.speakerSettings.accepts(invalid))
        // Headset mode departure (8 December 2026): the typed relay binding is accepted by the
        // strict schema and survives the settings write; an unknown provider is refused. Nothing
        // here runs the fixture command or a relay. — Claude Opus 5.5
        var bound = settings
        bound.destinations[0].command?.provider = SpeakerModeProvider.scarlettRelayV1.rawValue
        bound.destinations.append(.init(names: "Fixture computer", output: "No such ordinary output"))
        let boundJSON = try HControlField.json(bound)
        XCTAssertTrue(HControlField.speakerSettings.accepts(boundJSON))
        let latestOutcome = try await send("settings.read")
        let latest = try XCTUnwrap(latestOutcome.result as? [String: Any])
        let latestRevision = try XCTUnwrap(latest["revision"] as? String)
        let boundSave = try await send("settings.speakerDestinations", ["revision": latestRevision, "settings": boundJSON])
        XCTAssertEqual(boundSave.state, .confirmed)
        XCTAssertEqual(SpeakerOutputSettings.load(), bound)
        XCTAssertEqual(SpeakerOutputSettings.load().modeEndpoints.map(\.executable), ["/usr/bin/printf"])
        XCTAssertNil(SpeakerOutputSettings.load().destinations[1].command, "Ordinary rows stay command-free")
        var unknown = boundJSON as! [String: Any]
        var unknownRows = unknown["destinations"] as! [[String: Any]]
        var unknownCommand = unknownRows[0]["command"] as! [String: Any]
        unknownCommand["provider"] = "someRelayV9"; unknownRows[0]["command"] = unknownCommand; unknown["destinations"] = unknownRows
        XCTAssertFalse(HControlField.speakerSettings.accepts(unknown))
        // Review r3: a supplied provider must be a known string even on a disabled command, and
        // JSON null or another type is not "absent". Each is refused through the real API with a
        // fresh revision, and the saved settings stay exactly as they were. — Claude Opus 5.5
        let invalidProviders: [(String, Any, Bool)] = [("someRelayV9", "someRelayV9", false), ("null", NSNull(), true),
                                                        ("number", 1, true), ("bool", true, true), ("empty", "", true)]
        for (name, value, enabled) in invalidProviders {
            var candidate = boundJSON as! [String: Any]
            var candidateRows = candidate["destinations"] as! [[String: Any]]
            var candidateCommand = candidateRows[0]["command"] as! [String: Any]
            candidateCommand["provider"] = value; candidateCommand["enabled"] = enabled
            candidateRows[0]["command"] = candidateCommand; candidate["destinations"] = candidateRows
            XCTAssertFalse(HControlField.speakerSettings.accepts(candidate), "Provider \(name) must be refused")
            let freshOutcome = try await send("settings.read")
            let fresh = try XCTUnwrap(freshOutcome.result as? [String: Any])
            let freshRevision = try XCTUnwrap(fresh["revision"] as? String)
            do {
                _ = try await send("settings.speakerDestinations", ["revision": freshRevision, "settings": candidate])
                XCTFail("Provider \(name) was saved")
            } catch {}
            XCTAssertEqual(SpeakerOutputSettings.load(), bound, "A refused write leaves the saved settings unchanged")
        }
        // Review r3 (F4): a disabled bound row and a legacy row with no provider are still
        // accepted through the real API (fresh revisions). Neither is a mode or an unresolved one.
        var disabledBound = bound
        disabledBound.destinations[0].command?.enabled = false
        var legacy = bound
        legacy.destinations[0].command?.provider = nil
        for (name, candidate) in [("disabled", disabledBound), ("legacy", legacy)] {
            let json = try HControlField.json(candidate)
            XCTAssertTrue(HControlField.speakerSettings.accepts(json), name)
            let freshOutcome = try await send("settings.read")
            let fresh = try XCTUnwrap(freshOutcome.result as? [String: Any])
            let freshRevision = try XCTUnwrap(fresh["revision"] as? String)
            let saved = try await send("settings.speakerDestinations", ["revision": freshRevision, "settings": json])
            XCTAssertEqual(saved.state, .confirmed, name)
            XCTAssertEqual(SpeakerOutputSettings.load(), candidate, name)
            XCTAssertTrue(SpeakerOutputSettings.load().modeEndpoints.isEmpty, name)
            XCTAssertFalse(SpeakerOutputSettings.load().hasUnresolvedModeProvider, name)
        }
        // The reader stays tolerant: an unknown value saved by another build keeps the whole list,
        // unchanged and editable. Enabled, it is an unresolved relay (review r3, F4): the settings
        // issue turns spoken speaker commands off and both selection paths refuse (see the speaker
        // owner tests). It is never silently left out of a plan.
        var historical = bound
        historical.destinations[0].command?.provider = "someRelayV9"
        historical.save()
        XCTAssertEqual(SpeakerOutputSettings.load(), historical, "The saved list round-trips unchanged")
        XCTAssertTrue(SpeakerOutputSettings.load().modeEndpoints.isEmpty)
        XCTAssertTrue(SpeakerOutputSettings.load().hasUnresolvedModeProvider)
        XCTAssertNotNil(SpeakerOutputSettings.load().issue)
        bound.save()
        XCTAssertFalse(model.enabled, "The test never starts recognition")
        await model.notificationReplies.shutdown()
    }

    func testReplacementCommandEditorRendersWithoutLaunchingOrSelectingAnything() async throws {
        _ = NSApplication.shared
        let command = SpeakerDestinationCommand(executable: "/fixture/relayctl", arguments: ["start"], expectedState: "running",
                                                provider: SpeakerModeProvider.scarlettRelayV1.rawValue)
        let view = NSHostingView(rootView: Form { SpeakerDestinationCommandFields(command: .constant(command)) }.formStyle(.grouped))
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 560, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view
        defer { window.close() }
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); await Task.yield() }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("output-command-editor.png"))
        }
        XCTAssertFalse(window.isVisible)
    }
}
