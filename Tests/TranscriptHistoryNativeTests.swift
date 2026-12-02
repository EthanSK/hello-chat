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
        func pane(_ text: String) -> TranscriptPane {
            TranscriptPane(segments: text.isEmpty ? [] : [text], phrase: "Show voice", endPhrase: "", similar: false,
                enabled: true, viewportHeight: 300, scale: 1, controlPhrases: [], history: reader,
                liveDocument: .init(id: liveID, startedAt: liveStart, text: text))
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
            liveDocument: .init(id: nextID, startedAt: liveStart.addingTimeInterval(1), text: "A new recognition batch"))
        try await Task.sleep(nanoseconds: 50_000_000); host.layoutSubtreeIfNeeded()
        check(text.string == outsideText, "A recognition reset cannot replace a held older reading window")
        let emptyRoot = root.appendingPathComponent("empty")
        let emptyReader = TranscriptHistoryReader(directory: emptyRoot)
        func otherPane(_ document: TranscriptHistoryDocument?) -> TranscriptPane {
            TranscriptPane(segments: document.map { [$0.text] } ?? [], phrase: "Show voice", endPhrase: "", similar: false,
                enabled: true, viewportHeight: 300, scale: 1, controlPhrases: [], history: emptyReader, liveDocument: document)
        }
        // A separate native identity models reopening Home with another archive.
        let alternate = NSHostingView(rootView: otherPane(nil))
        window.contentView = alternate
        await settle(alternate) { find(NSTextView.self, in: alternate)?.string == "Nothing heard yet" }
        let emptyText = find(NSTextView.self, in: alternate)!, emptyScroll = find(NSScrollView.self, in: alternate)!
        check(emptyText.string == "Nothing heard yet", "An empty archive remains the existing useful empty state")
        let short = TranscriptHistoryDocument(id: UUID(), startedAt: liveStart, text: "A short transcript")
        alternate.rootView = otherPane(short)
        await settle(alternate) { emptyText.string == short.text }
        check(emptyText.string == short.text, "A short transcript fits without history glitches")
        check(emptyScroll.contentView.bounds.minY == 0, "Short content does not acquire an artificial scroll offset")
        let long = TranscriptHistoryDocument(id: UUID(), startedAt: liveStart.addingTimeInterval(3),
            text: "LONG START " + String(repeating: "Long-context Unicode 🧑🏽‍🚀 words. ", count: 2400) + " LONG END")
        alternate.rootView = otherPane(long)
        await settle(alternate) { emptyText.string.hasSuffix("LONG END") }
        check(emptyText.string.utf16.count < 15_000, "A very long live context initially lays out only a bounded tail")
        var longLoads = 0
        while !emptyText.string.contains("LONG START") && longLoads < 20 {
            let old = emptyText.string
            emptyScroll.contentView.scroll(to: .zero); emptyScroll.reflectScrolledClipView(emptyScroll.contentView)
            await settle(alternate) { emptyText.string != old }; longLoads += 1
        }
        check(emptyText.string.contains("LONG START"), "Unicode paging reaches the first character of a very long current context")
        check(emptyText.string.utf16.count < 61_000, "Long-context page loading trims the opposite unselected edge")
        check(!emptyText.string.contains("\u{FFFD}"), "Native long-context pages never split surrogate pairs")
        alternate.appearance = NSAppearance(named: .darkAqua)
        alternate.layoutSubtreeIfNeeded()
        if let directory = ProcessInfo.processInfo.environment["HCHAT_TRANSCRIPT_HISTORY_CAPTURE_DIR"],
           let bitmap = alternate.bitmapImageRepForCachingDisplay(in: alternate.bounds) {
            let output = URL(fileURLWithPath: directory)
            alternate.cacheDisplay(in: alternate.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: output.appendingPathComponent("history-oldest-native.png"))
            }
        }
        check(!window.isVisible, "The native test never ordered in its window")
        print("Native transcript history: \(checks) checks passed; \(loads) older loads, \(forwards) newer loads; no visible window/audio/input.")
    }
}
