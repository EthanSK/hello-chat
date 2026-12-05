/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechService.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Prepared-model server lifetime, composed with the actual kernel-peer
// adoption boundary. The caller supplies model preparation and the existing RPC
// server. This file opens no microphone and dispatches no command. — GPT-6.1 Sol
import Foundation
import Darwin
import Security

final class WarmSpeechService: @unchecked Sendable {
    struct Message: Codable {
        enum Kind: String, Codable { case ready, reserve, reserved, attach, attached, rpc, refused, cancel }
        let version: Int
        let kind: Kind
        var transaction: UUID?
        var selection: WarmSpeechLease.Selection?
        var expires: Double?
        var share: Double?
        init(kind: Kind, transaction: UUID? = nil, selection: WarmSpeechLease.Selection? = nil,
             expires: Double? = nil, share: Double? = nil, version: Int = WarmSpeechProtocol.version) {
            self.version = version; self.kind = kind; self.transaction = transaction
            self.selection = selection; self.expires = expires; self.share = share
        }
    }
    enum Failure: Error { case invalidRequest, previousOwner, expired, closed }
    private let selection: WarmSpeechLease.Selection
    private let bootstrap: Int32
    private let previousRequirement: SecRequirement
    private let replacementRequirement: SecRequirement
    private let replacementHash: String
    private let root: URL
    private let preparationExpires: Double
    private let lock = NSLock()
    private let controlQueue = DispatchQueue(label: "com.ethansk.HeyChat.warm-control", qos: .utility)
    private var descriptors: Set<Int32> = []
    private var sockets: [(URL, dev_t, ino_t)] = []
    private var ended = false
    private var expiry: DispatchSourceTimer?
    private var adoption: WarmSpeechAdoption?
    private let previousExit = DispatchSemaphore(value: 0)
    private let retire: @Sendable () -> Never
    var controlPath: String { root.appendingPathComponent("owner").path }
    var rpcPath: String { root.appendingPathComponent("frames").path }

    init(selection: WarmSpeechLease.Selection, bootstrap: Int32, root: URL,
         preparationExpires: Double,
         previousRequirement: SecRequirement, replacementRequirement: SecRequirement,
         replacementHash: String, retire: @escaping @Sendable () -> Never) {
        self.selection = selection; self.bootstrap = bootstrap; self.root = root
        self.preparationExpires = preparationExpires
        self.previousRequirement = previousRequirement
        self.replacementRequirement = replacementRequirement; self.replacementHash = replacementHash
        self.retire = retire
        descriptors.insert(bootstrap)
    }
    deinit {
        stop()
        for fd in descriptors { close(fd) }
    }

    // The control connection remains a dedicated lifetime channel after adoption.
    // Its EOF retires the worker even if a model actor is stuck in inference; no
    // second capture, permanent polling or process-tree kill is needed. — GPT-6.1 Sol
    func run(prepare: @Sendable () async throws -> Double,
             serve: @Sendable (Int32) async throws -> Void) async throws {
        defer { stop() }
        do { try await runOwned(prepare: prepare, serve: serve) }
        catch {
            // Native retirement shuts down blocked IO. That expected completion
            // must not race into an unhandled worker error or crash report.
            // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            guard isStopped else { throw error }
        }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return ended
    }

