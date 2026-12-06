// Paint the actual Settings section without ordering in a window or admitting
// audio work. Memory-only preferences keep both fresh and existing profiles inert. — GPT-6.1 Sol
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class VoiceClaritySettingsIntegrationTests: XCTestCase {
    final class MemoryDefaults: UserDefaults {
        var values: [String: Any] = [:]
        override func object(forKey key: String) -> Any? { values[key] }
        override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
        override func set(_ value: Bool, forKey key: String) { values[key] = value }
    }

    func testFreshAndSavedClaritySettingsRenderWithoutAudioOrDeviceWork() async throws {
        _ = NSApplication.shared
        for (available, enabled, duringMusic, name) in [
            (false, true, true, "unavailable-saved-on"),
            (true, false, true, "fresh"), (true, true, true, "other-audio"), (true, true, false, "all-call")
        ] {
            let defaults = MemoryDefaults(suiteName: "VoiceClaritySettingsIntegrationTests." + name)!
            if enabled { defaults.values[VoiceClarity.enabledKey] = true }
            if !duringMusic { defaults.values[VoiceClarity.duringMusicKey] = false }
            let clarity = VoiceClarity(defaults: defaults, reader: .init(read: { _ in
                XCTFail("Settings without a verified call must not read hardware or Spotify")
                return .init(route: .unavailable(.codexNotIdentified), music: nil, readAt: 0)
            }), isAvailable: available, record: { _, _, _ in })
            XCTAssertEqual(clarity.isAvailable, available)
            XCTAssertEqual(clarity.enabled, available && enabled)
            if !available {
                XCTAssertEqual(defaults.values[VoiceClarity.enabledKey] as? Bool, true)
            }
            XCTAssertEqual(clarity.duringMusicOnly, duringMusic)
            clarity.start()
            XCTAssertEqual(clarity.status, available && enabled ? .waitingForCall : .off)
            for (width, scheme, suffix) in [(CGFloat(500), ColorScheme.dark, "dark"), (CGFloat(380), ColorScheme.light, "compact-light")] {
                let root = Form { VoiceClaritySettingsSection(clarity: clarity) }
                    .formStyle(.grouped).environment(\.colorScheme, scheme)
                let view = NSHostingView(rootView: root)
                let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: width, height: 420),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = view
                defer { window.close() }
                for _ in 0..<8 { view.layoutSubtreeIfNeeded(); await Task.yield() }
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                    let output = URL(fileURLWithPath: directory)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                        to: output.appendingPathComponent("voice-clarity-" + name + "-" + suffix + ".png"))
                }
                XCTAssertFalse(window.isVisible)
                XCTAssertEqual(view.bounds.width, width, accuracy: 1)
            }
            await clarity.shutdown()
        }
    }
}
