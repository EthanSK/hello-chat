// One explicit local-update transaction, separate from GateModel.busy and normal
// command admission. There is no idle task, timer, capture or second recognizer.
// Native preparation/exit events drive this state; the installer still owns the
// ordinary guarded Quit, filesystem replacement and relaunch. — Codex
import Foundation

// The update waits for the existing producer's committed-frame event, never a
// lucky gap between an asynchronous model callback and the next input buffer.
// Like ForegroundObservation, one request has one expiry and cancellation path;
// there is no observer/task while ordinary listening has no update request.
// Found during installed warm acceptance; implemented by Codex.
@MainActor final class WarmSpeechBoundaryObservation {
    enum Decision { case waiting, accepted, refused }
    private let deadline: Double
    private let evaluate: () -> Decision
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timeout: Task<Void, Never>?
    private var result: Bool?
    init(deadline: Double, evaluate: @escaping () -> Decision) {
        self.deadline = deadline; self.evaluate = evaluate
    }
    func value() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let result { continuation.resume(returning: result); return }
                guard self.continuation == nil else { continuation.resume(returning: false); return }
                self.continuation = continuation
                guard !Task.isCancelled else { finish(false); return }
                signal()
                if self.continuation != nil {
                    // This is the original control request's expiry, not a new
                    // settling delay. An absent/stopped producer cannot hang Quit.
                    let remaining = max(0, min(120, deadline - ProcessInfo.processInfo.systemUptime))
                    timeout = Task { [weak self] in
                        do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                        catch { return }
                        self?.finish(false)
                    }
                }
            }
        } onCancel: { Task { @MainActor in self.finish(false) } }
    }
    func signal() {
        guard result == nil else { return }
        guard deadline.isFinite, ProcessInfo.processInfo.systemUptime < deadline else { finish(false); return }
        switch evaluate() {
        case .waiting: break
        case .accepted: finish(true)
        case .refused: finish(false)
        }
    }
    func cancel() { finish(false) }
    private func finish(_ value: Bool) {
        guard result == nil else { return }
        result = value
        timeout?.cancel(); timeout = nil
        let continuation = continuation; self.continuation = nil
        continuation?.resume(returning: value)
    }
}

@MainActor final class WarmSpeechUpdate {
    enum Phase: String, Codable { case idle, preparing, ready, arming, armed, handingOff, cancelling, failed }
    struct Snapshot: Codable {
        let phase: Phase
        let transaction: UUID?
        let model: String?
        let version: String?
        let build: Int64?
        let reason: String?
        func controlResult(canHandoff: Bool) throws -> [String: Any] {
            var result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as! [String: Any]
            result["canHandoff"] = canHandoff
            return result
        }
    }
    private(set) var phase: Phase = .idle
    private(set) var transaction: UUID?
    private var model: String?
    private var staged: URL?
    private var prepared: WarmSpeechPrepared?
    private var stored: WarmSpeechTicketStore.Stored?
    private var task: Task<Void, Never>?
    private var cancellation: (transaction: UUID, id: UUID, task: Task<Bool, Never>)?
    private var generation = UUID()
    private var reason: String?
    private let store: WarmSpeechTicketStore
    private let isCurrent: (String) -> Bool
    private let canHandoff: () -> Bool
    private let changed: (Snapshot) -> Void
    private let failed: (Error) -> Void

    init(store: WarmSpeechTicketStore, isCurrent: @escaping (String) -> Bool,
         canHandoff: @escaping () -> Bool, changed: @escaping (Snapshot) -> Void = { _ in },
         failed: @escaping (Error) -> Void = { _ in }) {
        self.store = store; self.isCurrent = isCurrent; self.canHandoff = canHandoff
        self.changed = changed; self.failed = failed
    }
    var snapshot: Snapshot {
        .init(phase: phase, transaction: transaction, model: model, version: prepared?.candidate.version,
              build: prepared?.candidate.build, reason: reason)
    }
    // "Last updated": the prepared candidate's signed code hash, so the exit note can
    // name the exact code a local warm install puts in place. Deliberately not part of
    // Snapshot, so AgentControl responses stay unchanged. — Claude Opus 5.5
    var preparedCodeHash: Data? { prepared?.candidate.codeHash }
    var isArmed: Bool { phase == .armed }
    var isHandingOff: Bool { phase == .handingOff }

