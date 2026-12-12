// Read H Chat's existing transcript documents in bounded pages. The tiny header cache
// is derived from file identities, never another transcript store. — GPT-6.1 Sol
import Foundation
import Darwin

// Preserve actual outcomes across paging and restarts. Offsets are local to
// this exact document, with no phrase, script or new transcript copy. — GPT-6.3 Astra
struct TranscriptResultRange: Equatable, Codable, Sendable {
    let start: Int
    let end: Int
    let role: String
    func clipped(to range: Range<Int>) -> NSRange? {
        let lower = max(range.lowerBound, start), upper = min(range.upperBound, end)
        guard start >= 0, lower < upper else { return nil }
        return NSRange(location: lower - range.lowerBound, length: upper - lower)
    }
}

struct TranscriptHistoryDocument: Equatable, Sendable {
    let id: UUID
    let startedAt: Date
    let text: String
    var results: [TranscriptResultRange] = []
}

struct TranscriptHistoryPosition: Equatable, Sendable {
    let day: String
    let startedAt: Date
    let documentID: UUID
    let utf16Offset: Int
}

struct TranscriptHistoryPiece: Equatable, Sendable {
    let documentID: UUID
    let startedAt: Date
    let day: String
    let start: Int
    let end: Int
    let text: String
    var results: [TranscriptResultRange] = []
    var before: TranscriptHistoryPosition { .init(day: day, startedAt: startedAt, documentID: documentID, utf16Offset: start) }
    var after: TranscriptHistoryPosition { .init(day: day, startedAt: startedAt, documentID: documentID, utf16Offset: end) }
}

struct TranscriptHistoryPage: Sendable {
    let pieces: [TranscriptHistoryPiece]
    let hasMore: Bool
    let unreadableDocuments: Int
}

