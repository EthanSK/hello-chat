// Exercises Home's model-library destination in the real Settings Form, including its
// first layout, without showing a window, recognizing speech or downloading a model.
// Run through scripts/test-control-integration.sh's isolated profile. — GPT-6.1 Sol
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class SpeechModelNavigationIntegrationTests: XCTestCase {
    func testColdSettingsRetainsModelDestinationUntilTheWindowHasLayout() async throws {
        try isolatedHome()
        _ = NSApplication.shared
        let library = SpeechModelLibrary(preview: [.nemotron560: .init(availability: .bundled)])
        let model = GateModel(enableSpotifyControl: false, speechModels: library)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 560, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let request = UUID()
        library.revealRequest = request
        let view = NSHostingView(rootView: SettingsView(model: model, zoom: InterfaceZoom(), updater: AppUpdater()))
        // A new scene can receive the request before its first usable geometry. Keep it
        // detached while SwiftUI processes that publication, then attach the real window.
        view.frame = .zero
        for _ in 0..<5 { view.layoutSubtreeIfNeeded(); await Task.yield() }
        XCTAssertEqual(library.revealRequest, request, "An unlaid-out destination cannot acknowledge navigation")
        window.contentView = view
        view.frame = NSRect(x: 0, y: 0, width: 560, height: 700)
        for _ in 0..<40 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000); if library.revealRequest == nil { break } }
        let scroll = try XCTUnwrap(scrollView(in: view))
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).bounds.height, scroll.contentView.bounds.height + 500)
        XCTAssertNil(library.revealRequest)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 200, "The gear must reveal Speech Models on the first opening")
        XCTAssertFalse(window.isVisible)

        // A later request still works from another scroll position and is consumed once.
        scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
        library.revealRequest = UUID()
        for _ in 0..<40 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000); if library.revealRequest == nil { break } }
        XCTAssertNil(library.revealRequest)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 200)
        let position = scroll.contentView.bounds.origin
        scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
        for _ in 0..<5 { view.layoutSubtreeIfNeeded(); await Task.yield() }
        XCTAssertEqual(scroll.contentView.bounds.origin, .zero, "A consumed request cannot pull later manual scrolling back")
        XCTAssertNotEqual(position, .zero)
        XCTAssertFalse(window.isVisible)
        await model.notificationReplies.shutdown()
    }

    func testNativeAnchorOnlyAcknowledgesTheCurrentLaidOutRequest() async throws {
        try isolatedHome()
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 500, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 2000))
        let anchor = SpeechModelRevealAnchor.Host(frame: NSRect(x: 0, y: 1200, width: 450, height: 60))
        document.addSubview(anchor); scroll.documentView = document; window.contentView = scroll
        var acknowledged: [UUID] = []
        anchor.revealed = { acknowledged.append($0) }
        anchor.request = UUID(); anchor.layout()
        let newer = UUID()
        anchor.request = newer; anchor.layout()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(acknowledged, [newer], "A queued old acknowledgement cannot consume a newer request")

        acknowledged = []
        anchor.request = UUID(); anchor.layout(); anchor.request = nil
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(acknowledged.isEmpty, "A cancelled request stays cancelled")

        anchor.request = UUID(); anchor.layout()
        scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(acknowledged.isEmpty, "Changed geometry must be checked again before acknowledgement")
        XCTAssertFalse(window.isVisible)
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func isolatedHome() throws {
        guard let expected = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              expected == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: expected).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: expected + "/control-fixture-owner")
        else { throw XCTSkip("Run scripts/test-control-integration.sh with its isolated home.") }
    }
}
