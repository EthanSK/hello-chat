// A confirmed Reply holds its own Agent Flow browser-video share. The existing
// notification owner heartbeat renews it; no microphone, media key or poller is added. — GPT-6.1 Sol
import AppKit
import CoreFoundation
import Foundation

@MainActor protocol NotificationReplyVideoHolding: AnyObject {
    func acquire(_ owner: UUID, changed: @escaping (NotificationReplyCoordinator.MediaHold) -> Void)
    func renew(_ owner: UUID)
    func release(_ owner: UUID, completion: @escaping (Bool) -> Void)
}

@MainActor protocol NotificationReplyVideoTransport: AnyObject {
    var received: (([AnyHashable: Any]) -> Void)? { get set }
    func post(_ fields: [String: Any])
}

// Same channels as the existing VideoBridge, with independent request/owner IDs.
// This observer receives only bridge receipts, never recognition audio. — GPT-6.1 Sol
@MainActor final class DistributedReplyVideoTransport: NotificationReplyVideoTransport {
    var received: (([AnyHashable: Any]) -> Void)?
    private var observer: NSObjectProtocol?
    init() {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: DistributedVideoBridgeTransport.reply, object: nil, queue: .main) { [weak self] notification in
                guard let fields = notification.userInfo else { return }
                Task { @MainActor [weak self] in self?.received?(fields) }
            }
    }
    deinit { if let observer { DistributedNotificationCenter.default().removeObserver(observer) } }
    func post(_ fields: [String: Any]) {
        DistributedNotificationCenter.default().postNotificationName(DistributedVideoBridgeTransport.request,
            object: nil, userInfo: fields, deliverImmediately: true)
    }
}

// Named leases use Agent Flow Bridge's existing serialized recording ownership.
// A posted command or a playback result alone never proves cleanup. — GPT-6.1 Sol
@MainActor final class NotificationReplyVideoHold: NotificationReplyVideoHolding {
    static let capability = "replyVideoPauseLeaseV1"
    typealias Scheduler = VideoBridge.Scheduler
    private enum Action: String { case status, acquire = "replyHoldAcquire", renew = "replyHoldRenew", release = "replyHoldRelease" }
    private final class Hold {
        let changed: (NotificationReplyCoordinator.MediaHold) -> Void
        var attempted = false, ending = false, renewalPending = false
        var acquirePending = false, closed = false
        var expiry: Int?
        var waiters: [(Bool) -> Void] = []
        init(changed: @escaping (NotificationReplyCoordinator.MediaHold) -> Void) { self.changed = changed }
    }
    private struct Pending {
        let owner: UUID, action: Action
        let completed: ([AnyHashable: Any]?) -> Void
        var cancel: () -> Void = {}
    }
    private let requireBoundPlayer: Bool
    private let transport: NotificationReplyVideoTransport
    private let now: () -> Int
    private let schedule: Scheduler
    private var holds: [UUID: Hold] = [:]
    private var pending: [UUID: Pending] = [:]
    private var finished: [UUID: Bool] = [:]
    private var finishedOrder: [UUID] = []