// The native text view asks only when it reaches an edge. All directory/JSON reads
// stay off MainActor, and only two days' small headers remain cached. — GPT-6.1 Sol
actor TranscriptHistoryReader {
    enum Direction: Sendable { case older, newer }
    private struct Header: Decodable { let id: UUID; let startedAt: Date }
    private struct TextDocument: Decodable { let id: UUID; let startedAt: Date; let text: String; let results: [TranscriptResultRange]? }
    private struct File: Equatable { let url: URL; let modified: Date?; let size: Int? }
    private struct Cached { let file: File; let header: Header }
    private struct Indexed { let file: File?; let header: Header; let liveText: String? }
    private let root: URL
    private var cached: [String: [URL: Cached]] = [:]
    private var recentDays: [String] = []
    private let decoder: JSONDecoder = {
        let value = JSONDecoder(); value.dateDecodingStrategy = .iso8601; return value
    }()
    init(directory: URL) { root = directory }
#if DEBUG
    // A fixture can hold one disk read while the real native scroller moves.
    // Release builds have no additional wait or control surface. — GPT-6.1 Sol
    private var beforePage: (@Sendable () -> Void)?
    init(directory: URL, beforePage: @escaping @Sendable () -> Void) { root = directory; self.beforePage = beforePage }
#endif

    static func day(_ date: Date) -> String {
        let format = ISO8601DateFormatter(); format.formatOptions = [.withFullDate]
        return format.string(from: date)
    }

    func page(direction: Direction, anchor: TranscriptHistoryPosition? = nil,
              live: TranscriptHistoryDocument? = nil, maximumUTF16: Int = 12_000) throws -> TranscriptHistoryPage {
#if DEBUG
        beforePage?()
#endif
        try Task.checkCancellation()
        guard live?.startedAt.timeIntervalSince1970.isFinite != false, anchor?.startedAt.timeIntervalSince1970.isFinite != false else { throw CocoaError(.fileReadCorruptFile) }
        let capacity = min(32_768, max(256, maximumUTF16))
        var budget = capacity, collected: [TranscriptHistoryPiece] = [], unreadable = 0
        let manager = FileManager.default
        var days: [String] = []
        if manager.fileExists(atPath: root.path) {
            days = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]).compactMap { url in
                let name = url.lastPathComponent
                guard name.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
                      let facts = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      facts.isDirectory == true, facts.isSymbolicLink != true else { return nil }
                return name
            }
        }
        if let live { days.append(Self.day(live.startedAt)) }
        days = Array(Set(days)).filter { day in
            guard let anchor else { return true }
            return direction == .older ? day <= anchor.day : day >= anchor.day
        }.sorted { direction == .older ? $0 > $1 : $0 < $1 }
        for day in days {
            try Task.checkCancellation()
            var records = try index(day: day, unreadable: &unreadable)
            if let live, Self.day(live.startedAt) == day {
                records.removeAll { $0.header.id == live.id }
                if !live.text.isEmpty { records.append(.init(file: nil, header: .init(id: live.id, startedAt: live.startedAt), liveText: live.text)) }
            }
            records.sort { lhs, rhs in
                if (lhs.liveText != nil) != (rhs.liveText != nil) { return direction == .older ? lhs.liveText != nil : rhs.liveText != nil }
                let precedes = lhs.header.startedAt == rhs.header.startedAt
                    ? lhs.header.id.uuidString < rhs.header.id.uuidString : lhs.header.startedAt < rhs.header.startedAt
                return direction == .older ? !precedes && lhs.header.id != rhs.header.id : precedes
            }
            for record in records {
                try Task.checkCancellation()
                if let anchor, record.header.id != anchor.documentID {
                    let older = record.header.startedAt == anchor.startedAt
                        ? record.header.id.uuidString < anchor.documentID.uuidString : record.header.startedAt < anchor.startedAt
                    if direction == .older ? !older : older { continue }
                }
                let content: String
                let results: [TranscriptResultRange]
                if let text = record.liveText { content = text; results = live?.results ?? [] }
                else {
                    guard let file = record.file, let data = try? read(file.url),
                          let value = try? decoder.decode(TextDocument.self, from: data),
                          value.id == record.header.id, value.startedAt == record.header.startedAt else { unreadable += 1; continue }
                    content = value.text
                    results = value.results ?? []
                }
                let text = content as NSString, length = text.length
                let boundary: Int
                if let anchor, record.header.id == anchor.documentID { boundary = min(length, max(0, anchor.utf16Offset)) }
                else { boundary = direction == .older ? length : 0 }
                let raw = direction == .older ? NSRange(location: max(0, boundary - budget), length: min(boundary, budget))
                    : NSRange(location: boundary, length: min(length - boundary, budget))
                guard raw.length > 0 else { continue }
                // Never cut an emoji/surrogate or combined character across pages. — GPT-6.1 Sol
                let range = text.rangeOfComposedCharacterSequences(for: raw)
                let piece = TranscriptHistoryPiece(documentID: record.header.id, startedAt: record.header.startedAt,
                    day: day, start: range.location, end: NSMaxRange(range), text: text.substring(with: range),
                    results: results.filter { $0.start >= 0 && $0.end <= length && $0.end > range.location && $0.start < NSMaxRange(range) })
                collected.append(piece); budget -= range.length
                let inside = direction == .older ? piece.start > 0 : piece.end < length
                if inside || budget <= 0 {
                    return .init(pieces: direction == .older ? collected.reversed() : collected, hasMore: true, unreadableDocuments: unreadable)
                }
            }
        }
        return .init(pieces: direction == .older ? collected.reversed() : collected, hasMore: false, unreadableDocuments: unreadable)
    }

    private func index(day: String, unreadable: inout Int) throws -> [Indexed] {
        let directory = root.appendingPathComponent(day)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey])
        var next: [URL: Cached] = [:]
        for url in urls where url.pathExtension == "json" {
            try Task.checkCancellation()
            guard let expectedID = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let facts = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]),
                  facts.isRegularFile == true, facts.isSymbolicLink != true else { continue }
            let file = File(url: url, modified: facts.contentModificationDate, size: facts.fileSize)
            if let old = cached[day]?[url], old.file == file { next[url] = old; continue }
            guard let data = try? read(url), let header = try? decoder.decode(Header.self, from: data), header.id == expectedID,
                  header.startedAt.timeIntervalSince1970.isFinite, Self.day(header.startedAt) == day else { unreadable += 1; continue }
            next[url] = .init(file: file, header: header)
        }
        cached[day] = next; recentDays.removeAll { $0 == day }; recentDays.append(day)
        while recentDays.count > 2 { cached[recentDays.removeFirst()] = nil }
        return next.values.map { .init(file: $0.file, header: $0.header, liveText: nil) }
    }

    private func read(_ url: URL) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var facts = stat()
        // Real recognizer contexts roll over; a corrupt giant document must not
        // turn opening history into an unlimited allocation. — GPT-6.1 Sol
        guard fstat(descriptor, &facts) == 0, facts.st_mode & S_IFMT == S_IFREG,
              facts.st_size >= 0, facts.st_size <= 16 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        return try handle.readToEnd() ?? Data()
    }
}

