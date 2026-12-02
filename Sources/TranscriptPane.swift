import SwiftUI
import AppKit

struct TranscriptPane: View {
    static let coordinateSpace = "transcriptViewport"
    let segments: [String]
    let phrase: String
    let endPhrase: String
    let similar: Bool
    let enabled: Bool
    let viewportHeight: CGFloat
    let scale: Double
    var controlPhrases: [String] = PhraseMatcher.controlPhrases
    var patterns: [PhrasePattern]? = nil
    var accepted: [PhraseHighlights.Accepted] = []
    var history: TranscriptHistoryReader? = nil
    var liveDocument: TranscriptHistoryDocument? = nil
    @State private var top: CGFloat?

    private var height: CGFloat {
        TranscriptViewport.height(viewport: viewportHeight, top: top, scale: scale)
    }
    var body: some View {
        NativeTranscript(segments: segments, phrase: phrase, endPhrase: endPhrase, similar: similar,
                         enabled: enabled, scale: scale, controlPhrases: controlPhrases, patterns: patterns, accepted: accepted, history: history, liveDocument: liveDocument)
            .frame(height: height)
            .background {
                GeometryReader { geometry in
                    Color.clear.onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.frame(in: .named(Self.coordinateSpace)).minY
                    } action: { top = $0 }
                }
            }
    }
}

