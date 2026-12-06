/* ============================================================
 **MOVED FROM — MOVE HISTORY**
 2026-11-24: port of the command-window and safety decisions in
 speak-action-reminder/reply-companion/handsfree_core.py.
 New: H Chat's existing recognizer supplies both commands and body;
 no standalone capture, stored PCM or second transcription pass.
 This is a behavioral port, not a claim that the earlier tests cover it.
 Port/provenance comments — GPT-6.1 Sol
 ============================================================ */
import Foundation

// Moved from NotificationReplyView: the detector, cue and gear share the same four
// NotificationReplyControl identities. No command wording or matching change. — GPT-6.1 Sol
enum NotificationReplyControl: String, CaseIterable, Identifiable {
    case reply, end, cancel, stop
    var id: String { rawValue }
}

/// One notification's owner-bound reply, driven only by the existing listener. — GPT-6.1 Sol
struct NotificationReplyCore {
    /// Frozen configured spellings for one attempt; nil uses built-ins, empty uses only the main phrase. — GPT-6.1 Sol
    struct Commands: Equatable {
        static let replyPhrase = "Reply", endReplyPhrase = "End reply", cancelReplyPhrase = "Cancel reply"
        static let replySpellingKey = "notificationReply", endReplySpellingKey = "notificationEndReply"
        static let cancelReplySpellingKey = "notificationCancelReply"
        static let stopSpeakingPhrase = "Shut up"
        static let stopSpeakingSpellingKey = "notificationStopSpeaking"
        static let defaultStopSpeakingSpellings: [String] = []
        static let finishHint = "Say \(endReplyPhrase) to send · \(cancelReplyPhrase) to discard."
        static let defaultReplySpellings: [String] = []
        static let defaultEndReplySpellings = ["And reply"]
        static let defaultCancelReplySpellings: [String] = []
        fileprivate static let canonicalEndForm = NotificationReplyCore.tokens(endReplyPhrase).map(\.word)
        fileprivate static let canonicalCancelForm = NotificationReplyCore.tokens(cancelReplyPhrase).map(\.word)
        fileprivate static let canonicalStopSpeakingForm = NotificationReplyCore.tokens(stopSpeakingPhrase).map(\.word)
        let replyForms: [[String]], endReplyForms: [[String]], cancelReplyForms: [[String]], stopSpeakingForms: [[String]]
        fileprivate let replyWordCounts: [Int], endWordCounts: [Int], stopSpeakingWordCounts: [Int]
        private let replyIndex: [Int: Set<[String]>], endIndex: [Int: Set<[String]>], cancelIndex: [Int: Set<[String]>], stopSpeakingIndex: [Int: Set<[String]>]

