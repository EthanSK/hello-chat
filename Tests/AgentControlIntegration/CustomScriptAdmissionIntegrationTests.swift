// Actual completed-utterance callback → durable receipt → harmless local process.
// Isolated profile, no microphone, native input, app activation or media. — GPT-6.1 Sol
import Foundation
import XCTest
@testable import HelloChat

#if DEBUG
@MainActor final class CustomScriptAdmissionIntegrationTests: XCTestCase {
    private func fixture() throws -> (GateModel, URL) {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
        let dir = URL(fileURLWithPath: home).appendingPathComponent("custom-admission-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Preserve this fixture’s literal admission checks; timing has paired owner tests.
        UserDefaults.standard.set(false, forKey: CommandTimingSettings.enabledPreferenceKey)
        UserDefaults.standard.removeObject(forKey: CommandTimingSettings.preferenceKey)
        let model = GateModel(enableSpotifyControl: false)
        model.soundEffects = false
        model.bringHomeForward = true
        model.openHome = { XCTFail("Custom scripts must retain their current native target/focus") }
        return (model, dir)
    }
    private func save(_ commands: [CustomScriptPhrases.Command], model: GateModel) throws {
        try FileManager.default.createDirectory(at: CustomScriptPhrases.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(commands).write(to: CustomScriptPhrases.file)
        model.loadCustomScriptPhrases()
    }
    private func entries() throws -> [SpokenCommandJournal.Entry] {
        let file = AppPaths.support.appendingPathComponent("CommandReceipts/recent.json")
        return FileManager.default.fileExists(atPath: file.path) ? try JSONDecoder().decode([SpokenCommandJournal.Entry].self, from: Data(contentsOf: file)) : []
    }
    private func wait(_ model: GateModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while model.runningCustomScript, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        // A completion schedules the next owned script on the main actor, without a timer.
        for _ in 0..<20 { await Task.yield() }
    }
    private final class VideoTransport: VideoBridgeTransport {
        var onReply: (@MainActor (VideoBridgeReply) -> Void)?
        var actions: [String] = []
        func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?) {
            actions.append(action)
            Task { @MainActor [weak self] in
                self?.onReply?(.init(requestId: requestId, action: action,
                    state: action == "status" ? "available" : "done", changed: action != "status", protocolVersion: 1))
            }
        }
    }
    func testCustomFeedbackKeepsActualBuiltinVideoRepeatTotals() async throws {
        let (guardedModel, dir) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        await guardedModel.notificationReplies.shutdown()
        let transport = VideoTransport()
        let model = GateModel(enableSpotifyControl: false,
            videoBridge: VideoBridge(transport: transport, now: { 10000 }, schedule: { _, _ in {} }))
        model.soundEffects = false
        model.bringHomeForward = false
        XCTAssertTrue(model.commandFixtureFrame("Pause video two times", reset: true))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(model.lastCommandMessage ?? "").hasSuffix("2 of 2"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(transport.actions.filter { $0 == "pause" }.count, 2)
        XCTAssertTrue(model.lastCommandMessage?.hasSuffix("2 of 2") == true)
        await model.notificationReplies.shutdown()
    }
    func testDistinctScriptsRunInOrderWithReceiptsAndNoFocusChange() async throws {
        let (model, dir) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("order.txt"), script = dir.appendingPathComponent("fixture.sh")
        try Data("/bin/sleep \"$1\"\n/usr/bin/printf '%s\\n' \"$2\" >> \"$3\"\n".utf8).write(to: script)
        let first = CustomScriptPhrases.Command(name: "Fixture alpha", phrases: ["Fixture alpha"], executable: "/bin/sh", arguments: [script.path, "0.15", "alpha", marker.path], workingDirectory: dir.path)
        let second = CustomScriptPhrases.Command(name: "Fixture beta", phrases: ["Fixture beta"], executable: "/bin/sh", arguments: [script.path, "0", "beta", marker.path], workingDirectory: dir.path)
        try save([first, second], model: model)
        let before = Set(try entries().map(\.id))
        XCTAssertTrue(model.commandFixtureFrame("Fixture alpha fixture beta", reset: true, finalized: true,
            completedCustom: [.init("Fixture alpha", wordRange: 0..<2), .init("Fixture beta", wordRange: 2..<4)]))
        XCTAssertTrue(model.runningCustomScript)
        XCTAssertEqual(try entries().filter { !before.contains($0.id) && $0.action == "customScript" }.count, 2)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while model.lastCommandMessage != "Fixture beta · Finished", ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.runningCustomScript)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "alpha\nbeta\n")
        let results = try entries().filter { !before.contains($0.id) && $0.action == "customScript" }
        XCTAssertEqual(results.map(\.phase), [.submitted, .submitted])
        XCTAssertEqual(model.lastCommandMessage, "Fixture beta · Finished")
        await model.notificationReplies.shutdown()
    }
    func testExpiredCustomWordsNeverLaunchAndNonzeroExitRemainsUnconfirmed() async throws {
        let (model, dir) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let command = CustomScriptPhrases.Command(name: "Fixture failure", phrases: ["Fixture failure"], executable: "/bin/sh", arguments: ["-c", "exit 7"], workingDirectory: dir.path)
        try save([command], model: model)
        let before = Set(try entries().map(\.id)), now = Diagnostics.now
        XCTAssertTrue(model.commandFixtureFrame("Fixture failure", reset: true, capturedAt: now - 3, liveDeadline: now - 1,
            completedCustom: [.init("Fixture failure")]))
        XCTAssertFalse(model.runningCustomScript)
        XCTAssertEqual(try entries().filter { !before.contains($0.id) && $0.action == "customScript" }.map(\.phase), [.failedBeforeDispatch])
        XCTAssertTrue(model.commandFixtureFrame("Fixture failure", reset: true, completedCustom: [.init("Fixture failure")]))
        try await wait(model)
        XCTAssertEqual(model.lastCommandMessage, "Fixture failure · Failed")
        XCTAssertEqual(model.lastCommandDetail, "The program exited with status 7.")
        XCTAssertEqual(try entries().filter { !before.contains($0.id) && $0.action == "customScript" }.map(\.phase), [.failedBeforeDispatch, .unknown])
        await model.notificationReplies.shutdown()
    }
    // The real listener publishes ordinary onFrame before completed custom words (R12: a custom
    // route's completions are now taken inside that onFrame and queued in word order, after its
    // bookkeeping; injected completions without a route still follow the frame — Claude Opus 5.5).
    // That consumes the general final-frame flag; a fresh quiet-final command must
    // still account for its own existing model pause, without reviving old audio.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func testFreshCustomQuietFinalRetainsItsOwnFinalizationAcrossActualCallbackOrder() async throws {
        for finalized in [false, true] {
            let (model, dir) = try fixture()
            defer { try? FileManager.default.removeItem(at: dir) }
            let phrase = finalized ? "Fixture final" : "Fixture quiet"
            let marker = dir.appendingPathComponent("ran.txt")
            let command = CustomScriptPhrases.Command(name: phrase, phrases: [phrase], executable: "/usr/bin/touch",
                arguments: [marker.path], workingDirectory: dir.path)
            try save([command], model: model)
            let before = Set(try entries().map(\.id))
            let now = Diagnostics.now, capturedAt = now - 0.05
            let horizon = try XCTUnwrap(SpeechFrameFreshness(liveSampleRate: 16000).maximumAge)
            let timings = [(word: "fixture", start: 0.1, end: 0.3),
                           (word: finalized ? "final" : "quiet", start: 0.4, end: 0.6)]
            var speech = TimedCustomSpeech()
            speech.update(phrase, timings: timings, matches: { $0 == phrase })
            let completed = speech.completed(through: 2.64, quietFinals: [.init(phrase)], matches: { $0 == phrase })
            XCTAssertEqual(completed.count, 1)
            XCTAssertTrue(model.commandFixtureFrame(phrase, reset: true, timings: timings, finalized: finalized,
                capturedAt: capturedAt, inputAudioTime: 2.64, liveDeadline: capturedAt + horizon,
                completedCustom: completed))
            try await wait(model)
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "A fresh2.04s quiet final runs the harmless script")
            let results = try entries().filter { !before.contains($0.id) && $0.action == "customScript" }
            XCTAssertEqual(results.count, 1); XCTAssertEqual(results.first?.phase, .submitted)
            XCTAssertEqual(model.lastCommandMessage, phrase + " · Finished")
            speech.update(phrase, timings: timings, matches: { $0 == phrase })
            let republished = speech.completed(through: 2.64, quietFinals: [.init(phrase)], matches: { $0 == phrase })
            XCTAssertTrue(republished.isEmpty, "The actual custom utterance detector owns once-only publication")
            XCTAssertTrue(model.commandFixtureFrame(phrase, timings: timings, finalized: true,
                capturedAt: Diagnostics.now, inputAudioTime: 2.64, liveDeadline: Diagnostics.now + horizon,
                completedCustom: republished))
            try await wait(model)
            XCTAssertEqual(try entries().filter { !before.contains($0.id) && $0.action == "customScript" }.count, 1,
                "Republished same final must not launch a second command")
            await model.notificationReplies.shutdown()
        }
    }
    func testQuietFinalNeverRevivesAnExpiredCapturedFrameOrLongOldWords() async throws {
        for staleFrame in [false, true] {
            let (model, dir) = try fixture()
            defer { try? FileManager.default.removeItem(at: dir) }
            let phrase = staleFrame ? "Fixture stale" : "Fixture old"
            let marker = dir.appendingPathComponent("must-not-run.txt")
            let command = CustomScriptPhrases.Command(name: phrase, phrases: [phrase], executable: "/usr/bin/touch",
                arguments: [marker.path], workingDirectory: dir.path)
            try save([command], model: model)
            let before = Set(try entries().map(\.id)), now = Diagnostics.now
            let words = PhraseMatcher.words(phrase)
            let timings = [(word: words[0], start: 0.1, end: 0.3), (word: words[1], start: 0.4, end: 0.6)]
            XCTAssertTrue(model.commandFixtureFrame(phrase, reset: true, timings: timings, finalized: true,
                capturedAt: staleFrame ? now - 3 : now, inputAudioTime: staleFrame ? 2.64 : 26.6,
                liveDeadline: staleFrame ? now - 1 : now + 2,
                completedCustom: [.init(phrase)]))
            XCTAssertFalse(model.runningCustomScript)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
            XCTAssertEqual(try entries().filter { !before.contains($0.id) && $0.action == "customScript" }.map(\.phase), [.failedBeforeDispatch])
            await model.notificationReplies.shutdown()
        }
    }
}
#endif
