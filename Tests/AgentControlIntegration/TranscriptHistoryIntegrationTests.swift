// Exercise the actual recognizer callback, shared archive identity and held reader metadata.
// All words/ports belong to the isolated app fixture; no microphone or native input. — GPT-6.1 Sol
import Foundation
import XCTest
@testable import HelloChat

#if DEBUG
@MainActor final class TranscriptHistoryIntegrationTests: XCTestCase {
    private func requireFixture() throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
    }
    private func model() -> GateModel {
        let native = NativeVoice(transport: .init(snapshot: {
            VoiceSnapshot(pid: nil, inputRunning: false, recorderRunning: false, microphone: nil, accessibilityAllowed: true)
        }, send: { _, _ in XCTFail("No real Voice shortcut"); throw CancellationError() },
            activate: { _ in XCTFail("No activation"); throw CancellationError() },
            requestEnd: { XCTFail("No real End"); throw CancellationError() }, startSession: { .interactive }))
        let model = GateModel(enableSpotifyControl: false, voice: native)
        model.openHome = { XCTFail("Ordinary fixture speech cannot open Home") }
        return model
    }
    func testFirstWordsOwnStableArchiveIdentityAndNewContextKeepsPreviousSavedWords() async throws {
        try requireFixture()
        let previousSaving = UserDefaults.standard.object(forKey: "saveTranscripts")
        defer { UserDefaults.standard.set(previousSaving, forKey: "saveTranscripts") }
        UserDefaults.standard.set(true, forKey: "saveTranscripts")
        let model = model()
        XCTAssertNil(model.transcriptDocument)
        XCTAssertTrue(model.commandFixtureFrame("Earlier ordinary words.", reset: true))
        let first = try XCTUnwrap(model.transcriptDocument)
        XCTAssertEqual(first.text, model.transcript)
        XCTAssertTrue(model.commandFixtureFrame("Earlier ordinary words revised and extended."))
        let revised = try XCTUnwrap(model.transcriptDocument)
        XCTAssertEqual(revised.id, first.id); XCTAssertEqual(revised.startedAt, first.startedAt)
        XCTAssertNotEqual(revised.text, first.text)
        XCTAssertTrue(model.commandFixtureFrame("Another recognition context.", reset: true))
        let next = try XCTUnwrap(model.transcriptDocument)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertGreaterThanOrEqual(next.startedAt, first.startedAt)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var stored: [TranscriptArchive.Document] = []
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        repeat {
            stored = (FileManager.default.enumerator(at: TranscriptArchive.directory, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
                .filter { $0.pathExtension == "json" }.compactMap { try? decoder.decode(TranscriptArchive.Document.self, from: Data(contentsOf: $0)) }
            if stored.contains(where: { $0.id == next.id }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        XCTAssertEqual(stored.first { $0.id == first.id }?.text, revised.text)
        XCTAssertEqual(stored.first { $0.id == next.id }?.text, next.text)
        let page = try await model.transcriptHistory.page(direction: .older, live: next)
        XCTAssertEqual(page.pieces.filter { $0.documentID == next.id }.count, 1)
        XCTAssertEqual(page.pieces.last?.text, next.text)
        XCTAssertTrue(page.pieces.contains { $0.documentID == first.id && $0.text == revised.text })
        await model.notificationReplies.shutdown()
    }
    func testSavingOffKeepsNewHistoryInMemoryWithoutEnablingArchive() async throws {
        try requireFixture()
        let previousSaving = UserDefaults.standard.object(forKey: "saveTranscripts")
        defer { UserDefaults.standard.set(previousSaving, forKey: "saveTranscripts") }
        UserDefaults.standard.set(false, forKey: "saveTranscripts")
        let model = model()
        XCTAssertFalse(model.saveTranscripts)
        XCTAssertTrue(model.commandFixtureFrame("Unsaved ordinary first context.", reset: true))
        let first = try XCTUnwrap(model.transcriptDocument)
        XCTAssertTrue(model.commandFixtureFrame("Unsaved ordinary second context.", reset: true))
        let second = try XCTUnwrap(model.transcriptDocument)
        XCTAssertNotEqual(first.id, second.id)
        var window = TranscriptHistoryWindow()
        window.updateLive(first); window.updateLive(second)
        XCTAssertEqual(window.segments.map(\.text), [first.text, second.text])
        let page = try await model.transcriptHistory.page(direction: .older, live: second)
        XCTAssertFalse(page.pieces.contains { $0.documentID == first.id })
        XCTAssertEqual(page.pieces.filter { $0.documentID == second.id }.count, 1)
        XCTAssertFalse(model.saveTranscripts)
        await model.notificationReplies.shutdown()
    }
}
#endif
