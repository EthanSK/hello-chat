import Foundation

@main enum TranscriptArchiveTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HelloChatArchiveTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = TranscriptArchive(directory: directory)
        let date = Date(timeIntervalSince1970: 1_792_300_000)
        archive.update("Hello", model: "test", microphone: "test", at: date)
        archive.update("Hello Chad", model: "test", microphone: "test", at: date.addingTimeInterval(0.2))
        archive.update("Hello Chat", model: "test", microphone: "test", at: date.addingTimeInterval(0.4))
        archive.update("Hello Chat another phrase", model: "test", microphone: "test", at: date.addingTimeInterval(3))
        archive.flush()
        func files() -> [URL] {
            (FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" }
        }
        precondition(files().count == 1, "Partial updates must replace one document, not duplicate every hypothesis")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        var value = try decoder.decode(TranscriptArchive.Document.self, from: Data(contentsOf: files()[0]))
        precondition(value.text == "Hello Chat another phrase" && value.phrases.count == 2)
        precondition(value.phrases.map(\.text) == ["Hello Chat", "another phrase"], "Paused phrases retain distinct rough timestamps")
        precondition(value.phrases[0].firstHeardAt == date)
        archive.update("Hello Chat another corrected phrase", model: "test", microphone: "test", at: date.addingTimeInterval(3.2))
        archive.boundary(at: date.addingTimeInterval(4)); archive.flush()
        value = try decoder.decode(TranscriptArchive.Document.self, from: Data(contentsOf: files()[0]))
        precondition(value.phrases.map(\.text).joined(separator: " ") == value.text, "Revised text and phrase timeline cannot diverge")
        precondition(value.endedAt == date.addingTimeInterval(4))
        let permission = try FileManager.default.attributesOfItem(atPath: files()[0].path)[.posixPermissions] as? NSNumber
        precondition(permission?.intValue == 0o600)
        archive.update("next context", model: "other", microphone: "test", at: date.addingTimeInterval(86_400))
        archive.flush()
        precondition(files().count == 2, "Context and day boundaries preserve the earlier file")
        // Throttling must persist continuous updates before an explicit stop.
        let automatic = TranscriptArchive(directory: directory.appendingPathComponent("automatic"))
        automatic.update("ongoing speech", model: "test", microphone: "test", at: date)
        // The one-second throttle runs on a utility queue. Wait for its observable
        // write with bounded scheduling slack; flushing here would hide regressions.
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while files().count < 3 && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        precondition(files().count == 3, "Continuous speech is saved without waiting for silence or shutdown")
        let linkedRoot = directory.appendingPathComponent("linked-contexts")
        let linked = TranscriptArchive(directory: linkedRoot)
        let context = UUID(), nextContext = UUID()
        linked.update("first context", model: "test", microphone: "test", at: date,
                      contextID: context, startedAt: date)
        linked.flush()
        linked.boundary(at: date.addingTimeInterval(1))
        // Re-enabling saving during this context must replace its existing file,
        // including after midnight; the UI identity/start stays authoritative.
        linked.update("first context with later words", model: "test", microphone: "test", at: date.addingTimeInterval(86_400),
                      contextID: context, startedAt: date)
        let results = [TranscriptResultRange(start: 0, end: 5, role: "skipped")]
        linked.updateResults(results, contextID: context, text: "first context with later words")
        linked.updateResults([], contextID: context, text: "stale text")
        linked.flush()
        var linkedFiles = files().filter { $0.path.contains("/linked-contexts/") }
        precondition(linkedFiles.count == 1 && linkedFiles[0].lastPathComponent == context.uuidString + ".json")
        let linkedValue = try decoder.decode(TranscriptArchive.Document.self, from: Data(contentsOf: linkedFiles[0]))
        precondition(linkedValue.results == results)
        precondition(linkedValue.startedAt == date && linkedValue.text == "first context with later words")
        linked.update(linkedValue.text, model: "test", microphone: "test", at: date.addingTimeInterval(86_401),
                      contextID: nextContext, startedAt: date.addingTimeInterval(86_401))
        linked.flush()
        linkedFiles = files().filter { $0.path.contains("/linked-contexts/") }
        precondition(linkedFiles.count == 2, "Identical words in a genuine new context still create a distinct saved context")
        let linkedValues = try linkedFiles.map { try decoder.decode(TranscriptArchive.Document.self, from: Data(contentsOf: $0)) }
        precondition(linkedValues.first { $0.id == context }?.endedAt == date.addingTimeInterval(86_401))
        precondition(linkedValues.first { $0.id == nextContext }?.results == nil)
        precondition(Set(linkedValues.map(\.id)) == [context, nextContext])
        print("Transcript archive: revision, phrase timing, finalization, day boundary, permissions and timed persistence passed")
    }
}
