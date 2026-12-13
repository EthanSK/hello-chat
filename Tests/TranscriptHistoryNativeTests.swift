// Exercise the actual native transcript pager offscreen; no ordered window, microphone or app controls. — GPT-6.1 Sol
import SwiftUI
import AppKit

final class PageGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var armed = false
    private var entered = false
    func arm() { lock.lock(); armed = true; entered = false; lock.unlock() }
    var hasEntered: Bool { lock.lock(); defer { lock.unlock() }; return entered }
    func beforePage() {
        lock.lock(); let wait = armed; if wait { armed = false; entered = true }; lock.unlock()
        if wait { precondition(release.wait(timeout: .now() + 5) == .success, "Fixture released its bounded page gate") }
    }
    func unblock() { release.signal() }
}

/// A manual uptime for the pane's one idle check. Advancing fires due checks in deadline order,
/// including any they re-arm, so no step waits ten real seconds. — Claude Opus 5.5
final class ManualScrollbackClock {
    private struct Check { let id: Int; let deadline: TimeInterval; let fire: () -> Void }
    private(set) var now: TimeInterval = 1_000
    var pointerHeld = false
    /// The pane reads the pointer once per return decision, so this shows a decision was made. — Claude Opus 5.5
    private(set) var decisions = 0
    private var pending: [Check] = []
    private var cancelled: [Check] = []
    private var nextID = 0
    var pendingDeadlines: [TimeInterval] { pending.map(\.deadline).sorted() }
    var cancelledCount: Int { cancelled.count }
    var scheduler: TranscriptScrollback.Scheduler {
        .init(now: { self.now }, pointerHeld: { self.decisions += 1; return self.pointerHeld }, schedule: { deadline, fire in
            self.nextID += 1
            let check = Check(id: self.nextID, deadline: deadline, fire: fire)
            self.pending.append(check)
            return {
                guard let index = self.pending.firstIndex(where: { $0.id == check.id }) else { return }
                self.cancelled.append(self.pending.remove(at: index))
            }
        })
    }
    func advance(to time: TimeInterval) {
        now = max(now, time)
        while let next = pending.filter({ $0.deadline <= now }).min(by: { $0.deadline < $1.deadline }) {
            pending.removeAll { $0.id == next.id }
            next.fire()
        }
    }
    /// Fires checks the pane already cancelled, as a late timer callback would. — Claude Opus 5.5
    func fireCancelledChecks() {
        let late = cancelled
        cancelled.removeAll()
        late.forEach { $0.fire() }
    }
}

/// Lets the fixture remove the actual pane from SwiftUI, which dismantles its native view. — Claude Opus 5.5
struct TemporaryHost: View {
    let pane: TranscriptPane?
    var body: some View {
        if let pane { pane } else { Color.clear }
    }
}