    private func runOwned(prepare: @Sendable () async throws -> Double,
                          serve: @Sendable (Int32) async throws -> Void) async throws {
        try validateDirectory()
        let started = ProcessInfo.processInfo.systemUptime
        guard preparationExpires.isFinite, preparationExpires > started, preparationExpires <= started + 600 else { throw Failure.expired }
        let previous = try WarmSpeechPeer.verified(bootstrap, requirement: previousRequirement)
        let ownerListener = try listener(path: controlPath)
        let rpcListener = try listener(path: rpcPath)
        let adoption = WarmSpeechAdoption(selection: selection, previous: previous,
                                         onPreviousExit: { [weak self] in self?.previousExit.signal() },
                                         onClosed: { [weak self] in self?.stop(); self?.retire() })
        self.adoption = adoption
        let preparationDeadline = preparationExpires
        armExpiry(preparationDeadline) {
            adoption.expirePreparation(at: ProcessInfo.processInfo.systemUptime, deadline: preparationDeadline)
        }
        let proposal = PendingReservation()
        // The old app can cancel preparation without closing itself. Start the
        // native control reader before awaiting Core ML, so a stuck model does
        // not hide that cancellation. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        controlQueue.async { [self] in
            do {
                let request = try Self.receive(from: bootstrap)
                guard request.kind != .cancel else { adoption.cancel(); throw Failure.closed }
                proposal.complete(.success(request))
            } catch {
                adoption.cancel()
                proposal.complete(.failure(error))
            }
        }
        let share = try await prepare()
        guard adoption.prepared(selection) else { throw Failure.closed }
        try Self.send(.init(kind: .ready, selection: selection, share: share), to: bootstrap)
        let reservation: Message
        do { reservation = try await proposal.value() }
        catch WarmSpeechChannel.Failure.closed {
            // Before a reservation there is no replacement owner. Creator EOF
            // cancels immediately, independently of when its kernel exit arrives.
            // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            adoption.cancel()
            return
        }
        guard reservation.kind == .reserve, let transaction = reservation.transaction,
              reservation.selection == selection, let deadline = reservation.expires else { throw Failure.invalidRequest }
        let now = ProcessInfo.processInfo.systemUptime
        // A reservation is a bounded recovery lease, never an added settling wait.
        // The caller must finish its real swap before this existing deadline.
        guard deadline.isFinite, deadline > now, deadline <= now + 600 else { throw Failure.expired }
        guard adoption.reserve(.init(transaction: transaction, expectedExecutableHash: replacementHash, expires: deadline),
                               from: previous, at: now) else { throw Failure.previousOwner }
        armExpiry(deadline) { adoption.expire(at: ProcessInfo.processInfo.systemUptime) }
        try Self.send(.init(kind: .reserved, transaction: transaction, selection: selection), to: bootstrap)
        // Closing the old control socket alone is not an ownership handoff. The
        // already registered native exit event must establish old-process exit.
        controlQueue.async { [weak self] in
            guard let self else { return }
            defer { self.release(self.bootstrap) }
            if let message = try? Self.receive(from: self.bootstrap), message.kind == .cancel { adoption.cancel() }
        }
        let owner = try await blocking {
            while true {
                let fd = try self.acceptOwned(ownerListener)
                do {
                    // A restored old app may retire its exact failed update,
                    // while only the reserved new code can acquire frames.
                    // The private transaction and kernel owner still apply.
                    let peer = try WarmSpeechPeer.verified(fd, requirement: self.previousRequirement)
                    let request = try Self.receive(from: fd)
                    guard request.transaction == transaction, request.selection == self.selection,
                          request.kind == .attach || request.kind == .cancel else { throw Failure.invalidRequest }
                    guard request.kind == .cancel || peer.owner != previous.owner else { throw Failure.invalidRequest }
                    // A legitimate new GUI may arrive before the kernel-exit
                    // callback has run. Wait for that exact event within the
                    // reservation, never infer exit from a caller or old EOF.
                    // Signed exact-transaction cancellation grants no frames
                    // and must still work before the old creator quits. Found
                    // and fixed during integration by Codex.
                    if request.kind == .attach, peer.owner != previous.owner && !adoption.hasPreviousExited {
                        guard self.previousExit.wait(timeout: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime)) == .success
                        else { throw Failure.expired }
                    }
                    if request.kind == .cancel { adoption.cancel(); throw Failure.closed }
                    guard adoption.attach(peer, transaction: transaction, selection: self.selection,
                                          at: ProcessInfo.processInfo.systemUptime) else { throw Failure.invalidRequest }
                    try Self.send(.init(kind: .attached, transaction: transaction, selection: self.selection, share: share), to: fd)
                    return (fd, peer)
                } catch {
                    try? Self.send(.init(kind: .refused), to: fd)
                    self.release(fd)
                }
            }
        }
        releaseListener(ownerListener, path: controlPath)
        cancelExpiry()
        controlQueue.async { [weak self] in
            guard let self else { return }
            // Any completion or EOF on this owned, otherwise quiet channel ends
            // the lifetime. RPC traffic runs separately on the next connection.
            _ = try? Self.receive(from: owner.0)
            self.adoption?.disconnected(owner.1)
        }
        let frames = try await blocking {
            while true {
                let fd = try self.acceptOwned(rpcListener)
                do {
                    let peer = try WarmSpeechPeer.verified(fd, requirement: self.replacementRequirement)
                    let request = try Self.receive(from: fd)
                    guard peer.owner == owner.1.owner, adoption.allowsFrames(from: peer),
                          request.kind == .rpc, request.transaction == transaction,
                          request.selection == self.selection else { throw Failure.invalidRequest }
                    try Self.send(.init(kind: .attached, transaction: transaction), to: fd)
                    return fd
                } catch {
                    try? Self.send(.init(kind: .refused), to: fd)
                    self.release(fd)
                }
            }
        }
        releaseListener(rpcListener, path: rpcPath)
        try await serve(frames)
        adoption.disconnected(owner.1)
    }

    private func stop() {
        lock.lock()
        guard !ended else { lock.unlock(); return }
        ended = true
        let owned = descriptors
        let paths = sockets; sockets.removeAll()
        let timer = expiry; expiry = nil
        lock.unlock()
        timer?.cancel()
        previousExit.signal()
        for fd in owned { shutdown(fd, SHUT_RDWR) }
        // Blocked readers still own their descriptors. Shutdown wakes them; the
        // service retains the numbers until its queues finish instead of closing
        // them under a read and risking descriptor reuse. — GPT-6.1 Sol
        for (url, device, inode) in paths {
            var current = stat()
            if lstat(url.path, &current) == 0, current.st_dev == device, current.st_ino == inode,
               current.st_uid == geteuid(), (current.st_mode & S_IFMT) == S_IFSOCK { unlink(url.path) }
        }
        // A production worker exits itself through retire after ownership loss.
        // Finite fixtures release these descriptors when all readers drop self.
    }

    private func validateDirectory() throws {
        var info = stat()
        guard lstat(root.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw Failure.invalidRequest }
    }
    private func listener(path: String) throws -> Int32 {
        let fd = try WarmSpeechSocket.make()
        try retain(fd)
        try WarmSpeechSocket.bind(fd, path: path)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFSOCK else { throw Failure.invalidRequest }
        lock.lock(); sockets.append((URL(fileURLWithPath: path), info.st_dev, info.st_ino)); lock.unlock()
        return fd
    }
    private func acceptOwned(_ listener: Int32) throws -> Int32 {
        var fd: Int32
        repeat { fd = Darwin.accept(listener, nil, nil) } while fd < 0 && errno == EINTR
        guard fd >= 0 else { throw WarmSpeechChannel.Failure.system(errno) }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { let error = errno; close(fd); throw WarmSpeechChannel.Failure.system(error) }
        try retain(fd)
        return fd
    }
    private func retain(_ fd: Int32) throws {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { close(fd); throw Failure.closed }
        descriptors.insert(fd)
    }
    private func release(_ fd: Int32) {
        lock.lock(); let owned = descriptors.remove(fd) != nil; lock.unlock()
        if owned { shutdown(fd, SHUT_RDWR); close(fd) }
    }
    private func releaseListener(_ fd: Int32, path: String) {
        release(fd)
        lock.lock()
        let owned = sockets.filter { $0.0.path == path }
        sockets.removeAll { $0.0.path == path }
        lock.unlock()
        for (url, device, inode) in owned {
            var current = stat()
            if lstat(url.path, &current) == 0, current.st_dev == device, current.st_ino == inode,
               current.st_uid == geteuid(), current.st_mode & S_IFMT == S_IFSOCK { unlink(url.path) }
        }
    }
    private func armExpiry(_ deadline: Double, perform: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime))
        timer.setEventHandler(handler: perform)
        lock.lock()
        let previous = expiry
        if !ended { expiry = timer }
        let alreadyEnded = ended
        lock.unlock()
        previous?.cancel()
        timer.resume()
        if alreadyEnded { timer.cancel() }
    }
    private func cancelExpiry() {
        lock.lock(); let timer = expiry; expiry = nil; lock.unlock()
        timer?.cancel()
    }
    private func blocking<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do { continuation.resume(returning: try operation()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    static func send(_ message: Message, to fd: Int32) throws { try WarmSpeechChannel.send(JSONEncoder().encode(message), to: fd) }
    static func receive(from fd: Int32) throws -> Message {
        let message = try JSONDecoder().decode(Message.self, from: WarmSpeechChannel.receive(from: fd))
        guard message.version == WarmSpeechProtocol.version else { throw Failure.invalidRequest }
        return message
    }

    // One result from the already running native control reader, with no polling
    // or asynchronous model work on that reader's queue. — GPT-6.1 Sol
    private final class PendingReservation: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<Message, Error>?
        private var waiter: CheckedContinuation<Message, Error>?
        func complete(_ result: Result<Message, Error>) {
            lock.lock()
            guard self.result == nil else { lock.unlock(); return }
            self.result = result
            let waiter = self.waiter; self.waiter = nil
            lock.unlock()
            waiter?.resume(with: result)
        }
        func value() async throws -> Message {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result { lock.unlock(); continuation.resume(with: result) }
                else { waiter = continuation; lock.unlock() }
            }
        }
    }
}
