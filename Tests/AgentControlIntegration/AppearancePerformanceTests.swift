import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

// Exercise the same hidden Home and command registry, with no actual speech, device or focus changes.
// The timings are observations, not a wall-clock pass threshold on shared build machines.
@MainActor final class AppearancePerformanceTests: XCTestCase {
    func testHomeScrollResizeAndSpeech() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["HCHAT_CONTROL_FIXTURE_HOME"], root == env["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: root).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: root + "/control-fixture-owner") else { throw XCTSkip("Requires isolated settings") }
        _ = NSApplication.shared
        let model = GateModel(enableSpotifyControl: false, speechModels: SpeechModelLibrary(preview: [.nemotron560: .init(availability: .bundled)]))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: MainView(model: model, zoom: InterfaceZoom(), updater: AppUpdater()))
        window.contentView = view
        func scrollViews(_ node: NSView) -> [NSScrollView] {
            (node as? NSScrollView).map { [$0] } ?? node.subviews.flatMap(scrollViews)
        }
        func flush() {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            CATransaction.flush()
        }
        for _ in 0..<8 { flush(); try await Task.sleep(for: .milliseconds(15)) }
        let box = try XCTUnwrap(scrollViews(view).max(by: { $0.bounds.height < $1.bounds.height }))
        let distance = try XCTUnwrap(box.documentView).bounds.height - box.contentView.bounds.height
        XCTAssertGreaterThan(distance, 50)
        let patterns = model.phrasePatterns
        var visits = 0
        for task in ["scroll", "resize", "meter", "speech", "idle"] {
            var times = [Double]()
            let cpu = clock()
            for i in 0..<48 {
                let start = CACurrentMediaTime()
                switch task {
                case "scroll":
                    box.contentView.scroll(to: CGPoint(x: 0, y: distance * CGFloat(min(i, 47-i)) / 23))
                    box.reflectScrolledClipView(box.contentView)
                case "resize": window.setContentSize(NSSize(width: 480 + 3 * min(i, 47-i), height: 640 + i % 8))
                case "meter":
                    let time = Double(i) / 20
                    model.meter.show(.init(rmsAmplitude: Double(i % 10) / 20, peakAmplitude: 0.6, capturedAt: time), now: time)
                case "speech":
                    let sequence = DirectCommandSequence(text: "we were just talking about design in the kitchen and now I think I might say play video", patterns: patterns)
                    visits += sequence.timingCandidates.count
                default: break
                }
                flush()
                await Task.yield()
                flush()
                times.append(1000 * (CACurrentMediaTime() - start))
                try await Task.sleep(for: .milliseconds(2))
            }
            let elapsed = Double(clock() - cpu) / Double(CLOCKS_PER_SEC) * 1000
            let sorted = times.sorted()
            print("HCHAT_BENCH", task, "count", sorted.count, "p50_ms", sorted[24], "p95_ms", sorted[45], "cpu_ms", elapsed, "matches", visits)
        }
        XCTAssertFalse(model.enabled)
        XCTAssertFalse(window.isVisible)
        await model.notificationReplies.shutdown()
    }
}
