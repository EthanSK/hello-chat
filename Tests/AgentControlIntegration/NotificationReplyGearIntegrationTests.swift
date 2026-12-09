// Settings' Notification Replies gears, painted offscreen with temporary preferences. No model,
// recognizer, microphone, cue, media, notification or delivery is started. — Claude Opus 5.5
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class NotificationReplyGearIntegrationTests: XCTestCase {
    // Paints the real view offscreen; the window is never ordered in. Captures only when a
    // task-owned destination is supplied.
    private func capture<V: View>(_ root: V, name: String, width: CGFloat, height: CGFloat,
                                  inspect: ((NSView) throws -> Void)? = nil) async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        let view = NSHostingView(rootView: root.environment(\.colorScheme, .dark).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = view
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(window.isVisible)
        if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let destination = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try png.write(to: destination.appendingPathComponent(name + ".png"))
        }
        try inspect?(view)
        XCTAssertFalse(window.isVisible, "A settings render must not cover a working display")
    }

    // Every real notification action is rendered in the existing order. An offscreen
    // hosting window has no interactive SwiftUI AX tree; opening each real gear and
    // pressing Done belong to the signed app's manual check, not this render fixture.
    // Rendering never writes a spelling choice. — GPT-6.1 Sol
    func testNotificationControlEditorsRenderEveryRealActionWithoutSaving() async throws {
        XCTAssertEqual(NotificationReplyControl.allCases.map(\.phrase), ["Reply", "End reply", "Cancel reply", "Shut up", "Show notification chat"])
        XCTAssertEqual(NotificationReplyControl.allCases.map(\.identifier),
                       ["notificationReplySpellings", "notificationEndReplySpellings", "notificationCancelReplySpellings", "notificationStopSpeakingSpellings", "notificationOpenChatSpellings"])
        let name = "HChatNotificationGearTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = NotificationReplySettings(defaults: defaults); settings.enabled = true
        var reply: [String]?, end: [String]? = ["Finish response", "And reply"], cancel: [String]? = [], stop: [String]?
        try await capture(Form {
            NotificationReplySettingsSection(settings: settings,
                replySpellings: Binding(get: { reply }, set: { reply = $0 }),
                endReplySpellings: Binding(get: { end }, set: { end = $0 }),
                cancelReplySpellings: Binding(get: { cancel }, set: { cancel = $0 }),
                stopSpeakingSpellings: Binding(get: { stop }, set: { stop = $0 }),
                similar: true, readiness: { .ready }, preview: nil)
        }.formStyle(.grouped), name: "notification-gears-settings", width: 560, height: 420)
        for control in NotificationReplyControl.allCases {
            for similar in [true, false] {
                var dictionary: [String]? = control == .end ? end : nil
                let listed = (dictionary ?? control.builtIn).count
                try await capture(NotificationReplyControlEditor(control: control, commandSeconds: settings.limits.commandSeconds,
                    dictionary: Binding(get: { dictionary }, set: { dictionary = $0 }), listed: listed, unused: 0, similar: similar,
                    validate: { _ in nil }, preview: nil), name: "notification-gear-\(control.rawValue)" + (similar ? "" : "-alternates-off"),
                    width: 460, height: 320)
                XCTAssertEqual(dictionary, control == .end ? end : nil, "Opening and closing a gear never saves spellings")
            }
        }
        XCTAssertNil(reply); XCTAssertNil(stop)
        XCTAssertEqual(end, ["Finish response", "And reply"]); XCTAssertEqual(cancel, [], "An explicit empty list stays canonical-only")
        XCTAssertEqual(defaults.object(forKey: NotificationReplySettings.enabledKey) as? Bool, true)
    }
}