        init(replySpellings: [String]? = nil, endReplySpellings: [String]? = nil, cancelReplySpellings: [String]? = nil, stopSpeakingSpellings: [String]? = nil, alternateSpellings: Bool = true) {
            replyForms = Self.forms(Self.replyPhrase, alternateSpellings ? replySpellings ?? Self.defaultReplySpellings : [])
            endReplyForms = Self.forms(Self.endReplyPhrase, alternateSpellings ? endReplySpellings ?? Self.defaultEndReplySpellings : [])
            cancelReplyForms = Self.forms(Self.cancelReplyPhrase, alternateSpellings ? cancelReplySpellings ?? Self.defaultCancelReplySpellings : [])
            stopSpeakingForms = Self.forms(Self.stopSpeakingPhrase, alternateSpellings ? stopSpeakingSpellings ?? Self.defaultStopSpeakingSpellings : [])
            replyIndex = Dictionary(grouping: replyForms, by: \.count).mapValues { Set($0) }
            endIndex = Dictionary(grouping: endReplyForms, by: \.count).mapValues { Set($0) }
            cancelIndex = Dictionary(grouping: cancelReplyForms, by: \.count).mapValues { Set($0) }
            stopSpeakingIndex = Dictionary(grouping: stopSpeakingForms, by: \.count).mapValues { Set($0) }
            replyWordCounts = replyIndex.keys.sorted(by: >); endWordCounts = Set(endIndex.keys).union(cancelIndex.keys).sorted(by: >)
            stopSpeakingWordCounts = stopSpeakingIndex.keys.sorted(by: >)
        }
        fileprivate func matchesReply(_ words: [String]) -> Bool { replyIndex[words.count]?.contains(words) == true }
        fileprivate func matchesEnd(_ words: [String]) -> Bool { endIndex[words.count]?.contains(words) == true }
        fileprivate func matchesCancel(_ words: [String]) -> Bool { cancelIndex[words.count]?.contains(words) == true }
        fileprivate func matchesStopSpeaking(_ words: [String]) -> Bool { stopSpeakingIndex[words.count]?.contains(words) == true }
        var hasConflictingFinishes: Bool {
            endReplyForms.contains { words in cancelIndex.contains { $0.key <= words.count && $0.value.contains(Array(words.prefix($0.key))) } }
                || cancelReplyForms.contains { words in endIndex.contains { $0.key <= words.count && $0.value.contains(Array(words.prefix($0.key))) } }
        }
        static let finishConflict = "End reply and Cancel reply spellings can’t start with one another."
        private static func forms(_ main: String, _ additions: [String]) -> [[String]] {
            var seen = Set<[String]>()
            return ([main] + additions).compactMap {
                let words = NotificationReplyCore.tokens($0).map(\.word)
                return !words.isEmpty && seen.insert(words).inserted ? words : nil
            }
        }
    }
    static let maxSetupSeconds: Double = 180
    static let maxAnnouncementSeconds: Double = 45
    static let ownerLeaseSeconds: Double = 10
    enum Phase: String, Codable {
        case preparing, announcing, waiting, composing, releasing, cancelled, unavailable, queued, delivered
    }
    struct Limits: Equatable, Codable {
        var idleSeconds: Double = 60
        var replySeconds: Double = 120
        var commandSeconds: Double { 5 }
        var confirmationSeconds: Double { 1.5 }
        // A finite allowance for the selected provider's native final decode.
        // Explicit notification End does not require whole-room quiet. — GPT-6.1 Sol
        var endConfirmationSeconds: Double { 3.5 }
        var commandDrainSeconds: Double { 0.6 + confirmationSeconds }
        var maxHoldSeconds: Double { commandSeconds + commandDrainSeconds + replySeconds + endConfirmationSeconds + 4 }
        init(idleSeconds: Double = 60, replySeconds: Double = 120) {
            self.idleSeconds = idleSeconds.isFinite ? min(180, max(10, idleSeconds)) : 60
            self.replySeconds = replySeconds.isFinite ? min(180, max(10, replySeconds)) : 120
        }
    }
    struct Word: Equatable {
        let text: String
        let start: Double
        let end: Double
    }
    struct Recognition {
        let batch: UUID
        let text: String
        let words: [Word]
        let stableWords: Int
        var confirmedStartWords = 0
    }
    let limits: Limits
    let manualFinish: Bool
    let stopSpeaking: Bool
    let spokenInputAvailable: Bool
    private static let retiredCommands = Commands(alternateSpellings: false)
    private var commands: Commands
    let preparedAt: Double
    private(set) var phase: Phase = .preparing
    private(set) var reason = ""
    private(set) var body: String?
    private(set) var audioEndedAt: Double?
    // Speech exit and visual fallback share one opportunity, without inventing an audio event. — GPT-6.1 Sol
    private(set) var opportunityAt: Double?
    private(set) var acceptedAt: Double?
    private(set) var finalizeThrough: Double?
    // Only genuinely accepted controls enter this finite set. Guard/API cancellation and
    // partial recognition must not manufacture a command cue. — GPT-6.1 Sol
    private(set) var acceptedControls: Set<NotificationReplyControl> = []
    // Preserve the existing acceptedCount readback without a second acceptance store.
    var acceptedCount: Int { acceptedControls.contains(.reply) ? 1 : 0 }
    private(set) var textRevision = 0
    // Ethan's click/type Reply uses this same attempt. Once typing takes over,
    // recognition is no longer a draft or command source for it.
    private(set) var typedReply = false
    private var typedDraft: String?
    var typingReply: Bool { typedReply && phase == .composing }
    var canBeginTyping: Bool { manualFinish && !typedReply && [.waiting, .composing].contains(phase) }
    var canSubmitTypedReply: Bool {
        typingReply && !(typedDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var batches: [Recognition] = []
    private var activation: CommandSpan?
    private var startCandidate: CommandSpan?
    private var startCandidatePrefix: [TimedToken] = []
    private var startCandidateSeenAt: Double?
    private var endCandidateSeenAt: Double?
    private var endCandidate: CommandSpan?
    private var cancelCandidate = false
    private var endCandidatePrefix: [BatchPrefix] = []
    private var windowProcessedAt: Double?
    private var ownerSeenAt: Double?
    private var announcementStartedAt: Double?
    private var echoStopSpeakingForms: Set<[String]> = []
    private var stopSpeakingCandidate: CommandSpan?
    private var stopSpeakingPrefix: [TimedToken] = []
    private var rejectedStopSpeakingThrough: Double?

    init(at now: Double, limits: Limits = .init(), commands: Commands = .init(), manualFinish: Bool = false, stopSpeaking: Bool = false, spokenText: String = "", spokenInputAvailable: Bool = true) {
        preparedAt = now; self.limits = limits; self.commands = commands; self.manualFinish = manualFinish
        self.stopSpeaking = stopSpeaking
        self.spokenInputAvailable = spokenInputAvailable
        // Ethan's "shut up" uses this existing listener. A phrase in our own
        // announcement is ambiguous; refuse it without guessing who spoke. — GPT-6.1 Sol
        if stopSpeaking {
            let spokenWords = Self.tokens(spokenText).map(\.word)
            for length in commands.stopSpeakingWordCounts where length <= spokenWords.count {
                for index in 0...(spokenWords.count - length) {
                    let form = Array(spokenWords[index..<(index + length)])
                    if commands.matchesStopSpeaking(form) { echoStopSpeakingForms.insert(form) }
                }
            }
        }
        if spokenInputAvailable, commands.hasConflictingFinishes { cancel("command-spellings-conflict", unavailable: true) }
    }

    var interceptsSpeech: Bool {
        [.preparing, .announcing, .waiting, .composing, .releasing].contains(phase)
    }
    var releaseRequested: Bool { [.releasing, .cancelled, .unavailable, .queued, .delivered].contains(phase) }
    var confirmingReply: Bool { phase == .waiting && startCandidate != nil }
    // A complete, separate wake belongs to H Chat, not to an unaccepted Reply
    // prompt. Keep actual replies, pending Reply words and pre-exit speech owned.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func canYieldUnclaimedSpeech(_ value: Recognition, now: Double) -> Bool {
        guard phase == .waiting, spokenInputAvailable, !typedReply,
              activation == nil, startCandidate == nil,
              let ended = opportunityAt, let first = value.words.first,
              let last = value.words.last, (0...value.words.count).contains(value.stableWords),
              first.start >= ended, last.end <= now + 0.05 else { return false }
        let tokens = Self.tokens(value.text).map(\.word)
        guard tokens == value.words.map(\.text), !commands.matchesReply(tokens) else { return false }
        return value.words.enumerated().allSatisfy { index, word in
            word.start.isFinite && word.end.isFinite && word.end >= word.start &&
                (index == 0 || (word.start >= value.words[index - 1].start &&
                    word.start - value.words[index - 1].end <= 0.6))
        }
    }
    // At an unused Reply timeout the newest words may be only the start of a
    // wake. The coordinator may preserve that existing recognition context;
    // this grants no command, extra time, or protection to an accepted reply.
    // Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol.
    func unclaimedRecognition(now: Double) -> Recognition? {
        guard let value = batches.last, canYieldUnclaimedSpeech(value, now: now) else { return nil }
        return value
    }
    // The panel's pending End/Cancel: a timed finish control heard but not yet natively final.
    // Read-only; only evaluate() accepts or refuses it. — Claude Opus 5.5
    var confirmingFinish: NotificationReplyControl? {
        guard phase == .composing, endCandidate != nil else { return nil }
        return cancelCandidate ? .cancel : .end
    }
    // The HUD must not promise a command that this event's own-text guard refuses. — GPT-6.1 Sol
    var canSayStopSpeaking: Bool {
        spokenInputAvailable && phase == .announcing && stopSpeaking && !echoStopSpeakingForms.contains(Commands.canonicalStopSpeakingForm)
    }
    var ownerLeaseExpiresUptime: Double? {
        manualFinish && phase == .composing ? ownerSeenAt.map { $0 + Self.ownerLeaseSeconds } : nil
    }
    var canDispatch: Bool { phase == .releasing && reason == "end-reply" && body?.isEmpty == false }

    mutating func audioStarted(at time: Double? = nil) {
        guard phase == .preparing else { return }
        announcementStartedAt = time ?? preparedAt
        phase = .announcing
    }
    // Only the instance-bound client that received prepare can acknowledge its bounded pre-audio setup. — GPT-6.1 Sol
    mutating func ownerSeen(at time: Double) {
        guard time.isFinite else { return }
        if manualFinish, phase == .composing {
            if let expiry = ownerLeaseExpiresUptime, time >= expiry { cancel("owner-lost"); return }
            ownerSeenAt = time
        } else if phase == .preparing { ownerSeenAt = time }
    }
    mutating func audioEnded(at time: Double, completed: Bool, now: Double) {
        guard phase == .preparing || phase == .announcing else { return }
        stopSpeakingCandidate = nil; stopSpeakingPrefix.removeAll(); finalizeThrough = nil
        guard completed, time.isFinite, time >= preparedAt, time <= now + 0.05 else {
            cancel("announcement-not-completed"); return
        }
        if let started = announcementStartedAt, time - started > Self.maxAnnouncementSeconds {
            cancel("announcement-limit"); return
        }
        audioEndedAt = time; opportunityAt = time; phase = .waiting
        evaluate(now: now)
    }

    mutating func fallbackReady(at time: Double) {
        guard phase == .preparing, announcementStartedAt == nil, opportunityAt == nil,
              time.isFinite, time >= preparedAt, time - preparedAt <= Self.maxSetupSeconds else { return }
        opportunityAt = time; phase = .waiting
        evaluate(now: time)
    }

    @discardableResult mutating func beginTyping(now: Double) -> Bool {
        tick(now: now)
        guard canBeginTyping else { return false }
        let previous = draftText
        retireRecognition()
        typedReply = true; typedDraft = previous; textRevision += 1
        phase = .composing; acceptedAt = now; ownerSeenAt = now
        acceptedControls.insert(.reply)
        return true
    }
    @discardableResult mutating func updateTypedText(_ text: String) -> Bool {
        guard typingReply, text.utf8.count <= 32_768 else { return false }
        guard typedDraft != text else { return true }
        typedDraft = text; textRevision += 1
        return true
    }
    @discardableResult mutating func submitTypedReply(now: Double) -> Bool {
        tick(now: now)
        guard canSubmitTypedReply else { return false }
        body = (typedDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .releasing; reason = "end-reply"; finalizeThrough = nil
        acceptedControls.insert(.end)
        return true
    }

    /// Revisions replace their own batch; stable prefixes and timed controls are never counted twice. — GPT-6.1 Sol
    mutating func observe(_ value: Recognition, now: Double) {
        guard interceptsSpeech, phase != .releasing, !typedReply, spokenInputAvailable else { return }
        if let expiry = ownerLeaseExpiresUptime, now >= expiry { cancel("owner-lost"); return }
        let tokens = Self.tokens(value.text)
        guard value.words.count == tokens.count,
              zip(value.words, tokens).allSatisfy({ $0.text == $1.word && $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }),
              (0...value.words.count).contains(value.stableWords),
              (0...value.words.count).contains(value.confirmedStartWords) else {
            cancel("recognition-timing-unavailable"); return
        }
        if let index = batches.firstIndex(where: { $0.batch == value.batch }) {
            let previous = batches[index]
            let stable = previous.stableWords
            guard value.words.count >= stable,
                  Array(value.words.prefix(stable).map(\.text)) == Array(previous.words.prefix(stable).map(\.text)) else {
                cancel("finalized-recognition-changed"); return
            }
            if previous.text != value.text { textRevision += 1 }
            batches[index] = value
        } else { batches.append(value); textRevision += 1 }
        if let activation, activation.tokens.contains(where: {
            $0.position.batch == value.batch &&
                (!value.words.indices.contains($0.position.index) || value.words[$0.position.index].text != $0.word.text)
        }) {
            cancel("reply-prefix-revised"); return
        }
        if activation == nil, let end = opportunityAt {
            // TTS heard before the opportunity is only context for standalone-command admission.
            batches.removeAll { $0.words.last.map { $0.end < end - 3 } ?? true }
        }
        guard batches.reduce(0, { $0 + $1.text.utf8.count }) <= 32_768, batches.count <= 256 else {
            cancel("reply-size-limit"); return
        }
        evaluate(now: now)
    }

    mutating func tick(now: Double) {
        guard interceptsSpeech, phase != .releasing else { return }
        if phase == .preparing {
            if now - preparedAt > Self.maxSetupSeconds { cancel("announcement-setup-limit"); return }
            if now - (ownerSeenAt ?? preparedAt) > 10 { cancel("announcement-not-started"); return }
        }
        if phase == .announcing, let started = announcementStartedAt, now - started > Self.maxAnnouncementSeconds {
            cancel("announcement-limit"); return
        }
        if !(manualFinish && phase == .composing), let ended = opportunityAt,
           now - ended > limits.maxHoldSeconds { cancel("session-limit"); return }
        // Without a listener there is no native-final drain to await. Offer the
        // same existing five-second opportunity for an explicit click only.
        if !spokenInputAvailable, phase == .waiting, let ended = opportunityAt,
           now - ended >= limits.commandSeconds { cancel("no-command"); return }
        evaluate(now: now)
        if phase == .waiting {
            if let seen = startCandidateSeenAt {
                if now - seen >= limits.confirmationSeconds { cancel("reply-command-unconfirmed") }
            } else if let passed = windowProcessedAt,
                      now - passed >= limits.confirmationSeconds { cancel("no-command") }
        }
        if phase == .composing, let accepted = acceptedAt {
            if let expiry = ownerLeaseExpiresUptime, now >= expiry { cancel("owner-lost"); return }
            if typedReply { return }
            if let firstSeen = endCandidateSeenAt, now - firstSeen > limits.endConfirmationSeconds {
                cancel(cancelCandidate ? "cancel-command-unconfirmed" : "end-command-unconfirmed"); return
            }
            if !manualFinish, now - accepted >= limits.replySeconds,
               endCandidateSeenAt == nil { cancel("reply-limit"); return }
            let last = flattened().drop { !isAfterActivation($0.position) }.map { $0.word.end }.max() ?? accepted
            if !manualFinish, now - max(accepted, last) >= limits.idleSeconds { cancel("idle-safety-limit") }
        }
    }

    mutating func processed(through time: Double, now: Double) {
        if phase == .waiting, let ended = opportunityAt, time >= ended + limits.commandSeconds + 0.6,
           windowProcessedAt == nil { windowProcessedAt = now }
    }

    mutating func cancel(_ value: String, unavailable: Bool = false) {
        // Keep the already accepted, negotiated speaker-stop result readable until
        // its native owner consumes it. Generic client/owner cleanup must not erase
        // this exact stop request; ordinary cancellation behavior stays unchanged.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        guard !(phase == .cancelled && reason == "user-stop-speaking" && acceptedControls.contains(.stop)) else { return }
        guard phase != .queued && phase != .delivered else { return }
        phase = unavailable ? .unavailable : .cancelled
        reason = value; body = nil; retireRecognition()
    }
    mutating func queued() {
        guard canDispatch else { return }
        phase = .queued; body = nil; retireRecognition()
    }
    mutating func delivered() { if phase == .queued { phase = .delivered } }
    // Expiring observation after a native-accepted send is an unknown outcome, never a
    // fresh dispatch or a claim that the user cancelled. The body is already retired. — GPT-6.1 Sol
    mutating func relayDeliveryExpired() {
        guard phase == .queued || canDispatch else { return }
        phase = .unavailable; reason = "relay-send-unconfirmed"; body = nil; retireRecognition()
    }
    // Only the coordinator's exact native relay-arrival proof calls this; it never authorizes another send. — GPT-6.1 Sol
    mutating func relayDelivered() {
        phase = .delivered; reason = "end-reply"; body = nil; retireRecognition()
    }

    // Terminal records keep their outcome, not the active attempt's compiled dictionary or word spans. — GPT-6.1 Sol
    private mutating func retireRecognition() {
        typedDraft = nil
        commands = Self.retiredCommands; batches.removeAll(); activation = nil; finalizeThrough = nil
        startCandidate = nil; startCandidatePrefix.removeAll(); startCandidateSeenAt = nil
        endCandidatePrefix.removeAll(); endCandidate = nil; endCandidateSeenAt = nil
        stopSpeakingCandidate = nil; stopSpeakingPrefix.removeAll(); rejectedStopSpeakingThrough = nil
        echoStopSpeakingForms.removeAll()
    }

    private mutating func evaluate(now: Double) {
        let all = flattened()
        if phase == .announcing {
            evaluateStopSpeaking(in: all, now: now)
            return
        }
        if phase == .waiting, let ended = opportunityAt {
            if let candidate = startCandidate {
                guard let current = currentTimedSpan(candidate, in: all), isContiguous(current),
                      sameTimedWords(startCandidatePrefix, startPrefix(through: current, in: all, since: ended - 0.05)) else {
                    cancel("reply-command-unconfirmed"); return
                }
                startCandidate = current
                for length in commands.endWordCounts where length <= all.count {
                    let cancelling = CommandSpan(tokens: Array(all.suffix(length)))
                    if cancelling.first.word.start > candidate.last.word.end, isContiguous(cancelling),
                       commands.matchesCancel(cancelling.tokens.map({ $0.word.text })), cancelling.tokens.allSatisfy(\.stable),
                       finishContextAllowed(cancelling, in: all) {
                        cancelReplyCommand(); return
                    }
                }
            }
            for (index, item) in all.enumerated() {
                let word = item.word
                guard word.start >= ended - 0.05, word.start <= ended + limits.commandSeconds else { continue }
                let previous = index > 0 ? all[index - 1].word : nil
                let standalone = previous.map { Self.fillers.contains($0.text) || word.start - $0.end >= 0.25 } ?? true
                guard standalone else { continue }
                guard let span = replySpan(in: all, at: index) else { continue }
                if span.tokens.allSatisfy({ $0.stable || $0.confirmedStart }) {
                    activation = span; acceptedAt = span.last.word.end
                    acceptedControls.insert(.reply)
                    phase = .composing; finalizeThrough = nil
                    if manualFinish { ownerSeenAt = now }
                    startCandidate = nil; startCandidatePrefix.removeAll(); startCandidateSeenAt = nil
                } else {
                    if startCandidate == nil {
                        startCandidate = span; startCandidateSeenAt = now; startCandidatePrefix = startPrefix(through: span, in: all, since: ended - 0.05)
                        textRevision += 1
                    }
                    finalizeThrough = span.last.word.end + 0.15
                }
                break
            }
        }
        guard phase == .composing, let accepted = acceptedAt else { return }
        let content = all.filter { isAfterActivation($0.position) }
        // The user has already requested End at this timed boundary. A real
        // native final may include later room speech; validate the unchanged
        // prefix and finish HERE rather than swallowing End into later words.
        if let candidate = endCandidate {
            let prefixMatches = endCandidatePrefix.allSatisfy { prefix in
                guard let batch = batches.first(where: { $0.batch == prefix.batch }) else { return false }
                return batch.words.count >= prefix.words.count && Array(batch.words.prefix(prefix.words.count).map(\.text)) == prefix.words
            }
            // "And reply" may be ordinary sentence text. Unlike the canonical End,
            // an alias must remain at the end of current recognition. — GPT-6.1 Sol
            let stillEnds = candidate.canonicalControl || candidate.last.position == content.last?.position
            if prefixMatches && stillEnds,
               let current = currentSpan(candidate, in: content), isContiguous(current) {
                if current.tokens.allSatisfy(\.stable), let through = finalizeThrough,
                   current.last.word.end <= through {
                    if cancelCandidate { cancelReplyCommand() }
                    else { finishReply(at: current.first.position) }
                }
                return
            }
            endCandidate = nil; endCandidateSeenAt = nil; endCandidatePrefix = []; finalizeThrough = nil
            textRevision += 1
        }
        // Lookup only recognized suffix lengths, independent of the number of configured spellings. — GPT-6.1 Sol
        for length in commands.endWordCounts where length <= content.count {
            let span = CommandSpan(tokens: Array(content.suffix(length)))
            let first = span.first
            let words = span.tokens.map { $0.word.text }
            let cancelling = commands.matchesCancel(words)
            guard cancelling || commands.matchesEnd(words), isContiguous(span),
                  manualFinish || first.word.start <= accepted + limits.replySeconds else { continue }
            guard finishContextAllowed(span, in: content) else { continue }
            if span.tokens.allSatisfy(\.stable) {
                if cancelling { cancelReplyCommand() }
                else { finishReply(at: first.position) }
                return
            }
            if endCandidate?.first.position != span.first.position || endCandidate?.last.position != span.last.position {
                endCandidate = span; endCandidateSeenAt = now
                cancelCandidate = cancelling
                endCandidatePrefix = prefixes(for: span)
                textRevision += 1
            }
            finalizeThrough = span.last.word.end + 0.15
            return
        }
        endCandidate = nil; endCandidateSeenAt = nil; endCandidatePrefix.removeAll()
    }

    /// Stop only this negotiated announcement after native confirmation; never send a reply. — GPT-6.1 Sol
    private mutating func evaluateStopSpeaking(in all: [TimedToken], now: Double) {
        guard stopSpeaking, let started = announcementStartedAt else { return }
        if let candidate = stopSpeakingCandidate {
            let canonical = candidate.tokens.map { $0.word.text } == Commands.canonicalStopSpeakingForm
            guard let current = currentTimedSpan(candidate, in: all), isContiguous(current),
                  current.first.word.start >= started - 0.05, current.last.word.end <= now + 0.05,
                  sameTimedWords(stopSpeakingPrefix, startPrefix(through: current, in: all, since: started - 0.05)),
                  stopSpeakingContextAllowed(current, in: all),
                  stopSpeakingStillStandalone(current, in: all, canonical: canonical) else {
                rejectedStopSpeakingThrough = max(rejectedStopSpeakingThrough ?? 0, candidate.last.word.end)
                stopSpeakingCandidate = nil; stopSpeakingPrefix.removeAll(); finalizeThrough = nil
                return
            }
            if current.tokens.allSatisfy(\.stable) { stopSpeakingCommand() }
            return
        }
        for length in commands.stopSpeakingWordCounts where length <= all.count {
            let span = CommandSpan(tokens: Array(all.suffix(length)))
            let words = span.tokens.map { $0.word.text }
            guard span.first.word.start >= started - 0.05, span.last.word.end <= now + 0.05,
                  rejectedStopSpeakingThrough.map({ span.first.word.start > $0 + 0.05 }) ?? true,
                  isContiguous(span), zip(span.tokens, span.tokens.dropFirst()).allSatisfy({ $1.word.start >= $0.word.start }),
                  commands.matchesStopSpeaking(words), !echoStopSpeakingForms.contains(words),
                  stopSpeakingContextAllowed(span, in: all) else { continue }
            if span.tokens.allSatisfy(\.stable) { stopSpeakingCommand(); return }
            stopSpeakingCandidate = span
            stopSpeakingPrefix = startPrefix(through: span, in: all, since: started - 0.05)
            finalizeThrough = span.last.word.end + 0.15
            return
        }
    }

    /// A continued phrase may be a mention; a later separate sentence does not revoke a confirmed command. — GPT-6.1 Sol
    private func stopSpeakingStillStandalone(_ span: CommandSpan, in all: [TimedToken], canonical: Bool) -> Bool {
        guard let last = all.firstIndex(where: { $0.position == span.last.position }) else { return false }
        if last == all.count - 1 { return true }
        let next = all[last + 1]
        return canonical && (beginsSentence(next.position) || next.word.start - span.last.word.end >= 0.25)
    }

    /// Punctuation after "say" is still a mention; quotes and negation never silence speech. — GPT-6.1 Sol
    private func stopSpeakingContextAllowed(_ span: CommandSpan, in all: [TimedToken]) -> Bool {
        guard let started = announcementStartedAt else { return false }
        // A pause or nearby modifier must not erase negation or a mention heard
        // during this announcement. Only older pre-audio context can age out.
        // Found and fixed by GPT-6.1 Sol.
        let preceding = all.prefix { $0.position != span.first.position }
            .suffix(4).filter { $0.word.end >= started - 0.05 || span.first.word.start - $0.word.end <= 0.6 }.map { $0.word.text }
        // The Voice speaker alias “No shut up” must not stop an announcement.
        if preceding.last == "no", span.tokens.map({ $0.word.text }) == Commands.canonicalStopSpeakingForm { return false }
        guard !preceding.contains(where: {
            ["not", "never", "say", "says", "said", "saying", "phrase", "command", "word", "words", "called", "named"].contains($0)
        }), !zip(preceding, preceding.dropFirst()).contains(where: {
            ["don", "didn", "won", "can"].contains($0.0) && $0.1 == "t"
        }),
              let batch = batches.first(where: { $0.batch == span.first.position.batch }) else { return false }
        let tokens = Self.tokens(batch.text), index = span.first.position.index
        guard tokens.indices.contains(index) else { return false }
        let before = index > 0 ? tokens[index - 1].range.upperBound : batch.text.startIndex
        return !batch.text[before..<tokens[index].range.lowerBound].contains(where: { "\"'“”‘’".contains($0) })
    }

    private func replySpan(in all: [TimedToken], at index: Int) -> CommandSpan? {
        for length in commands.replyWordCounts where index + length <= all.count {
            let span = CommandSpan(tokens: Array(all[index..<(index + length)]))
            if commands.matchesReply(span.tokens.map { $0.word.text }) && isContiguous(span) { return span }
        }
        return nil
    }
    private func finishContextAllowed(_ span: CommandSpan, in content: [TimedToken]) -> Bool {
        let before = content.prefix { $0.position != span.first.position }
        // A recognizer's adjacent batch boundary is not a new sentence that can
        // erase “do not”. Keep actual punctuation and separate utterances intact.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        let adjacentBatch = before.last.map {
            $0.position.batch != span.first.position.batch && span.first.word.start - $0.word.end <= 0.6
        } ?? false
        let writtenBreak = before.last.map {
            hasWrittenSentenceBreak(after: $0.position, before: span.first.position)
        } ?? false
        if writtenBreak || (beginsSentence(span.first.position) && !adjacentBatch) { return true }
        let preceding = before.suffix(2).map { $0.word.text }
        return !preceding.suffix(1).contains(where: { ["not", "never", "say", "saying", "phrase", "command"].contains($0) })
            && Array(preceding) != ["don", "t"]
    }
    private func currentSpan(_ candidate: CommandSpan, in content: [TimedToken]) -> CommandSpan? {
        guard let first = content.firstIndex(where: { $0.position == candidate.first.position }),
              first + candidate.tokens.count <= content.count else { return nil }
        let span = CommandSpan(tokens: Array(content[first..<(first + candidate.tokens.count)]))
        return span.last.position == candidate.last.position ? span : nil
    }
    private func sameTimedWords(_ lhs: [TimedToken], _ rhs: [TimedToken]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy {
            $0.position.batch == $1.position.batch && $0.word.text == $1.word.text
                && abs($0.word.start - $1.word.start) < 0.05 && abs($0.word.end - $1.word.end) < 0.05
        }
    }
    private func startPrefix(through span: CommandSpan, in all: [TimedToken], since: Double) -> [TimedToken] {
        guard let last = all.firstIndex(where: { $0.position == span.last.position }) else { return [] }
        return all.prefix(last + 1).filter { $0.word.end >= since }
    }
    // Refactor of existing currentStartSpan, shared with the announcing control.
    // A native correction may retokenize earlier words. Bind these controls to
    // unchanged timed words and in-window context, not obsolete indices. — GPT-6.1 Sol
    private func currentTimedSpan(_ candidate: CommandSpan, in all: [TimedToken]) -> CommandSpan? {
        var match: CommandSpan?
        for first in all.indices where first + candidate.tokens.count <= all.count {
            let span = CommandSpan(tokens: Array(all[first..<(first + candidate.tokens.count)]))
            if sameTimedWords(candidate.tokens, span.tokens) {
                guard match == nil else { return nil }
                match = span
            }
        }
        return match
    }
    private func prefixes(for span: CommandSpan) -> [BatchPrefix] {
        batches.compactMap { batch in
            guard let last = span.tokens.last(where: { $0.position.batch == batch.batch }) else { return nil }
            return BatchPrefix(batch: batch.batch, words: Array(batch.words.prefix(last.position.index + 1).map(\.text)))
        }
    }

    private mutating func cancelReplyCommand() {
        acceptedControls.insert(.cancel)
        cancel("cancel-reply")
    }
    private mutating func stopSpeakingCommand() {
        acceptedControls.insert(.stop)
        cancel("user-stop-speaking")
    }
    private mutating func finishReply(at end: Position) {
        let text = renderBody(endingAt: end)
        guard Self.tokens(text).contains(where: { !Self.hesitations.contains($0.word) }) else {
            cancel("no-reply-content"); return
        }
        acceptedControls.insert(.end)
        body = text; phase = .releasing; reason = "end-reply"; finalizeThrough = nil
        endCandidatePrefix.removeAll()
    }

    private struct Position: Equatable { let batch: UUID; let index: Int }
    private struct BatchPrefix { let batch: UUID; let words: [String] }
    private struct CommandSpan {
        let tokens: [TimedToken]
        var first: TimedToken { tokens[0] }
        var last: TimedToken { tokens[tokens.count - 1] }
        var canonicalControl: Bool {
            let words = tokens.map { $0.word.text }
            return words == Commands.canonicalEndForm || words == Commands.canonicalCancelForm
        }
    }
    private func isContiguous(_ span: CommandSpan) -> Bool {
        zip(span.tokens, span.tokens.dropFirst()).allSatisfy { previous, current in
            CommandPhraseTiming.acceptsContinuationGap(current.word.start - previous.word.end)
                && !hasWrittenSentenceBreak(after: previous.position, before: current.position)
        }
    }
    private func beginsSentence(_ position: Position) -> Bool {
        guard let batch = batches.first(where: { $0.batch == position.batch }) else { return false }
        if position.index == 0 { return true }
        let words = Self.tokens(batch.text)
        guard words.indices.contains(position.index) else { return false }
        return batch.text[words[position.index - 1].range.upperBound..<words[position.index].range.lowerBound]
            .contains(where: { ".!?".contains($0) })
    }
    // A provider boundary removes neither the previous batch's trailing punctuation
    // nor the next batch's leading punctuation. Read the same stored text used by
    // beginsSentence; a display newline alone is still not a sentence ending.
    // Found by GPT-6.2 Astra; fixed by GPT-6.1 Sol.
    private func hasWrittenSentenceBreak(after previous: Position, before current: Position) -> Bool {
        guard let first = batches.firstIndex(where: { $0.batch == previous.batch }),
              let last = batches.firstIndex(where: { $0.batch == current.batch }), first <= last, first < last || previous.index < current.index else { return false }
        for index in first...last {
            let text = batches[index].text
            let words = Self.tokens(text)
            var lower = text.startIndex, upper = text.endIndex
            if index == first {
                guard words.indices.contains(previous.index) else { return false }
                lower = words[previous.index].range.upperBound
            }
            if index == last {
                guard words.indices.contains(current.index) else { return false }
                upper = words[current.index].range.lowerBound
            }
            if text[lower..<upper].contains(where: { ".!?".contains($0) }) { return true }
        }
        return false
    }
    private struct TimedToken { let position: Position; let word: Word; let stable: Bool; let confirmedStart: Bool }
    private func flattened() -> [TimedToken] {
        batches.flatMap { batch in batch.words.enumerated().map {
            TimedToken(position: .init(batch: batch.batch, index: $0.offset), word: $0.element,
                       stable: $0.offset < batch.stableWords, confirmedStart: $0.offset < batch.confirmedStartWords)
        } }
    }
    private func isAfterActivation(_ value: Position) -> Bool {
        guard let activation, let first = batches.firstIndex(where: { $0.batch == activation.last.position.batch }),
              let current = batches.firstIndex(where: { $0.batch == value.batch }) else { return false }
        return current > first || (current == first && value.index > activation.last.position.index)
    }
    // Ethan's "same text from H Chat" is a read-only rendering of this shared
    // recognition state, not another editable transcript or recognizer.
    var draftText: String { body ?? typedDraft ?? renderBody(endingAt: endCandidate?.first.position) }
    private func renderBody(endingAt end: Position?) -> String {
        guard let activation else { return "" }
        var parts: [String] = [], started = false
        for batch in batches {
            if batch.batch == activation.last.position.batch { started = true }
            guard started else { continue }
            let tokens = Self.tokens(batch.text)
            let first = batch.batch == activation.last.position.batch ? activation.last.position.index + 1 : 0
            let last = batch.batch == end?.batch ? end!.index : tokens.count
            if first < last, first < tokens.count {
                let upper = last < tokens.count ? tokens[last].range.lowerBound : batch.text.endIndex
                let part = String(batch.text[tokens[first].range.lowerBound..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !part.isEmpty { parts.append(part) }
            }
            if batch.batch == end?.batch { break }
        }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func tokens(_ value: String) -> [(word: String, range: Range<String.Index>)] {
        let expression = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+")
        return expression.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap {
            guard let range = Range($0.range, in: value) else { return nil }
            return (String(value[range]).lowercased(), range)
        }
    }
    private static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "er", "erm", "hmm", "mm", "ok", "okay", "so", "oh", "right", "well"]
    private static let hesitations: Set<String> = ["um", "umm", "uh", "uhh", "er", "erm"]
}
