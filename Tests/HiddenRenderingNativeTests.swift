// Exercise the actual window-event adapter, meter leaf and transcript coordinator while
// rendering is suspended. Every window stays offscreen and unordered; time and levels are
// synthetic, with no microphone, media, shortcuts or persistent settings. — GPT-6.1 Sol
import AppKit
import SwiftUI

@main @MainActor enum HiddenRenderingNativeTests {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        precondition(value(), message); checks += 1
    }
    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let value = view as? T { return value }
        return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
    static func settle(_ view: NSView, until ready: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            view.layoutSubtreeIfNeeded()
            if ready() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        preconditionFailure("The real native fixture did not reach its requested state")
    }
    static func window<V: View>(_ content: V) -> (NSWindow, NSHostingView<V>) {
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 440, height: 340),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content)
        window.contentView = host
        return (window, host)
    }

    static func main() async throws {
        _ = NSApplication.shared
        try await visibilityEvents()
        try await meterObservation()
        try await transcriptSuspension()
        check(NSApp.windows.allSatisfy { !$0.isVisible }, "No physical window was ordered in")
        print("Hidden rendering native: \(checks) checks passed; native events and views, no visible window/audio/input.")
    }

    /// A native update marker lets the fixture await SwiftUI's actual transaction instead of
    /// sleeping between hidden updates that otherwise have no visible acknowledgement. — GPT-6.1 Sol
    struct Marker: NSViewRepresentable {
        let revision: Int
        final class View: NSView { var revision = -1 }
        func makeNSView(context: Context) -> View { View() }
        func updateNSView(_ view: View, context: Context) { view.revision = revision }
    }
    struct Host<Content: View>: View {
        let content: Content
        let revision: Int
        var body: some View { VStack { content; Marker(revision: revision).frame(height: 1) } }
    }
    static func hasRevision(_ revision: Int, in view: NSView) -> Bool {
        find(Marker.View.self, in: view)?.revision == revision
    }

    static func visibilityEvents() async throws {
        var visible = false
        var observations: [Bool] = []
        let initiallyActive = NSApp.isActive
        let adapter = WindowRenderingVisibility(onChange: { observations.append($0) }, readVisibility: { _ in visible })
        let (owned, host) = window(adapter)
        defer { owned.close() }
        try await settle(host) { observations == [false] }
        visible = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: owned)
        try await settle(host) { observations == [false, true] }
        check(NSApp.isActive == initiallyActive && observations.last == true,
              "A visibility event is delivered without activating the application")
        for _ in 0..<5 { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: owned) }
        visible = false
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: owned)
        visible = true
        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: owned)
        await Task.yield(); host.layoutSubtreeIfNeeded(); await Task.yield()
        check(observations == [false, true], "Queued older hides coalesce to the newest visibility without duplicate reports")
        visible = false
        NotificationCenter.default.post(name: NSApplication.didHideNotification, object: NSApp)
        try await settle(host) { observations == [false, true, false] }
        check(!owned.isVisible, "Visibility injection never orders in the fixture window")
        let nativeAdapter = WindowRenderingVisibility(onChange: { observations.append($0) })
        let (nativeWindow, nativeView) = window(nativeAdapter)
        defer { nativeWindow.close() }
        try await settle(nativeView) { observations.count == 4 }
        check(observations.last == false, "The real AppKit visibility reader rejects an unordered window")
        let nativeHost = try require(find(WindowRenderingVisibility.Host.self, in: host))
        nativeHost.retire()
        visible = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: owned)
        await Task.yield(); await Task.yield()
        check(observations == [false, true, false, false], "A retired visibility observer cannot update the old view")
    }

    static func meterObservation() async throws {
        let meter = AudioMeter()
        func sample(_ amplitude: Double, at now: Double) {
            meter.show(.init(rmsAmplitude: amplitude, peakAmplitude: amplitude, capturedAt: now), now: now)
        }
        let start = ProcessInfo.processInfo.systemUptime
        sample(0.1, at: start)
        var revision = 0
        func content(_ allowed: Bool) -> Host<EquatableView<NativeMeter>> {
            Host(content: NativeMeter(meter: meter, active: true, renderingAllowed: allowed).equatable(), revision: revision)
        }
        let (owned, host) = window(content(true))
        defer { owned.close() }
        try await settle(host) { find(MicrophoneLevelView.self, in: host) != nil }
        let initialMeter = try require(find(MicrophoneLevelView.self, in: host))
        check(abs(initialMeter.doubleValue + 20) < 0.01,
              "A visible meter displays the actual initial dBFS")
        revision += 1; host.rootView = content(false)
        try await settle(host) { hasRevision(revision, in: host) }
        let frozen = try require(find(MicrophoneLevelView.self, in: host))
        let heldValue = frozen.doubleValue
        for step in 1...30 {
            sample(0.2 + Double(step % 7) * 0.08, at: start + Double(step) * 0.05)
            // Parent transcript/status publications must not rebuild the frozen hidden
            // readout either. Use the actual Home caller's Equatable boundary. — GPT-6.1 Sol
            revision += 1; host.rootView = content(false)
            try await settle(host) { hasRevision(revision, in: host) }
            check(frozen.doubleValue == heldValue, "Hidden meter publications cannot update its native readout")
        }
        check(meter.display.shownDBFS != heldValue, "The real input-level model remains current while display work is paused")
        revision += 1; host.rootView = content(true)
        try await settle(host) {
            hasRevision(revision, in: host) && find(MicrophoneLevelView.self, in: host)?.doubleValue == meter.display.shownDBFS
        }
        check(find(MicrophoneLevelView.self, in: host)?.doubleValue == meter.display.shownDBFS,
              "Revealing the meter immediately reads the latest level instead of replaying hidden frames")
    }

    static func transcriptSuspension() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-transcript-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reader = TranscriptHistoryReader(directory: directory)
        let firstID = UUID(), secondID = UUID(), started = Date(timeIntervalSince1970: 1_700_000_000)
        var document = TranscriptHistoryDocument(id: firstID, startedAt: started,
            text: "Retained unsaved first context. " + String(repeating: "ordinary words ", count: 90))
        var allowed = true, refresh = 0, revision = 0
        var now = 1_000.0
        var pending: [UUID: (Double, () -> Void)] = [:]
        let clock = TranscriptScrollback.Scheduler(now: { now }, pointerHeld: { false }, schedule: { deadline, fire in
            let id = UUID(); pending[id] = (deadline, fire)
            return { _ = pending.removeValue(forKey: id) }
        })
        func content() -> Host<TranscriptPane> {
            Host(content: TranscriptPane(segments: [document.text], phrase: "Show voice", endPhrase: "", similar: false,
                enabled: true, viewportHeight: 300, scale: 1, controlPhrases: [], history: reader,
                liveDocument: document, showNewestRequest: refresh, scrollbackScheduler: clock,
                renderingAllowed: allowed), revision: revision)
        }
        let (owned, host) = window(content())
        defer { owned.close() }
        try await settle(host) { find(NSTextView.self, in: host)?.string == document.text }
        let text = try require(find(NSTextView.self, in: host)), scroll = try require(find(NSScrollView.self, in: host))
        func update() async throws {
            revision += 1; host.rootView = content()
            try await settle(host) { hasRevision(revision, in: host) }
        }
        let firstNative = text.string
        allowed = false; try await update()
        document = .init(id: firstID, startedAt: started, text: document.text + " Appended while hidden.")
        try await update()
        check(text.string == firstNative, "Hidden live updates do not replace or restyle native text")
        document = .init(id: secondID, startedAt: started.addingTimeInterval(1), text: "Second unsaved hidden context.")
        try await update()
        check(text.string == firstNative && pending.isEmpty, "Hidden contexts do no native layout, paging or idle scheduling")
        allowed = true; try await update()
        try await settle(host) { text.string.contains("Second unsaved hidden context.") }
        check(text.string.contains("Appended while hidden.") && text.string.contains("Retained unsaved first context."),
              "Hidden rendering preserves unsaved contexts in the bounded logical window")
        check(scroll.documentVisibleRect.maxY >= text.bounds.maxY - 25, "A following view catches up at the bottom")

        scroll.contentView.scroll(to: .init(x: 0, y: max(50, (text.bounds.height - scroll.contentSize.height) / 2)))
        scroll.reflectScrolledClipView(scroll.contentView)
        let selected = (text.string as NSString).range(of: "Retained unsaved")
        text.setSelectedRange(selected)
        let held = text.string
        allowed = false; try await update()
        now += 20
        allowed = true; try await update()
        check(text.string == held && text.selectedRange() == selected, "Hiding without new words preserves the reader and selection")

        allowed = false; try await update()
        document = .init(id: secondID, startedAt: document.startedAt, text: document.text + " New words while reading hidden.")
        try await update()
        check(text.string == held && pending.isEmpty, "A hidden reader retains its screen without a running idle check")
        now += 20
        allowed = true; try await update()
        try await settle(host) { text.string.contains("New words while reading hidden.") }
        check(scroll.documentVisibleRect.maxY >= text.bounds.maxY - 25, "Reveal reevaluates elapsed idle time with the newest waiting words")

        scroll.contentView.scroll(to: .init(x: 0, y: 50)); scroll.reflectScrolledClipView(scroll.contentView)
        allowed = false; try await update()
        refresh += 1; try await update()
        allowed = true; try await update()
        check(scroll.documentVisibleRect.maxY >= text.bounds.maxY - 25, "Refresh requested while hidden is consumed on reveal")
        let archivedFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        check(archivedFiles.isEmpty,
              "Display suspension never creates a transcript archive")

        // A frozen native anchor must not pin a follower's old context forever. This
        // regression crosses the real logical-window limit while no rendering occurs.
        // Found by GPT-6.1 Sol in the new visibility draft. — GPT-6.1 Sol
        allowed = false; try await update()
        for index in 1...80 {
            document = .init(id: UUID(), startedAt: started.addingTimeInterval(Double(index + 1)),
                text: "Hidden context \(index). " + String(repeating: "bounded words ", count: 100))
            try await update()
        }
        allowed = true; try await update()
        let retained = text.string.utf16.count
        FileHandle.standardError.write(Data("Hidden follower retained UTF16: \(retained)\n".utf8))
        check(retained <= 49_000 && text.string.contains("Hidden context 80."),
              "Many hidden contexts retain only the bounded newest tail before reveal")
    }
    static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw NSError(domain: "HiddenRenderingFixture", code: 1) }
        return value
    }
}
