import Accelerate
import Foundation

// Ethan's “Pause video during voice” listens for nearby speech over Mac playback.
// Both streams are reduced to the same speech band. Estimate the acoustic path
// afresh on each window, so an old gain or Bluetooth delay cannot become a
// permanent subtraction. No voiceprint or transcription. — GPT-6.3 Astra
struct VideoSpeechDetector {
    static let rate = 8000
    static let hop = 320
    static let window = 2 * hop
    static let history = rate / 2
    private var recent = 0
    private var quiet = 0
    private(set) var speaking = false

    // Restart evidence collection after lost input. A turn already underway
    // must still get a complete endpoint after recovery. — GPT-6.3 Astra
    mutating func discontinuity() {
        recent = 0
        quiet = 0
    }

    // Count only observed audio. A gap in either stream is never evidence
    // of silence. The 1.12 s endpoint spans breaths in the overlap fixtures.
    // — GPT-6.3 Astra
    mutating func observe(_ mic: [Float], left: [Float], right: [Float]) -> Bool {
        guard mic.count == Self.window, left.count == Self.history, right.count == left.count else { return speaking }
        let power = energy(mic)
        var local = false
        if power > Float(mic.count) * (speaking ? 0.000006 : 0.000016) {
            var residual = mic
            // Fit the strongest direct path and early reflections, including
            // the opposite stereo channel. Recompute after each subtraction.
            // — GPT-6.3 Astra
            let a = Reference(left), b = Reference(right)
            for _ in 0..<4 {
                let x = a.match(residual), y = b.match(residual)
                let (path, fit) = x.power >= y.power ? (left, x) : (right, y)
                guard fit.power > power * 0.035 else { break }
                for i in residual.indices { residual[i] -= path[i + fit.offset] * fit.gain }
            }
            let clean = energy(residual)
            // Allow a marginal third vote after two clear voiced frames.
            // Keep the stricter echo test throughout the turn so dialogue
            // cannot as easily extend a pause. — GPT-6.3 Astra
            let fraction: Float = !speaking && recent & 3 == 3 ? 0.32 : 0.36
            if clean > power * fraction, clean > Float(mic.count) * (speaking ? 0.000005 : 0.000012) {
                local = Self.voiced(residual)
            }
        }
        recent = (recent << 1 | (local ? 1 : 0)) & 15
        quiet = local && recent.nonzeroBitCount >= 2 ? 0 : min(quiet + 1, 28)
        if recent.nonzeroBitCount >= 3 { speaking = true }
        if quiet == 28 { speaking = false }
        return speaking
    }

    private func energy(_ x: [Float]) -> Float {
        var p: Float = 0
        vDSP_svesq(x, 1, &p, vDSP_Length(x.count))
        return p
    }

    // A periodic fundamental in a sustained, modulated signal. Reject isolated
    // clicks, low rumble, steady pure tones and unvoiced broadband noise.
    // — GPT-6.3 Astra
    private static func voiced(_ x: [Float]) -> Bool {
        var blocks = [Float](repeating: 0, count: 8)
        var crossings = 0
        for i in x.indices {
            blocks[i / 80] += x[i] * x[i]
            if i > 0, x[i].sign != x[i-1].sign { crossings += 1 }
        }
        let peak = blocks.max() ?? 0
        guard crossings > 10, crossings < 260, blocks.filter({ $0 > peak * 0.04 }).count >= 4,
              (blocks.min() ?? 0) < peak * 0.85 else { return false }
        let n = x.count - 112
        var ac = [Float](repeating: 0, count: 113)
        vDSP_conv(x, 1, x, 1, &ac, 1, 113, vDSP_Length(n))
        guard ac[0] > 0 else { return false }
        return (ac[19...].max() ?? 0) > 0.33 * ac[0]
    }

    private struct Reference {
        let samples: [Float]
        let powers: [Float]
        init(_ samples: [Float]) {
            self.samples = samples
            var sum = Double(0)
            var p = [Float]()
            p.reserveCapacity(samples.count - window + 1)
            for i in samples.indices {
                sum += Double(samples[i] * samples[i])
                if i >= window { sum -= Double(samples[i-window] * samples[i-window]) }
                if i >= window - 1 { p.append(Float(max(sum, 0))) }
            }
            powers = p
        }
        func match(_ x: [Float]) -> (power: Float, gain: Float, offset: Int) {
            var dots = [Float](repeating: 0, count: powers.count)
            vDSP_conv(samples, 1, x, 1, &dots, 1, vDSP_Length(dots.count), vDSP_Length(x.count))
            var best: (Float, Float, Int) = (0, 0, 0)
            for i in dots.indices where powers[i] > 0.000001 {
                let gain = dots[i] / powers[i]
                let p = gain * dots[i]
                if p > best.0 { best = (p, gain, i) }
            }
            return best
        }
    }
}

// Streaming box filter and DC blocker. Fractional sample counts carry over
// across callbacks, including 44.1 kHz devices. — GPT-6.3 Astra
struct VideoSpeechBand {
    private var phase = 0.0
    private var sum: Float = 0, count: Float = 0, dc: Float = 0
    mutating func append(_ value: Float, rate: Double) -> Float? {
        sum += value.isFinite ? value : 0
        count += 1
        phase += Double(VideoSpeechDetector.rate)
        guard phase >= rate else { return nil }
        phase -= rate
        let mean = sum / count
        sum = 0
        count = 0
        dc += 0.075 * (mean - dc)
        return mean - dc
    }
}