// Keep a small native reading window. Prepending/appending changes the window,
// never the archive or recognizer; visible/selected documents stay protected. — GPT-6.1 Sol
struct TranscriptHistoryWindow {
    struct Segment {
        let documentID: UUID
        let start: Int
        var end: Int
        var text: String
        var results: [TranscriptResultRange]
        var displayRange: NSRange
    }
    private(set) var pieces: [TranscriptHistoryPiece] = []
    var hasOlder = true
    var hasNewer = false
    let maximumUTF16: Int
    init(maximumUTF16: Int = 48_000) { self.maximumUTF16 = max(1024, maximumUTF16) }
    var segments: [Segment] {
        var result: [Segment] = [], position = 0
        for piece in pieces {
            if let last = result.last, last.documentID == piece.documentID, last.end == piece.start {
                result[result.count - 1].text += piece.text; result[result.count - 1].end = piece.end
                result[result.count - 1].results += piece.results.filter { $0.start >= piece.start }
                result[result.count - 1].displayRange.length += piece.text.utf16.count
            } else {
                if !result.isEmpty { position += 1 }
                result.append(.init(documentID: piece.documentID, start: piece.start, end: piece.end,
                    text: piece.text, results: piece.results, displayRange: NSRange(location: position, length: piece.text.utf16.count)))
            }
            position += piece.text.utf16.count
        }
        return result
    }
    func position(at index: Int) -> TranscriptHistoryPosition? {
        for (offset, segment) in segments.enumerated() {
            if index <= NSMaxRange(segment.displayRange) || offset == segments.count - 1,
               let piece = pieces.first(where: { $0.documentID == segment.documentID }) {
                return .init(day: piece.day, startedAt: piece.startedAt, documentID: piece.documentID,
                    utf16Offset: segment.start + min(segment.displayRange.length, max(0, index - segment.displayRange.location)))
            }
        }
        return nil
    }
    func index(for position: TranscriptHistoryPosition) -> Int? {
        segments.first { $0.documentID == position.documentID && position.utf16Offset >= $0.start && position.utf16Offset <= $0.end }
            .map { $0.displayRange.location + position.utf16Offset - $0.start }
    }
    mutating func insert(_ page: TranscriptHistoryPage, direction: TranscriptHistoryReader.Direction,
                         protecting positions: [TranscriptHistoryPosition] = []) {
        let additions = page.pieces.filter { piece in !pieces.contains(where: { $0.documentID == piece.documentID && $0.start == piece.start && $0.end == piece.end }) }
        if direction == .older { pieces.insert(contentsOf: additions, at: 0); hasOlder = page.hasMore }
        else { pieces.append(contentsOf: additions); hasNewer = page.hasMore }
        trim(from: direction == .older ? .newer : .older, protecting: positions)
    }
    // A colour change alone must never move a reader to the bottom. — GPT-6.3 Astra
    mutating func updateResults(for live: TranscriptHistoryDocument) {
        let text = live.text as NSString
        for index in pieces.indices where pieces[index].documentID == live.id {
            let piece = pieces[index]
            guard piece.end <= text.length, piece.start >= 0, piece.start <= piece.end,
                  text.substring(with: NSRange(location: piece.start, length: piece.end - piece.start)) == piece.text else { continue }
            pieces[index].results = live.results.filter { $0.start < piece.end && $0.end > piece.start }
        }
    }
    mutating func updateLive(_ live: TranscriptHistoryDocument, protecting positions: [TranscriptHistoryPosition] = []) {
        guard !live.text.isEmpty else { return }
        pieces.removeAll { $0.documentID == live.id }
        let text = live.text as NSString, end = text.length
        var start = max(0, end - Self.newestViewUTF16)
        if start < end { start = text.rangeOfComposedCharacterSequence(at: start).location }
        // Keep one contiguous reading window. Retaining an earlier context
        // before a truncated live tail hides the tail's missing prefix behind
        // an internal gap, so top paging can never reach it.
        // Found and fixed by GPT-6.1 Sol, 2 December 2026.
        if start > 0 { pieces.removeAll() }
        pieces.append(.init(documentID: live.id, startedAt: live.startedAt, day: TranscriptHistoryReader.day(live.startedAt),
            start: start, end: end, text: text.substring(from: start), results: live.results))
        hasNewer = false
        if start > 0 { hasOlder = true }
        trim(from: .older, protecting: positions)
    }
    /// Returning from temporary scrollback (an idle return or Refresh) keeps about one page of
    /// the newest text and drops the older pages a reader loaded. Only whole older pieces go, and
    /// only while the rest still holds `limit`, so a short newest context keeps the text before
    /// it rather than leaving a near-empty view that immediately reads the same page again. The
    /// newest piece always stays, so no character is ever split. Call this only on a window whose
    /// tail is the newest text. — Claude Opus 5.5
    mutating func keepNewest(maximumUTF16 limit: Int = TranscriptHistoryWindow.newestViewUTF16) {
        var count = utf16Count
        while pieces.count > 1, count - pieces[0].text.utf16.count >= limit {
            count -= pieces.removeFirst().text.utf16.count
            hasOlder = true
        }
    }
    var utf16Count: Int { pieces.reduce(0) { $0 + $1.text.utf16.count } }
    private mutating func trim(from direction: TranscriptHistoryReader.Direction, protecting positions: [TranscriptHistoryPosition]) {
        var count = pieces.reduce(0) { $0 + $1.text.utf16.count }
        // The first position is the actual viewport anchor. Retain nearby text
        // selections too, but don't let a far-offscreen old selection force the
        // entire archive into one native layout as the reader keeps scrolling.
        // The visible anchor remains protected even at this bound. — GPT-6.1 Sol
        let retained = count > maximumUTF16 * 2 ? Array(positions.prefix(1)) : positions
        while count > maximumUTF16, pieces.count > 1 {
            let index = direction == .older ? 0 : pieces.count - 1
            let piece = pieces[index]
            guard !retained.contains(where: {
                $0.documentID == piece.documentID && $0.utf16Offset >= piece.start && $0.utf16Offset <= piece.end
            }) else { break }
            count -= pieces.remove(at: index).text.utf16.count
            if direction == .older { hasOlder = true } else { hasNewer = true }
        }
    }
    /// One reader page: the live tail shown first, and about what a return to the newest words keeps. — Claude Opus 5.5
    static let newestViewUTF16 = 12_000
}
