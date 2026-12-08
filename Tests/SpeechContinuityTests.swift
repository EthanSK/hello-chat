import Foundation

@main struct SpeechContinuityTests {
    static func main() async {
        let live = SpeechFrameFreshness(liveSampleRate: 16_000)
        precondition(live.maximumAge == 2.048)
        precondition(live.accepts(capturedAt: 100, now: 101.45), "Preserve a complete short command burst")
        precondition(!live.accepts(capturedAt: 100, now: 126), "A delivered frame can expire outside the stream")
        precondition(!live.accepts(capturedAt: 100, now: .nan) && !live.accepts(capturedAt: .infinity, now: 101))
        precondition(!live.accepts(capturedAt: 102, now: 101), "Future capture clocks cannot grant command permission")
        precondition(SpeechFrameFreshness(liveSampleRate: nil).accepts(capturedAt: 100, now: 126), "Recorded fixtures retain their existing pacing")
        precondition(SpeechFrameFreshness.spokenAt(capturedAt: 100, hostNow: 101, wallNow: 1000, modelAge: 0.2) == 998.8,
                     "Receipts include queue/consume time as well as model-word age")
        await delayedFrame(live)
        var callScope = SpeechCallScope()
        precondition(!callScope.observe("a", known: true))
        precondition(!callScope.observe(nil, known: false), "Unknown does not fabricate an End")
        precondition(callScope.observe("b", known: true), "A replacement still retires old controls after an intervening unknown")
        precondition(!callScope.observe("b", known: true))
        precondition(callScope.observe(nil, known: true), "A proven End retires unstarted Voice controls")
        precondition(!callScope.observe("c", known: true), "A fresh initial call does not cancel its accepted wake")
        var timing = SpeechTimingTracker()
        _ = timing.update("hello", at: 1, supplied: nil)
        let later = timing.update("hello chat", at: 30, supplied: nil)
        precondition(later[0].start == 1 && later[1].start == 30, "Do not renew an earlier word when text grows")
        let correction = timing.update("hallo chat", at: 31, supplied: nil)
        precondition(correction[1].start == 30, "Earlier corrections preserve the suffix time")
        let native = timing.update("hello chat", at: 40, supplied: [("hello", 10, 10.3), ("chat", 10.5, 10.8)])
        precondition(native[0].start == 10 && native[1].start == 10.5, "Prefer model audio times to delayed callback time")
        let mismatch = timing.update("hello chat", at: 50, supplied: [("other", 49, 50)])
        precondition(mismatch.count == 2 && mismatch[0].word == "hello", "Misaligned timing cannot change recognized words")
        var boundary = SpeechContextBoundary()
        precondition(boundary.accepts(capturedAt: 0) && !boundary.takeReset())
        boundary.invalidate(at: 10)
        precondition(!boundary.accepts(capturedAt: 9), "Discard audio captured during Agent Flow recording")
        precondition(boundary.accepts(capturedAt: 10) && boundary.takeReset())
        precondition(!boundary.takeReset(), "Reset only once before fresh audio")
        boundary.invalidate(at: 12)
        precondition(!boundary.accepts(capturedAt: 11), "Reject an old inference that finishes after the ownership change")
        boundary.invalidate(at: 15)
        precondition(!boundary.accepts(capturedAt: 14) && boundary.accepts(capturedAt: 15))
        // Every captured frame exists: only the old queued frames are intentionally
        // excluded. The previous timestamp-only path reported two missing buffers.
        var intentional = SpeechContinuity(), replyBoundary = SpeechContextBoundary()
        precondition(intentional.admit(sequence: 0, capturedAt: 9, boundary: &replyBoundary)?.audioGap == false)
        replyBoundary.invalidate(at: 10, nextSequence: 3)
        precondition(intentional.admit(sequence: 1, capturedAt: 9.8, boundary: &replyBoundary) == nil)
        precondition(intentional.admit(sequence: 2, capturedAt: 9.9, boundary: &replyBoundary) == nil)
        let admitted = intentional.admit(sequence: 3, capturedAt: 10.1, boundary: &replyBoundary)
        precondition(admitted?.contextReset == true && admitted?.audioGap == false && intentional.missingFrames == 0)
        precondition(intentional.admit(sequence: 4, capturedAt: 10.2, boundary: &replyBoundary)?.contextReset == false)
        precondition(intentional.admit(sequence: 6, capturedAt: 10.4, boundary: &replyBoundary)?.audioGap == true,
                     "A later real post-boundary drop must still interrupt a reply")
        var firstMissing = SpeechContinuity(), missingBoundary = SpeechContextBoundary()
        missingBoundary.invalidate(at: 10, nextSequence: 3)
        let missing = firstMissing.admit(sequence: 5, capturedAt: 10.3, boundary: &missingBoundary)
        precondition(missing?.contextReset == true && missing?.audioGap == true && firstMissing.missingFrames == 2,
                     "Even the first new frame must reveal actual post-boundary loss")
        var tiedClock = SpeechContinuity(), tiedBoundary = SpeechContextBoundary()
        let cursor = SpeechCaptureCursor(clock: { 10 })
        let oldFrame = cursor.capture(), mark = cursor.boundary(), newFrame = cursor.capture()
        precondition(mark.sequence == 1 && mark.capturedAt == 10 && newFrame.sequence == 1)
        tiedBoundary.invalidate(at: mark.capturedAt, nextSequence: mark.sequence)
        precondition(tiedClock.admit(sequence: oldFrame.sequence, capturedAt: oldFrame.capturedAt, boundary: &tiedBoundary) == nil,
                     "The exact sequence cut also excludes old frames sharing the cutoff timestamp")
        precondition(tiedClock.admit(sequence: newFrame.sequence, capturedAt: newFrame.capturedAt, boundary: &tiedBoundary)?.audioGap == false)
        let parallelCursor = SpeechCaptureCursor(clock: { 20 })
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in _ = parallelCursor.capture() }
        precondition(parallelCursor.boundary().sequence == 1000, "Capture and boundary share one atomic sequence owner")
        let newSession = SpeechCaptureCursor(clock: { 30 })
        precondition(newSession.capture().sequence == 0, "A new physical capture session starts its own sequence")
        var ambient = SpeechContinuity(), noBoundary = SpeechContextBoundary()
        precondition(ambient.admit(sequence: 0, capturedAt: 1, boundary: &noBoundary)?.audioGap == false)
        precondition(ambient.admit(sequence: 1, capturedAt: 2, boundary: &noBoundary)?.contextReset == false)
        precondition(ambient.admit(sequence: 4, capturedAt: 3, boundary: &noBoundary)?.audioGap == true,
                     "Ordinary ambient overflow keeps the existing recovery policy")
        replyBoundary.invalidate(at: 12, nextSequence: 10)
        replyBoundary.invalidate(at: 13, nextSequence: 12)
        precondition(intentional.admit(sequence: 11, capturedAt: 13, boundary: &replyBoundary) == nil)
        precondition(intentional.admit(sequence: 12, capturedAt: 13, boundary: &replyBoundary)?.audioGap == false,
                     "The newest context cut owns both its clock and sequence")
        var silent = AudioProgressWatchdog(now: 0)
        for time in stride(from: 1.0, through: 120.0, by: 1) {
            silent.captured(at: time); silent.processed(at: time)
            precondition(silent.stalled(at: time) == nil, "Silent audio is not a stalled pipeline")
        }
        var lostCapture = AudioProgressWatchdog(now: 10)
        precondition(lostCapture.stalled(at: 24.9) == nil)
        precondition(lostCapture.stalled(at: 25) == "capture")
        precondition(lostCapture.stalled(at: 45) == nil, "Only one recovery per session")
        var stalledWorker = AudioProgressWatchdog(now: 0)
        stalledWorker.captured(at: 14)
        precondition(stalledWorker.stalled(at: 15) == "processing")
        stalledWorker.processed(at: 15.2)
        precondition(stalledWorker.stalled(at: 15.35) == nil, "A completed local recovery makes the pending restart obsolete")
        precondition(stalledWorker.stalled(at: 31) == "capture", "A separate later stall still has a recovery owner")
        var resumed = AudioProgressWatchdog(now: 50)
        resumed.captured(at: 60); resumed.processed(at: 60)
        precondition(resumed.stalled(at: 64) == nil, "New session resets timeout")
        // Fable finding 1, with no added wait: the owner's existing 350 ms check counts the
        // loop's real progress after the stall, not only a fully published frame. — Claude Opus 5.5
        var heldActor = AudioProgressWatchdog(now: 0)
        heldActor.captured(at: 25.9)
        precondition(heldActor.stalled(at: 26) == "processing")
        precondition(!heldActor.recovered(since: 26), "The stall report itself proves nothing")
        heldActor.advanced(at: 26.2)  // the loop took the next frame; reset and inference still to come
        precondition(heldActor.recovered(since: 26), "Real loop progress within 350 ms: the restart is skipped")
        precondition(!heldActor.recovered(since: 26.2), "Progress counts only after the stall time")
        precondition(heldActor.stalled(at: 40) == nil, "Re-armed from that progress, not from the old frame")
        heldActor.captured(at: 41)
        precondition(heldActor.stalled(at: 41.2) == "processing",
                     "Still nothing published 15 s after the progress: a later genuine stall is reported")
        heldActor.processed(at: 41.5)
        precondition(heldActor.stalled(at: 50) == nil, "A published frame is healthy")
        // A never-returning decoder: no progress, so the owner restarts, and only once.
        var stuckBackend = AudioProgressWatchdog(now: 0)
        stuckBackend.captured(at: 25.9)
        precondition(stuckBackend.stalled(at: 26) == "processing")
        stuckBackend.captured(at: 26.3)
        precondition(!stuckBackend.recovered(since: 26), "Capture alone is not processing progress")
        precondition(stuckBackend.stalled(at: 60) == nil, "One restart request per stall without progress")
        // Progress before the stall never counts as recovery from it.
        var early = AudioProgressWatchdog(now: 0)
        early.advanced(at: 10)
        precondition(early.stalled(at: 15) == "capture")
        precondition(!early.recovered(since: 15))
        var continuity = SpeechContinuity()
        precondition(!continuity.hasGap(sequence: 0))
        precondition(!continuity.hasGap(sequence: 1))
        precondition(continuity.hasGap(sequence: 9))
        precondition(!continuity.hasGap(sequence: 10))
        // At 48 kHz a simulated 1.45s stall overflows the former 12-buffer queue. Preserve
        // the command's last word, then verify a longer stall still drops stale input.
        let capacity = SpeechContinuity.liveBufferCount(sampleRate: 48_000)
        precondition(capacity == 24 && SpeechContinuity.liveBufferCount(sampleRate: 96_000) == 47)
        let (burst, input) = AsyncStream<UInt64>.makeStream(bufferingPolicy: .bufferingNewest(capacity))
        for frame in 0..<17 { if case .dropped = input.yield(UInt64(frame)) { fatalError("Dropped command audio") } }
        input.finish()
        var burstFrames = [UInt64]()
        for await frame in burst { burstFrames.append(frame) }
        precondition(burstFrames == (0..<17).map(UInt64.init))
        var lost = SpeechContinuity()
        precondition(!lost.hasGap(sequence: 0) && lost.hasGap(sequence: 4) && lost.missingFrames == 3)
        // Exercise the same queue policy with an actual dropped-buffer event.
        let (stream, continuation) = AsyncStream<UInt64>.makeStream(bufferingPolicy: .bufferingNewest(2))
        continuation.yield(0); continuation.yield(1)
        if case .dropped(let old) = continuation.yield(2) { precondition(old == 0) }
        else { fatalError("Expected stale audio to be dropped") }
        continuation.finish()
        var detector = SpeechContinuity(), resets = 0, received: [UInt64] = []
        for await value in stream {
            if detector.hasGap(sequence: value) { resets += 1 }
            received.append(value)
        }
        precondition(received == [1, 2] && resets == 1)
        // Reproduce the live failure: resetting takes long enough for more
        // input to overflow. Those queued gaps belong to the same recovery.
        var slowReset = SpeechContinuity()
        precondition(!slowReset.hasGap(sequence: 0))
        precondition(slowReset.hasGap(sequence: 15))
        slowReset.resetCompleted(at: 3)
        for capturedAt in [1.0, 1.5, 2.9] {
            precondition(!slowReset.accepts(capturedAt: capturedAt), "Do not decode stale recovery backlog")
        }
        precondition(slowReset.accepts(capturedAt: 3))
        precondition(!slowReset.hasGap(sequence: 42), "First fresh frame must not trigger another reset")
        precondition(!slowReset.hasGap(sequence: 43))
        precondition(slowReset.hasGap(sequence: 47), "A later independent drop must still reset recognition")
        slowReset.resetCompleted(at: 5)
        precondition(!slowReset.accepts(capturedAt: 4.9) && slowReset.accepts(capturedAt: 5.1))
        precondition(!slowReset.hasGap(sequence: 60) && !slowReset.hasGap(sequence: 61))
        var throttle = CaptureRestartThrottle()
        for time in [0.0, 0.5, 1.0] {
            precondition(throttle.delay(at: time) == 0)
            throttle.started(at: time)
        }
        precondition(throttle.delay(at: 1.5) == 8.5)
        precondition(throttle.delay(at: 2) == 8, "A cancelled request must not push the deadline out")
        precondition(throttle.delay(at: 10) == 0)
        throttle.started(at: 10)
        precondition(throttle.delay(at: 10.1) > 0)
        precondition(throttle.delay(at: 20) == 0)
        let timeout = NSError(domain: "com.apple.CoreML", code: 0)
        precondition(SpeechRecovery.isTransient(timeout))
        precondition(SpeechRecovery.isTransient(NSError(domain: "wrapper", code: 1,
            userInfo: [NSUnderlyingErrorKey: timeout])))
        precondition(!SpeechRecovery.isTransient(NSError(domain: "configuration", code: 1)))
        var recovery = SpeechRecovery()
        for _ in 0..<3 { precondition(recovery.retry()) }
        precondition(!recovery.retry(), "Persistent failure must not cause unlimited model reloads")
        // A successful prepare alone is insufficient: a model can fail on its
        // first prediction. Only sustained processed audio restores retries.
        recovery.processed(at: 100)
        recovery.processed(at: 114.9)
        precondition(recovery.attempts == 3)
        recovery.processed(at: 115)
        precondition(recovery.attempts == 0 && recovery.retry())
        precondition(!SpeechRecovery.isTransient(CancellationError()))
        recovery = SpeechRecovery() // Eligible dock/wake/manual restart.
        precondition(recovery.retry())
        print("Passed audio backlog recovery checks: bounded newest buffers, dropped-frame detection, one reset and continued processing. No capture, playback or Voice calls used.")
    }

    // Real AsyncStream backpressure and suspended consumer, with injected time and
    // the production admission/freshness policy. No audio backend is opened. — GPT-6.1 Sol
    static func delayedFrame(_ freshness: SpeechFrameFreshness) async {
        let clock = Clock(), entered = Latch(), release = Latch(), recovered = Latch()
        let (stream, input) = AsyncStream<(UInt64, Double)>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let consumer = Task {
            var boundary = SpeechContextBoundary(), continuity = SpeechContinuity()
            var dispatched = 0, resets = 0
            for await (sequence, capturedAt) in stream {
                guard let admission = continuity.admit(sequence: sequence, capturedAt: capturedAt, boundary: &boundary) else { continue }
                if admission.contextReset || admission.audioGap { resets += 1 }
                guard freshness.accepts(capturedAt: capturedAt, now: clock.now) else { continue }
                if sequence == 0 { await entered.open(); await release.wait() }
                guard freshness.accepts(capturedAt: capturedAt, now: clock.now) else {
                    boundary.invalidate(at: clock.now, nextSequence: 104)
                    await recovered.open(); continue
                }
                dispatched += 1
            }
            return (dispatched, resets)
        }
        input.yield((0, 0)); await entered.wait()
        clock.now = 26
        for sequence in 1..<104 { input.yield((UInt64(sequence), 26)) }
        await release.open(); await recovered.wait()
        input.yield((104, 26)); input.finish()
        let result = await consumer.value
        precondition(result.0 == 1 && result.1 == 1, "Zero stale effects, one local reset, one fresh command after a 26-second held frame")
        let cursor = SpeechCaptureCursor(clock: { clock.now })
        _ = cursor.capture()
        for level in 0..<1000 {
            precondition(cursor.offerMeter(.init(rmsAmplitude: Double(level), peakAmplitude: Double(level), capturedAt: 26)) == (level == 0), "Only one pending meter task during a UI stall")
        }
        clock.now = 52
        precondition(cursor.lastCapturedAt == 26 && cursor.takeMeter()?.rmsAmplitude == 999, "A delayed meter cannot renew capture time")
        precondition(cursor.offerMeter(.init(rmsAmplitude: 1, peakAmplitude: 1, capturedAt: 26)), "The next real meter update may schedule again")
        precondition(SpeechHandoffBoundary.isQuiet(quietSeconds: 2, hasWords: false, lastWordEnd: nil, inputTime: nil, pauseSeconds: 2), "Actual quiet without words can hand off")
        precondition(!SpeechHandoffBoundary.isQuiet(quietSeconds: 1.9, hasWords: false, lastWordEnd: nil, inputTime: nil, pauseSeconds: 2), "No extra early-quiet threshold")
        precondition(!SpeechHandoffBoundary.isQuiet(quietSeconds: 8, hasWords: true, lastWordEnd: 9.9, inputTime: 10, pauseSeconds: 2), "Soft recognized speech still protects the boundary despite low RMS")
        precondition(SpeechHandoffBoundary.isQuiet(quietSeconds: 3, hasWords: true, lastWordEnd: 8, inputTime: 10, pauseSeconds: 2), "Existing word-clock pause permits handoff")
        precondition(!SpeechHandoffBoundary.isQuiet(quietSeconds: 8, hasWords: true, lastWordEnd: nil, inputTime: 10, pauseSeconds: 2), "Untimed words cannot be invented as quiet")
        precondition(!SpeechHandoffBoundary.isQuiet(quietSeconds: 8, hasWords: true, lastWordEnd: 11, inputTime: 10, pauseSeconds: 2), "Reversed word clock cannot authorize handoff")
        let handoff = SpeechCaptureCursor(clock: { clock.now })
        let complete = handoff.captureIfOpen()!
        clock.now += 1
        let newer = handoff.captureIfOpen()!
        precondition(!handoff.claimHandoff(processedAt: complete.capturedAt), "New captured audio defeats an older commit")
        precondition(handoff.claimHandoff(processedAt: newer.capturedAt), "Only the latest fully committed frame can claim handoff")
        precondition(handoff.handoffAt == clock.now && handoff.lastCapturedAt == newer.capturedAt, "Handoff has its own measured gap clock")
        precondition(handoff.captureIfOpen() == nil, "No later frame is silently represented as committed")
        precondition(!handoff.claimHandoff(processedAt: newer.capturedAt), "One capture ownership handoff only")
    }
}

private actor Latch {
    private var ready = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !ready { await withCheckedContinuation { waiters.append($0) } } }
    func open() { ready = true; let pending = waiters; waiters = []; pending.forEach { $0.resume() } }
}
private final class Clock: @unchecked Sendable {
    private let lock = NSLock(); private var time = 0.0
    var now: Double {
        get { lock.lock(); defer { lock.unlock() }; return time }
        set { lock.lock(); defer { lock.unlock() }; time = newValue }
    }
}
