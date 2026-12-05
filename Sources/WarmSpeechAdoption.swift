/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechAdoption.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Warm-handoff coordinator: authenticated native peers and kernel exit
// events own adoption. No microphone, command dispatch, polling or model lives
// here. — GPT-6.1 Sol
import Foundation
import Darwin

final class WarmSpeechAdoption: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.ethansk.HeyChat.warm-ownership", qos: .utility)
    private var lease: WarmSpeechLease
    private let previous: WarmSpeechLease.Owner
    private var previousExited = false
    private var source: DispatchSourceProcess?
    private var notifiedClosed = false
    private let onPreviousExit: () -> Void
    private let onClosed: () -> Void

    init(selection: WarmSpeechLease.Selection, previous: WarmSpeechPeer.Identity,
         onPreviousExit: @escaping () -> Void = {}, onClosed: @escaping () -> Void = {}) {
        self.lease = WarmSpeechLease(selection: selection)
        self.previous = previous.owner
        self.onPreviousExit = onPreviousExit
        self.onClosed = onClosed
        // Register while the authenticated old peer is still connected. A kernel
        // exit event, not EOF or a caller's claimed Boolean, permits adoption.
        let observer = DispatchSource.makeProcessSource(identifier: previous.pid, eventMask: .exit, queue: queue)
        observer.setEventHandler { [weak self] in self?.previousDidExit(previous.owner) }
        source = observer
        observer.resume()
    }
    deinit { source?.cancel() }

    var hasPreviousExited: Bool {
        lock.lock(); defer { lock.unlock() }
        return previousExited
    }

    func prepared(_ selection: WarmSpeechLease.Selection) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return lease.prepared(selection)
    }

    func reserve(_ reservation: WarmSpeechLease.Reservation, from peer: WarmSpeechPeer.Identity, at now: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard peer.owner == previous, !previousExited else { return false }
        return lease.reserve(reservation, at: now)
    }

    func attach(_ peer: WarmSpeechPeer.Identity, transaction: UUID, selection: WarmSpeechLease.Selection, at now: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let hash = peer.codeHash.map { String(format: "%02x", $0) }.joined()
        guard lease.attach(peer.owner, transaction: transaction, executableHash: hash,
                           selection: selection, previousOwnerExited: previousExited, at: now) else { return false }
        source?.cancel()
        // Once attached, only this new process incarnation owns frames and EOF.
        let observer = DispatchSource.makeProcessSource(identifier: peer.pid, eventMask: .exit, queue: queue)
        observer.setEventHandler { [weak self] in self?.disconnected(peer) }
        source = observer
        observer.resume()
        return true
    }

    func allowsFrames(from peer: WarmSpeechPeer.Identity) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return lease.allowsFrames(from: peer.owner)
    }

    func disconnected(_ peer: WarmSpeechPeer.Identity) {
        lock.lock()
        lease.ownerExited(peer.owner)
        let notify = takeCloseNotification()
        lock.unlock()
        if notify { onClosed() }
    }

    func expire(at now: Double) {
        lock.lock()
        lease.expire(at: now)
        let notify = takeCloseNotification()
        lock.unlock()
        if notify { onClosed() }
    }

    func expirePreparation(at now: Double, deadline: Double) {
        lock.lock()
        lease.expirePreparation(at: now, deadline: deadline)
        let notify = takeCloseNotification()
        lock.unlock()
        if notify { onClosed() }
    }

    func cancel() {
        lock.lock()
        lease.cancel()
        let notify = takeCloseNotification()
        lock.unlock()
        if notify { onClosed() }
    }

    private func previousDidExit(_ owner: WarmSpeechLease.Owner) {
        lock.lock()
        guard owner == previous, !previousExited else { lock.unlock(); return }
        previousExited = true
        // If its creator died before reserving a replacement, this worker has
        // nobody to adopt it. A reserved handoff alone survives the old exit.
        if case .reserved = lease.state { } else { lease.cancel() }
        let notify = takeCloseNotification()
        lock.unlock()
        onPreviousExit()
        if notify { onClosed() }
    }
    // Called with the lock held; cleanup runs outside it so a server can safely
    // close its descriptor/actor without re-entering the ownership lock.
    private func takeCloseNotification() -> Bool {
        guard lease.state == .closed, !notifiedClosed else { return false }
        notifiedClosed = true
        source?.cancel()
        return true
    }
}
