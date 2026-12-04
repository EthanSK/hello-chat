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
        XCTAssertEqual(model.lastCommandDetail, "Its script exited with status 7.")
        XCTAssertEqual(try entries().filter { !before.contains($0.id) && $0.action == "customScript" }.map(\.phase), [.failedBeforeDispatch, .unknown])
        await model.notificationReplies.shutdown()
    }
}
#endif
