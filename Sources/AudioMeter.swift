// Only the Command microphone meter observes these publications. Actual input
// RMS/peak readings never invalidate the transcript or whole window. — GPT-6.1 Sol
import Combine
import Foundation

@MainActor final class AudioMeter: ObservableObject {
    struct Display: Equatable {
        var rmsDBFS: Double?
        var shownDBFS = MicrophoneMeterScale.minimumDBFS
        var peakDBFS: Double?
        var clipping = false
    }
    @Published private(set) var display = Display()
    private var previousCapture: Double?
    private var peakUntil = -Double.infinity
    private var clipUntil = -Double.infinity

    // Refactor of AudioMeter.show’s percentage easing. Rise is immediate; fall is
    // measured in dB per second. Peak/clip hold keeps the original capture clock.
    // No timer, sleep, recognition change or additional UI-task producer. — GPT-6.1 Sol
    func show(_ reading: InputAudioLevel, now: Double = ProcessInfo.processInfo.systemUptime) {
        if let previousCapture, reading.capturedAt < previousCapture { return }
        guard reading.isValid, reading.capturedAt <= now,
              now - reading.capturedAt <= MicrophoneMeterScale.maximumReadingAge,
              let db = reading.rmsDBFS else { reset(); return }
        let elapsed = max(0, reading.capturedAt - (previousCapture ?? reading.capturedAt))
        previousCapture = reading.capturedAt
        let target = min(0, max(MicrophoneMeterScale.minimumDBFS, db))
        var next = display
        next.rmsDBFS = db
        next.shownDBFS = db.isFinite ? max(target, display.shownDBFS - MicrophoneMeterScale.releaseDBPerSecond * elapsed)
            : MicrophoneMeterScale.minimumDBFS
        let expires = reading.peakCapturedAt + MicrophoneMeterScale.peakHoldSeconds
        if let peak = reading.peakDBFS, peak.isFinite, peak >= MicrophoneMeterScale.minimumDBFS, expires > now {
            let higher = next.peakDBFS.map { peak >= $0 } ?? true
            if higher || peakUntil <= now {
                next.peakDBFS = peak; peakUntil = expires
            }
        } else if peakUntil <= now { next.peakDBFS = nil }
        if reading.peakAmplitude >= 1, expires > now { clipUntil = max(clipUntil, expires) }
        next.clipping = clipUntil > now
        if next != display { display = next }
    }
    func reset() {
        previousCapture = nil; peakUntil = -.infinity; clipUntil = -.infinity
        if display != Display() { display = Display() }
    }
}
