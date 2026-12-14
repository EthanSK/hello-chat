// Actual selected-input amplitude for the Command microphone meter. Samples stay
// in the existing capture path; only level and band summaries reach the UI. — GPT-6.1 Sol
import Foundation

struct InputAudioLevel: Equatable, Sendable {
    let rmsAmplitude: Double
    let peakAmplitude: Double
    let capturedAt: Double
    let windowStartedAt: Double
    let peakCapturedAt: Double
    let isValid: Bool
    var bandPower = SIMD8<Double>.zero

    init(rmsAmplitude: Double, peakAmplitude: Double, capturedAt: Double,
         peakCapturedAt: Double? = nil, isValid: Bool = true, windowStartedAt: Double? = nil) {
        let peakTime = peakCapturedAt ?? capturedAt
        let windowStart = windowStartedAt ?? capturedAt
        self.isValid = isValid && rmsAmplitude.isFinite && rmsAmplitude >= 0
            && peakAmplitude.isFinite && peakAmplitude >= 0 && capturedAt.isFinite
            && peakTime.isFinite && peakTime <= capturedAt
            && windowStart.isFinite && windowStart <= capturedAt
        self.rmsAmplitude = self.isValid ? rmsAmplitude : 0
        self.peakAmplitude = self.isValid ? peakAmplitude : 0
        self.capturedAt = capturedAt.isFinite ? capturedAt : 0
        self.windowStartedAt = windowStart.isFinite ? windowStart : self.capturedAt
        self.peakCapturedAt = peakTime.isFinite ? peakTime : self.capturedAt
    }
    var rmsDBFS: Double? { isValid ? decibels(rmsAmplitude) : nil }
    var peakDBFS: Double? { isValid ? decibels(peakAmplitude) : nil }
    static func silence(at time: Double) -> Self { .init(rmsAmplitude: 0, peakAmplitude: 0, capturedAt: time) }

    // Preserve a recent peak while the existing single UI task is pending. Its
    // original capture time survives; consuming it cannot renew an old clip. — GPT-6.1 Sol
    func preservingPeak(from previous: Self?) -> Self {
        guard let previous, previous.isValid, isValid, previous.peakAmplitude > peakAmplitude,
              capturedAt >= previous.peakCapturedAt,
              capturedAt - previous.peakCapturedAt <= MicrophoneMeterScale.peakHoldSeconds else { return self }
        var merged = Self(rmsAmplitude: rmsAmplitude, peakAmplitude: previous.peakAmplitude,
            capturedAt: capturedAt, peakCapturedAt: previous.peakCapturedAt, windowStartedAt: windowStartedAt)
        merged.bandPower = bandPower
        return merged
    }
    private func decibels(_ amplitude: Double) -> Double { amplitude > 0 ? 20 * log10(amplitude) : -.infinity }
}

// One display scale: 0 dBFS is full-scale amplitude, not the previous RMS×8
// percentage. The brief peak hold affects display only, never recognition. — GPT-6.1 Sol
enum MicrophoneMeterScale {
    // The installed unfocused bar spent about89ms collecting a100ms window,
    // versus about15ms delivering it. Bound this meter-only path to20Hz;
    // recognition chunks, command timing and peak hold remain independent.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    static let publicationInterval = 0.05
    static let minimumDBFS = -60.0
    static let releaseDBPerSecond = 48.0
    static let peakHoldSeconds = 0.6
    static let maximumReadingAge = 0.5
    static func fraction(_ decibels: Double?) -> Double {
        guard let decibels, !decibels.isNaN else { return 0 }
        return min(1, max(0, (decibels - minimumDBFS) / -minimumDBFS))
    }
}

// Accumulate every selected-channel sample between bounded meter
// publications, so a short full-scale peak between callbacks is retained. — GPT-6.1 Sol
struct InputAudioLevelAccumulator {
    // Ethan’s wave runs from bass to treble. One vector of band-pass
    // filters shares the existing meter pass. Keep only the delay values
    // between windows, never samples. — GPT-6.3 Astra
    private var gain = SIMD8<Double>.zero
    private var feedback = SIMD8<Double>.zero
    private var decay = SIMD8<Double>.zero
    private var first = SIMD8<Double>.zero
    private var second = SIMD8<Double>.zero
    private var bands = SIMD8<Double>.zero
    init(sampleRate: Double = 0) {
        guard sampleRate.isFinite, sampleRate >= 8_000 else { return }
        for (i, centre) in [100.0, 180, 320, 560, 980, 1800, 3300, 6100].enumerated() {
            guard centre < sampleRate / 2 else { continue }
            let omega = 2 * Double.pi * centre / sampleRate
            let alpha = sin(omega) / 6
            gain[i] = alpha / (1 + alpha)
            feedback[i] = 2 * cos(omega) / (1 + alpha)
            decay[i] = (alpha - 1) / (1 + alpha)
        }
    }
    private var energy = 0.0
    private var count = 0
    private var peak = 0.0
    private var peakAt = 0.0
    private var windowStart = 0.0
    private var valid = true
    mutating func add(_ sample: Float, capturedAt: Double) {
        if count == 0 { windowStart = capturedAt }
        count += 1
        guard sample.isFinite else { valid = false; return }
        let amplitude = Double(sample)
        if gain[0] > 0 {
            let input = gain * amplitude
            let signal = input + first
            first = feedback * signal + second
            second = decay * signal - input
            bands += signal * signal
        }
        energy += amplitude * amplitude
        if abs(amplitude) >= peak { peak = abs(amplitude); peakAt = capturedAt }
    }
    // Extraction of SpeechPCM.accumulateLevel's first-channel loop. Both the raw
    // capture meter and PCM fixtures use this same calculation. — GPT-6.1 Sol
    mutating func add(_ samples: UnsafePointer<Float>, frames: Int, stride: Int, capturedAt: Double) {
        for frame in 0..<frames { add(samples[frame * stride], capturedAt: capturedAt) }
    }
    mutating func take(capturedAt: Double) -> InputAudioLevel {
        var level = InputAudioLevel(rmsAmplitude: count > 0 ? sqrt(energy / Double(count)) : 0,
            peakAmplitude: peak, capturedAt: capturedAt, peakCapturedAt: count > 0 ? peakAt : capturedAt,
            isValid: valid, windowStartedAt: count > 0 ? windowStart : capturedAt)
        if level.isValid && count > 0 { level.bandPower = bands / Double(count) }
        else { first = .zero; second = .zero }
        // Retain the filters across windows, never the energy or peak.
        count = 0; energy = 0; peak = 0; peakAt = 0; valid = true; bands = .zero
        return level
    }
}
