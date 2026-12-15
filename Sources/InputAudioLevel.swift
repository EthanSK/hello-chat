// Actual selected-input amplitude for the Command microphone meter. Samples stay
// in the existing capture path; only level and band summaries reach the UI. — GPT-6.1 Sol
import Foundation
import Accelerate

struct InputAudioLevel: Equatable, Sendable {
    let rmsAmplitude: Double
    let peakAmplitude: Double
    let capturedAt: Double
    let windowStartedAt: Double
    let peakCapturedAt: Double
    let isValid: Bool
    var bandPower = VoicePowers.zero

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
    private let spectrum: MeterSpectrum?
    init(sampleRate: Double = 0) {
        spectrum = MeterSpectrum(sampleRate: sampleRate)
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
        spectrum?.add(sample)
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
        level.bandPower = spectrum?.take(valid: level.isValid) ?? .zero
        count = 0; energy = 0; peak = 0; peakAt = 0; valid = true
        return level
    }
}

// A 50 ms snapshot of Ethan's “frequency spectrum”. Accelerate reuses one FFT
// plan per capture. No microphone, task, lock or per-frame allocation here.
// Only 23 scalar powers leave the capture thread. — GPT-6.3 Astra
typealias VoicePowers = SIMD32<Double>

private final class MeterSpectrum {
    // Give speech more of the header's width. Each bar still measures a
    // separate interval. The last one includes the airy top of a consonant.
    static let edges = [80.0, 140, 200, 260, 320, 390, 470, 560, 660, 770, 890, 1020,
                        1160, 1310, 1470, 1650, 1850, 2070, 2330, 2630, 2980, 3400, 3900, 7600]
    let plan: FFTSetup
    let exponent: vDSP_Length
    let n: Int
    let samples: UnsafeMutablePointer<Float>
    let window: UnsafeMutablePointer<Float>
    let real: UnsafeMutablePointer<Float>
    let imaginary: UnsafeMutablePointer<Float>
    let ranges: [Range<Int>]
    private var filled = 0

    init?(sampleRate: Double) {
        guard sampleRate.isFinite, (8000...384000).contains(sampleRate) else { return nil }
        let exponent = vDSP_Length(ceil(log2(0.05 * sampleRate)))
        guard let plan = vDSP_create_fftsetup(exponent, FFTRadix(kFFTRadix2)) else { return nil }
        self.plan = plan
        self.exponent = exponent
        let length = 1 << Int(exponent)
        n = length
        let bins = Self.edges.map { min(length / 2, max(1, Int(($0 * Double(length) / sampleRate).rounded()))) }
        ranges = zip(bins, bins.dropFirst()).map { $0..<$1 }
        samples = .allocate(capacity: length)
        window = .allocate(capacity: length)
        real = .allocate(capacity: length)
        imaginary = .allocate(capacity: length)
        samples.initialize(repeating: 0, count: length)
        window.initialize(repeating: 0, count: length)
        real.initialize(repeating: 0, count: length)
        imaginary.initialize(repeating: 0, count: length)
    }

    deinit {
        vDSP_destroy_fftsetup(plan)
        for pointer in [samples, window, real, imaginary] {
            pointer.deinitialize(count: n)
            pointer.deallocate()
        }
    }

    @inline(__always) func add(_ value: Float) {
        if filled < n { samples[filled] = value; filled += 1 }
    }

    func take(valid: Bool) -> VoicePowers {
        defer {
            vDSP_vclr(samples, 1, vDSP_Length(filled))
            filled = 0
        }
        var power = VoicePowers.zero
        guard valid, filled >= 32 else { return power }
        let count = vDSP_Length(filled)
        vDSP_hann_window(window, count, Int32(vDSP_HANN_DENORM))
        vDSP_vmul(samples, 1, window, 1, real, 1, count)
        if n > filled { vDSP_vclr(real + filled, 1, vDSP_Length(n - filled)) }
        vDSP_vclr(imaginary, 1, vDSP_Length(n))
        var z = DSPSplitComplex(realp: real, imagp: imaginary)
        vDSP_fft_zip(plan, &z, 1, exponent, FFTDirection(FFT_FORWARD))
        vDSP_zvmags(&z, 1, window, 1, vDSP_Length(n / 2))
        // One-sided power, including the Hann window's 3/8 mean square.
        let scale = 16.0 / (3 * Double(n * filled))
        for i in ranges.indices where !ranges[i].isEmpty {
            let band = ranges[i]
            var sum: Float = 0
            vDSP_sve(window + band.lowerBound, 1, &sum, vDSP_Length(band.count))
            power[i] = Double(sum) * scale
        }
        return power
    }
}
