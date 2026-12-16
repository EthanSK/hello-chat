// ================================================================
// **MOVED FROM — MOVE HISTORY**
// 2026-12-16 • SpotifyVolumeSession.swift
// Extraction of existing lifecycle decisions for the Codex Voice change detector.
// ================================================================
import Foundation

public enum VoiceCallPresence: String, Sendable { case active, inactive, unknown }

public struct VoiceCallObservation: Equatable {
    public init(presence: VoiceCallPresence, callIdentifier: String?, verifiedCallIdentifier: String? = nil,
                evidence: String? = nil, observedAt: TimeInterval? = nil,
                microphoneMuted: Bool? = nil, outputSilenced: Bool? = nil) {
        self.presence = presence
        self.callIdentifier = callIdentifier
        self.verifiedCallIdentifier = verifiedCallIdentifier
        self.evidence = evidence
        self.observedAt = observedAt
        self.microphoneMuted = microphoneMuted
        self.outputSilenced = outputSilenced
    }

    public let presence: VoiceCallPresence
    public let callIdentifier: String?
    public var verifiedCallIdentifier: String? = nil
    // Metadata-only explanation for diagnostics. Never a call or thread identifier.
    public var evidence: String? = nil
    // Monotonic start time of the native observation; UI must not apply a read
    // begun before its own newer Start/End confirmation. Other consumers ignore it.
    public var observedAt: TimeInterval? = nil
    public var microphoneMuted: Bool? = nil
    public var outputSilenced: Bool? = nil
}

// Saved boundaries read after the current Codex process launched. `ended`
// holds sessions with their own session-ended record, even if restarted.
public struct VoiceLedgerSessions: Equatable {
    public init(startedAtMilliseconds: [String: Int64], ended: Set<String> = []) {
        self.startedAtMilliseconds = startedAtMilliseconds
        self.ended = ended
    }

    public var startedAtMilliseconds: [String: Int64]
    public var ended: Set<String> = []
    public var active: Set<String> { Set(startedAtMilliseconds.keys) }
}

// Saved final End events outrank stale AX buttons. Session identity also
// catches End/Start pairs whose short inactive interval was never observed.
public struct SavedCallBoundaries {
    public init() {}
    public struct Outcome: Equatable {
        public var endPrevious = false
        public var suppressControls = false
        // The known session left the active set without its own End record.
        public var vanished = false
    }
    public private(set) var activeSessions: Set<String>?
    private var suppressUntilControlsClear = false
    public var hasActiveCall: Bool { activeSessions.map { !$0.isEmpty } ?? false }
    public var callIdentifier: String? { activeSessions?.count == 1 ? activeSessions?.first : nil }

    // Only the known session's own End record proves the call closed. A session
    // that merely disappears (another launch cutoff, pruned or unresolved rows)
    // is indeterminate. The ledger stops vouching for it and fresh native
    // controls decide; keeping the stale set would block a real restore.
    public mutating func observe(_ current: VoiceLedgerSessions?, controlsPresent: Bool,
                          controlsComplete: Bool) -> Outcome {
        var outcome = Outcome()
        if let current {
            if let previous = activeSessions, !previous.isEmpty, previous.isDisjoint(with: current.active) {
                if previous.isSubset(of: current.ended) {
                    outcome.endPrevious = true
                    suppressUntilControlsClear = current.active.isEmpty
                } else { outcome.vanished = true }
            }
            if !current.active.isEmpty { suppressUntilControlsClear = false }
            activeSessions = current.active
        }
        outcome.suppressControls = suppressUntilControlsClear
        if controlsComplete && !controlsPresent { suppressUntilControlsClear = false }
        return outcome
    }
}

// One fresh native read. `ledger` is nil when the verified Codex process or its
// launch time is unresolved, or the private schema/read is unavailable.
public struct VoiceCallRead {
    public init(controlsPresent: Bool, controlsComplete: Bool, applicationAbsent: Bool, process: pid_t?,
                ledger: VoiceLedgerSessions? = nil, ledgerResolved: Bool = true, accessibilityAllowed: Bool = true, identityEligible: Bool = true,
                microphoneMuted: Bool? = nil, outputSilenced: Bool? = nil) {
        self.controlsPresent = controlsPresent
        self.controlsComplete = controlsComplete
        self.applicationAbsent = applicationAbsent
        self.process = process
        self.ledger = ledger
        self.ledgerResolved = ledgerResolved
        self.accessibilityAllowed = accessibilityAllowed
        self.identityEligible = identityEligible
        self.microphoneMuted = microphoneMuted
        self.outputSilenced = outputSilenced
    }

    public var controlsPresent: Bool
    public var controlsComplete: Bool
    public var applicationAbsent: Bool
    public var process: pid_t?
    public var ledger: VoiceLedgerSessions?
    public var ledgerResolved = true
    public var accessibilityAllowed = true
    public var identityEligible: Bool
    public var microphoneMuted: Bool? = nil
    public var outputSilenced: Bool? = nil
}

