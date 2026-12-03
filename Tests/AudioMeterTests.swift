// Actual amplitude/clock/display checks without a microphone, audio device,
// native window or Voice call. — GPT-6.1 Sol
import Foundation
import Combine

@main enum AudioMeterTests {
    @MainActor static func main() {
        var accumulator = InputAudioLevelAccumulator()
        for index in 0..<100 { accumulator.add(0.125, capturedAt: Double(index) / 1000) }
        let known = accumulator.take(capturedAt: 0.1)
        precondition(abs((known.rmsDBFS ?? 0) - -18.0617997398) < 0.000001)
        precondition(known.peakAmplitude == 0.125)
        precondition(known.windowStartedAt == 0, "The window retains its first callback, not only its last")
        precondition(accumulator.take(capturedAt: 0.2).rmsAmplitude == 0, "Taking a window resets its energy")
        for sample in [Float(0), 1, 0, -1] { accumulator.add(sample, capturedAt: 1) }
        let fullScalePeak = accumulator.take(capturedAt: 1)
        precondition(abs((fullScalePeak.rmsDBFS ?? 0) - -3.0102999566) < 0.000001)
        precondition(fullScalePeak.peakDBFS == 0)
        accumulator.add(.nan, capturedAt: 2)
        precondition(!accumulator.take(capturedAt: 2).isValid)
        precondition(InputAudioLevel.silence(at: 0).rmsDBFS == -.infinity)
        precondition(MicrophoneMeterScale.fraction(-60) == 0 && MicrophoneMeterScale.fraction(0) == 1)
        precondition(abs(MicrophoneMeterScale.fraction(-40) - 1.0/3) < 0.000001)
        precondition(abs(MicrophoneMeterScale.fraction(-20) - 2.0/3) < 0.000001)
        precondition(MicrophoneMeterScale.fraction(.nan) == 0)

        let meter = AudioMeter()
        var publications = 0
        let subscription = meter.objectWillChange.sink { publications += 1 }
        meter.show(.init(rmsAmplitude: 0.125, peakAmplitude: 0.25, capturedAt: 10), now: 10)
        precondition(abs(meter.display.shownDBFS - -18.0617997398) < 0.000001, "Rise is immediate")
        meter.show(.init(rmsAmplitude: 0.01, peakAmplitude: 0.02, capturedAt: 10.1), now: 10.1)
        precondition(abs(meter.display.shownDBFS - -22.8617997398) < 0.000001, "Fall follows elapsed time, not callback count")
        precondition(meter.display.rmsDBFS == -40, "The number always shows actual input, not the decaying bar")
        meter.show(.silence(at: 10.2), now: 10.2)
        precondition(meter.display.rmsDBFS == -.infinity && meter.display.shownDBFS == -60)
        meter.show(.init(rmsAmplitude: 0.1, peakAmplitude: 1, capturedAt: 11), now: 11)
        precondition(meter.display.clipping)
        let oldPeak = InputAudioLevel(rmsAmplitude: 0.1, peakAmplitude: 1, capturedAt: 11)
        let coalesced = InputAudioLevel(rmsAmplitude: 0.01, peakAmplitude: 0.02, capturedAt: 11.4,
                                       windowStartedAt: 11.3).preservingPeak(from: oldPeak)
        precondition(coalesced.peakCapturedAt == 11 && coalesced.peakAmplitude == 1)
        precondition(coalesced.windowStartedAt == 11.3, "An older held peak does not replace the current RMS window clock")
        meter.show(coalesced, now: 11.5)
        precondition(meter.display.clipping)
        meter.show(.init(rmsAmplitude: 0.01, peakAmplitude: 0.02, capturedAt: 11.7), now: 11.7)
        precondition(!meter.display.clipping, "An old peak cannot renew itself when consumed")
        let expired = InputAudioLevel(rmsAmplitude: 0.01, peakAmplitude: 0.02, capturedAt: 12).preservingPeak(from: oldPeak)
        precondition(expired.peakAmplitude == 0.02)
        let current = meter.display
        meter.show(oldPeak, now: 12)
        precondition(meter.display == current, "Out-of-order data cannot replace newer input")
        meter.show(.init(rmsAmplitude: 0.1, peakAmplitude: 0.2, capturedAt: 13), now: 14)
        precondition(meter.display.rmsDBFS == nil, "Stale input is unavailable, not fresh silence")
        meter.reset()
        let before = publications
        meter.reset()
        precondition(publications == before, "Unchanged resets do not publish")
        meter.show(.init(rmsAmplitude: 0.1, peakAmplitude: 0.2, capturedAt: 100), now: 100)
        let publication = meter.publication
        let unchangedCount = publications
        meter.show(.init(rmsAmplitude: 0.1, peakAmplitude: 0.2, capturedAt: 100.1), now: 100.1)
        precondition(meter.publication?.sequence == publication?.sequence && publications == unchangedCount,
                     "Passive timing must not create publications for an unchanged level")
        meter.reset()
        precondition(meter.publication == nil, "A reset cannot retain a pending draw sample")

        let timing = AudioMeter.Timing()
        precondition(timing.published(capturedAt: .nan, at: 20) == nil)
        precondition(timing.published(capturedAt: 21, at: 20) == nil)
        precondition(timing.published(capturedAt: 20, at: 20.01, windowStartedAt: 20.1) == nil)
        let first = timing.published(capturedAt: 20, at: 20.01, windowStartedAt: 19.91)!
        timing.drawn(first, at: 20.03, foreground: false)
        precondition(timing.captureToPublication.count == 1)
        precondition(abs(timing.captureToPublication.total - 10) < 0.000001)
        precondition(abs(timing.background.publicationToDraw.total - 20) < 0.000001)
        precondition(abs(timing.background.captureToDraw.total - 30) < 0.000001)
        precondition(abs(timing.sampleWindow.total - 90) < 0.000001)
        precondition(abs(timing.background.firstCallbackToDraw.total - 120) < 0.000001,
                     "The diagnostic separates the existing RMS window from UI delivery and paint")
        timing.drawn(first, at: 20.2, foreground: true)
        precondition(timing.foreground.captureToDraw.count == 0, "Animation repaints do not invent extra samples")
        let second = timing.published(capturedAt: 21, at: 21.02)!
        timing.drawn(second, at: 21.01, foreground: true)
        precondition(timing.foreground.captureToDraw.count == 0, "A draw cannot predate its publication")
        timing.drawn(second, at: 21.04, foreground: true)
        precondition(timing.foreground.captureToDraw.count == 1)
        precondition(abs(timing.foreground.captureToDraw.total - 40) < 0.000001)
        timing.drawn(first, at: 22, foreground: false)
        precondition(timing.background.captureToDraw.count == 1, "An older paint cannot replace a newer measured frame")
        let retained = timing.published(capturedAt: 22, at: 22.01, windowStartedAt: 21.91)!
        timing.drawn(retained, at: 23, foreground: false)
        precondition(timing.lateOrRevealed.count == 1 && timing.background.captureToDraw.count == 1,
                     "A late or newly revealed frame is reported separately, not credited as a measured renderer stall")
        precondition((try? JSONSerialization.data(withJSONObject: timing.fields)) != nil)
        precondition((try? JSONSerialization.data(withJSONObject: AudioMeter.Timing().fields)) != nil,
                     "Empty summaries remain valid JSON with explicit missing timings")
        withExtendedLifetime(subscription) {}
        print("Passed actual RMS/dBFS, scale, silence, clipping, capture-clock peak hold, release, unchanged publication and passive timing/deduplication checks.")
    }
}
