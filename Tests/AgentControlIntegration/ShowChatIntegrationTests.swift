// Real command planning/navigation with injected native ports and isolated UI.
// No Codex link, Voice, microphone or audible sound is used. — GPT-6.1 Sol
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class ShowChatIntegrationTests: XCTestCase {
    func testActualHomeEditorDefaultsAndSavedScopeRenderWithoutOpeningAWindow() async throws {
        guard let path = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: path + "/control-fixture-owner") else { throw XCTSkip("Requires isolated app profile") }
        let d = UserDefaults.standard, oldScope = d.object(forKey: ShowChatSettings.pinnedOnlyKey)
        defer { d.set(oldScope, forKey: ShowChatSettings.pinnedOnlyKey) }
        d.removeObject(forKey: ShowChatSettings.pinnedOnlyKey)
        XCTAssertTrue(ShowChatSettings().pinnedOnly)
        d.set(false, forKey: ShowChatSettings.pinnedOnlyKey)
        let model = GateModel(enableSpotifyControl: false)
        XCTAssertFalse(model.showChatPinnedOnly)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments]))
            return try await control.handle(request)
        }
        let read = try await perform("settings.read")
        let snapshot = try XCTUnwrap(read.result as? [String: Any])
        XCTAssertEqual((snapshot["settings"] as? [String: Any])?["showChatPinnedOnly"] as? Bool, false)
        let revision = try XCTUnwrap(snapshot["revision"] as? String)
        _ = try await perform("settings.showChatPinnedOnly", ["value": true, "revision": revision])
        XCTAssertTrue(model.showChatPinnedOnly)
        XCTAssertTrue(ShowChatSettings().pinnedOnly)
        do {
            _ = try await perform("settings.showChatPinnedOnly", ["value": false, "revision": revision])
            XCTFail("A stale settings revision changed Show chat scope")
        } catch { }
        XCTAssertTrue(model.showChatPinnedOnly)
        let command = try XCTUnwrap(HomeCommand.containing(.showChatPhrase))
        XCTAssertEqual(command.title, "Show chat")
        XCTAssertEqual(command.phrases(in: model.phraseConfiguration).first, "Show chat")
        XCTAssertNotEqual(PhraseSlot.showChatPhrase.cue, PhraseSlot.showVoicePhrase.cue)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 620, height: 680), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: CommandPhrasesView(model: model, slots: command.slots)
            .environment(\.colorScheme, .dark).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = view
        for _ in 0..<12 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000) }
        if let folder = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("show-chat-settings.png"))
        }
        XCTAssertFalse(window.isVisible); XCTAssertFalse(model.enabled)
        window.close(); await model.notificationReplies.shutdown()
    }
}
