// Real named-input model, revision and rendered editor in a disposable profile.
// No recognition, microphone capture, route write or visible window. — GPT-6.1 Sol
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class NamedMicrophoneIntegrationTests: XCTestCase {
    private func requireIsolatedHome() throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: home).appendingPathComponent("control-fixture-owner").path)
        else { throw XCTSkip("Use the isolated control fixture") }
    }
    func testNamedMicrophonePersistenceAndActualSettingsRevision() async throws {
        try requireIsolatedHome()
        let key = SwitchInputNamedMicrophones.defaultsKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let model = GateModel(enableSpotifyControl: false)
        let captureUID = model.inputs.selectedUID, capturePriority = model.inputs.priority
        let bareUID = model.switchInputMicrophones.selectedUID
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func snapshot() async throws -> [String: Any] {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1,
                "id": UUID().uuidString, "expiresAt": Date().timeIntervalSince1970 + 20,
                "operation": "settings.read", "arguments": [:]]))
            let response = try await control.handle(request)
            return try XCTUnwrap(response.result as? [String: Any])
        }
        let initial = try await snapshot()
        model.switchInputNamedMicrophones = .init(microphones: [
            .init(names: ["Headset", "Head set"], uid: "fixture-headset", deviceName: "Fixture headset"),
            .init(names: ["Studio"], uid: "fixture-studio", deviceName: "Fixture studio")])
        let updated = try await snapshot()
        XCTAssertNotEqual(initial["revision"] as? String, updated["revision"] as? String)
        let settings = try XCTUnwrap(updated["settings"] as? [String: Any])
        let entries = try XCTUnwrap(settings["switchInputNamedMicrophones"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0]["names"] as? [String], ["Headset", "Head set"])
        XCTAssertEqual(SwitchInputNamedMicrophones.load(), model.switchInputNamedMicrophones)
        XCTAssertEqual(model.inputs.selectedUID, captureUID)
        XCTAssertEqual(model.inputs.priority, capturePriority)
        XCTAssertEqual(model.switchInputMicrophones.selectedUID, bareUID)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
    func testNamedMicrophoneEditorRendersWithoutSelectingDevices() async throws {
        try requireIsolatedHome()
        let key = SwitchInputNamedMicrophones.defaultsKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let model = GateModel(enableSpotifyControl: false)
        let fixtures = [MicrophoneInput(id: 1, uid: "fixture-laptop", name: "Laptop microphone"),
                        MicrophoneInput(id: 2, uid: "fixture-headset", name: "USB headset microphone"),
                        MicrophoneInput(id: 3, uid: "fixture-studio", name: "Studio microphone with a long descriptive name")]
        let suite = "HChat.NamedMicRender." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let inputs = MicrophoneInputs(defaults: defaults, hardware: .init(devices: { fixtures }, systemDefault: { fixtures[0].id }))
        model.switchInputNamedMicrophones = .init(microphones: [
            .init(names: ["Headset", "Head set", "Headphones"], uid: fixtures[1].uid, deviceName: fixtures[1].name),
            .init(names: ["Studio"], uid: fixtures[2].uid, deviceName: fixtures[2].name),
            .init(names: ["Travel headset"], uid: "fixture-disconnected", deviceName: "Disconnected travel headset"),
            .init(names: ["New input"])])
        let before = model.switchInputNamedMicrophones
        let directory = try XCTUnwrap(ProcessInfo.processInfo.environment["HCHAT_MICROPHONE_RENDER_DIR"])
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for (name, scheme, width) in [("named-input-dark", ColorScheme.dark, CGFloat(560)),
                                      ("named-input-light", ColorScheme.light, CGFloat(560)),
                                      ("named-input-narrow", ColorScheme.dark, CGFloat(420))] {
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 1800),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: SwitchInputSettingsView(model: model, inputs: inputs, commandInputs: inputs)
                .padding().environment(\.colorScheme, scheme).background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 1800)
            window.contentView = host
            for _ in 0..<6 { host.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000) }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            XCTAssertFalse(window.isVisible)
            XCTAssertGreaterThan(png.count, 1000)
        }
        XCTAssertEqual(model.switchInputNamedMicrophones, before)
        XCTAssertEqual(inputs.selected?.uid, fixtures[0].uid)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
}
