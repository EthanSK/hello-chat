import Foundation
import XCTest
@testable import HelloChat

final class PauseVideoDuringVoiceTests: XCTestCase {
    // Exercise the production acoustic detector, including a delayed stereo
    // reference, both voices at once, and a reply after the local voice ends.
    // No hardware access, downloaded models or user recordings. — GPT-6.3 Astra
    func testDialogueInterruptionAndReply() {
        for scenario in ["dialogue", "reply", "overlap", "short", "noise", "click", "changedDelay", "silence"] {
            var detector = VideoSpeechDetector()
            var random: UInt32 = 123
            var left = [Float](), right = [Float](), mic = [Float]()
            var edges = [Int]()
            let stop = scenario == "short" ? 17280 : 25600
            for i in 0..<40000 {
                random = 1664525 &* random &+ 1013904223
                let t = Double(i) / 8000
                let noise = Float(random) / Float(UInt32.max) - 0.5
                let tone = Float(sin(t * 910 + sin(t * 9) * 10) * (0.1 + 0.07 * cos(69 * t)))
                let reply = Float(sin(t * 1390) * (0.1 + 0.07 * cos(43 * t)))
                let near = Float(sin(t * 735 + 2 * sin(34*t)) * (0.05 + 0.038 * cos(58 * t)))
                left.append(scenario == "silence" || scenario == "reply" || i >= 17000 ? 0 : tone)
                right.append(scenario == "reply" || (scenario != "silence" && i > 24400) ? reply : 0)
                let lag = scenario == "changedDelay" && i >= 14000 ? 760 : 250
                var value = noise * (scenario == "noise" ? 0.04 : 0.001)
                if i > lag + 32 {
                    value += 0.24 * left[i-lag] + 0.1 * left[i-lag-32] + 0.35 * right[i-lag]
                }
                if scenario == "click" && i == 16000 { value += 0.8 }
                if (scenario == "short" || scenario == "overlap") && (15360..<stop).contains(i) { value += near }
                mic.append(value)
                if i >= 4000 && i % 320 == 0 {
                    if scenario == "overlap", i == 22400 {
                        XCTAssertTrue(detector.speaking)
                        detector.discontinuity()
                        XCTAssertTrue(detector.speaking)
                    }
                    let previous = detector.speaking
                    let active = detector.observe(Array(mic.suffix(640)), left: Array(left.suffix(4000)), right: Array(right.suffix(4000)))
                    if previous != active { edges.append(i) }
                }
            }
            if scenario == "short" || scenario == "overlap" {
                XCTAssertEqual(edges.count, 2, "\(scenario) \(edges)")
                guard edges.count == 2 else { continue }
                XCTAssertTrue((15360...17280).contains(edges[0]), scenario)
                XCTAssertTrue((stop+8000...stop+10400).contains(edges[1]), scenario)
            } else { XCTAssertEqual(edges, [], scenario) }
        }
    }

    @MainActor private final class Bridge: NotificationReplyVideoHolding {
        var acquisitions: [UUID] = [], renewals: [UUID] = [], releases: [UUID] = []
        func acquire(_ owner: UUID, changed: @escaping (NotificationReplyCoordinator.MediaHold) -> Void) {
            acquisitions.append(owner)
            changed(.paused)
        }
        func renew(_ owner: UUID) { renewals.append(owner) }
        func release(_ owner: UUID, completion: @escaping (Bool) -> Void) {
            releases.append(owner)
            completion(true)
        }
    }

    @MainActor func testContinuousSpeechDoesNotRetakeManualControl() async {
        let bridge = Bridge()
        let turn = VideoSpeechTurn(bridge)
        turn.observe(speaking: false, now: 0)
        XCTAssertTrue(bridge.releases.isEmpty)
        for time in 1...12 { turn.observe(speaking: true, now: Double(time)) }
        XCTAssertEqual(bridge.acquisitions.count, 1)
        XCTAssertEqual(bridge.renewals, bridge.acquisitions + bridge.acquisitions)
        turn.observe(speaking: false, now: 13)
        turn.finish()
        XCTAssertEqual(bridge.releases, bridge.acquisitions)
        turn.observe(speaking: true, now: 15)
        turn.finish()
        XCTAssertEqual(Set(bridge.acquisitions).count, 2)
        XCTAssertEqual(bridge.releases, bridge.acquisitions)
    }

    @MainActor private final class Wire: NotificationReplyVideoTransport {
        var received: (([AnyHashable: Any]) -> Void)?
        var posts = [[String: Any]]()
        func post(_ fields: [String: Any]) { posts.append(fields) }
        func reply(_ caps: [String]) {
            var response = posts[0]
            response["capabilities"] = caps
            response["protocolVersion"] = 1
            response["state"] = "available"
            received?(response)
        }
    }

    @MainActor func testOldBridgeCannotPauseOrResumeAndLateStatusCannotStart() async {
        for mode in ["old", "new", "late"] {
            let wire = Wire()
            let hold = NotificationReplyVideoHold(transport: wire, requireBoundPlayer: true, schedule: { _, _ in {} })
            let turn = VideoSpeechTurn(hold)
            turn.observe(speaking: true, now: 0)
            if mode == "late" { turn.finish() }
            wire.reply(["replyVideoPauseLeaseV1"] + (mode == "old" ? [] : ["boundReplyVideoV1"]))
            turn.finish()
            let actions = wire.posts.compactMap { $0["action"] as? String }
            XCTAssertEqual(actions, mode == "new" ? ["status","replyHoldAcquire","replyHoldRelease"] : ["status"])
            if mode == "new" {
                XCTAssertEqual(wire.posts[1]["replyLeaseId"] as? String, wire.posts[2]["replyLeaseId"] as? String)
            }
        }
    }

    @MainActor func testCheckboxAndControlDefaultOnAndRememberAnOptOut() async throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
        let key = PauseVideoDuringVoice.preference
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func request(_ op: String, _ args: [String: Any] = [:]) throws -> HControlRequest {
            try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": op, "arguments": args]))
        }
        XCTAssertTrue(model.pauseVideoDuringVoice)
        for value in [false, true] {
            let read = try await control.handle(request("settings.read"))
            let before = try XCTUnwrap(read.result as? [String: Any])
            XCTAssertEqual((before["settings"] as? [String: Any])?[key] as? Bool, !value)
            _ = try await control.handle(request("settings." + key, ["value": value, "revision": try XCTUnwrap(before["revision"] as? String)]))
            XCTAssertEqual(model.pauseVideoDuringVoice, value)
            XCTAssertEqual(UserDefaults.standard.bool(forKey: key), value)
            XCTAssertEqual(GateModel(enableSpotifyControl: false).pauseVideoDuringVoice, value)
            XCTAssertFalse(model.nearbyVoiceDetected)
        }
    }
}
