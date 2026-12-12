// Exercise the actual paged archive reader with private documents, no app/capture. — GPT-6.1 Sol
import Foundation
import Darwin

@main struct TranscriptHistoryTests {
    struct Stored: Encodable { let id: UUID; let startedAt: Date; let text: String; var results: [TranscriptResultRange]? }
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ reason: String) {
        precondition(value(), reason); checks += 1
    }
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TranscriptHistory-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = TranscriptHistoryReader(directory: root)
        var page = try await reader.page(direction: .older)
        check(page.pieces.isEmpty && !page.hasMore, "Empty history terminates")
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        func write(_ value: Stored) throws -> URL {
            let day = root.appendingPathComponent(TranscriptHistoryReader.day(value.startedAt))
            try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
            let file = day.appendingPathComponent(value.id.uuidString + ".json")
            try encoder.encode(value).write(to: file); return file
        }
        let testRange = TranscriptResultRange(start: 249, end: 270, role: "confirmed")
        let testDocument = Stored(id: UUID(), startedAt: base, text: String(repeating: "x", count: 510), results: [testRange])
        let testURL = try write(testDocument)
        let tail = try await reader.page(direction: .older, maximumUTF16: 256)
        let head = try await reader.page(direction: .older, anchor: tail.pieces.first!.before, maximumUTF16: 256)
        var resultWindow = TranscriptHistoryWindow()
        resultWindow.insert(tail, direction: .older)
        check(tail.pieces.first?.results == [testRange], "partial result persisted")
        check(testRange.clipped(to: 254..<510) == NSRange(location: 0, length: 16), "clipped outcome")
        resultWindow.insert(head, direction: .older)
        check(resultWindow.segments.first?.results == [testRange], "one outcome across pages")
        try FileManager.default.removeItem(at: testURL)
        var documents: [Stored] = []
        for number in 0..<65 {
            let date = base.addingTimeInterval(Double(number / 23) * 86400 + Double(number % 23))
            let value = Stored(id: UUID(), startedAt: date, text: "Document \(number): " + String(repeating: "readable words \(number) ", count: 22))
            _ = try write(value); documents.append(value)
        }
        func flatten(_ pieces: [TranscriptHistoryPiece]) -> [(UUID, String)] {
            var output: [(UUID, String)] = []
            for piece in pieces {
                if output.last?.0 == piece.documentID { output[output.count - 1].1 += piece.text }
                else { output.append((piece.documentID, piece.text)) }
            }
            return output
        }
        var all: [TranscriptHistoryPiece] = [], cursor: TranscriptHistoryPosition?, reads = 0
        repeat {
            page = try await reader.page(direction: .older, anchor: cursor, maximumUTF16: 700)
            let repeated = try await reader.page(direction: .older, anchor: cursor, maximumUTF16: 700)
            check(page.pieces == repeated.pieces, "Repeating one cursor is deterministic")
            check(page.pieces.reduce(0) { $0 + $1.text.utf16.count } <= 700, "Plain text page obeys the actual character budget")
            all.insert(contentsOf: page.pieces, at: 0); cursor = page.pieces.first?.before; reads += 1
            check(reads < 100, "Older paging always advances and reaches the beginning")
        } while page.hasMore
        let joined = flatten(all)
        check(joined.map { $0.0 } == documents.map { $0.id }, "Every archived document reaches its correct order exactly once")
        check(joined.map { $0.1 } == documents.map { $0.text }, "Paging loses and duplicates no characters")
        check(reads > 20 && all.first?.start == 0, "Repeated small pages reach the real oldest character")
        let first = try await reader.page(direction: .older, maximumUTF16: 700)
        var forwards: [TranscriptHistoryPiece] = [], forward = all.first?.before, forwardReads = 0
        repeat {
            page = try await reader.page(direction: .newer, anchor: forward, maximumUTF16: 700)
            forwards += page.pieces; forward = page.pieces.last?.after; forwardReads += 1
            check(forwardReads < 100, "Forward paging advances toward the live end")
        } while page.hasMore
        check(flatten(forwards).map { $0.1 } == documents.map { $0.text }, "Reading forwards after reaching the beginning retains every character")
        let live = TranscriptHistoryDocument(id: documents.last!.id, startedAt: documents.last!.startedAt,
                                             text: "Fresh live replacement " + String(repeating: "🧑🏽‍🚀 café ", count: 90))
        page = try await reader.page(direction: .older, live: live, maximumUTF16: 256)
        check(page.pieces.last?.documentID == live.id, "Live words replace the same archived ID, never duplicate it")
        check(page.pieces.last?.text.contains("\u{FFFD}") == false, "Page boundaries preserve complete emoji and accented characters")
        let liveLast = page.pieces.last!
        let prior = try await reader.page(direction: .older, anchor: liveLast.before, live: live, maximumUTF16: 256)
        check(prior.pieces.last?.end == liveLast.start, "Adjacent Unicode chunks meet at an exact character boundary")
        let newValue = Stored(id: UUID(), startedAt: documents.last!.startedAt.addingTimeInterval(2), text: "A later new context")
        _ = try write(newValue)
        let held = try await reader.page(direction: .older, anchor: first.pieces.first?.before, maximumUTF16: 700)
        check(!held.pieces.contains { $0.documentID == newValue.id }, "New speech does not enter an older anchored page")
        let latest = try await reader.page(direction: .older, maximumUTF16: 700)
        check(latest.pieces.last?.text == newValue.text, "A new context invalidates the day index and appears at the latest edge")
        let corrupt = root.appendingPathComponent(TranscriptHistoryReader.day(base)).appendingPathComponent(UUID().uuidString + ".json")
        try Data("{partial".utf8).write(to: corrupt)
        let unrelated = root.appendingPathComponent("not-a-day"); try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: corrupt.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".json"), withDestinationURL: corrupt)
        let oldest = try await reader.page(direction: .newer, maximumUTF16: 700)
        check(!oldest.pieces.isEmpty && oldest.unreadableDocuments == 1, "Malformed documents and symlinks do not prevent valid history loading")
        let replacement = Stored(id: documents[0].id, startedAt: documents[0].startedAt, text: "Updated archive text")
        _ = try write(replacement)
        let changed = try await reader.page(direction: .newer, maximumUTF16: 700)
        check(changed.pieces.first?.text == replacement.text, "A changed source document refreshes the derived header/text")
        var window = TranscriptHistoryWindow(maximumUTF16: 1400)
        window.insert(first, direction: .older)
        let oldText = window.segments.map(\.text).joined(separator: "\n")
        let selected = window.position(at: min(100, oldText.utf16.count))!
        let oldIndex = window.index(for: selected)!
        let earlier = try await reader.page(direction: .older, anchor: window.pieces.first?.before, maximumUTF16: 700)
        window.insert(earlier, direction: .older, protecting: [selected])
        check(window.index(for: selected)! > oldIndex, "Prepending maps the held character to its new display position")
        check(window.position(at: window.index(for: selected)!) == selected, "Character identity survives prepend round trips")
        for _ in 0..<8 {
            let earlier = try await reader.page(direction: .older, anchor: window.pieces.first?.before, maximumUTF16: 700)
            window.insert(earlier, direction: .older)
        }
        check(window.pieces.reduce(0) { $0 + $1.text.utf16.count } <= 1400, "An unselected reading window remains bounded while loading older pages")
        check(window.hasNewer, "Trimmed newer pages remain explicitly loadable")
        let selectedDocument = window.pieces.first!.documentID
        let protected = window.pieces.first!.before
        let later = try await reader.page(direction: .newer, anchor: window.pieces.last?.after, maximumUTF16: 700)
        window.insert(later, direction: .newer, protecting: [protected])
        check(window.pieces.contains { $0.documentID == selectedDocument }, "Loading new pages does not discard a selected document")
        var liveWindow = TranscriptHistoryWindow()
        liveWindow.updateLive(live)
        check(liveWindow.segments.map(\.text).joined() == live.text, "Live text keeps its exact characters")
        let nextLive = TranscriptHistoryDocument(id: UUID(), startedAt: live.startedAt.addingTimeInterval(3), text: "Next recognition context")
        liveWindow.updateLive(nextLive)
        check(liveWindow.pieces.count == 2, "A new recognition batch preserves the preceding live context for reading")
        liveWindow.updateLive(.init(id: nextLive.id, startedAt: nextLive.startedAt, text: "Next corrected recognition context"))
        check(liveWindow.pieces.count == 2 && liveWindow.pieces.last?.text == "Next corrected recognition context", "Revisions replace one live context without duplicating it")
        let longLive = TranscriptHistoryDocument(id: UUID(), startedAt: nextLive.startedAt.addingTimeInterval(2),
            text: "LONG START " + String(repeating: "long words 🧑🏽‍🚀 ", count: 2400) + " LONG END")
        liveWindow.updateLive(longLive)
        check(liveWindow.pieces.first?.documentID == longLive.id && liveWindow.pieces.first!.start > 0,
              "A truncated current tail has no older internal context hiding its missing prefix")
        var longReads = 0
        while !liveWindow.pieces.contains(where: { $0.documentID == longLive.id && $0.start == 0 }) && longReads < 20 {
            let previous = try await reader.page(direction: .older, anchor: liveWindow.pieces.first?.before, live: longLive)
            liveWindow.insert(previous, direction: .older); longReads += 1
        }
        check(liveWindow.pieces.contains(where: { $0.documentID == longLive.id && $0.start == 0 && $0.text.hasPrefix("LONG START") }),
              "Paging a long current context reaches its first character after a preceding live context")
        check(liveWindow.pieces.reduce(0) { $0 + $1.text.utf16.count } < 61_000, "A long unselected context stays inside a small reading window")
        // Returning from temporary scrollback keeps the newest whole pieces only. — Claude Opus 5.5
        var paged = TranscriptHistoryWindow(maximumUTF16: 60_000)
        for _ in 0..<12 {
            let older = try await reader.page(direction: .older, anchor: paged.pieces.first?.before, maximumUTF16: 700)
            paged.insert(older, direction: .older)
            if !older.hasMore { break }
        }
        let loadedPieces = paged.pieces
        check(paged.utf16Count > 4_000, "The fixture loaded several pages before returning to the newest")
        paged.keepNewest(maximumUTF16: 2_000)
        check(Array(loadedPieces.suffix(paged.pieces.count)) == paged.pieces, "Keeping the newest drops only older pieces, in order, without changing kept text")
        check(paged.utf16Count >= 2_000 && paged.utf16Count - paged.pieces[0].text.utf16.count < 2_000,
              "It keeps the smallest whole-piece tail that still holds the limit")
        check(paged.hasOlder && !paged.hasNewer, "Dropped older pages stay loadable by scrolling up")
        var shortWindow = TranscriptHistoryWindow()
        shortWindow.updateLive(live); shortWindow.updateLive(nextLive)
        let shortPieces = shortWindow.pieces
        shortWindow.keepNewest()
        check(shortWindow.pieces == shortPieces, "A newest view under one page keeps its earlier context")
        var unicodeWindow = TranscriptHistoryWindow()
        unicodeWindow.updateLive(longLive)
        let unicodePieces = unicodeWindow.pieces
        unicodeWindow.keepNewest(maximumUTF16: 1_000)
        check(unicodeWindow.pieces == unicodePieces && !unicodeWindow.pieces[0].text.contains("\u{FFFD}"),
              "The newest piece is never cut, even when it alone exceeds the limit")
        check(TranscriptHistoryWindow().utf16Count == 0, "An empty window counts no text")
        print("Transcript history: \(checks) checks passed; \(reads) older pages and \(forwardReads) newer pages, no app/audio/input.")
    }
}
