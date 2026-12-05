// One authenticated next-GUI attachment. The old listener must actually exit
// before the service grants this owner frames; EOF and caller assertions cannot
// substitute for that kernel event. No capture or detector lives here. — Codex
import Foundation
import Darwin

final class WarmSpeechAttachment: @unchecked Sendable {
    let frames: WarmSpeechConnection
    let lifetime: WarmSpeechConnection
    let worker: WarmSpeechPeer.Identity
    let share: Double
    private init(frames: WarmSpeechConnection, lifetime: WarmSpeechConnection, worker: WarmSpeechPeer.Identity, share: Double) {
        self.frames = frames; self.lifetime = lifetime; self.worker = worker; self.share = share
    }
    // Connections close when their last owner releases them. The model RPC may
    // retain both after this construction result leaves scope.
    func disconnect() { lifetime.disconnect(); frames.disconnect() }

    enum Retirement: String { case exited, previousBoot, missing, refused, unconfirmed }
    static func retire(ticket: WarmSpeechTicket) async -> Retirement {
        // Recovery is independent of a cancelled listening/update task. Only
        // the exact signed worker incarnation/transaction can receive Cancel.
        await Task.detached {
            do {
                try ticket.validate()
                guard ticket.bootSession == WarmSpeechTicket.currentBootSession else { return Retirement.previousBoot }
                guard ticket.hasSameEndpointDirectory() else {
                    var info = stat()
                    return lstat(ticket.endpointDirectory.path, &info) != 0 && errno == ENOENT ? .missing : .refused
                }
                let fd = try WarmSpeechSocket.make()
                let owner = WarmSpeechConnection(fd: fd)
                defer { owner.disconnect() }
                let event = try await owner.perform { fd in
                    try deadline(fd, seconds: 5)
                    try WarmSpeechSocket.connect(fd, path: ticket.endpointDirectory.appendingPathComponent("owner").path)
                    let peer = try verifiedWorker(fd, ticket: ticket)
                    let event = ExitEvent(pid: peer.pid)
                    let current = try verifiedWorker(fd, ticket: ticket)
                    guard current.owner == peer.owner else { throw WarmSpeechPeer.Failure.untrusted }
                    try WarmSpeechService.send(.init(kind: .cancel, transaction: ticket.transaction, selection: ticket.selection), to: fd)
                    do {
                        _ = try WarmSpeechService.receive(from: fd)
                        throw WarmSpeechService.Failure.invalidRequest
                    } catch WarmSpeechChannel.Failure.closed {
                        // EOF alone is not exit proof; await the registered
                        // kernel event below. A refused response cannot pass.
                    }
                    return event
                }
                owner.disconnect()
                return await event.value() ? .exited : .unconfirmed
            } catch { return .unconfirmed }
        }.value
    }

    static func attach(ticket: WarmSpeechTicket, selection: WarmSpeechLease.Selection,
                       applicationCodeHash: Data, workerExecutable: URL) async throws -> WarmSpeechAttachment {
        try ticket.validate()
        guard ticket.isFresh(at: ProcessInfo.processInfo.systemUptime), ticket.hasSameEndpointDirectory(),
              ticket.selection == selection, ticket.applicationCodeHash == applicationCodeHash else { throw WarmSpeechService.Failure.invalidRequest }
        let owner = try connect(ticket: ticket, name: "owner")
        var retainedOwner = false
        defer { if !retainedOwner { owner.disconnect() } }
        let (worker, attached) = try await owner.perform { fd in
            let peer = try verify(fd, ticket: ticket, workerExecutable: workerExecutable)
            try WarmSpeechService.send(.init(kind: .attach, transaction: ticket.transaction, selection: selection), to: fd)
            let response = try WarmSpeechService.receive(from: fd)
            guard response.kind == .attached, response.transaction == ticket.transaction, response.selection == selection,
                  let share = response.share, share.isFinite, (0...1).contains(share) else { throw WarmSpeechService.Failure.invalidRequest }
            let current = try verify(fd, ticket: ticket, workerExecutable: workerExecutable)
            guard current.owner == peer.owner else { throw WarmSpeechPeer.Failure.untrusted }
            return (current, share)
        }
        let frames = try connect(ticket: ticket, name: "frames")
        var retainedFrames = false
        defer { if !retainedFrames { frames.disconnect() } }
        try await frames.perform { fd in
            guard try verify(fd, ticket: ticket, workerExecutable: workerExecutable).owner == worker.owner else { throw WarmSpeechPeer.Failure.untrusted }
            try WarmSpeechService.send(.init(kind: .rpc, transaction: ticket.transaction, selection: selection), to: fd)
            let response = try WarmSpeechService.receive(from: fd)
            guard response.kind == .attached, response.transaction == ticket.transaction,
                  ticket.isFresh(at: ProcessInfo.processInfo.systemUptime), ticket.hasSameEndpointDirectory() else { throw WarmSpeechService.Failure.invalidRequest }
            try deadline(fd, seconds: 0) // Inference cancellation belongs to the independent lifetime channel.
        }
        retainedOwner = true; retainedFrames = true
        return WarmSpeechAttachment(frames: frames, lifetime: owner, worker: worker, share: attached)
    }

