import Foundation

// Prefer audio timestamps. If a backend omits them, retain the first observed
// time of unchanged words across revisions so appending "chat" cannot renew
// an old "hello". Context resets discard this bounded transcript state.
struct SpeechTimingTracker {
    private var previous: [(word: String, start: Double, end: Double)] = []
    mutating func update(_ text: String, at time: Double,
                         supplied: [(word: String, start: Double, end: Double)]?) -> [(word: String, start: Double, end: Double)] {
        let words = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if let supplied, supplied.map(\.word) == words {
            previous = supplied
            return supplied
        }
        let prefix = zip(words, previous).prefix { $0.0 == $0.1.word }.count
        var result = Array(previous.prefix(prefix))
        result += words.dropFirst(prefix).map { (word: $0, start: time, end: time) }
        // Preserve a stable suffix when an earlier word is corrected.
        var index = words.count - 1, oldIndex = previous.count - 1
        while index >= prefix, oldIndex >= prefix, words[index] == previous[oldIndex].word {
            result[index] = previous[oldIndex]; index -= 1; oldIndex -= 1
        }
        previous = result
        return result
    }
}

// Ethan's "self recover": retry transient local model failures, but do not
// spin forever when Core ML is unavailable. Real audio progress replenishes
// the budget; a dock/wake or explicit user change can start another episode.
struct SpeechRecovery {
    private(set) var attempts = 0
    private var healthySince: Double?
    mutating func retry() -> Bool {
        healthySince = nil
        guard attempts < 3 else { return false }
        attempts += 1
        return true
    }
    mutating func processed(at now: Double) {
        if healthySince == nil { healthySince = now }
        if now - healthySince! >= 15 { attempts = 0 }
    }
    static func isTransient(_ error: Error) -> Bool {
        var error = error as NSError
        // Core ML can wrap the device-service timeout in an underlying error.
        for _ in 0..<8 {
            if error.domain == "com.apple.CoreML" { return true }
            guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
                  underlying !== error else { return false }
            error = underlying
        }
        return false
    }
}

// Changing recording ownership invalidates both queued audio and an inference
// already in flight. Reset once at the first new frame, without reloading models.
struct SpeechContextBoundary {
    private var cutoff = -Double.infinity
    private var resetPending = false
    private(set) var nextSequence: UInt64?
    mutating func invalidate(at time: Double, nextSequence: UInt64? = nil) {
        cutoff = time; resetPending = true; self.nextSequence = nextSequence
    }
    func accepts(capturedAt time: Double) -> Bool { time >= cutoff }
    func accepts(sequence: UInt64, capturedAt time: Double) -> Bool {
        accepts(capturedAt: time) && nextSequence.map { sequence >= $0 } != false
    }
    mutating func takeReset() -> Bool {
        let value = resetPending; resetPending = false; return value
    }
}

// Snapshot the existing producer's clock and next frame together. A frame published
// after a boundary can otherwise be mistaken for deliberately discarded old audio. — GPT-6.1 Sol
final class SpeechCaptureCursor: @unchecked Sendable {
    struct Mark { let sequence: UInt64; let capturedAt: Double }
    private let lock = NSLock()
    private var next: UInt64 = 0
    private var latest: Double?
    private var handoff: Double?
    private var meter: InputAudioLevel?
    private let clock: () -> Double
    init(clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }
    func capture() -> Mark {
        lock.lock(); defer { lock.unlock() }
        return nextMark()
    }
    func captureIfOpen() -> Mark? {
        lock.lock(); defer { lock.unlock() }
        guard handoff == nil else { return nil }
        return nextMark()
    }
    private func nextMark() -> Mark {
        let mark = Mark(sequence: next, capturedAt: clock())
        latest = mark.capturedAt
        next &+= 1
        return mark
    }
    // Freeze only if the fully committed result is STILL the latest producer
    // frame. New audio racing the quit guard refuses handoff instead of being
    // mistaken for already processed speech. No queue replay or second capture.
    func claimHandoff(processedAt: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard processedAt.isFinite, latest == processedAt, handoff == nil else { return false }
        handoff = clock()
        return true
    }
    var handoffAt: Double? { lock.lock(); defer { lock.unlock() }; return handoff }
    func boundary() -> Mark {
        lock.lock(); defer { lock.unlock() }
        return Mark(sequence: next, capturedAt: clock())
    }
    var lastCapturedAt: Double? {
        lock.lock(); defer { lock.unlock() }; return latest
    }
    // At most one pending UI meter task. The producer retains the current level
    // and capture clock while MainActor is busy, rather than queuing old meters.
    func offerMeter(_ level: InputAudioLevel) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let needsTask = meter == nil; meter = level.preservingPeak(from: meter); return needsTask
    }
    func takeMeter() -> InputAudioLevel? {
        lock.lock(); defer { lock.unlock() }
        defer { meter = nil }; return meter
    }
}

