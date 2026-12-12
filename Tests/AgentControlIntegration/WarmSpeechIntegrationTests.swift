// Real catalogue/GUI coordinator and real model transport, with a private home
// and inert socket peer. No microphone, app Quit, model or installed app. — Codex
import Foundation
import Darwin
import XCTest
@testable import HelloChat

final class WarmSpeechIntegrationTests: XCTestCase {
    // The same boundary classification must survive the real worker transport.
    // Older senders omit it and safely retain reset semantics. — GPT-6.1 Sol
    func testContinuousRolloverSurvivesWorkerWireAndOldMessagesStayClosed() throws {
        let update = SpeechUpdate(text: "volume plus ten", audioTime: 2, reset: true, continuousRollover: true)
        let data = try JSONEncoder().encode(SpeechUpdateWire(update))
        XCTAssertTrue(try JSONDecoder().decode(SpeechUpdateWire.self, from: data).update().continuousRollover)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "continuousRollover")
        let oldData = try JSONSerialization.data(withJSONObject: old)
        XCTAssertFalse(try JSONDecoder().decode(SpeechUpdateWire.self, from: oldData).update().continuousRollover)
    }
    private func requireIsolatedHome() throws {
        guard let expected = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              expected == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: expected).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: expected).appendingPathComponent("control-fixture-owner").path)
        else { throw XCTSkip("Run scripts/test-control-integration.sh to supply an isolated home.") }
    }
    @MainActor func testLocalUpdateCatalogueRefusesBeforeEffectsWhenListeningOff() async throws {
        try requireIsolatedHome()
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        let before = UserDefaults.standard.dictionaryRepresentation()
        let transaction = UUID().uuidString
        func invoke(_ name: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: [
                "version": 1, "id": UUID().uuidString, "expiresAt": Date().timeIntervalSince1970 + 20,
                "operation": name, "arguments": arguments])))
        }
        for name in ["update.localStatus", "update.prepareLocal", "update.waitLocal", "update.armLocal", "update.cancelLocal"] {
            XCTAssertNotNil(control.operations[name], name)
        }
        let idle = try await invoke("update.localStatus")
        XCTAssertEqual((idle.result as? [String: Any])?["phase"] as? String, "idle")
        XCTAssertEqual((idle.result as? [String: Any])?["canHandoff"] as? Bool, false)
        let invalid = try await invoke("update.prepareLocal", ["stagedAppPath": "relative.app", "transaction": transaction])
        XCTAssertEqual(invalid.state, .invalid)
        let blocked = try await invoke("update.prepareLocal", ["stagedAppPath": "/nonexistent.app", "transaction": transaction])
        XCTAssertEqual(blocked.state, .unavailable)
        let wait = try await invoke("update.waitLocal", ["transaction": transaction])
        XCTAssertEqual((wait.result as? [String: Any])?["phase"] as? String, "idle")
        let arm = try await invoke("update.armLocal", ["transaction": transaction])
        XCTAssertEqual(arm.state, .unavailable)
        let quit = try await invoke("app.quit", ["localUpdateTransaction": transaction])
        XCTAssertEqual(quit.state, .unavailable)
        XCTAssertNil(quit.afterReceipt, "A failed warm binding must never request native Quit")
        let cancel = try await invoke("update.cancelLocal", ["transaction": transaction])
        XCTAssertEqual(cancel.state, .confirmed)
        XCTAssertFalse(model.enabled); XCTAssertFalse(model.busy); XCTAssertFalse(model.quitting)
        XCTAssertTrue(NSDictionary(dictionary: before).isEqual(to: UserDefaults.standard.dictionaryRepresentation()))
        let worker = await model.speechWorkerResources()
        XCTAssertNil(worker)
        await model.notificationReplies.shutdown()
    }

    func testCancellingVisibleMetricsDoesNotCancelRecognitionSocket() async throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        let rpc = WarmSpeechRPC(fd: fds[0]), peer = fds[1]
        defer { rpc.disconnect() }
        let started = expectation(description: "actual metrics message")
        let gate = MetricsGate()
        let server = Task.detached {
            defer { close(peer) }
            let (request, _) = try SpeechWorkerWire.decode(WarmSpeechChannel.receive(from: peer))
            guard request.method == .metrics else { throw SpeechWorkerWire.Failure.invalidMessage }
            started.fulfill()
            await gate.wait()
            var response = SpeechWorkerWire.Response(id: request.id)
            response.metrics = .init(pid: getpid(), cpuSeconds: 1, footprintMB: 2, neuralFootprintMB: 3)
            try WarmSpeechChannel.send(JSONEncoder().encode(response), to: peer)
            let (next, _) = try SpeechWorkerWire.decode(WarmSpeechChannel.receive(from: peer))
            guard next.method == .finish, next.id == request.id + 1 else { throw SpeechWorkerWire.Failure.wrongResponse }
            var finished = SpeechWorkerWire.Response(id: next.id); finished.text = "still connected"
            try WarmSpeechChannel.send(JSONEncoder().encode(finished), to: peer)
        }
        let visibleView = Task { await rpc.resources() }
        await fulfillment(of: [started], timeout: 5)
        visibleView.cancel() // Exact SwiftUI .task disappearance hazard.
        await gate.open()
        let metrics = await visibleView.value
        XCTAssertEqual(metrics?.footprintMB, 2)
        let inference = try await rpc.perform(.init(id: 1, method: .finish))
        XCTAssertEqual(inference.text, "still connected")
        try await server.value
    }

    func testFailedWordHintsRefuseReadinessBeforeCapture() async throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        let rpc = WarmSpeechRPC(fd: fds[0]), peer = fds[1]
        let backend = WarmSpeechBackend(channel: rpc, share: 0.75)
        defer { rpc.disconnect() }
        let server = Task.detached {
            defer { close(peer) }
            let (request, _) = try SpeechWorkerWire.decode(WarmSpeechChannel.receive(from: peer))
            guard request.method == .setWordHints, request.english == .american, request.phrases == [] else { throw SpeechWorkerWire.Failure.invalidMessage }
            var failed = SpeechWorkerWire.Response(id: request.id); failed.failed = true
            try WarmSpeechChannel.send(JSONEncoder().encode(failed), to: peer)
        }
        await backend.setWordHints([], english: .american)
        do { try await backend.ensureReady(); XCTFail("Failed hint exchange was reported ready") }
        catch SpeechWorkerWire.Failure.disconnected { }
        try await server.value
    }
}

private actor MetricsGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() { opened = true; continuation?.resume(); continuation = nil }
}
