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
    var commandPrefix = ""
    var history: TranscriptHistoryReader? = nil
    var liveDocument: TranscriptHistoryDocument? = nil
    /// Home's Refresh increments this to return to the newest words at once. The first value a
    /// pane sees is only recorded, so opening Home never counts as a Refresh. — Claude Opus 5.5
    var showNewestRequest = 0
    /// Uptime and the one idle check behind temporary scrollback; fixtures pass a manual clock. — Claude Opus 5.5
    var scrollbackScheduler: TranscriptScrollback.Scheduler = .system
    /// Home supplies its native window visibility. Direct offscreen fixtures retain their
    /// explicit rendering until they exercise this gate themselves. — GPT-6.1 Sol
    var renderingAllowed = true
    @State private var availableHeight: CGFloat?

    private var height: CGFloat {
        availableHeight ?? TranscriptViewport.height(viewport: viewportHeight, top: nil, scale: scale)
    }
    var body: some View {
        NativeTranscript(segments: segments, phrase: phrase, endPhrase: endPhrase, similar: similar,
                         enabled: enabled, scale: scale, controlPhrases: controlPhrases, patterns: patterns, accepted: accepted,
                         commandPrefix: commandPrefix, history: history, liveDocument: liveDocument,
                         showNewestRequest: showNewestRequest, scrollbackScheduler: scrollbackScheduler,
                         renderingAllowed: renderingAllowed)
            .frame(height: height)
            .background {
                GeometryReader { geometry in
                    Color.clear.onGeometryChange(for: CGFloat.self) { geometry in
                        // Moving the transcript changes its y position every frame.
                        // Only ask AppKit for a new layout when its height actually changes.
                        TranscriptViewport.height(viewport: viewportHeight,
                            top: geometry.frame(in: .named(Self.coordinateSpace)).minY, scale: scale)
                    } action: { availableHeight = $0 }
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
    let commandPrefix: String
    let history: TranscriptHistoryReader?
    let liveDocument: TranscriptHistoryDocument?
    let showNewestRequest: Int
    let scrollbackScheduler: TranscriptScrollback.Scheduler
    let renderingAllowed: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.setAccessibilityIdentifier("transcriptScroll")
        let text = NSTextView(frame: .zero)
        text.textContainer?.replaceLayoutManager(TranscriptLayoutManager())
        text.isEditable = false; text.isSelectable = true; text.drawsBackground = false
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = .zero; text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 2.5 // Leave room for the outline at the line edges.
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityIdentifier("heardText")
        text.setAccessibilityLabel("Live transcription")
        scroll.documentView = text
        context.coordinator.scroll = scroll
        context.coordinator.history = history
        context.coordinator.scrollbackScheduler = scrollbackScheduler
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        // A selection or caret change is reading activity too; see TranscriptScrollback. — Claude Opus 5.5
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.selectionChanged),
                                               name: NSTextView.didChangeSelectionNotification, object: text)
        DispatchQueue.main.async {
            if context.coordinator.history != nil { context.coordinator.historyViewportChanged() }
            else { context.coordinator.apply(context.coordinator.latest, following: true, forceLayout: true) }
        } // Initial SwiftUI sizing arrives after the first text update.
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let resumedRendering = coordinator.setRenderingAllowed(renderingAllowed)
        let configuration = HeardTranscript.HighlightCache.Configuration(phrase: phrase, endPhrase: endPhrase, similar: similar,
                                                                        controlPhrases: controlPhrases, patterns: patterns, accepted: accepted,
                                                                        commandPrefix: commandPrefix)
        // Retain a hidden Refresh request until it can reset the visible view. — GPT-6.1 Sol
        let showNewest = coordinator.takeShowNewestRequest(showNewestRequest, consume: renderingAllowed)
        if let history {
            coordinator.history = history
            coordinator.scrollbackScheduler = scrollbackScheduler
            coordinator.historyRender = { values, cache, config in nativeText(values, cache: cache, configuration: config) }
            // Apply the latest words first, so Refresh lands on them rather than one update behind. — Claude Opus 5.5
            coordinator.updateHistory(liveDocument, configuration: configuration, scale: scale, enabled: enabled,
                                      refreshLayout: resumedRendering)
            if showNewest { coordinator.showNewest(.refresh) }
            return
        }
        guard renderingAllowed else { return }
        let appearanceChanged = coordinator.configuration != configuration || coordinator.scale != scale
        // A parent publication (for example command status) is not new speech.
        // Retain the native text, selection and highlight result when every styling
        // input is unchanged. Scroll/resize notifications still own following.
        // Found and fixed by GPT-6.1 Sol, 2 December 2026.
        guard resumedRendering || showNewest || appearanceChanged || coordinator.latestSegments != segments || coordinator.enabled != enabled else { return }
        coordinator.configuration = configuration; coordinator.scale = scale
        coordinator.enabled = enabled
        coordinator.latestSegments = segments
        coordinator.latest = nativeText(segments, cache: coordinator.cache, configuration: configuration)
        if segments.isEmpty || coordinator.isAtBottom || showNewest { coordinator.followsLatest = true }
        // Refresh must scroll even when the words are unchanged. — Claude Opus 5.5
        if coordinator.followsLatest { coordinator.apply(coordinator.latest, following: true, forceLayout: showNewest || resumedRendering) }
        else if appearanceChanged || resumedRendering { // Restyle the held words without replacing them with pending speech or moving the reader.
            coordinator.apply(nativeText(coordinator.displayedSegments, cache: coordinator.cache, configuration: configuration),
                              following: false, forceLayout: resumedRendering)
        }
    }
    /// SwiftUI removing the pane (Home closed or replaced) retires its page read and idle check
    /// at once, so neither can act on a view that no longer exists. — Claude Opus 5.5
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.tearDown() }
    private func nativeText(_ segments: [String], cache: HeardTranscript.HighlightCache,
                            configuration: HeardTranscript.HighlightCache.Configuration) -> NSAttributedString {
        let styled = segments.isEmpty ? AttributedString(enabled ? "Nothing heard yet" : "Start listening to see what's heard") : cache.render(segments, configuration: configuration)
        // OI-196: one shared role palette (command kinds and the light-blue argument role).
        return TranscriptHighlightStyle.native(styled, font: NSFont.systemFont(ofSize: 13 * scale))
    }

    final class Coordinator: NSObject {
        enum ShowNewestReason: String { case idle, refresh }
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
        var scrollbackScheduler: TranscriptScrollback.Scheduler = .system
        private var reading = TranscriptHistoryWindow()
        /// While the reader scrolls back, the view a follower would see now. New words update
        /// it offscreen, so returning to the newest words needs no read and keeps unsaved
        /// earlier contexts when Save transcripts is off. Nil while following. — Claude Opus 5.5
        private var newestWhileReading: TranscriptHistoryWindow?
        private var scrollback = TranscriptScrollback()
        private var scrollbackCheckToken: UUID?
        private var cancelScrollbackCheckWork: (() -> Void)?
        private var currentLive: TranscriptHistoryDocument?
        private var displayedLive: TranscriptHistoryDocument?
        /// The most recent live context with words. The recognizer briefly clears its text
        /// between contexts; that empty moment is not the newest view. — Claude Opus 5.5
        private var latestLive: TranscriptHistoryDocument?
        private var historyStyles: [UUID: HeardTranscript.HighlightCache] = [:]
        private var historyTask: Task<Void, Never>?
        private var historyRequest: UUID?
        private var pendingLive = false
        private var historyInitialized = false
        private var viewportAnchor: ReadingAnchor?
        private var readingViewport = false
        /// The scroll origin and selection this coordinator last set or saw. A change from these
        /// outside `applying` is the reader's own scrolling or selecting; an unchanged repeat
        /// notification, layout or page prepend is not. — Claude Opus 5.5
        private var settledScrollOrigin: NSPoint?
        private var settledSelection: [NSRange] = []
        private var handledShowNewestRequest: Int?
        private var renderingAllowed = true
        private var needsRenderingCatchUp = false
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
        deinit { historyTask?.cancel(); cancelScrollbackCheckWork?(); NotificationCenter.default.removeObserver(self) }

        var isAtBottom: Bool {
            guard let scroll, let text = scroll.documentView else { return false }
            return scroll.documentVisibleRect.maxY >= text.bounds.maxY - 24
        }
        @objc func scrolled() {
            guard renderingAllowed, !needsRenderingCatchUp else { return }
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
        @objc func selectionChanged() {
            guard renderingAllowed, !needsRenderingCatchUp, history != nil, !applying,
                  let text = scroll?.documentView as? NSTextView else { return }
            let ranges = text.selectedRanges.map(\.rangeValue)
            guard ranges != settledSelection else { return }
            settledSelection = ranges
            recordReaderActivity()
        }
        // History shares the existing native text view and its matcher caches. New
        // speech stays at the tail; a reader above it retains a document/character
        // anchor rather than a fragile pixel offset after prepends. — GPT-6.1 Sol
        // That hold is now temporary: new words also update the offscreen newest view and
        // may return an idle reader to it (TranscriptScrollback). — Claude Opus 5.5
        func updateHistory(_ live: TranscriptHistoryDocument?, configuration next: HeardTranscript.HighlightCache.Configuration,
                           scale nextScale: Double, enabled nextEnabled: Bool, refreshLayout: Bool = false) {
            let styleChanged = configuration != next || scale != nextScale || enabled != nextEnabled || refreshLayout
            configuration = next; scale = nextScale; enabled = nextEnabled
            let changed = currentLive?.id != live?.id || currentLive?.text != live?.text ||
                currentLive?.startedAt != live?.startedAt
            let resultsChanged = currentLive?.results != live?.results
            if !changed, resultsChanged, let live {
                reading.updateResults(for: live)
                newestWhileReading?.updateResults(for: live)
                if displayedLive?.id == live.id && displayedLive?.text == live.text { displayedLive = live }
            }
            currentLive = live
            if let live { latestLive = live }
            if refreshLayout, (live == nil || !changed), checkScrollbackReturn() { return }
            if !historyInitialized {
                historyInitialized = true
                if let live { reading.updateLive(live); displayedLive = live }
                applyHistory(anchor: readingAnchor(), following: true)
                if live == nil { loadHistory(.older) }
            } else if changed {
                if followsLatest {
                    historyTask?.cancel(); historyTask = nil; historyRequest = nil
                    let anchor = readingAnchor()
                    // A hidden follower's frozen native anchor must not retain old contexts
                    // indefinitely. Keep the normal tail bound; restore a cached selection
                    // only if its words are still retained when revealed. Found and fixed
                    // by GPT-6.1 Sol in the hidden-rendering change. — GPT-6.1 Sol
                    if let live { reading.updateLive(live, protecting: renderingAllowed ? anchor.protected : []); displayedLive = live }
                    pendingLive = false; applyHistory(anchor: anchor, following: true)
                } else {
                    pendingLive = true; reading.hasNewer = true
                    // Only real words count as new transcription; a recognizer clearing its
                    // text between contexts is not a reason to move the reader. — Claude Opus 5.5
                    if let live {
                        var newest = newestWhileReading ?? followingSnapshot()
                        newest.updateLive(live)
                        newestWhileReading = newest
                        scrollback.recordNewWordsWhileReading()
                        checkScrollbackReturn()
                    }
                    if !followsLatest, styleChanged { applyHistory(anchor: readingAnchor(), following: false) }
                }
            } else if styleChanged || resultsChanged { applyHistory(anchor: readingAnchor(), following: followsLatest) }
            if refreshLayout, reading.pieces.isEmpty, reading.hasOlder { loadHistory(.older) }
        }
        /// Pause only native rendering and page/timer work. Lightweight bounded history still
        /// receives live contexts, including unsaved ones. The cached character anchor keeps
        /// the old native string from being mapped through newer hidden text. — GPT-6.1 Sol
        func setRenderingAllowed(_ allowed: Bool) -> Bool {
            guard allowed != renderingAllowed else { return false }
            if !allowed {
                viewportAnchor = readingAnchor()
                renderingAllowed = false
                historyTask?.cancel(); historyTask = nil; historyRequest = nil
                cancelScrollbackCheck()
            } else {
                renderingAllowed = true
                needsRenderingCatchUp = true
            }
            return allowed
        }
        /// Ethan, 3 December 2026: "the refresh button should reset it and scrol to bottom", and
        /// an idle reader returns once new words arrive. Both leave temporary scrollback the
        /// same way: retire any page read and idle check, keep about one page of the newest
        /// words, drop the older pages and their highlight caches, then follow the bottom again.
        /// This resets only the view; saved transcript files are never touched. A selection
        /// that is still inside the newest words stays selected. — Claude Opus 5.5
        func showNewest(_ reason: ShowNewestReason) {
            guard historyInitialized, scroll != nil else { return }
            historyTask?.cancel(); historyTask = nil; historyRequest = nil
            cancelScrollbackCheck()
            let anchor = readingAnchor(), heldUTF16 = reading.utf16Count
            var newest = newestWhileReading ?? followingSnapshot()
            newest.keepNewest()
            reading = newest
            if let latestLive { displayedLive = latestLive }
            pendingLive = false
            setFollowsLatest(true)
            applyHistory(anchor: anchor, following: true)
            // Refresh can interrupt the first archive read on a pane with no live words yet. — Claude Opus 5.5
            if reading.pieces.isEmpty, reading.hasOlder { loadHistory(.older) }
            Diagnostics.shared.record("transcript.history.newest", numbers: ["held_utf16": Double(heldUTF16), "kept_utf16": Double(reading.utf16Count)],
                                      info: ["reason": reason.rawValue])
        }
        /// Records the first value without resetting the view. Later hidden requests remain
        /// pending until rendering resumes. — Claude Opus 5.5; GPT-6.1 Sol
        func takeShowNewestRequest(_ request: Int, consume: Bool = true) -> Bool {
            let previous = handledShowNewestRequest
            if previous == nil || consume { handledShowNewestRequest = request }
            return consume && (previous.map { $0 != request } ?? false)
        }
        func tearDown() {
            NotificationCenter.default.removeObserver(self)
            historyTask?.cancel(); historyTask = nil; historyRequest = nil
            cancelScrollbackCheck()
        }
        func historyViewportChanged() {
            guard renderingAllowed, !needsRenderingCatchUp, !applying, !readingViewport, historyInitialized else { return }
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
            guard renderingAllowed, !needsRenderingCatchUp, !applying, !readingViewport, historyInitialized,
                  let scroll, let text = scroll.documentView as? NSTextView else { return }
            if !afterReflow, scroll.contentSize != viewportSize || text.bounds.height != documentHeight {
                historyViewportChanged(); return
            }
            readingViewport = true
            defer { readingViewport = false }
            // A reflow restores the reader's character itself; only a moved origin that this
            // coordinator didn't set is the reader scrolling. — Claude Opus 5.5
            let origin = scroll.contentView.bounds.origin
            if origin != settledScrollOrigin {
                settledScrollOrigin = origin
                if !afterReflow { recordReaderActivity() }
            }
            viewportAnchor = readingAnchor()
            setFollowsLatest(isAtBottom && !reading.hasNewer)
            if followsLatest, pendingLive {
                let anchor = readingAnchor()
                if let currentLive { reading.updateLive(currentLive, protecting: anchor.protected); displayedLive = currentLive }
                pendingLive = false; applyHistory(anchor: anchor, following: true)
            }
            if isAtBottom, reading.hasNewer { loadHistory(.newer) }
            else if scroll.contentView.bounds.minY <= 80, reading.hasOlder { loadHistory(.older) }
        }
        /// Leaving the bottom starts temporary scrollback with a snapshot of the newest view;
        /// following again ends it and retires its idle check. — Claude Opus 5.5
        private func setFollowsLatest(_ following: Bool) {
            guard following != followsLatest else { return }
            followsLatest = following
            if following {
                newestWhileReading = nil
                scrollback.resetAfterFollowingResumed()
                cancelScrollbackCheck()
            } else {
                newestWhileReading = followingSnapshot()
            }
        }
        /// The view a follower would see now. A window whose newer edge was trimmed, or that is
        /// waiting for newer words, can't supply it without a gap, so start from the newest
        /// live words instead. — Claude Opus 5.5
        private func followingSnapshot() -> TranscriptHistoryWindow {
            guard reading.hasNewer else { return reading }
            var window = TranscriptHistoryWindow(maximumUTF16: reading.maximumUTF16)
            if let latestLive { window.updateLive(latestLive) }
            return window
        }
        private func recordReaderActivity() { scrollback.recordReaderActivity(at: scrollbackScheduler.now()) }
        @discardableResult private func checkScrollbackReturn() -> Bool {
            guard renderingAllowed, history != nil, !followsLatest else { cancelScrollbackCheck(); return false }
            switch scrollback.decideReturn(at: scrollbackScheduler.now(), pointerHeld: scrollbackScheduler.pointerHeld()) {
            case .keepReading: cancelScrollbackCheck()
            case .returnToNewest: showNewest(.idle); return true
            case .checkAgain(let deadline): scheduleScrollbackCheck(at: deadline)
            }
            return false
        }
        /// One pending check at most. Reader activity only moves the deadline later, so an
        /// already scheduled check is never late: it decides again when it fires and re-arms
        /// for the new deadline if the reader acted meanwhile. Its token makes a cancelled or
        /// late callback inert, including after a return or teardown. — Claude Opus 5.5
        private func scheduleScrollbackCheck(at deadline: TimeInterval) {
            guard scrollbackCheckToken == nil else { return }
            let token = UUID()
            scrollbackCheckToken = token
            let cancel = scrollbackScheduler.schedule(deadline) { [weak self] in
                guard let self, self.scrollbackCheckToken == token else { return }
                self.scrollbackCheckToken = nil; self.cancelScrollbackCheckWork = nil
                self.checkScrollbackReturn()
            }
            // Keep the handle only if this check is still the pending one. — Claude Opus 5.5
            if scrollbackCheckToken == token { cancelScrollbackCheckWork = cancel }
        }
        private func cancelScrollbackCheck() {
            let cancel = cancelScrollbackCheckWork
            scrollbackCheckToken = nil; cancelScrollbackCheckWork = nil
            cancel?()
        }
        private func loadHistory(_ direction: TranscriptHistoryReader.Direction) {
            guard renderingAllowed, !needsRenderingCatchUp, historyTask == nil, let history else { return }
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
                        self.setFollowsLatest(true)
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
            if !renderingAllowed || needsRenderingCatchUp { return viewportAnchor ?? .init() }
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
            guard renderingAllowed, !applying, let scroll, let text = scroll.documentView as? NSTextView, let storage = text.textStorage,
                  let configuration, let render = historyRender else { return }
            let value = NSMutableAttributedString(string: "")
            let segments = reading.segments
            for (index, segment) in segments.enumerated() {
                if index > 0 { value.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 13 * (scale ?? 1))])) }
                let style = historyStyles[segment.documentID] ?? HeardTranscript.HighlightCache()
                historyStyles[segment.documentID] = style
                var config = configuration
                if segment.documentID != currentLive?.id || segment.start != 0 {
                    config.accepted = []
                    config.commandPrefix = ""
                }
                let rendered = render([segment.text], style, config)
                // A saved result belongs to one document and the exact UTF-16 interval.
                // Never assign it to the same words in another recording. — GPT-6.3 Astra
                if !segment.results.isEmpty && (segment.documentID != currentLive?.id || segment.start != 0 || config.accepted.isEmpty) {
                    let restored = NSMutableAttributedString(attributedString: rendered)
                    let font = NSFont.systemFont(ofSize: 13 * (scale ?? 1))
                    for mark in segment.results {
                        guard let role = TranscriptHighlightStyle.Role(rawValue: mark.role),
                              let range = mark.clipped(to: segment.start..<segment.end),
                              NSMaxRange(range) <= restored.length else { continue }
                        restored.addAttributes(role.attributes(font: font), range: range)
                    }
                    value.append(restored)
                } else { value.append(rendered) }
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
            needsRenderingCatchUp = false
            viewportAnchor = readingAnchor()
            // This layout's own scroll and selection are not reader activity. — Claude Opus 5.5
            settledScrollOrigin = scroll.contentView.bounds.origin
            settledSelection = text.selectedRanges.map(\.rangeValue)
        }
        func apply(_ value: NSAttributedString, following: Bool, forceLayout: Bool = false) {
            guard renderingAllowed, !applying, let scroll, let text = scroll.documentView as? NSTextView,
                  let storage = text.textStorage else { return }
            if following { displayedSegments = latestSegments }
            guard forceLayout || !storage.isEqual(to: value) else { return }
            applying = true
            defer { applying = false }
            let selection = text.selectedRanges, origin = scroll.contentView.bounds.origin
            needsRenderingCatchUp = false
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