// A delivered frame can outlive the bounded stream while its consumer is suspended.
// Use the SAME existing live-buffer horizon at every asynchronous publication edge.
// Found by GPT-6.2 Astra; implemented by GPT-6.1 Sol. — GPT-6.1 Sol
struct SpeechFrameFreshness {
    let maximumAge: Double?
    init(liveSampleRate: Double?) {
        maximumAge = liveSampleRate.map { Double(SpeechContinuity.liveBufferCount(sampleRate: $0)) * Double(SpeechContinuity.captureFrames) / $0 }
    }
    func accepts(capturedAt: Double, now: Double) -> Bool {
        guard capturedAt.isFinite, now.isFinite, now >= capturedAt else { return false }
        return maximumAge.map { now - capturedAt <= $0 } ?? true
    }
    static func spokenAt(capturedAt: Double?, hostNow: Double, wallNow: Double, modelAge: Double) -> Double {
        wallNow - max(0, capturedAt.map { hostNow - $0 } ?? 0) - max(0, modelAge)
    }
    // Extracted from GateModel.reserveSpeech's dispatchBefore calculation so the
    // real speech-admission clock can be exercised without capture or dispatch. — GPT-6.1 Sol
    static func commandDeadline(frameDeadline: Double?, modelAge: Double, finalizationPause: Double = 0) -> Double? {
        guard modelAge.isFinite, finalizationPause.isFinite, finalizationPause >= 0 else { return -.infinity }
        // Argument-taking commands wait for the model's existing finalization pause.
        // Account for that deliberate pause, while retaining BOTH the captured frame's
        // original queue horizon and a bounded word age. A long stall stays expired.
        return frameDeadline.map { $0 - max(0, modelAge - finalizationPause) }
    }
}

// A quiet RMS reading alone can still contain softly spoken recognized words.
// Update handoff uses both existing audio quiet and the actual word/input clock,
// with the recognizer's existing pause threshold supplied by its owner. No new
// capture, delay, timer or ordinary command admission rule is added. — Codex
enum SpeechHandoffBoundary {
    static func isQuiet(quietSeconds: Double, hasWords: Bool, lastWordEnd: Double?,
                        inputTime: Double?, pauseSeconds: Double) -> Bool {
        guard pauseSeconds.isFinite, pauseSeconds > 0, quietSeconds.isFinite,
              quietSeconds >= pauseSeconds else { return false }
        guard hasWords else { return true }
        guard let lastWordEnd, let inputTime, lastWordEnd.isFinite, inputTime.isFinite,
              inputTime >= lastWordEnd else { return false }
        return inputTime - lastWordEnd >= pauseSeconds
    }
}

// Retain the last KNOWN call through an unknown read. A proven End/replacement
// invalidates only unstarted Voice controls; the observer never toggles anything. — GPT-6.1 Sol
struct SpeechCallScope {
    private var call: String?
    mutating func observe(_ next: String?, known: Bool) -> Bool {
        guard known else { return false }
        defer { call = next }
        return call != nil && call != next
    }
}

