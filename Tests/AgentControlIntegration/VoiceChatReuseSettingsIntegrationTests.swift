// Render actual reuse rows without a visible window, starting Voice or changing
// personal preferences. Settings readback uses the existing isolated profile. — GPT-6.1 Sol
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class VoiceChatReuseSettingsIntegrationTests: XCTestCase {
    func testReuseRowsAndExistingSettingsReadbackUseTheSameSavedChoices() async throws {
        guard let path = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: path + "/control-fixture-owner") else { throw XCTSkip("Needs the isolated control fixture profile.") }
        let keys = [VoiceChatReuseSettings.enabledKey, VoiceChatReuseSettings.pinnedOnlyKey, VoiceChatReuseSettings.rememberedKey]
        let old = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { UserDefaults.standard.set(value, forKey: key) } }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        XCTAssertTrue(VoiceChatReuseSettings().enabled)
        XCTAssertFalse(VoiceChatReuseSettings().pinnedOnly) // fresh default off since 7 Dec 2026
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func snapshot() async throws -> [String: Any] {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": "settings.read", "arguments": [:]]))
            let outcome = try await control.handle(request)
            return try XCTUnwrap(outcome.result as? [String: Any])
        }
        let fresh = try await snapshot()
        let values = try XCTUnwrap(fresh["settings"] as? [String: Any])
        XCTAssertEqual(values["reuseLastCreatedVoiceChat"] as? Bool, true)
        XCTAssertEqual(values["reuseVoiceChatOnlyIfPinned"] as? Bool, false)
        _ = NSApplication.shared
        for (enabled, pinned, name) in [(false, true, "explicit-off"), (true, true, "pinned"), (true, false, "unpinned")] {
            UserDefaults.standard.set(enabled, forKey: keys[0]); UserDefaults.standard.set(pinned, forKey: keys[1])
            let root = Form { Section("Voice chats") { VoiceChatReuseSettingsRows(enabled: .constant(enabled), pinnedOnly: .constant(pinned)) } }
                .formStyle(.grouped).environment(\.colorScheme, .dark)
            let view = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 480, height: 250), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = view
            defer { window.close() }
            for _ in 0..<8 { view.layoutSubtreeIfNeeded(); await Task.yield() }
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                let output = URL(fileURLWithPath: directory)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("voice-reuse-" + name + ".png"))
            }
            XCTAssertFalse(window.isVisible)
            let current = try await snapshot(), settings = try XCTUnwrap(current["settings"] as? [String: Any])
            XCTAssertEqual(settings["reuseLastCreatedVoiceChat"] as? Bool, enabled)
            XCTAssertEqual(settings["reuseVoiceChatOnlyIfPinned"] as? Bool, pinned)
            if !enabled || pinned {
                XCTAssertNotEqual(current["revision"] as? String, fresh["revision"] as? String)
            } else {
                XCTAssertEqual(current["revision"] as? String, fresh["revision"] as? String)
            }
        }
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
}
