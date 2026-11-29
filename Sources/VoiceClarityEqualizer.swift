// Codex Voice Clarity's speech equalizer: one fixed, gentle presence curve with headroom and a
// sample-accurate ceiling. The real-time callback in VoiceClarityAudio and the offline checks in
// Tests/VoiceClarityTests run this same code, so the measured response is the shipped response.
// — Claude Opus 5.5
import Foundation

/// Processes interleaved Float32 frames in place of the original Voice audio. All memory is
/// allocated in `init`; `process` only reads and writes that memory, so it is safe to call from
/// Core Audio's real-time IO thread (no allocation, locks, logging or Swift collections).
///
/// Each channel keeps its own filter state, so one channel's audio never leaks into another.
/// The safety ceiling uses one gain for all channels at a frame, which keeps the stereo image
/// steady when it acts; a silent channel stays exactly silent. — Claude Opus 5.5
final class VoiceClarityEqualizer {
    /// Channel layouts above this are refused rather than narrowed. — Claude Opus 5.5
    static let maximumChannels = 16

    let channels: Int
    let sampleRate: Double
    let profile: VoiceClarityProfile
    private let sectionCount: Int
    // Five normalized coefficients per section: b0, b1, b2, a1, a2.
    private let coefficients: UnsafeMutablePointer<Double>
    // Transposed direct form II state, two values per section per channel.
    private let state: UnsafeMutablePointer<Double>
    // [0] safety-ceiling gain, [1] current wet amount. Raw memory keeps the class free of `var`
    // stored properties, so the callback never triggers exclusivity checks.
    private let scalars: UnsafeMutablePointer<Float>
    private let trim: Double
    private let ceiling: Float
    private let releaseCoefficient: Float
    private let rampStep: Float

    init?(profile: VoiceClarityProfile = .speech, sampleRate: Double, channels: Int) {
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 768_000,
              (1...Self.maximumChannels).contains(channels) else { return nil }
        self.channels = channels; self.sampleRate = sampleRate; self.profile = profile
        // Bands too close to Nyquist would warp; they are skipped rather than mis-shaped.
        let designs = profile.bands.compactMap { $0.coefficients(sampleRate: sampleRate) }
        sectionCount = designs.count
        coefficients = .allocate(capacity: max(1, designs.count * 5))
        for (index, design) in designs.enumerated() {
            for value in 0..<5 { coefficients[index * 5 + value] = design[value] }
        }
        state = .allocate(capacity: max(1, channels * designs.count * 2))
        state.initialize(repeating: 0, count: max(1, channels * designs.count * 2))
        scalars = .allocate(capacity: 2)
        scalars.initialize(repeating: 0, count: 2)
        scalars[0] = 1
        trim = pow(10, profile.trimDecibels / 20)
        ceiling = Float(pow(10, profile.ceilingDecibels / 20))
        releaseCoefficient = Float(1 - exp(-1 / (profile.releaseSeconds * sampleRate)))
        rampStep = Float(1 / max(1, profile.rampSeconds * sampleRate))
    }

    deinit {
        coefficients.deallocate(); state.deallocate(); scalars.deallocate()
    }

    /// Writes `frames` interleaved frames to `output`. `wetTarget` 0 passes the input through
    /// (still under the ceiling) and 1 applies the full curve; the change is ramped per sample
    /// so engaging or releasing the curve never clicks. `input` and `output` may be the same
    /// buffer. Non-finite input samples become silence. — Claude Opus 5.5
    func process(_ input: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, frames: Int, wetTarget: Float) {
        guard frames > 0 else { return }
        let target = min(1, max(0, wetTarget.isFinite ? wetTarget : 0))
        var gain = scalars[0], wet = scalars[1]
        let sections = sectionCount
        for frame in 0..<frames {
            if wet < target { wet = min(target, wet + rampStep) } else if wet > target { wet = max(target, wet - rampStep) }
            let base = frame * channels
            var peak: Float = 0
            for channel in 0..<channels {
                let raw = input[base + channel]
                let dry = raw.isFinite ? Double(raw) : 0
                var value = dry
                let channelState = state + channel * sections * 2
                for section in 0..<sections {
                    let c = coefficients + section * 5, z = channelState + section * 2
                    let filtered = c[0] * value + z[0]
                    var next1 = c[1] * value - c[3] * filtered + z[1]
                    var next2 = c[2] * value - c[4] * filtered
                    // Flush decaying state so long silences settle to exact zeros. — Claude Opus 5.5
                    if abs(next1) < 1e-30 { next1 = 0 }
                    if abs(next2) < 1e-30 { next2 = 0 }
                    z[0] = next1; z[1] = next2
                    value = filtered
                }
                if !value.isFinite {
                    // Extreme input cannot poison later audio: restart this channel's filters.
                    for index in 0..<(sections * 2) { channelState[index] = 0 }
                    value = 0
                }
                let mixed = Float(dry + Double(wet) * (value * trim - dry))
                output[base + channel] = mixed
                peak = max(peak, abs(mixed))
            }
            // Instant attack and no lookahead: the gain needed for this frame applies to this
            // frame, so no sample exceeds the ceiling and no latency is added. — Claude Opus 5.5
            gain += (1 - gain) * releaseCoefficient
            if peak * gain > ceiling { gain = ceiling / peak }
            for channel in 0..<channels {
                let limited = output[base + channel] * gain
                output[base + channel] = min(ceiling, max(-ceiling, limited))
            }
        }
        scalars[0] = gain; scalars[1] = wet
    }

