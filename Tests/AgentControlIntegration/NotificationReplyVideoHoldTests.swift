// Exercise the real Reply video owner with injected IPC/time. No browser, media,
// distributed notifications, microphone or app-control action is used. — GPT-6.1 Sol
import Foundation
import XCTest
@testable import HelloChat

@MainActor final class NotificationReplyVideoHoldTests: XCTestCase {
    private final class Transport: NotificationReplyVideoTransport {
        var received: (([AnyHashable: Any]) -> Void)?
        var sent: [[String: Any]] = []
        func post(_ fields: [String: Any]) { sent.append(fields) }
        func answer(_ fields: [String: Any], index: Int? = nil) {
            let request = sent[index ?? sent.count - 1]
            guard let id = request["requestId"], let action = request["action"] else { XCTFail("Invalid fixture request"); return }
            var reply: [AnyHashable: Any] = ["requestId": id, "action": action, "protocolVersion": 1]
            if let owner = request["replyLeaseId"] { reply["replyLeaseId"] = owner }
            for (key, value) in fields { reply[key] = value }
            received?(reply)
        }
    }
    @MainActor private final class Clock {
        var value = 100_000
        var pending: [UUID: (Int, @MainActor () -> Void)] = [:]
        func schedule(_ seconds: Double, _ action: @escaping @MainActor () -> Void) -> () -> Void {
            let id = UUID(); pending[id] = (value + Int(seconds * 1000), action)
            return { [weak self] in self?.pending[id] = nil }
        }
        func advance(_ seconds: Double) {
            value += Int(seconds * 1000)
            let due = pending.filter { $0.value.0 <= value }.map(\.key)
            for id in due { pending.removeValue(forKey: id)?.1() }
        }
    }
    private func accepted(_ transport: Transport, clock: Clock) {
        transport.answer(["state": "available", "capabilities": [NotificationReplyVideoHold.capability]])
        transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": true,
                          "leaseReleased": false, "leaseExpiresAt": clock.value + 15_000, "paused": true, "confirmed": true])
    }
    func testNamedAcquireRenewAndReleaseRequireBothIdentitiesAndDurableProof() {
        let transport = Transport(), clock = Clock(), owner = UUID()
        let video = NotificationReplyVideoHold(transport: transport, now: { clock.value }, schedule: clock.schedule)
        var shown: [NotificationReplyCoordinator.MediaHold] = [], outcomes: [Bool] = []
        video.acquire(owner) { shown.append($0) }
        XCTAssertEqual(transport.sent.count, 1)
        XCTAssertEqual(transport.sent[0]["action"] as? String, "status")
        accepted(transport, clock: clock)
        XCTAssertEqual(shown.last, .paused)
        video.renew(owner)
        XCTAssertEqual(transport.sent.last?["action"] as? String, "replyHoldRenew")
        transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": true,
                          "leaseExpiresAt": clock.value + 15_000, "confirmed": false])
        XCTAssertEqual(shown.last, NotificationReplyCoordinator.MediaHold.none, "Renewal removes a historical physical-pause claim; ownership alone cannot prove it")
        video.release(owner) { outcomes.append($0) }
        let count = transport.sent.count
        transport.answer(["state": "done", "replyLeaseId": UUID().uuidString,
                          "leaseConfirmed": true, "leaseActive": false, "leaseReleased": true])
        XCTAssertTrue(outcomes.isEmpty, "Another owner cannot acknowledge this cleanup")
        transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": false,
                          "leaseReleased": true, "resumed": false, "confirmed": false])
        XCTAssertEqual(outcomes, [true], "Cleanup need not resume another recording's or manually paused video")
        video.release(owner) { outcomes.append($0) }
        video.renew(owner)
        video.acquire(owner) { shown.append($0) }
        XCTAssertEqual(outcomes, [true, true])
        XCTAssertEqual(transport.sent.count, count, "No replay or second release after completion")
    }
    func testAbsentCapabilityOrEndDuringStatusNeverAttemptsPause() {
        for earlyEnd in [false, true] {
            let transport = Transport(), clock = Clock(), owner = UUID()
            let video = NotificationReplyVideoHold(transport: transport, now: { clock.value }, schedule: clock.schedule)
            var clean: Bool?
            video.acquire(owner) { _ in }
            if earlyEnd { video.release(owner) { clean = $0 } }
            transport.answer(["state": "available", "capabilities": earlyEnd ? [NotificationReplyVideoHold.capability] : []])
            if !earlyEnd { video.release(owner) { clean = $0 } }
            XCTAssertEqual(clean, true)
            XCTAssertEqual(transport.sent.count, 1)
        }
    }
    func testUnknownAcquireCannotClaimCleanFromMalformedOrUnconfirmedRelease() {
        let transport = Transport(), clock = Clock(), owner = UUID()
        let video = NotificationReplyVideoHold(transport: transport, now: { clock.value }, schedule: clock.schedule)
        var clean: Bool?
        video.acquire(owner) { _ in }
        transport.answer(["state": "available", "capabilities": [NotificationReplyVideoHold.capability]])
        clock.advance(5.1)
        video.release(owner) { clean = $0 }
        transport.answer(["state": "done", "leaseConfirmed": NSNumber(value: 1), "leaseActive": false, "leaseReleased": true])
        XCTAssertEqual(clean, false, "A numeric one is not a Boolean acknowledgement")
        let count = transport.sent.count
        video.release(owner) { clean = $0 }
        XCTAssertEqual(clean, false)
        XCTAssertEqual(transport.sent.count, count)
    }
    func testEndCanOvertakeAcquireAndLateReceiptCannotReopenOwner() {
        let transport = Transport(), clock = Clock(), owner = UUID()
        let video = NotificationReplyVideoHold(transport: transport, now: { clock.value }, schedule: clock.schedule)
        var shown: [NotificationReplyCoordinator.MediaHold] = [], clean: Bool?
        video.acquire(owner) { shown.append($0) }
        transport.answer(["state": "available", "capabilities": [NotificationReplyVideoHold.capability]])
        let acquisition = transport.sent.count - 1
        video.release(owner) { clean = $0 }
        transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": false, "leaseReleased": true])
        transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": true,
                          "leaseExpiresAt": clock.value + 15_000, "paused": true, "confirmed": true], index: acquisition)
        XCTAssertEqual(clean, true)
        XCTAssertFalse(shown.contains(.paused))
        XCTAssertEqual(transport.sent.filter { $0["action"] as? String == "replyHoldRelease" }.count, 1)
    }
    func testLostRenewalReceiptKeepsLiveHeartbeatWithoutReacquiring() {
        let transport = Transport(), clock = Clock(), owner = UUID()
        let video = NotificationReplyVideoHold(transport: transport, now: { clock.value }, schedule: clock.schedule)
        video.acquire(owner) { _ in }; accepted(transport, clock: clock)
        video.renew(owner); clock.advance(5.1); video.renew(owner)
        XCTAssertEqual(transport.sent.filter { $0["action"] as? String == "replyHoldAcquire" }.count, 1)
        XCTAssertEqual(transport.sent.filter { $0["action"] as? String == "replyHoldRenew" }.count, 2)
        transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": false, "leaseReleased": true])
        let count = transport.sent.count; video.renew(owner)
        XCTAssertEqual(transport.sent.count, count, "A confirmed closed owner cannot renew or reacquire")
    }
    func testLostAcquireReceiptRenewsOnlyThatOwnerAndCannotReopenAfterEnd() {
        for ending in [false, true] {
            let transport = Transport(), clock = Clock(), owner = UUID()
            let video = NotificationReplyVideoHold(transport: transport, now: { clock.value }, schedule: clock.schedule)
            var shown: [NotificationReplyCoordinator.MediaHold] = [], clean: Bool?
            video.acquire(owner) { shown.append($0) }
            transport.answer(["state": "available", "capabilities": [NotificationReplyVideoHold.capability]])
            video.renew(owner)
            XCTAssertEqual(transport.sent.count, 2, "No renewal while initial acquire is still in flight")
            clock.advance(5.1); video.renew(owner)
            XCTAssertEqual(shown.last, .unconfirmed)
            XCTAssertEqual(transport.sent.last?["action"] as? String, "replyHoldRenew")
            XCTAssertEqual(transport.sent.last?["replyLeaseId"] as? String, owner.uuidString)
            let renewal = transport.sent.count - 1
            if ending {
                video.release(owner) { clean = $0 }
                transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": false, "leaseReleased": true])
                XCTAssertEqual(clean, true)
            }
            transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": true,
                              "leaseExpiresAt": clock.value + 15_000, "confirmed": false], index: renewal)
            if !ending {
                XCTAssertEqual(shown.last, NotificationReplyCoordinator.MediaHold.none, "Renewed ownership alone does not prove physical pause")
                video.renew(owner)
                transport.answer(["state": "done", "leaseConfirmed": true, "leaseActive": false, "leaseReleased": true])
            }
            let count = transport.sent.count; video.renew(owner)
            video.acquire(owner) { shown.append($0) }
            XCTAssertEqual(transport.sent.count, count, "Confirmed closed or Ended owners cannot reopen")
            XCTAssertEqual(transport.sent.filter { $0["action"] as? String == "replyHoldAcquire" }.count, 1)
        }
    }
}