@main struct HistoryNativeTests {
    struct Stored: Encodable { let id: UUID; let startedAt: Date; let text: String }
    @MainActor static var checks = 0
    @MainActor static func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
    @MainActor static func settle(_ host: NSView, until condition: () -> Bool) async {
        for _ in 0..<300 { host.layoutSubtreeIfNeeded(); if condition() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    @MainActor static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HistoryNative-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        for index in 0..<80 {
            let value = Stored(id: UUID(), startedAt: base.addingTimeInterval(Double(index)),
                text: "Archived context \(index). " + String(repeating: "Earlier words remain readable. ", count: 22))
            let day = root.appendingPathComponent(TranscriptHistoryReader.day(base))
            try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
            try encoder.encode(value).write(to: day.appendingPathComponent(value.id.uuidString + ".json"))
        }
        let gate = PageGate()
        let reader = TranscriptHistoryReader(directory: root, beforePage: { gate.beforePage() })
        let liveID = UUID(), liveStart = base.addingTimeInterval(100)
        // This clock never advances, so these held-reader checks never meet the idle return.
        // The temporary-scrollback section below drives its own clock. — Claude Opus 5.5
        let heldClock = ManualScrollbackClock()
        func pane(_ text: String) -> TranscriptPane {
            TranscriptPane(segments: text.isEmpty ? [] : [text], phrase: "Show voice", endPhrase: "", similar: false,
                enabled: true, viewportHeight: 300, scale: 1, controlPhrases: [], history: reader,
                liveDocument: .init(id: liveID, startedAt: liveStart, text: text), scrollbackScheduler: heldClock.scheduler)
        }
        let original = "Show voice " + String(repeating: "Current live words. ", count: 70)
        let host = NSHostingView(rootView: pane(original))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 420, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.close() }
        await settle(host) { find(NSTextView.self, in: host)?.string == original }
        let text = find(NSTextView.self, in: host)!, scroll = find(NSScrollView.self, in: host)!
        check(text.string == original, "Actual native view initially shows exact live text")
        check(scroll.documentVisibleRect.maxY >= text.bounds.maxY - 25, "Initial live text follows its actual native bottom")
        let appended = original + " A new spoken sentence."
        host.rootView = pane(appended)
        await settle(host) { text.string.hasSuffix("A new spoken sentence.") }
        check(text.string == appended, "New speech appears while following")
        check(scroll.documentVisibleRect.maxY >= text.bounds.maxY - 25, "New speech retains following at the bottom")
        let caretOffset = (text.string as NSString).range(of: "A new spoken sentence.").location + 3
        text.setSelectedRange(NSRange(location: caretOffset, length: 0))
        gate.arm()
        scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
        await settle(host) { gate.hasEntered }
        check(gate.hasEntered, "The actual archive page remains in flight while the reader scrolls")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, (text.bounds.height - scroll.contentSize.height) / 2)))
        scroll.reflectScrolledClipView(scroll.contentView)
        let beforeLoadPoint = scroll.contentView.bounds.minY
        gate.unblock()
        await settle(host) { text.string.contains("Archived context") }
        check(scroll.contentView.bounds.minY > beforeLoadPoint, "A page finishing after a user scroll preserves the moved reading anchor")
        check(text.string.contains("Archived context"), "Reaching the top loads the actual archive")
        check(text.selectedRange().length == 0 && text.selectedRange().location == (text.string as NSString).range(of: "A new spoken sentence.").location + 3,
              "Prepending preserves the same unhighlighted keyboard position without retaining extra pages")
        check(scroll.contentView.bounds.minY > 100, "Prepending keeps the prior visible words in place instead of snapping to the new top")
        let heldOrigin = scroll.contentView.bounds.origin
        let heldText = text.string
        let selectedRange = (heldText as NSString).range(of: "Current live words")
        text.setSelectedRange(selectedRange)
        host.rootView = pane(appended + " Speech continues while reading.")
        await settle(host) { text.string == heldText }
        check(text.string == heldText, "New speech does not replace a held reading window")
        check(abs(scroll.contentView.bounds.minY - heldOrigin.y) < 1, "New speech does not move a reader above the bottom")
        check(text.selectedRange() == selectedRange, "A held selection remains exact during speech updates")
        text.setSelectedRange(.init(location: 0, length: 0))
        var loads = 0
        while !text.string.contains("Archived context 0.") && loads < 20 {
            let before = text.string
            scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
            await settle(host) { text.string != before }
            loads += 1
        }
        check(text.string.contains("Archived context 0."), "Repeated real native top scrolling reaches the very first saved context")
        check(text.string.utf16.count <= 50_000, "Reading to the beginning does not accumulate an unbounded native document")
        let oldestText = text.string
        scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(nanoseconds: 100_000_000)
        check(text.string == oldestText, "Repeated scrolling at the beginning does not duplicate or loop")
        var forwards = 0
        while !text.string.hasSuffix("Speech continues while reading.") && forwards < 20 {
            let before = text.string
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, text.bounds.height - scroll.contentSize.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            await settle(host) { text.string != before }
            forwards += 1
        }
        check(text.string.hasSuffix("Speech continues while reading."), "Reading forwards returns to the current live tail")
        host.rootView = pane(appended + " Speech continues while reading. Following again.")
        await settle(host) { text.string.hasSuffix("Following again.") }
        check(text.string.hasSuffix("Following again."), "Following resumes after reaching the real current bottom")
        // Near the real tail is following; farther away remains a held reader.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, text.bounds.height - scroll.contentSize.height - 12)))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.rootView = pane(appended + " Near-bottom words.")
        await settle(host) { text.string.hasSuffix("Near-bottom words.") }
        check(text.string.hasSuffix("Near-bottom words."), "A reader twelve pixels from the bottom follows new speech")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, text.bounds.height - scroll.contentSize.height - 70)))
        scroll.reflectScrolledClipView(scroll.contentView)
        let outsideText = text.string, outsideOrigin = scroll.contentView.bounds.minY
        host.rootView = pane(appended + " Outside-bottom pending words.")
        try await Task.sleep(nanoseconds: 50_000_000); host.layoutSubtreeIfNeeded()
        check(text.string == outsideText && abs(scroll.contentView.bounds.minY - outsideOrigin) < 1,
              "A reader seventy pixels above the bottom retains both text and position")
        // Reflow a held native view and retain the same top character/screen offset.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: (text.bounds.height - scroll.contentSize.height) / 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        let layout = text.layoutManager!, container = text.textContainer!
        let oldTopGlyph = layout.glyphIndex(for: NSPoint(x: 0, y: scroll.contentView.bounds.minY), in: container)
        let oldTopCharacter = layout.characterIndexForGlyph(at: oldTopGlyph)
        let oldGlyphRect = layout.boundingRect(forGlyphRange: NSRange(location: oldTopGlyph, length: 1), in: container)
        let oldScreenY = oldGlyphRect.minY - scroll.contentView.bounds.minY
        window.setContentSize(NSSize(width: 550, height: 200)); host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 50_000_000); host.layoutSubtreeIfNeeded()
        let newTopGlyph = layout.glyphIndexForCharacter(at: oldTopCharacter)
        let newGlyphRect = layout.boundingRect(forGlyphRange: NSRange(location: newTopGlyph, length: 1), in: container)
        let newScreenY = newGlyphRect.minY - scroll.contentView.bounds.minY
        let wantedOrigin = max(0, min(text.bounds.height - scroll.contentSize.height, newGlyphRect.minY - oldScreenY))
        let resize: [String: Any] = ["anchorCharacter": oldTopCharacter, "beforeScreenY": oldScreenY,
            "afterScreenY": newScreenY, "delta": newScreenY - oldScreenY, "textPreserved": text.string == outsideText,
            "wantedOrigin": wantedOrigin, "actualOrigin": scroll.contentView.bounds.minY]
        if let directory = ProcessInfo.processInfo.environment["HCHAT_TRANSCRIPT_HISTORY_CAPTURE_DIR"] {
            try JSONSerialization.data(withJSONObject: resize, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("resize-measurement.json"))
        }
        check(abs(scroll.contentView.bounds.minY - wantedOrigin) < 1 && text.string == outsideText,
              "Resizing a held transcript keeps the same readable character at its prior screen height")
        // A new recognition context is additional history, not an identity reset.
        let nextID = UUID()
        host.rootView = TranscriptPane(segments: ["A new recognition batch"], phrase: "Show voice", endPhrase: "", similar: false,
            enabled: true, viewportHeight: 300, scale: 1, controlPhrases: [], history: reader,
            liveDocument: .init(id: nextID, startedAt: liveStart.addingTimeInterval(1), text: "A new recognition batch"),
            scrollbackScheduler: heldClock.scheduler)
        try await Task.sleep(nanoseconds: 50_000_000); host.layoutSubtreeIfNeeded()
        check(text.string == outsideText, "A recognition reset cannot replace a held older reading window")
        let scrollbackChecks = try await temporaryScrollbackChecks(reader: reader, gate: gate, window: window, base: base)
        let emptyRoot = root.appendingPathComponent("empty")
        let emptyReader = TranscriptHistoryReader(directory: emptyRoot)
        let otherClock = ManualScrollbackClock()
        var otherRefreshes = 0
        func otherPane(_ document: TranscriptHistoryDocument?) -> TranscriptPane {
            TranscriptPane(segments: document.map { [$0.text] } ?? [], phrase: "Show voice", endPhrase: "", similar: false,
                enabled: true, viewportHeight: 300, scale: 1, controlPhrases: [], history: emptyReader, liveDocument: document,
                showNewestRequest: otherRefreshes, scrollbackScheduler: otherClock.scheduler)
        }
        // A separate native identity models reopening Home with another archive.
        let alternate = NSHostingView(rootView: otherPane(nil))
        window.contentView = alternate
        await settle(alternate) { find(NSTextView.self, in: alternate)?.string == "Nothing heard yet" }
        let emptyText = find(NSTextView.self, in: alternate)!
        check(emptyText.string == "Nothing heard yet", "An empty archive remains the existing useful empty state")
        // Refresh on empty and short panes is a smoke check: nothing visible should change. — Claude Opus 5.5
        otherRefreshes += 1; alternate.rootView = otherPane(nil); alternate.layoutSubtreeIfNeeded(); await Task.yield()
        check(emptyText.string == "Nothing heard yet", "Refresh on an empty archive keeps the empty state")
        let older = TranscriptHistoryDocument(id: UUID(), startedAt: liveStart.addingTimeInterval(-1),
            text: "Show voice", results: [.init(start: 0, end: 10, role: "skipped")])
        alternate.rootView = otherPane(older)
        await settle(alternate) { emptyText.string == older.text }
        let newer = TranscriptHistoryDocument(id: UUID(), startedAt: liveStart, text: "Show voice")
        alternate.rootView = otherPane(newer)
        await settle(alternate) { emptyText.string == "Show voice\nShow voice" }
        check(emptyText.layoutManager is TranscriptLayoutManager, "The history pane draws skip outlines")
        check(emptyText.textStorage?.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor == .clear &&
              emptyText.textStorage?.attribute(TranscriptHighlightStyle.outlineKey, at: 0, effectiveRange: nil) as? NSColor ==
              TranscriptHighlightStyle.skippedOrange, "An earlier skip keeps its unfilled orange outline")
        check(emptyText.textStorage?.attribute(TranscriptHighlightStyle.outlineKey, at: 11, effectiveRange: nil) == nil,
              "The next occurrence has no outline")
        check(emptyText.textStorage?.attribute(.backgroundColor, at: 11, effectiveRange: nil) as? NSColor ==
              NSColor.clear, "Identical later phrase is only heard")
        let short = TranscriptHistoryDocument(id: UUID(), startedAt: liveStart, text: "A short transcript")
        let shortHost = NSHostingView(rootView: otherPane(short))
        window.contentView = shortHost
        await settle(shortHost) { find(NSTextView.self, in: shortHost)?.string == short.text }
        let shortText = find(NSTextView.self, in: shortHost)!, shortScroll = find(NSScrollView.self, in: shortHost)!
        check(shortText.string == short.text, "A short transcript fits without history glitches")
        check(shortScroll.contentView.bounds.minY == 0, "Short content does not acquire an artificial scroll offset")
        let shortSelection = NSRange(location: 2, length: 5)
        shortText.setSelectedRange(shortSelection)
        otherRefreshes += 1; shortHost.rootView = otherPane(short); shortHost.layoutSubtreeIfNeeded(); await Task.yield()
        check(shortText.string == short.text && shortScroll.contentView.bounds.minY == 0 && shortText.selectedRange() == shortSelection,
              "Refresh on a short transcript keeps its words, selection and zero scroll offset")
        let long = TranscriptHistoryDocument(id: UUID(), startedAt: liveStart.addingTimeInterval(3),
            text: "LONG START " + String(repeating: "Long-context Unicode 🧑🏽‍🚀 words. ", count: 2400) + " LONG END")
        shortHost.rootView = otherPane(long)
        await settle(shortHost) { shortText.string.hasSuffix("LONG END") }
        check(shortText.string.utf16.count < 15_000, "A very long live context initially lays out only a bounded tail")
        var longLoads = 0
        while !shortText.string.contains("LONG START") && longLoads < 20 {
            let old = shortText.string
            shortScroll.contentView.scroll(to: .zero); shortScroll.reflectScrolledClipView(shortScroll.contentView)
            await settle(shortHost) { shortText.string != old }; longLoads += 1
        }
        check(shortText.string.contains("LONG START"), "Unicode paging reaches the first character of a very long current context")
        check(shortText.string.utf16.count < 61_000, "Long-context page loading trims the opposite unselected edge")
        check(!shortText.string.contains("\u{FFFD}"), "Native long-context pages never split surrogate pairs")
        shortHost.appearance = NSAppearance(named: .darkAqua)
        shortHost.layoutSubtreeIfNeeded()
        if let directory = ProcessInfo.processInfo.environment["HCHAT_TRANSCRIPT_HISTORY_CAPTURE_DIR"],
           let bitmap = shortHost.bitmapImageRepForCachingDisplay(in: shortHost.bounds) {
            let output = URL(fileURLWithPath: directory)
            shortHost.cacheDisplay(in: shortHost.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: output.appendingPathComponent("history-oldest-native.png"))
            }
        }
        otherRefreshes += 1; shortHost.rootView = otherPane(long)
        await settle(shortHost) { !shortText.string.contains("LONG START") }
        check(shortText.string.hasSuffix("LONG END") && !shortText.string.contains("LONG START"),
              "Refresh at the first character of a long context returns to its newest tail")
        check(shortText.string.utf16.count <= TranscriptHistoryWindow.newestViewUTF16 + 64 && !shortText.string.contains("\u{FFFD}"),
              "The newest Unicode tail is about one page and splits no surrogate pair")
        check(shortScroll.documentVisibleRect.maxY >= shortText.bounds.maxY - 25, "Refresh scrolls to the actual native bottom")
        check(!window.isVisible, "The native test never ordered in its window")
        print("Native transcript history: \(checks) checks passed; \(loads) older loads, \(forwards) newer loads, \(scrollbackChecks) temporary-scrollback checks; no visible window/audio/input.")
    }

    // Temporary scrollback (Ethan, 3 December 2026): an idle reader returns to the newest words
    // once new words arrive, and Refresh returns at once. The manual clock fires the pane's one
    // idle check, so no step waits ten real seconds. Returns the number of checks run. — Claude Opus 5.5
    @MainActor static func temporaryScrollbackChecks(reader: TranscriptHistoryReader, gate: PageGate, window: NSWindow, base: Date) async throws -> Int {
        let before = checks
        let clock = ManualScrollbackClock()
        let liveID = UUID(), liveStart = base.addingTimeInterval(200)
        var words = "Temporary live start. " + String(repeating: "Newest live words. ", count: 70)
        var refreshes = 0
        func pane() -> TranscriptPane {
            TranscriptPane(segments: [words], phrase: "Show voice", endPhrase: "", similar: false,
                enabled: true, viewportHeight: 300, scale: 1, controlPhrases: [], history: reader,
                liveDocument: .init(id: liveID, startedAt: liveStart, text: words),
                showNewestRequest: refreshes, scrollbackScheduler: clock.scheduler)
        }
        let host = NSHostingView(rootView: TemporaryHost(pane: pane()))
        window.contentView = host
        await settle(host) { find(NSTextView.self, in: host)?.string == words }
        let text = find(NSTextView.self, in: host)!, scroll = find(NSScrollView.self, in: host)!
        func showsNewestAtBottom() -> Bool { text.string == words && scroll.documentVisibleRect.maxY >= text.bounds.maxY - 25 }
        func userScroll(to y: CGFloat) { scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView) }
        func middle(_ offset: CGFloat) -> CGFloat { max(120, (text.bounds.height - scroll.contentSize.height) / 2 + offset) }
        func readOlderPage() async {
            let previous = text.string
            userScroll(to: 0)
            await settle(host) { text.string != previous }
        }
        // Wait for the pane to see the words: a held reader makes a return decision, a follower shows them.
        func speak(_ addition: String) async {
            words += " " + addition
            let decided = clock.decisions
            host.rootView = TemporaryHost(pane: pane())
            await settle(host) { clock.decisions > decided || text.string == words }
        }
        check(showsNewestAtBottom(), "A temporary-scrollback pane starts by following its newest words")

        // 1. Continued scrolling, selecting and a held press keep the reader; ten idle seconds return.
        await readOlderPage()
        check(text.string.contains("Archived context") && !showsNewestAtBottom(), "Scrolling to the top reads an older saved page on request")
        let firstHeld = text.string
        clock.advance(to: 1_001)
        await speak("First pending words.")
        check(text.string == firstHeld, "New words do not move an active reader")
        check(clock.pendingDeadlines == [1_010], "One idle check waits ten seconds after the last scroll")
        for step in 0..<6 {
            clock.advance(to: 1_001 + Double(step + 1) * 3)
            userScroll(to: middle(step % 2 == 0 ? 30 : -30))
            await speak("Mixed words \(step).")
            check(text.string == firstHeld, "Rapid mixed scrolling and speech keep the held words (\(step))")
            check(clock.pendingDeadlines.count == 1, "Rapid mixed updates keep a single idle check (\(step))")
        }
        check(clock.pendingDeadlines == [1_026], "Each check re-arms from the latest scroll, not from new words")
        clock.advance(to: 1_027)
        let selected = (text.string as NSString).range(of: "Temporary live start")
        text.setSelectedRange(selected)
        clock.advance(to: 1_029)
        check(text.string == firstHeld && text.selectedRange() == selected, "Selecting counts as reading and keeps the exact selection")
        check(clock.pendingDeadlines == [1_037], "A selection moves the idle deadline")
        clock.pointerHeld = true
        clock.advance(to: 1_037)
        check(text.string == firstHeld && clock.pendingDeadlines == [1_047], "A press held still, such as a paused drag-selection, keeps the reader in place")
        clock.pointerHeld = false
        clock.advance(to: 1_046.5)
        check(text.string == firstHeld, "Nine and a half idle seconds still keep the reader")
        clock.advance(to: 1_047)
        check(showsNewestAtBottom(), "Ten idle seconds with waiting words return to the newest words at the bottom")
        check(!text.string.contains("Archived context"), "The idle return drops the older pages the reader loaded")
        check(clock.pendingDeadlines.isEmpty, "No idle check remains after the return")
        check(text.selectedRange() == (words as NSString).range(of: "Temporary live start"),
              "A selection inside the newest words stays exactly selected after the return")
        text.setSelectedRange(NSRange(location: 0, length: 0))

        // 2. Idle with no new words keeps everything; the first new words after that return at once.
        clock.advance(to: 2_000)
        await readOlderPage()
        let secondHeld = text.string, secondOrigin = scroll.contentView.bounds.origin
        check(secondHeld.contains("Archived context"), "A second visit reads the older page again")
        clock.advance(to: 2_600)
        check(text.string == secondHeld && scroll.contentView.bounds.origin == secondOrigin && clock.pendingDeadlines.isEmpty,
              "Without new words an idle reader keeps words and position, with no timer running")
        await speak("Words after a long pause.")
        check(showsNewestAtBottom() && clock.pendingDeadlines.isEmpty, "The first new words after the idle period return immediately")

        // 3. Refresh far back retires the idle check, and a late page read cannot overwrite it.
        clock.advance(to: 3_000)
        for _ in 0..<4 { await readOlderPage() }
        clock.advance(to: 3_001)
        await speak("Words while far back.")
        check(text.string.contains("Archived context") && !showsNewestAtBottom() && clock.pendingDeadlines == [3_010],
              "Several older pages are loaded and new words wait")
        gate.arm()
        userScroll(to: 0)
        await settle(host) { gate.hasEntered }
        check(gate.hasEntered, "An older page read is held in flight")
        refreshes += 1
        host.rootView = TemporaryHost(pane: pane())
        await settle(host) { showsNewestAtBottom() }
        check(showsNewestAtBottom() && !text.string.contains("Archived context"), "Refresh from far back shows only the newest words, at the bottom")
        check(clock.pendingDeadlines.isEmpty && clock.cancelledCount >= 1, "Refresh retires the pending idle check")
        gate.unblock()
        // The reader actor runs one page at a time, so this read finishes after the cancelled one.
        _ = try await reader.page(direction: .older, maximumUTF16: 256)
        for _ in 0..<5 { await Task.yield(); host.layoutSubtreeIfNeeded() }
        check(showsNewestAtBottom() && !text.string.contains("Archived context"), "A cancelled page finishing late cannot overwrite the newest view")

        // 4. A retired check firing late is inert, and removing the pane retires the current one.
        clock.advance(to: 4_000)
        await readOlderPage()
        clock.advance(to: 4_001)
        await speak("Words in a fresh reading session.")
        let fourthHeld = text.string
        check(clock.pendingDeadlines == [4_010], "A new reading session schedules its own single check")
        clock.fireCancelledChecks()
        check(text.string == fourthHeld && clock.pendingDeadlines == [4_010], "A late retired callback neither returns the reader nor adds a second check")
        host.rootView = TemporaryHost(pane: nil)
        await settle(host) { clock.pendingDeadlines.isEmpty }
        check(clock.pendingDeadlines.isEmpty, "Removing the pane retires its idle check")
        clock.fireCancelledChecks()
        clock.advance(to: 5_000)
        return checks - before
    }
}
