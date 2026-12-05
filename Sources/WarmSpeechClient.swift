// Explicit-update preparation. The old app keeps its normal listener; this
// client launches only a verified, no-capture helper and never loads a model in
// the GUI. Ordinary listening starts do not construct this object. — Codex
import Foundation
import Security
import Darwin

actor WarmSpeechPrepared {
    enum Failure: Error { case workerPID, workerPath, changedCandidate, reserving }
    let candidate: WarmSpeechBundle.Identity
    let helper: WarmSpeechBundle.WorkerIdentity
    let selection: WarmSpeechLease.Selection
    let transaction: UUID
    let worker: WarmSpeechPeer.Identity
    let share: Double
    private let pending: Preparation
    private var reserved: WarmSpeechTicket?
    private var reserving = false
    private var reservationAttempt: WarmSpeechTicket?
    private var cancelled = false
    private var cancellation: Task<Bool, Never>?

    private init(candidate: WarmSpeechBundle.Identity, helper: WarmSpeechBundle.WorkerIdentity,
                 selection: WarmSpeechLease.Selection, transaction: UUID,
                 worker: WarmSpeechPeer.Identity, share: Double, pending: Preparation) {
        self.candidate = candidate; self.helper = helper; self.selection = selection; self.transaction = transaction
        self.worker = worker; self.share = share; self.pending = pending
    }

    static func prepare(bundle: URL, model: String, transaction: UUID, minimumBuild: Int64 = 0,
                        permit: @escaping @Sendable () throws -> Void = {},
                        onExit: @escaping @Sendable () -> Void = {}) async throws -> WarmSpeechPrepared {
        let pending = Preparation(onExit: onExit)
        do {
            return try await withTaskCancellationHandler {
                let setup = try await native {
                    try Task.checkCancellation()
                    let trust = try WarmSpeechBundle.ownRequirement()
                    let candidate = try WarmSpeechBundle.inspect(bundle, requirement: trust, identifier: "com.ethansk.HeyChat")
                    guard candidate.build > minimumBuild else { throw WarmSpeechService.Failure.invalidRequest }
                    let helper = try candidate.worker(requirement: trust), selection = try candidate.selection(model: model)
                    try permit()
                    try pending.launch(helper: helper)
                    return (candidate, helper, selection)
                }
                guard let incoming = pending.incoming else { throw WarmSpeechService.Failure.closed }
                let fd = try await incoming.value()
                let connection = WarmSpeechConnection(fd: fd)
                try pending.connected(connection)
                let (peer, ready) = try await connection.perform { fd in
                    let peer = try WarmSpeechPeer.verified(fd, requirement: WarmSpeechPeer.codeRequirement(hash: setup.1.codeHash))
                    guard peer.pid == pending.process.processIdentifier else { throw Failure.workerPID }
                    // Security returns /private/tmp while Foundation can resolve
                    // the same candidate to /tmp. Compare the pinned real file,
                    // after native code-hash/PID authentication, not URL spelling.
                    // Found and fixed in the signed fixture by Codex.
                    guard setup.1.matchesExecutable(peer.executable) else { throw Failure.workerPath }
                    guard setup.0.stillAtSameExecutable(), setup.1.stillAtSameExecutable() else { throw Failure.changedCandidate }
                    try pending.authenticated()
                    let request = WarmSpeechPreparation(selection: setup.2, applicationCodeHash: setup.0.codeHash,
                                                        expires: ProcessInfo.processInfo.systemUptime + 600)
                    try WarmSpeechChannel.send(JSONEncoder().encode(request), to: fd)
                    return (peer, try WarmSpeechService.receive(from: fd))
                }
                try Task.checkCancellation()
                guard ready.kind == .ready, ready.selection == setup.2,
                      let share = ready.share, share.isFinite, (0...1).contains(share) else { throw WarmSpeechService.Failure.invalidRequest }
                pending.removeBootstrap()
                return WarmSpeechPrepared(candidate: setup.0, helper: setup.1, selection: setup.2,
                    transaction: transaction, worker: peer, share: share, pending: pending)
            } onCancel: { pending.cancelPreparation() }
        } catch {
            pending.cancelPreparation()
            await nativeWait(pending.process)
            pending.removeBootstrap(); pending.removeEmptyRoot()
            throw error
        }
    }

    // Arm only at the app/installer's fresh safe boundary. Preparing alone never
    // reserves a replacement or stops commands. One transaction is idempotent.
    func reserve() async throws -> WarmSpeechTicket {
        guard !cancelled, let connection = pending.connection,
              candidate.stillAtSameExecutable(), helper.stillAtSameExecutable() else { throw WarmSpeechService.Failure.closed }
        if let reserved { return reserved }
        guard !reserving else { throw Failure.reserving }
        reserving = true
        defer { reserving = false }
        let now = ProcessInfo.processInfo.systemUptime, expires = now + 600
        guard let root = pending.root, let identity = pending.rootIdentity else { throw WarmSpeechService.Failure.closed }
        let ticket = WarmSpeechTicket(transaction: transaction, applicationCodeHash: candidate.codeHash,
            workerCodeHash: helper.codeHash, worker: worker.owner, selection: selection,
            endpointDirectory: root, directoryIdentity: identity, created: now, expires: expires)
        try ticket.validate()
        reservationAttempt = ticket // Retain the real request even if its reply is lost.
        let response = try await connection.perform { fd in
            try WarmSpeechService.send(.init(kind: .reserve, transaction: self.transaction,
                selection: self.selection, expires: expires), to: fd)
            return try WarmSpeechService.receive(from: fd)
        }
        guard !cancelled, response.kind == .reserved, response.transaction == transaction,
              response.selection == selection else { throw WarmSpeechService.Failure.closed }
        reserved = ticket
        return ticket
    }

    @discardableResult func cancel() async -> Bool {
        if let cancellation { return await cancellation.value }
        cancelled = true
        // Concurrent cleanup callers must all wait for the SAME real exit,
        // rather than one returning while another still owns a live helper.
        // Found and fixed during integration by Codex.
        let cleanup = Task { await retireOwned() }
        cancellation = cleanup
        let retired = await cleanup.value
        if !retired { cancellation = nil }
        return retired
    }
    private func retireOwned() async -> Bool {
        // This cleanup must still run when its initiating update task was
        // cancelled. The native reader handles it independently of Core ML.
        if let reservationAttempt {
            // A reservation can have committed just before its bootstrap reply
            // was lost. EOF then preserves it for adoption, so retire that exact
            // transaction through the independently authenticated owner socket.
            // This never grants the old process frame ownership. — Codex
            // Sending then closing can erase LOCAL_PEERTOKEN before the receiver
            // authenticates it. Mini qualification exposed a full lease-length
            // stall; the deterministic native close/keep probe reproduces it.
            // Reuse the same connected-through-EOF + native-exit retirement as
            // rollback. Unconfirmed cleanup retains this owner and its receipt.
            // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            let result = await WarmSpeechAttachment.retire(ticket: reservationAttempt)
            guard result == .exited || !pending.process.isRunning else { return false }
        } else if let connection = pending.connection {
            _ = try? await Task.detached {
                try await connection.perform { fd in try WarmSpeechService.send(.init(kind: .cancel), to: fd) }
            }.value
        }
        pending.cancelPreparation()
        await Self.nativeWait(pending.process)
        pending.removeBootstrap(); pending.removeEmptyRoot()
        return true
    }

    func relinquishForQuit() {
        // Reserved EOF is intentionally not retirement. The worker will wait
        // for the authenticated old process's real kernel exit, then the new GUI.
        pending.connection?.disconnect()
    }

    private static func native<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do { continuation.resume(returning: try operation()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    private static func nativeWait(_ process: Process) async {
        // Foundation's owned child-exit notification/wait, never a PID poll.
        // A process that was never launched has no termination to wait for.
        guard process.processIdentifier > 0 else { return }
        _ = try? await native { process.waitUntilExit() }
    }

    private final class Preparation: @unchecked Sendable {
        let process = Process()
        private let lock = NSLock()
        private var cancelled = false
        private var hasAuthenticated = false
        private(set) var incoming: WarmSpeechIncoming?
        private(set) var connection: WarmSpeechConnection?
        private(set) var root: URL?
        private(set) var rootIdentity: WarmSpeechTicket.DirectoryIdentity?
        private var bootstrapIdentity: WarmSpeechTicket.DirectoryIdentity?
        private let onExit: @Sendable () -> Void
        init(onExit: @escaping @Sendable () -> Void) { self.onExit = onExit }

        func launch(helper: WarmSpeechBundle.WorkerIdentity) throws {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled, helper.stillAtSameExecutable() else { throw WarmSpeechService.Failure.closed }
            let root = URL(fileURLWithPath: "/private/tmp/hchat-speech-" + UUID().uuidString + ".noindex")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            self.root = root
            var info = stat()
            guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else { throw WarmSpeechService.Failure.invalidRequest }
            rootIdentity = .init(info)
            let fd = try WarmSpeechSocket.make()
            do {
                let path = root.appendingPathComponent("prepare")
                try WarmSpeechSocket.bind(fd, path: path.path)
                guard lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { throw WarmSpeechService.Failure.invalidRequest }
                bootstrapIdentity = .init(info)
                incoming = try WarmSpeechIncoming(fd: fd)
            } catch { close(fd); throw error }
            process.executableURL = helper.executable; process.arguments = ["--speech-worker", root.path]
            process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] _ in self?.childExited() }
            try process.run()
        }
        func connected(_ connection: WarmSpeechConnection) throws {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled else { connection.disconnect(); throw WarmSpeechService.Failure.closed }
            self.connection = connection
            incoming = nil // One accepted bootstrap; retire the listening descriptor.
        }
        func authenticated() throws {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled else { throw WarmSpeechService.Failure.closed }
            hasAuthenticated = true
        }
        func cancelPreparation() {
            lock.lock()
            cancelled = true
            let incoming = incoming, connection = connection, terminate = !hasAuthenticated && process.isRunning
            lock.unlock()
            incoming?.cancel(); connection?.disconnect()
            // Only our still-owned Foundation child, before authentication/model
            // preparation. Authenticated cancellation uses the native EOF reader.
            if terminate { process.terminate() }
        }
        private func childExited() {
            lock.lock(); let incoming = incoming, connection = connection; lock.unlock()
            incoming?.cancel(); connection?.disconnect()
            onExit()
        }
        func removeBootstrap() {
            guard let root, let rootIdentity, let bootstrapIdentity else { return }
            var directory = stat(), socket = stat()
            let path = root.appendingPathComponent("prepare")
            if lstat(root.path, &directory) == 0, WarmSpeechTicket.DirectoryIdentity(directory) == rootIdentity,
               lstat(path.path, &socket) == 0, socket.st_uid == geteuid(), socket.st_mode & S_IFMT == S_IFSOCK,
               WarmSpeechTicket.DirectoryIdentity(socket) == bootstrapIdentity { unlink(path.path) }
        }
        func removeEmptyRoot() {
            guard let root, let rootIdentity else { return }
            var info = stat()
            if lstat(root.path, &info) == 0, info.st_uid == geteuid(),
               WarmSpeechTicket.DirectoryIdentity(info) == rootIdentity { rmdir(root.path) }
        }
    }
}
