// Exercises Home's model-library destination in the real Settings Form, including its
// first layout, without showing a window, recognizing speech or downloading a model.
// Run through scripts/test-control-integration.sh's isolated profile. — GPT-6.1 Sol
import AppKit
import SwiftUI
import Vision
import XCTest
@testable import HelloChat

@MainActor final class SpeechModelNavigationIntegrationTests: XCTestCase {
    func testColdModelGearShowsTheRenderedModelSectionAtBothZooms() async throws {
        try isolatedHome()
        _ = NSApplication.shared
        let previous = UserDefaults.standard.object(forKey: "interfaceZoom")
        defer { UserDefaults.standard.set(previous, forKey: "interfaceZoom") }
        for scale in [1.0, 1.5] {
            UserDefaults.standard.set(scale, forKey: "interfaceZoom")
            let library = SpeechModelLibrary(preview: [.nemotron560: .init(availability: .bundled)])
            let model = GateModel(enableSpotifyControl: false, speechModels: library)
            library.revealRequest = UUID()
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 695),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var lastFrames = SpeechModelRevealFrames()
            var lastSize = CGSize.zero
            let view = NSHostingView(rootView: SettingsView(model: model, zoom: InterfaceZoom(), updater: AppUpdater())
                .onPreferenceChange(SpeechModelRevealFrames.self) { lastFrames = $0 }
                .onPreferenceChange(SpeechModelViewportSize.self) { lastSize = $0 ?? .zero })
            window.contentView = view
            for _ in 0..<40 {
                view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000)
                if library.revealRequest == nil { break }
            }
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try XCTUnwrap(bitmap.cgImage)
            let text = VNRecognizeTextRequest()
            text.recognitionLanguages = ["en-US"]; text.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([text])
            let words = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                let folder = URL(fileURLWithPath: directory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = "model-gear-first-\(Int(scale * 100))"
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
                try words.joined(separator: "\n").write(to: folder.appendingPathComponent(name + ".ocr.txt"), atomically: true, encoding: .utf8)
            }
            XCTAssertTrue(words.contains { $0.lowercased().contains("speech models") },
                          "The actual section heading must be painted in the viewport at \(scale): \(words)")
            XCTAssertTrue(words.joined(separator: " ").contains("560"), "A real model row must also be visible")
            XCTAssertNil(library.revealRequest, "frames=\(lastFrames), viewport=\(lastSize)")
            XCTAssertFalse(window.isVisible)
            window.close()
            await model.notificationReplies.shutdown()
        }
    }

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

    func testOrdinarySettingsStayAtTheTopAndLaterGearRequestsCoalesce() async throws {
        try isolatedHome()
        _ = NSApplication.shared
        let library = SpeechModelLibrary(preview: [.nemotron560: .init(availability: .bundled)])
        let model = GateModel(enableSpotifyControl: false, speechModels: library)
        library.revealRequest = UUID()
        library.revealRequest = nil
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 695),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: SettingsView(model: model, zoom: InterfaceZoom(), updater: AppUpdater()))
        window.contentView = view
        for _ in 0..<20 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000) }
        let scroll = try XCTUnwrap(scrollView(in: view))
        XCTAssertLessThanOrEqual(scroll.contentView.bounds.minY, 1, "Ordinary Settings do not force the model destination")
        library.revealRequest = UUID()
        library.revealRequest = UUID()
        for _ in 0..<40 {
            view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000)
            if library.revealRequest == nil { break }
        }
        XCTAssertNil(library.revealRequest)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 200)
        XCTAssertFalse(window.isVisible)
        await model.notificationReplies.shutdown()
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