    init(transport: NotificationReplyVideoTransport? = nil,
         requireBoundPlayer: Bool = false,
         now: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) },
         schedule: @escaping Scheduler = VideoBridge.mainScheduler) {
        let transport = transport ?? DistributedReplyVideoTransport()
        self.requireBoundPlayer = requireBoundPlayer
        self.transport = transport; self.now = now; self.schedule = schedule
        transport.received = { [weak self] in self?.receive($0) }
    }
    func acquire(_ owner: UUID, changed: @escaping (NotificationReplyCoordinator.MediaHold) -> Void) {
        guard holds[owner] == nil, finished[owner] == nil else { return }
        let hold = Hold(changed: changed); holds[owner] = hold
        request(.status, owner: owner, timeout: VideoBridge.statusTimeout) { [weak self, weak hold] receipt in
            guard let self, let hold, self.holds[owner] === hold, !hold.ending else { return }
            guard let receipt, receipt["state"] as? String == "available",
                  let capabilities = receipt["capabilities"] as? [String], capabilities.contains(Self.capability),
                  !self.requireBoundPlayer || capabilities.contains("boundReplyVideoV1") else {
                // No acquire was sent: an older or absent bridge cannot break an ordinary reply.
                hold.changed(.none); return
            }
            hold.attempted = true; hold.acquirePending = true
            Diagnostics.shared.record("notification.reply.video_acquire", info: ["owner": owner.uuidString])
            self.request(.acquire, owner: owner, timeout: VideoBridge.commandTimeout) { [weak self, weak hold] receipt in
                guard let self, let hold, self.holds[owner] === hold, !hold.ending else { return }
                hold.acquirePending = false
                self.applyLease(receipt, to: hold)
            }
        }
    }
    func renew(_ owner: UUID) {
        // A lost acquire receipt is uncertain ownership, not absence. The SAME owner
        // heartbeat may renew after that attempt resolves; it never reacquires. — GPT-6.1 Sol
        guard let hold = holds[owner], hold.attempted, !hold.acquirePending, !hold.closed,
              !hold.ending, !hold.renewalPending else { return }
        if let expiry = hold.expiry, expiry <= now() { hold.changed(.unconfirmed) }
        hold.renewalPending = true
        request(.renew, owner: owner, timeout: VideoBridge.commandTimeout) { [weak self, weak hold] receipt in
            guard let self, let hold, self.holds[owner] === hold else { return }
            hold.renewalPending = false
            guard !hold.ending else { return }
            self.applyLease(receipt, to: hold, renewing: true)
        }
    }
    func release(_ owner: UUID, completion: @escaping (Bool) -> Void) {
        if let outcome = finished[owner] { completion(outcome); return }
        guard let hold = holds[owner] else { completion(false); return }
        hold.waiters.append(completion)
        guard !hold.ending else { return }
        hold.ending = true
        if !hold.attempted { finish(owner, hold: hold, clean: true); return }
        // Release may overtake acquire. The bridge tombstones this exact UUID,
        // so a delayed acquire cannot pause after a confirmed End. — GPT-6.1 Sol
        request(.release, owner: owner, timeout: VideoBridge.commandTimeout) { [weak self, weak hold] receipt in
            guard let self, let hold, self.holds[owner] === hold else { return }
            let clean = receipt.map {
                $0["state"] as? String == "done" && Self.boolean($0["leaseConfirmed"]) == true &&
                Self.boolean($0["leaseReleased"]) == true && Self.boolean($0["leaseActive"]) == false
            } ?? false
            self.finish(owner, hold: hold, clean: clean)
        }
    }
    private func applyLease(_ receipt: [AnyHashable: Any]?, to hold: Hold, renewing: Bool = false) {
        guard let receipt, receipt["state"] as? String == "done",
              Self.boolean(receipt["leaseConfirmed"]) == true, Self.boolean(receipt["leaseActive"]) == true,
              Self.boolean(receipt["leaseReleased"]) != true,
              let expiry = Self.integer(receipt["leaseExpiresAt"]), expiry > now(), expiry <= now() + 16_000 else {
            // A lost renewal receipt cannot revoke a previously confirmed owner.
            // Keep renewing from the same live app heartbeat; never acquire again. — GPT-6.1 Sol
            if let receipt, Self.boolean(receipt["leaseConfirmed"]) == true,
               Self.boolean(receipt["leaseActive"]) == false { hold.closed = true; hold.expiry = nil }
            hold.changed(.unconfirmed); return
        }
        hold.expiry = expiry
        // Lease ownership and physical playback are separate facts, including manual takeover.
        if Self.boolean(receipt["confirmed"]) == true, let paused = Self.boolean(receipt["paused"]) {
            hold.changed(paused ? .paused : .none)
        } else if renewing || receipt["reason"] as? String == "playback-control-relinquished" {
            // Renewal confirms the share, not current playback. Drop the historical
            // paused label rather than claiming it survived a manual change. — GPT-6.1 Sol
            hold.changed(.none)
        } else { hold.changed(.unconfirmed) }
    }
    private func finish(_ owner: UUID, hold: Hold, clean: Bool) {
        Diagnostics.shared.record("notification.reply.video_release", info: ["owner": owner.uuidString, "confirmed": String(clean), "attempted": String(hold.attempted)])
        holds[owner] = nil; finished[owner] = clean; finishedOrder.append(owner)
        while finishedOrder.count > 96 { finished.removeValue(forKey: finishedOrder.removeFirst()) }
        for id in Array(pending.keys) where pending[id]?.owner == owner { pending.removeValue(forKey: id)?.cancel() }
        let waiters = hold.waiters; hold.waiters.removeAll()
        for waiter in waiters { waiter(clean) }
    }
    private func request(_ action: Action, owner: UUID, timeout: Double,
                         completed: @escaping ([AnyHashable: Any]?) -> Void) {
        let id = UUID()
        pending[id] = Pending(owner: owner, action: action, completed: completed)
        let cancel = schedule(timeout) { [weak self] in self?.complete(id, receipt: nil) }
        if pending[id] != nil { pending[id]?.cancel = cancel } else { cancel() }
        var fields: [String: Any] = ["requestId": id.uuidString, "action": action.rawValue, "issuedAt": now()]
        if action != .status { fields["replyLeaseId"] = owner.uuidString }
        transport.post(fields)
    }
    private func receive(_ receipt: [AnyHashable: Any]) {
        guard let raw = receipt["requestId"] as? String, let id = UUID(uuidString: raw), let request = pending[id],
              receipt["action"] as? String == request.action.rawValue, Self.integer(receipt["protocolVersion"]) == 1 else { return }
        if request.action != .status {
            guard let rawOwner = receipt["replyLeaseId"] as? String, UUID(uuidString: rawOwner) == request.owner else { return }
        }
        complete(id, receipt: receipt)
    }
    private func complete(_ id: UUID, receipt: [AnyHashable: Any]?) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.cancel(); request.completed(receipt)
    }
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
              (0...1e14).contains(number.doubleValue) else { return nil }
        return number.intValue
    }
    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
