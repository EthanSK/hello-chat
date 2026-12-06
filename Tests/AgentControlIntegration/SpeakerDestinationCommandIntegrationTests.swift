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
        XCTAssertFalse(model.enabled, "The test never starts recognition")
        await model.notificationReplies.shutdown()
    }

    func testReplacementCommandEditorRendersWithoutLaunchingOrSelectingAnything() async throws {
        _ = NSApplication.shared
        let command = SpeakerDestinationCommand(executable: "/fixture/relayctl", arguments: ["start"], expectedState: "running")
        let view = NSHostingView(rootView: Form { SpeakerDestinationCommandFields(command: .constant(command)) }.formStyle(.grouped))
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 560, height: 530), styleMask: [.borderless], backing: .buffered, defer: false)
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
