// Exercise the actual delegate entry that previously left background downloads
// waiting for Quit. This never starts Sparkle or touches a real installation.
import Sparkle
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class AutomaticUpdateTests: XCTestCase {
    static func makeItem() throws -> SUAppcastItem {
        try XCTUnwrap(SUAppcastItem(dictionary: [
            "title": "Test update", "sparkle:version": "2000",
            "enclosure": ["url": "https://example.invalid/update.zip", "sparkle:version": "2000"]
        ]))
    }

    func testBackgroundDownloadRequestsGuardedRelaunchInsteadOfWaitingForQuit() throws {
        let controller = SPUStandardUpdaterController(startingUpdater: false,
            updaterDelegate: nil, userDriverDelegate: nil)
        let item = try Self.makeItem()
        let domain = "AutomaticUpdateTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let owner = AppUpdater(defaults: defaults)
        XCTAssertTrue(owner.automaticRestarts)
        var requested = 0
        let handled = owner.updater(controller.updater, willInstallUpdateOnQuit: item,
            immediateInstallationBlock: { requested += 1 })
        XCTAssertTrue(handled, "Keep Sparkle's automatic driver alive until its install callback runs")
        XCTAssertEqual(requested, 1, "An always-running helper must request the relaunch lane")
        XCTAssertEqual(owner.expectedInstallBuild, "2000")
        XCTAssertFalse(owner.waitingToInstall, "The later Sparkle relaunch delegate owns preparation")
    }

    func testOptOutPersistsAndLeavesTheDownloadForNormalQuit() throws {
        let controller = SPUStandardUpdaterController(startingUpdater: false,
            updaterDelegate: nil, userDriverDelegate: nil)
        let item = try Self.makeItem()
        let domain = "AutomaticUpdateTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        AppUpdater(defaults: defaults).automaticRestarts = false
        let owner = AppUpdater(defaults: defaults)
        XCTAssertFalse(owner.automaticRestarts)
        XCTAssertFalse(owner.updater(controller.updater, willInstallUpdateOnQuit: item,
            immediateInstallationBlock: { XCTFail("Opt-out requested an automatic restart") }))
        XCTAssertEqual(owner.expectedInstallBuild, "2000")
        XCTAssertFalse(owner.waitingToInstall)
        owner.automaticRestarts = true
        var requested = 0
        XCTAssertTrue(owner.updater(controller.updater, willInstallUpdateOnQuit: item,
            immediateInstallationBlock: { requested += 1 }))
        XCTAssertEqual(requested, 1)
    }

    func testRestartCheckboxAndSavedState() async throws {
        let domain = "AutomaticUpdateTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let owner = AppUpdater(defaults: defaults)
        _ = NSApplication.shared
        let section = UpdateSettingsSection(updater: owner)
        let root = Form { section }.hchatForm().environment(\.colorScheme, .dark)
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 440, height: 390),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for (width, enabled) in [(440, true), (350, false)] {
            window.setContentSize(.init(width: width, height: 390))
            for _ in 0..<8 { view.layoutSubtreeIfNeeded(); await Task.yield() }
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(owner.automaticRestarts, enabled)
            XCTAssertEqual(AppUpdater(defaults: defaults).automaticRestarts, enabled)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                let output = URL(fileURLWithPath: directory)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: output.appendingPathComponent("restart-\(enabled).png"))
            }
            section.$updater.automaticRestarts.wrappedValue.toggle()
            XCTAssertEqual(owner.automaticRestarts, !enabled)
        }
    }
}
