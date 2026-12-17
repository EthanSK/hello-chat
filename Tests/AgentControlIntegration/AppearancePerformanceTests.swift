import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

// Exercise the same hidden Home and command registry, with no actual speech, device or focus changes.
// The timings are observations, not a wall-clock pass threshold on shared build machines.
@MainActor final class AppearancePerformanceTests: XCTestCase {
    // Measure a scroll in both directions while the real Core Animation margins
    // and header receive synthetic speech. No recording or foreground window.
    func testScrollWithMovingMarginsAndSpeech() async throws {
        guard ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] != nil else { return }
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        let motion = HChatMotion()
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: VStack(spacing: 0) {
            HChatWindowHeader(title: "Hello Chat").frame(height: 42)
            Form { ForEach(0..<60) { n in Text("Command \(n)").frame(height: 54) } }.hchatForm()
        }.environment(\.hchatMotion, motion).environment(\.appearsActive, false)
        )
        window.contentView = view
        func find<T: NSView>(_ t: T.Type, in node: NSView) -> [T] {
            if let item = node as? T { return [item] }
            return node.subviews.flatMap { find(t, in: $0) }
        }
        func flush() {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            CATransaction.flush()
        }
        for _ in 0..<8 { flush(); try await Task.sleep(for: .milliseconds(15)) }
        let scroll = try XCTUnwrap(find(NSScrollView.self, in: view).first)
        let sides = find(RisingMargin.Host.self, in: view)
        XCTAssertEqual(sides.count, 2)
        let lanes = sides.flatMap(\.lanes)
        let start = sides.compactMap { $0.flow.presentation()?.position.y }
        let cpu = clock()
        var times = [Double]()
        for i in 0..<72 {
            let before = CACurrentMediaTime()
            if i.isMultiple(of: 3) {
                motion.read(VoicePowers((0..<32).map { $0 < 23 ? 0.0001 * Double((i + $0) % 7) : 0 }))
            }
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(i, 71-i) * 12))
            scroll.reflectScrolledClipView(scroll.contentView)
            flush()
            await Task.yield()
            flush()
            times.append(1000 * (CACurrentMediaTime() - before))
            try await Task.sleep(for: .milliseconds(15))
        }
        let duration = 1000 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        try await Task.sleep(for: .milliseconds(80))
        flush()
        let end = sides.compactMap { $0.flow.presentation()?.position.y }
        print("HCHAT_MOVING p50_ms", times.sorted()[36], "p95_ms", times.sorted()[68], "cpu_ms", duration,
              "speed", sides.map { $0.flow.speed }, "start", start, "end", end)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)
        XCTAssertEqual(lanes.count, 4)
        XCTAssertTrue(sides.allSatisfy { $0.flow.speed == 1 })
        XCTAssertEqual(start.count, 2)
        XCTAssertEqual(end.count, 2)
        for (old, current) in zip(start, end) { XCTAssertLessThan(current, old) }
        XCTAssertFalse(window.isVisible)
    }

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
        for task in ["scroll", "resize", "meter", "speech", "scroll+speech", "idle"] {
            var times = [Double]()
            let cpu = clock()
            for i in 0..<48 {
                let start = CACurrentMediaTime()
                switch task {
                case "scroll", "scroll+speech":
                    box.contentView.scroll(to: CGPoint(x: 0, y: distance * CGFloat(min(i, 47-i)) / 23))
                    box.reflectScrolledClipView(box.contentView)
                case "resize": window.setContentSize(NSSize(width: 480 + 3 * min(i, 47-i), height: 640 + i % 8))
                case "meter":
                    let time = Double(i) / 20
                    model.meter.show(.init(rmsAmplitude: Double(i % 10) / 20, peakAmplitude: 0.6, capturedAt: time), now: time)
                default: break
                }
                if task == "speech" || task == "scroll+speech" {
                    let sequence = DirectCommandSequence(text: "we were just talking about design in the kitchen and now I think I might say play video", patterns: patterns)
                    visits += sequence.timingCandidates.count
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

    // Hidden Home suspends its artwork. Drive the exposed window’s real decorations
    // separately so a cheap idle meter cannot conceal the cost of speaking. — GPT-6.3 Astra
    func testSpeechArtworkCost() async throws {
        let env = ProcessInfo.processInfo.environment
        // Exercise the optional performance capture without adding a real-time
        // animation run to every other integration test invocation. — GPT-6.3 Astra
        guard env["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] != nil else { return }
        guard let root = env["HCHAT_CONTROL_FIXTURE_HOME"], root == env["CFFIXED_USER_HOME"],
              FileManager.default.fileExists(atPath: root + "/control-fixture-owner") else { throw XCTSkip("Requires isolated settings") }
        _ = NSApplication.shared
        for mode in ["still", "speech", "foreground"] {
            let enabled = mode != "still"
            let motion = HChatMotion()
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 640),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = NSHostingView(rootView: VStack(spacing: 0) {
                HChatWindowHeader(title: "Hello Chat").frame(height: 42)
                Form { Text("Live transcription") }.hchatForm()
            }.environment(\.hchatMotion, enabled ? motion : nil)
                .environment(\.appearsActive, mode == "foreground"))
            window.contentView = view
            func flush() {
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                CATransaction.flush()
            }
            for _ in 0..<8 { flush(); try await Task.sleep(for: .milliseconds(15)) }
            for phase in ["quiet", "bands"] {
                var times = [Double]()
                let cpu = clock()
                let start = CACurrentMediaTime()
                for i in 0..<48 {
                    let before = CACurrentMediaTime()
                    let pulse = i.isMultiple(of: 2) ? 0.001 : 0.00001
                    motion.read(phase == "quiet" ? .zero : VoicePowers((0..<32).map { $0 >= 23 ? 0 : pulse * Double(($0 * 7) % 6) }))
                    flush()
                    await Task.yield()
                    flush()
                    times.append(1000 * (CACurrentMediaTime() - before))
                    try await Task.sleep(for: .milliseconds(50))
                }
                let elapsed = Double(clock() - cpu) / Double(CLOCKS_PER_SEC) * 1000
                let sorted = times.sorted()
                print("HCHAT_ART", phase, "mode", mode, "p50_ms", sorted[24], "p95_ms", sorted[45],
                      "cpu_ms", elapsed, "seconds", CACurrentMediaTime() - start)
            }
            XCTAssertFalse(window.isVisible)
        }
    }
}