// Combine native controls with saved boundaries for the same Codex process.
// Pure state, so replayed reads exercise the live observer's transitions.
public struct VoiceCallTracker {
    public init() {}
    private var boundaries = SavedCallBoundaries()
    private var decision = VoiceCallDecision()
    private var process: pid_t?
    public var presence: VoiceCallPresence { decision.presence }
    public var activeSessions: Set<String>? { boundaries.activeSessions }

    // Returns observations in publication order, and whether to read again now.
    public mutating func observe(_ read: VoiceCallRead) -> (observations: [VoiceCallObservation], readAgain: Bool) {
        var observations: [VoiceCallObservation] = []
        var replaced = false
        if let next = read.process, let owner = process, owner != next {
            // A replacement Codex process cannot continue the old process's
            // call, even if its exit was never observed between two reads.
            replaced = boundaries.hasActiveCall || decision.presence == .active
            boundaries = SavedCallBoundaries(); decision = VoiceCallDecision()
        }
        if let next = read.process { process = next }
        let boundary = boundaries.observe(read.ledger, controlsPresent: read.controlsPresent,
                                          controlsComplete: read.controlsComplete)
        let evidence = Self.evidence(read, boundary, replaced: replaced)
        // An End followed by Start can happen between two reads. The active
        // boolean stays true, but the previous call still ends.
        if replaced || boundary.endPrevious {
            // A saved replacement start cannot inherit confirmation of the old call.
            decision = VoiceCallDecision()
            observations.append(.init(presence: .inactive, callIdentifier: nil, evidence: evidence))
        }
        let readAgain = decision.observe(controlsPresent: read.controlsPresent,
            controlsComplete: read.controlsComplete, persistedCallActive: boundaries.hasActiveCall && (read.ledger != nil || !read.controlsComplete),
            applicationAbsent: read.applicationAbsent, savedCallEnded: boundary.suppressControls)
        // Continuity tolerates ledger-only presence and incomplete AX reads. Peer
        // End requires fresh evidence from both sources.
        let active = read.ledger?.active
        let verified = decision.presence == .active && !read.applicationAbsent && read.controlsPresent
            && read.accessibilityAllowed && read.identityEligible && read.process != nil
            && active?.count == 1 ? active?.first : nil
        let audioConfirmed = verified != nil && read.controlsComplete && read.microphoneMuted != nil && read.outputSilenced != nil
        observations.append(.init(presence: decision.presence, callIdentifier: boundaries.callIdentifier,
                                  verifiedCallIdentifier: verified, evidence: evidence,
                                  microphoneMuted: audioConfirmed ? read.microphoneMuted : nil,
                                  outputSilenced: audioConfirmed ? read.outputSilenced : nil))
        return (observations, readAgain)
    }

    private static func evidence(_ read: VoiceCallRead, _ boundary: SavedCallBoundaries.Outcome,
                                 replaced: Bool) -> String {
        let controls = read.controlsPresent ? "present" : read.controlsComplete ? "absent" : "incomplete"
        let saved: String
        if replaced { saved = "process_replaced" }
        else if boundary.endPrevious { saved = "ended" }
        else if boundary.vanished { saved = "vanished" }
        else if let ledger = read.ledger { saved = ledger.active.isEmpty ? "none" : "active" }
        else { saved = read.ledgerResolved ? "unreadable" : "unresolved" }
        return "controls=\(controls) saved=\(saved)" + (read.applicationAbsent ? " app=absent" : "")
    }
}

// Positive controls establish a call, including temporary chats. Persisted
// active sessions protect reconnects; incomplete AX reads never establish End.
public struct VoiceCallDecision {
    public init() {}
    public private(set) var presence: VoiceCallPresence = .unknown
    private var negativeReads = 0

    public mutating func observe(controlsPresent: Bool, controlsComplete: Bool,
                          persistedCallActive: Bool, applicationAbsent: Bool,
                          savedCallEnded: Bool = false) -> Bool {
        if savedCallEnded {
            negativeReads = 0; presence = .inactive; return false
        }
        if controlsPresent {
            negativeReads = 0; presence = .active; return false
        }
        if persistedCallActive && !applicationAbsent {
            negativeReads = 0
            // Startup acceptance can precede real controls. It may keep an
            // established call active, but cannot establish a call by itself.
            if presence != .active { presence = .unknown }
            return false
        }
        guard applicationAbsent || controlsComplete else {
            negativeReads = 0; presence = .unknown; return false
        }
        negativeReads += 1
        if negativeReads >= 2 { presence = .inactive; return false }
        // Request another actual read immediately, not a settling timer.
        presence = .unknown; return true
    }
}
