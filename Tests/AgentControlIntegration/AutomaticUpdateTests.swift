// Exercise the actual delegate entry that previously left background downloads
// waiting for Quit. This never starts Sparkle or touches a real installation.
import Sparkle
import XCTest
@testable import HelloChat

@MainActor final class AutomaticUpdateTests: XCTestCase {
    func testBackgroundDownloadRequestsGuardedRelaunchInsteadOfWaitingForQuit() throws {
        let controller = SPUStandardUpdaterController(startingUpdater: false,
            updaterDelegate: nil, userDriverDelegate: nil)
        let item = try XCTUnwrap(SUAppcastItem(dictionary: [
            "title": "Test update", "sparkle:version": "2000",
            "enclosure": ["url": "https://example.invalid/update.zip", "sparkle:version": "2000"]
        ]))
        let owner = AppUpdater()
        var requested = 0
        let handled = owner.updater(controller.updater, willInstallUpdateOnQuit: item,
            immediateInstallationBlock: { requested += 1 })
        XCTAssertTrue(handled, "Keep Sparkle's automatic driver alive until its install callback runs")
        XCTAssertEqual(requested, 1, "An always-running helper must request the relaunch lane")
        XCTAssertEqual(owner.expectedInstallBuild, "2000")
        XCTAssertFalse(owner.waitingToInstall, "The later Sparkle relaunch delegate owns preparation")
    }
}