    @discardableResult func begin(stagedApp: URL, model: String, transaction: UUID, minimumBuild: Int64,
                                 permit: @escaping @Sendable () throws -> Void = {}) -> Bool {
        if self.transaction == transaction, self.model == model, staged == stagedApp,
           [.preparing, .ready, .arming, .armed].contains(phase) { return true }
        guard [.idle, .failed].contains(phase), task == nil, cancellation == nil, prepared == nil, stored == nil,
              !store.hasTicket, isCurrent(model) else { return false }
        let token = UUID(); generation = token
        self.transaction = transaction; self.model = model; staged = stagedApp
        set(.preparing)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await WarmSpeechPrepared.prepare(bundle: stagedApp, model: model,
                    transaction: transaction, minimumBuild: minimumBuild, permit: permit, onExit: { [weak self] in
                        Task { @MainActor [weak self] in self?.workerExited(generation: token) }
                    })
                guard generation == token, phase == .preparing, isCurrent(model), !Task.isCancelled else {
                    await prepared.cancel(); return
                }
                self.prepared = prepared
                task = nil; set(.ready)
            } catch {
                guard generation == token, phase == .preparing else { return }
                task = nil; failed(error); set(.failed, reason: "prepare-failed")
            }
        }
        return true
    }

    func waitForPreparation(transaction: UUID) async -> Snapshot {
        guard self.transaction == transaction else { return snapshot }
        let pending = task
        await pending?.value
        return snapshot
    }

    func arm(transaction: UUID, permit: () throws -> Void) async -> Bool {
        if self.transaction == transaction, phase == .armed { return true }
        guard self.transaction == transaction, phase == .ready, let prepared, let model,
              isCurrent(model) else { return false }
        let token = generation
        set(.arming)
        var publication: WarmSpeechTicketStore.Stored?
        do {
            try permit()
            let ticket = try await prepared.reserve()
            try permit()
            guard generation == token, phase == .arming, isCurrent(model) else { throw WarmSpeechService.Failure.closed }
            let store = store
            let actual = try await Task.detached { try store.publish(ticket) }.value
            publication = actual
            try permit()
            guard generation == token, phase == .arming, isCurrent(model) else { throw WarmSpeechService.Failure.closed }
            stored = actual; set(.armed)
            return true
        } catch {
            if !(await prepared.cancel()) {
                if self.transaction == transaction {
                    self.prepared = prepared
                    if stored == nil { stored = publication }
                    set(.failed, reason: "retirement-unconfirmed")
                }
                return false
            }
            if let publication { let store = store; _ = try? await Task.detached { try store.remove(publication) }.value }
            guard generation == token else { return false }
            self.prepared = nil; stored = nil
            failed(error); set(.failed, reason: "arm-failed")
            return false
        }
    }

    // Reserving never stops capture or grants the worker frames. Only actual
    // Quit needs a committed quiet boundary, checked at that producer event.
    func isReadyToQuit(transaction: UUID) -> Bool {
        guard self.transaction == transaction, phase == .armed, let model,
              stored?.ticket.isFresh(at: ProcessInfo.processInfo.systemUptime) == true else { return false }
        return isCurrent(model)
    }
    // Mark synchronously before any quit cleanup can suspend. The fresh capture,
    // unfinished-phrase and own-operation checks still decide at actual Quit.
    func beginQuit(transaction: UUID) -> Bool {
        guard isReadyToQuit(transaction: transaction), canHandoff() else { return false }
        set(.handingOff)
        return true
    }
    func relinquishForQuit() async { await prepared?.relinquishForQuit() }
    func refuseQuit() { if phase == .handingOff { set(.armed, reason: "capture-advanced") } }

    @discardableResult func cancel(transaction requested: UUID) async -> Bool {
        guard !isHandingOff else { return false }
        if let cancellation {
            guard cancellation.transaction == requested else { return false }
            return await cancellation.task.value
        }
        if transaction != requested, prepared != nil || task != nil || stored != nil { return false }
        let id = UUID()
        let cleanup = Task { [self] in
            let result = await performCancel(transaction: requested)
            if cancellation?.id == id { cancellation = nil }
            return result
        }
        cancellation = (requested, id, cleanup)
        return await cleanup.value
    }

    private func performCancel(transaction requested: UUID) async -> Bool {
        if transaction != requested || [.idle, .failed].contains(phase) && prepared == nil && task == nil {
            // A restored app (including listening-Off) has no in-memory object
            // from its predecessor. It can retire only the exact saved update.
            let store = store
            guard store.hasTicket else { model = nil; staged = nil; transaction = nil; set(.idle); return true }
            let token = UUID(); generation = token
            set(.cancelling)
            do {
                let saved = try store.read()
                guard saved.ticket.transaction == requested else { set(.failed, reason: "transaction-mismatch"); return false }
                let retired = await WarmSpeechAttachment.retire(ticket: saved.ticket)
                guard [.exited, .previousBoot, .missing].contains(retired) else { set(.failed, reason: "retirement-unconfirmed"); return false }
                try store.remove(saved)
                if generation == token { model = nil; staged = nil; transaction = nil; set(.idle) }
                return true
            } catch { failed(error); set(.failed, reason: "cleanup-refused"); return false }
        }
        generation = UUID()
        let token = generation, pending = task, worker = prepared, saved = stored
        task = nil; prepared = nil; stored = nil
        set(.cancelling)
        pending?.cancel()
        await pending?.value
        if let worker, !(await worker.cancel()) {
            if generation == token {
                prepared = worker; stored = saved ?? stored
                set(.failed, reason: "retirement-unconfirmed")
            }
            return false
        }
        if let saved {
            do { try store.remove(saved) }
            catch { failed(error); if generation == token { set(.failed, reason: "cleanup-refused") }; return false }
        }
        if generation == token { model = nil; staged = nil; transaction = nil; set(.idle) }
        return true
    }
    func cancelForListeningStop() {
        guard !isHandingOff, let transaction else { return }
        Task { [weak self] in _ = await self?.cancel(transaction: transaction) }
    }
    func cancelCurrent() async -> Bool {
        if let cancellation { return await cancellation.task.value }
        guard let transaction else { return true }
        return await cancel(transaction: transaction)
    }
    private func workerExited(generation token: UUID) {
        guard generation == token, ![.idle, .handingOff, .cancelling, .failed].contains(phase) else { return }
        let transaction = transaction
        set(.failed, reason: "worker-exited")
        if let transaction { Task { [weak self] in _ = await self?.cancel(transaction: transaction) } }
    }
    private func set(_ phase: Phase, reason: String? = nil) {
        self.phase = phase; self.reason = reason
        changed(snapshot)
    }
}