    private static func connect(ticket: WarmSpeechTicket, name: String) throws -> WarmSpeechConnection {
        guard ticket.hasSameEndpointDirectory() else { throw WarmSpeechService.Failure.invalidRequest }
        let fd = try WarmSpeechSocket.make()
        do {
            try WarmSpeechSocket.connect(fd, path: ticket.endpointDirectory.appendingPathComponent(name).path)
            let remaining = ticket.expires - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw WarmSpeechService.Failure.expired }
            try deadline(fd, seconds: remaining)
            return WarmSpeechConnection(fd: fd)
        } catch { close(fd); throw error }
    }
    private static func verify(_ fd: Int32, ticket: WarmSpeechTicket, workerExecutable: URL) throws -> WarmSpeechPeer.Identity {
        let peer = try verifiedWorker(fd, ticket: ticket)
        var expected = stat(), actual = stat()
        guard lstat(workerExecutable.path, &expected) == 0, expected.st_mode & S_IFMT == S_IFREG,
              lstat(peer.executable.path, &actual) == 0, actual.st_mode & S_IFMT == S_IFREG,
              expected.st_dev == actual.st_dev, expected.st_ino == actual.st_ino else { throw WarmSpeechPeer.Failure.untrusted }
        return peer
    }
    private static func verifiedWorker(_ fd: Int32, ticket: WarmSpeechTicket) throws -> WarmSpeechPeer.Identity {
        // A well-formed private file is not a signing authority. Derive trust
        // from THIS running app's designated identity before comparing the
        // receipt's exact hash/incarnation. Never signal a foreign signer.
        // Found and fixed during integration by Codex.
        let peer = try WarmSpeechPeer.verified(fd, requirement: WarmSpeechBundle.ownRequirement())
        guard peer.owner == ticket.worker, peer.codeHash == ticket.workerCodeHash else { throw WarmSpeechPeer.Failure.untrusted }
        return peer
    }
    private static func deadline(_ fd: Int32, seconds: Double) throws {
        var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else { throw WarmSpeechChannel.Failure.system(errno) }
    }

    // One native exit observation with a finite recovery deadline. Success is
    // event-driven immediately; the timeout adds no settling delay or idle poll.
    // An unconfirmed cleanup preserves the receipt for its installer owner.
    private final class ExitEvent: @unchecked Sendable {
        private let source: DispatchSourceProcess
        private let timeout: DispatchSourceTimer
        private let lock = NSLock()
        private var result: Bool?
        private var waiter: CheckedContinuation<Bool, Never>?
        init(pid: Int32) {
            source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
            timeout = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            source.setEventHandler { [weak self] in self?.complete(true) }
            timeout.setEventHandler { [weak self] in self?.complete(false) }
            timeout.schedule(deadline: .now() + 5)
            source.resume(); timeout.resume()
        }
        deinit { source.cancel(); timeout.cancel() }
        func value() async -> Bool {
            await withCheckedContinuation { continuation in
                lock.lock()
                if let result { lock.unlock(); continuation.resume(returning: result) }
                else { waiter = continuation; lock.unlock() }
            }
        }
        private func complete(_ success: Bool) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = success
            let waiter = waiter; self.waiter = nil
            lock.unlock()
            source.cancel(); timeout.cancel()
            waiter?.resume(returning: success)
        }
    }
}