// SwiftUI Text drew the entire long history on every revision. NSTextView owns
// efficient scrolling and continuous selection; the matcher still styles each
// recognition segment separately through the same cache used by previews.
private struct NativeTranscript: NSViewRepresentable {
    let segments: [String]
    let phrase: String
    let endPhrase: String
    let similar: Bool
    let enabled: Bool
    let scale: Double
    let controlPhrases: [String]
    let patterns: [PhrasePattern]?
    let accepted: [PhraseHighlights.Accepted]
    let history: TranscriptHistoryReader?
    let liveDocument: TranscriptHistoryDocument?

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.setAccessibilityIdentifier("transcriptScroll")
        let text = NSTextView(frame: .zero)
        text.isEditable = false; text.isSelectable = true; text.drawsBackground = false
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = .zero; text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityIdentifier("heardText")
        text.setAccessibilityLabel("Live transcription")
        scroll.documentView = text
        context.coordinator.scroll = scroll
        context.coordinator.history = history
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        DispatchQueue.main.async {
            if context.coordinator.history != nil { context.coordinator.historyViewportChanged() }
            else { context.coordinator.apply(context.coordinator.latest, following: true, forceLayout: true) }
        } // Initial SwiftUI sizing arrives after the first text update.
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let configuration = HeardTranscript.HighlightCache.Configuration(phrase: phrase, endPhrase: endPhrase, similar: similar,
                                                                        controlPhrases: controlPhrases, patterns: patterns, accepted: accepted)
        if let history {
            coordinator.history = history
            coordinator.historyRender = { values, cache, config in nativeText(values, cache: cache, configuration: config) }
            coordinator.updateHistory(liveDocument, configuration: configuration, scale: scale, enabled: enabled)
            return
        }
        let appearanceChanged = coordinator.configuration != configuration || coordinator.scale != scale
        // A parent publication (for example command status) is not new speech.
        // Retain the native text, selection and highlight result when every styling
        // input is unchanged. Scroll/resize notifications still own following.
        // Found and fixed by GPT-6.1 Sol, 2 December 2026.
        guard appearanceChanged || coordinator.latestSegments != segments || coordinator.enabled != enabled else { return }
        coordinator.configuration = configuration; coordinator.scale = scale
        coordinator.enabled = enabled
        coordinator.latestSegments = segments
        coordinator.latest = nativeText(segments, cache: coordinator.cache, configuration: configuration)
        if segments.isEmpty || coordinator.isAtBottom { coordinator.followsLatest = true }
        if coordinator.followsLatest { coordinator.apply(coordinator.latest, following: true) }
        else if appearanceChanged { // Restyle the held words without replacing them with pending speech or moving the reader.
            coordinator.apply(nativeText(coordinator.displayedSegments, cache: coordinator.cache, configuration: configuration), following: false)
        }
    }
    private func nativeText(_ segments: [String], cache: HeardTranscript.HighlightCache,
                            configuration: HeardTranscript.HighlightCache.Configuration) -> NSAttributedString {
        let styled = segments.isEmpty ? AttributedString(enabled ? "Nothing heard yet" : "Start listening to see what's heard") : cache.render(segments, configuration: configuration)
        let font = NSFont.systemFont(ofSize: 13 * scale)
        let native = NSMutableAttributedString(string: String(styled.characters), attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        var location = 0
        for run in styled.runs {
            let length = String(styled.characters[run.range]).utf16.count
            if let color = run.foregroundColor {
                let nativeColor: NSColor = color == .green ? .systemGreen : (color == .orange ? .systemOrange : .systemPurple)
                native.addAttributes([.foregroundColor: nativeColor, .backgroundColor: nativeColor.withAlphaComponent(0.12),
                                      .font: NSFont.boldSystemFont(ofSize: font.pointSize)], range: NSRange(location: location, length: length))
            }
            location += length
        }
        return native
    }

    final class Coordinator: NSObject {
        let cache = HeardTranscript.HighlightCache()
        weak var scroll: NSScrollView?
        var latest = NSAttributedString()
        var followsLatest = true
        var latestSegments: [String] = []
        var displayedSegments: [String] = []
        var configuration: HeardTranscript.HighlightCache.Configuration?
        var scale: Double?
        var enabled: Bool?
        var history: TranscriptHistoryReader?
        var historyRender: (([String], HeardTranscript.HighlightCache, HeardTranscript.HighlightCache.Configuration) -> NSAttributedString)?
        private var reading = TranscriptHistoryWindow()
        private var currentLive: TranscriptHistoryDocument?
        private var displayedLive: TranscriptHistoryDocument?
        private var historyStyles: [UUID: HeardTranscript.HighlightCache] = [:]
        private var historyTask: Task<Void, Never>?
        private var historyRequest: UUID?
        private var pendingLive = false
        private var historyInitialized = false
        private var viewportAnchor: ReadingAnchor?
        private var readingViewport = false
        private struct ReadingAnchor {
            var position: TranscriptHistoryPosition?
            var screenY: CGFloat = 0
            var caret: TranscriptHistoryPosition?
            var selection: [(TranscriptHistoryPosition, TranscriptHistoryPosition)] = []
            var protected: [TranscriptHistoryPosition] { (position.map { [$0] } ?? []) + selection.flatMap { [$0.0, $0.1] } }
        }
        private var applying = false
        private var viewportSize = NSSize.zero
        private var documentHeight: CGFloat = 0
        deinit { historyTask?.cancel(); NotificationCenter.default.removeObserver(self) }

        var isAtBottom: Bool {
            guard let scroll, let text = scroll.documentView else { return false }
            return scroll.documentVisibleRect.maxY >= text.bounds.maxY - 24
        }
        @objc func scrolled() {
            if history != nil { historyScrolled(); return }
            guard !applying, let scroll, let text = scroll.documentView as? NSTextView else { return }
            if scroll.contentSize != viewportSize || text.bounds.height != documentHeight {
                viewportSize = scroll.contentSize; documentHeight = text.bounds.height
                if isAtBottom { followsLatest = true }
                if followsLatest { apply(latest, following: true, forceLayout: true) }
                return // Resizing the viewport or text is not a user scroll away from the bottom.
            }
            followsLatest = isAtBottom
            if followsLatest { apply(latest, following: true) }
        }
        // History shares the existing native text view and its matcher caches. New
        // speech stays at the tail; a reader above it retains a document/character
        // anchor rather than a fragile pixel offset after prepends. — GPT-6.1 Sol
        func updateHistory(_ live: TranscriptHistoryDocument?, configuration next: HeardTranscript.HighlightCache.Configuration,
                           scale nextScale: Double, enabled nextEnabled: Bool) {
            let styleChanged = configuration != next || scale != nextScale || enabled != nextEnabled
            configuration = next; scale = nextScale; enabled = nextEnabled
            let changed = currentLive != live
            currentLive = live
            if !historyInitialized {
                historyInitialized = true
                if let live { reading.updateLive(live); displayedLive = live }
                applyHistory(anchor: readingAnchor(), following: true)
                if live == nil { loadHistory(.older) }
            } else if changed {
                if followsLatest {
                    historyTask?.cancel(); historyTask = nil; historyRequest = nil
                    let anchor = readingAnchor()
                    if let live { reading.updateLive(live, protecting: anchor.protected); displayedLive = live }
                    pendingLive = false; applyHistory(anchor: anchor, following: true)
                } else {
                    pendingLive = true; reading.hasNewer = true
                    if styleChanged { applyHistory(anchor: readingAnchor(), following: false) }
                }
            } else if styleChanged { applyHistory(anchor: readingAnchor(), following: followsLatest) }
        }
        func historyViewportChanged() {
            guard !applying, !readingViewport, historyInitialized else { return }
            readingViewport = true
            // AppKit may reflow before its frame-change notification arrives.
            // Keep the character from the last real scroll/layout, rather than
            // reading a different character from the old pixel offset afterward.
            // Found and fixed by GPT-6.1 Sol, 2 December 2026.
            let current = readingAnchor()
            var anchor = viewportAnchor ?? current; anchor.selection = current.selection; anchor.caret = current.caret
            applyHistory(anchor: anchor, following: followsLatest)
            readingViewport = false
            historyScrolled(afterReflow: true)
        }
        private func historyScrolled(afterReflow: Bool = false) {
            guard !applying, !readingViewport, historyInitialized, let scroll, let text = scroll.documentView as? NSTextView else { return }
            if !afterReflow, scroll.contentSize != viewportSize || text.bounds.height != documentHeight {
                historyViewportChanged(); return
            }
            readingViewport = true
            defer { readingViewport = false }
            viewportAnchor = readingAnchor()
            followsLatest = isAtBottom && !reading.hasNewer
            if followsLatest, pendingLive {
                let anchor = readingAnchor()
                if let currentLive { reading.updateLive(currentLive, protecting: anchor.protected); displayedLive = currentLive }
                pendingLive = false; applyHistory(anchor: anchor, following: true)
            }
            if isAtBottom, reading.hasNewer { loadHistory(.newer) }
            else if scroll.contentView.bounds.minY <= 80, reading.hasOlder { loadHistory(.older) }
        }
        private func loadHistory(_ direction: TranscriptHistoryReader.Direction) {
            guard historyTask == nil, let history else { return }
            let cursor = direction == .older ? reading.pieces.first?.before : reading.pieces.last?.after
            let live = direction == .older && cursor?.documentID == displayedLive?.id ? displayedLive : currentLive
            let request = UUID(); historyRequest = request
            historyTask = Task { @MainActor [weak self] in
                do {
                    let page = try await history.page(direction: direction, anchor: cursor, live: live)
                    guard let self, !Task.isCancelled, self.historyRequest == request, self.scroll != nil else { return }
                    self.historyTask = nil; self.historyRequest = nil
                    let anchor = self.readingAnchor(), following = self.followsLatest
                    self.reading.insert(page, direction: direction, protecting: anchor.protected)
                    if direction == .newer, !page.hasMore, self.isAtBottom {
                        self.pendingLive = false
                        if let latest = self.currentLive { self.reading.updateLive(latest, protecting: anchor.protected); self.displayedLive = latest }
                        self.followsLatest = true
                    }
                    self.applyHistory(anchor: anchor, following: following || self.followsLatest)
                    Diagnostics.shared.record("transcript.history.page", numbers: ["pieces": Double(page.pieces.count), "unreadable": Double(page.unreadableDocuments)],
                        info: ["direction": direction == .older ? "older" : "newer", "has_more": String(page.hasMore)])
                } catch {
                    // A cancelled older read can finish after a replacement was
                    // admitted. Retire only its own slot, never the newer read.
                    // Found and fixed by GPT-6.1 Sol, 2 December 2026.
                    guard let self, self.historyRequest == request else { return }
                    self.historyTask = nil; self.historyRequest = nil
                    if !(error is CancellationError) { Diagnostics.shared.failure("transcript.history.read_failed", error) }
                }
            }
        }
        private func readingAnchor() -> ReadingAnchor {
            guard let scroll, let text = scroll.documentView as? NSTextView,
                  let layout = text.layoutManager, let container = text.textContainer else { return .init() }
            let top = scroll.contentView.bounds.minY
            let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: top), in: container)
            let character = glyph < layout.numberOfGlyphs ? layout.characterIndexForGlyph(at: glyph) : 0
            let rect = glyph < layout.numberOfGlyphs ? layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container) : .zero
            var result = ReadingAnchor(position: reading.position(at: character), screenY: rect.minY - top)
            let caret = text.selectedRange()
            if caret.length == 0, caret.location != NSNotFound { result.caret = reading.position(at: caret.location) }
            result.selection = text.selectedRanges.compactMap { value in
                let range = value.rangeValue
                guard range.length > 0 else { return nil }
                guard let start = reading.position(at: range.location), let end = reading.position(at: NSMaxRange(range)) else { return nil }
                return (start, end)
            }
            return result
        }
        private func applyHistory(anchor: ReadingAnchor, following: Bool) {
            guard !applying, let scroll, let text = scroll.documentView as? NSTextView, let storage = text.textStorage,
                  let configuration, let render = historyRender else { return }
            let value = NSMutableAttributedString(string: "")
            let segments = reading.segments
            for (index, segment) in segments.enumerated() {
                if index > 0 { value.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 13 * (scale ?? 1))])) }
                let style = historyStyles[segment.documentID] ?? HeardTranscript.HighlightCache()
                historyStyles[segment.documentID] = style
                var config = configuration
                if segment.documentID != currentLive?.id || segment.start != 0 { config.accepted = [] }
                value.append(render([segment.text], style, config))
            }
            if segments.isEmpty { value.append(render([], cache, configuration)) }
            let retained = Set(segments.map(\.documentID)); historyStyles = historyStyles.filter { retained.contains($0.key) }
            applying = true
            defer { applying = false }
            if !storage.isEqual(to: value) { storage.setAttributedString(value) }
            let selection = anchor.selection.compactMap { start, end -> NSValue? in
                guard let first = reading.index(for: start), let last = reading.index(for: end), last >= first else { return nil }
                return NSValue(range: NSRange(location: first, length: last - first))
            }
            // Restore the keyboard position too, without treating a plain caret
            // as a selection that retains offscreen pages.
            // Found and fixed by GPT-6.1 Sol, 2 December 2026.
            let caret = anchor.caret.flatMap { reading.index(for: $0) } ?? 0
            text.selectedRanges = selection.isEmpty ? [NSValue(range: NSRange(location: caret, length: 0))] : selection
            if let container = text.textContainer, let layout = text.layoutManager {
                container.containerSize = NSSize(width: max(1, scroll.contentSize.width), height: .greatestFiniteMagnitude)
                layout.ensureLayout(for: container)
                text.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, layout.usedRect(for: container).height)))
                viewportSize = scroll.contentSize; documentHeight = text.bounds.height
                if following { text.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
                else if let position = anchor.position, let index = reading.index(for: position), index < storage.length {
                    let glyph = layout.glyphIndexForCharacter(at: index)
                    let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: max(0, rect.minY - anchor.screenY)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
            viewportAnchor = readingAnchor()
        }
        func apply(_ value: NSAttributedString, following: Bool, forceLayout: Bool = false) {
            guard !applying, let scroll, let text = scroll.documentView as? NSTextView,
                  let storage = text.textStorage else { return }
            if following { displayedSegments = latestSegments }
            guard forceLayout || !storage.isEqual(to: value) else { return }
            applying = true
            defer { applying = false }
            let selection = text.selectedRanges, origin = scroll.contentView.bounds.origin
            if !storage.isEqual(to: value) { storage.setAttributedString(value) }
            text.selectedRanges = selection.map { value in
                let range = value.rangeValue
                let start = min(range.location, storage.length)
                return NSValue(range: NSRange(location: start, length: min(range.length, storage.length - start)))
            }
            if let container = text.textContainer, let layout = text.layoutManager {
                container.containerSize = NSSize(width: max(1, scroll.contentSize.width), height: CGFloat.greatestFiniteMagnitude)
                layout.ensureLayout(for: container)
                text.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, layout.usedRect(for: container).height)))
            }
            viewportSize = scroll.contentSize; documentHeight = text.bounds.height
            if following { text.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
            else { scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView) }
        }
    }
}