    /// The current wet amount after ramping, for checks and diagnostics. — Claude Opus 5.5
    var wet: Float { scalars[1] }

    /// Clears filter memory and restarts flat, as at a new engagement. — Claude Opus 5.5
    func reset() {
        for index in 0..<max(1, channels * sectionCount * 2) { state[index] = 0 }
        scalars[0] = 1; scalars[1] = 0
    }
}

/// The clarity curve Ethan asked to be investigated (“what the correct EQ boost should even be”).
/// These are first-pass proposals, kept subtle on purpose:
/// - Speech intelligibility weighting (ANSI S3.5 band importance) peaks around 1.5–4 kHz, where
///   consonants live. Only Voice is processed and music reaches the output unchanged, so a broad
///   +3 dB presence bell at 2.8 kHz (Q 0.9) raises speech over the music in exactly that region,
///   like broadcast dialogue enhancement, without reaching the 6–8 kHz sibilance band.
/// - A gentle −1 dB bell at 300 Hz trims the speech's own low-mid “boxiness” and its upward
///   masking of consonants, and pays for the presence lift so K-weighted loudness stays about
///   the same: clearer, not louder.
/// - An 80 Hz Butterworth high-pass removes rumble below voice fundamentals that only costs
///   headroom on speakers.
/// - No makeup gain. The −1 dBFS sample ceiling is the headroom guarantee; the curve itself
///   never lifts more than 3 dB.
/// A first pass trimmed −0.5 dB and cut −1.5 dB at 280 Hz; measured, that lowered 120–500 Hz by
/// up to 2 dB, which would make Voice quieter against music, so it was rebalanced.
/// Offline measurements of these values are evidence of shape and safety, not listener
/// acceptance. Change them here; the checks in VoiceClarityTests describe what must hold.
/// — Claude Opus 5.5
struct VoiceClarityProfile: Equatable {
    struct Band: Equatable {
        enum Kind: Equatable { case highPass, peak }
        let kind: Kind
        let frequency: Double
        let gainDecibels: Double
        let q: Double

        /// Robert Bristow-Johnson Audio EQ Cookbook biquad, normalized by a0. Returns nil above
        /// 45% of the sample rate, where the bilinear transform would distort the band.
        /// — Claude Opus 5.5
        func coefficients(sampleRate: Double) -> [Double]? {
            guard frequency > 0, q > 0, frequency < sampleRate * 0.45 else { return nil }
            let omega = 2 * Double.pi * frequency / sampleRate
            let cosine = cos(omega), alpha = sin(omega) / (2 * q)
            let b0, b1, b2, a0, a1, a2: Double
            switch kind {
            case .highPass:
                b0 = (1 + cosine) / 2; b1 = -(1 + cosine); b2 = (1 + cosine) / 2
                a0 = 1 + alpha; a1 = -2 * cosine; a2 = 1 - alpha
            case .peak:
                let amplitude = pow(10, gainDecibels / 40)
                b0 = 1 + alpha * amplitude; b1 = -2 * cosine; b2 = 1 - alpha * amplitude
                a0 = 1 + alpha / amplitude; a1 = -2 * cosine; a2 = 1 - alpha / amplitude
            }
            return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
        }
    }

    var bands: [Band]
    var trimDecibels: Double
    var ceilingDecibels: Double
    var releaseSeconds: Double
    var rampSeconds: Double

    static let speech = VoiceClarityProfile(
        bands: [Band(kind: .highPass, frequency: 80, gainDecibels: 0, q: 0.7071),
                Band(kind: .peak, frequency: 300, gainDecibels: -1, q: 1.0),
                Band(kind: .peak, frequency: 2_800, gainDecibels: 3, q: 0.9)],
        trimDecibels: 0, ceilingDecibels: -1, releaseSeconds: 0.08, rampSeconds: 0.03)

    /// Exact steady-state gain in decibels at `frequency`, from the same coefficients the
    /// filter uses. Checks compare measured audio against this. — Claude Opus 5.5
    func responseDecibels(at frequency: Double, sampleRate: Double) -> Double {
        let omega = 2 * Double.pi * frequency / sampleRate
        var magnitude = pow(10, trimDecibels / 20)
        for band in bands {
            guard let c = band.coefficients(sampleRate: sampleRate) else { continue }
            // |H(e^jw)| for b0 + b1 z^-1 + b2 z^-2 over 1 + a1 z^-1 + a2 z^-2.
            let numeratorReal = c[0] + c[1] * cos(omega) + c[2] * cos(2 * omega)
            let numeratorImaginary = -(c[1] * sin(omega) + c[2] * sin(2 * omega))
            let denominatorReal = 1 + c[3] * cos(omega) + c[4] * cos(2 * omega)
            let denominatorImaginary = -(c[3] * sin(omega) + c[4] * sin(2 * omega))
            magnitude *= (numeratorReal * numeratorReal + numeratorImaginary * numeratorImaginary).squareRoot()
                / (denominatorReal * denominatorReal + denominatorImaginary * denominatorImaginary).squareRoot()
        }
        return 20 * log10(magnitude)
    }
}