// Watch frame progress, never recognized words: silence is valid live audio.
// One recovery per session prevents a stalled source from spamming restarts.
//
// Fable finding 1 (8 Dec), with NO added wait. — Claude Opus 5.5
//
// The bug: after a long MainActor stall the watchdog asks its owner to restart. The owner's
// existing 350 ms check asked only whether a frame had been fully published since. A healthy
// listener needs up to 256 ms for the next frame, ~104 ms for the decoder reset and one
// inference before it publishes, so it was torn down and reloaded.
//
// The fix keeps that same 350 ms check but counts real loop progress as recovery:
// `advanced(at:)` is called by the listener's own loop when it takes the next frame for its
// current capture. That proves every decoder call before it returned, so the loop is no
// longer stuck, even before fresh words are published. The watchdog's own discard never
// calls it, so a stall can't prove its own recovery. A never-returning decoder, or capture
// that delivers nothing, makes no progress and still gets the original restart.
//
// Staying armed: stall detection still needs a fully PUBLISHED frame (`processedAt`), so a
// loop that only discards stale frames is not called healthy. After a report, the first real
// progress re-arms detection from that moment. If the loop then stops publishing again for
// the full timeout, a new stall is reported. Without any progress there is still exactly one
// report per capture.
struct AudioProgressWatchdog {
    private var captureAt: Double
    private var processedAt: Double
    private var advancedAt = -Double.infinity
    private var reported = false
    private var rearmedAt = -Double.infinity
    init(now: Double) { captureAt = now; processedAt = now }
    mutating func captured(at now: Double) { captureAt = now }
    mutating func processed(at now: Double) { processedAt = now; advancedAt = max(advancedAt, now); reported = false }
    mutating func advanced(at now: Double) {
        advancedAt = max(advancedAt, now)
        if reported { reported = false; rearmedAt = now }
    }
    func recovered(since time: Double) -> Bool { max(processedAt, advancedAt) > time }
    mutating func stalled(at now: Double, timeout: Double = 15) -> String? {
        guard !reported, now - max(processedAt, rearmedAt) >= timeout else { return nil }
        reported = true
        return now - captureAt >= timeout ? "capture" : "processing"
    }
}

// A bounded newest-audio queue can skip buffers when the Mac is temporarily
// busy. Reset recognition across that gap rather than combining unrelated
// pieces of speech or permanently disabling the detector.
struct SpeechContinuity {
    struct Admission { let contextReset: Bool; let audioGap: Bool }
    // Hold two seconds of already captured live audio during brief CPU stalls.
    // An empty queue delivers immediately. Longer overruns still reset recognition.
    static let captureFrames: UInt32 = 4096
    static func liveBufferCount(sampleRate: Double) -> Int {
        Int(min(128, max(2, ceil(sampleRate * 2 / Double(captureFrames)))))
    }
    private(set) var missingFrames: UInt64 = 0
    private var next: UInt64? = 0
    private var discardBefore = -Double.infinity
    // Intentional context disposal is not capture loss. Rebase to the boundary's
    // exact producer cursor, so real loss AFTER that boundary still cancels replies.
    // Found and fixed by GPT-6.1 Sol.
    mutating func admit(sequence: UInt64, capturedAt: Double, boundary: inout SpeechContextBoundary) -> Admission? {
        guard boundary.accepts(sequence: sequence, capturedAt: capturedAt), accepts(capturedAt: capturedAt) else { return nil }
        let reset = boundary.takeReset()
        if reset, let expected = boundary.nextSequence { next = expected }
        return Admission(contextReset: reset, audioGap: hasGap(sequence: sequence))
    }
    func accepts(capturedAt time: Double) -> Bool { time >= discardBefore }
    mutating func resetCompleted(at time: Double) {
        // A slow model reset can itself overflow the bounded input queue.
        // Discard that backlog and rebase on the first fresh frame, rather
        // than repeatedly resetting for audio lost during the same recovery.
        discardBefore = time
        next = nil
    }
    mutating func hasGap(sequence: UInt64) -> Bool {
        defer { next = sequence &+ 1 }
        missingFrames = next.flatMap { sequence >= $0 ? sequence - $0 : nil } ?? 0
        guard let next else { return false }
        return sequence != next
    }
}

// Bound model reloads even if the OS keeps changing its default audio route.
// A cancelled/debounced request does not consume an attempt.
struct CaptureRestartThrottle {
    private var starts: [Double] = []
    mutating func delay(at now: Double) -> Double {
        starts.removeAll { $0 <= now - 10 }
        return starts.count < 3 ? 0 : max(0, starts[0] + 10 - now)
    }
    mutating func started(at now: Double) {
        starts.removeAll { $0 <= now - 10 }
        starts.append(now)
    }
}
