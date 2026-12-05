/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechLease.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Ownership state for the approved warm update handoff: one prepared model and
// one command/capture owner. The worker never gains capture/command authority.
// Ethan approved this only if ordinary operation remains efficient. — GPT-6.1 Sol
import Foundation

struct WarmSpeechLease {
    // Describe NeuralSpeech's existing fixed Core ML policy; this is an ABI
    // value, not another user setting or compute fallback. — GPT-6.1 Sol
    enum ComputePolicy: String, Codable, Sendable { case cpuAndNeuralEngine }
    struct Selection: Equatable, Codable, Sendable {
        let model: String
        let modelFingerprint: String
        let computePolicy: ComputePolicy
    }
    struct Owner: Equatable, Codable, Sendable {
        let pid: Int32
        let lifetime: UInt64
    }
    struct Reservation: Equatable {
        let transaction: UUID
        let expectedExecutableHash: String
        let expires: Double
    }
    enum State: Equatable {
        case preparing
        case prepared
        case reserved(Reservation)
        case attached(Owner)
        case closed
    }
    let selection: Selection
    private(set) var state: State = .preparing

    mutating func prepared(_ actual: Selection) -> Bool {
        guard state == .preparing, selection == actual else { return false }
        state = .prepared
        return true
    }
    mutating func reserve(_ reservation: Reservation, at now: Double) -> Bool {
        guard state == .prepared, now.isFinite, reservation.expires.isFinite,
              reservation.expires > now, !reservation.expectedExecutableHash.isEmpty else { return false }
        state = .reserved(reservation)
        return true
    }
    mutating func attach(_ owner: Owner, transaction: UUID, executableHash: String,
                         selection actual: Selection, previousOwnerExited: Bool, at now: Double) -> Bool {
        guard case .reserved(let reservation) = state, now.isFinite,
              now < reservation.expires, reservation.transaction == transaction,
              executableHash == reservation.expectedExecutableHash, selection == actual,
              previousOwnerExited, owner.pid > 0, owner.lifetime > 0 else { return false }
        state = .attached(owner)
        return true
    }
    func allowsFrames(from owner: Owner) -> Bool { state == .attached(owner) }
    mutating func ownerExited(_ owner: Owner) {
        if state == .attached(owner) { state = .closed }
    }
    mutating func cancel() { state = .closed }
    mutating func expirePreparation(at now: Double, deadline: Double) {
        guard now.isFinite, deadline.isFinite, now >= deadline else { return }
        switch state {
        case .preparing, .prepared: state = .closed
        case .reserved, .attached, .closed: break
        }
    }
    mutating func expire(at now: Double) {
        if case .reserved(let reservation) = state, now >= reservation.expires { state = .closed }
    }
}
