// Finite actual Apple effect fixtures; no microphone, I/O unit or output device.
// Run through scripts/test.sh or compile with Sources/InputNoiseReduction.swift.
// Checks native formats, bounded variable blocks, state continuity and retirement.
// — GPT-6.1 Sol
import AVFoundation
import Foundation

@main enum InputNoiseReductionTests {
    static func main() async throws {
        var checks = 0
        for rate in [16000.0, 44100.0, 48000.0] {
            let count = Int(rate * 0.6)
            let samples = (0..<count).map { index -> Float in
                let t = Double(index) / rate
                return Float(0.2 * sin(t * 2 * .pi * 220) + 0.05 * sin(t * 2 * .pi * 1700))
            }
            let a = InputNoiseReductionProcessor(), b = InputNoiseReductionProcessor()
            let reference = try await render(samples, rate: rate, blocks: [1024], processor: a)
            let varied = try await render(samples, rate: rate, blocks: [257, 799, 4096, 11, 1000], processor: b)
            precondition(reference.samples.count == count && varied.samples.count == count)
            precondition(reference.samples.allSatisfy(\.isFinite) && varied.samples.allSatisfy(\.isFinite))
            precondition(reference.latency > 0 && reference.latency < 1 && reference.latency == varied.latency)
            let difference = zip(reference.samples, varied.samples).map { abs($0 - $1) }.max() ?? 0
            precondition(difference < 0.0001, "Chunk boundaries changed the continuous effect: \(rate)/\(difference)")
            await b.reset()
            let zero = Array(repeating: Float(0), count: Int(rate * 0.2))
            let reset = try await render(zero, rate: rate, blocks: [1024], processor: b)
            let fresh = try await render(zero, rate: rate, blocks: [1024], processor: InputNoiseReductionProcessor())
            precondition(zip(reset.samples, fresh.samples).allSatisfy { abs($0 - $1) < 0.000001 },
                         "Reset retained an old processed tail")
            print("rate=\(rate) frames=\(count) latency_ms=\(reference.latency * 1000) chunk_max_delta=\(difference)")
            checks += 5
        }
        let processor = InputNoiseReductionProcessor()
        let stereo = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, frameCapacity: 1)!
        stereo.frameLength = 1
        do { _ = try await processor.process(stereo); preconditionFailure("Stereo must be explicitly reduced by the existing mono selector") }
        catch { checks += 1 }
        let empty = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, frameCapacity: 1)!
        do { _ = try await processor.process(empty); preconditionFailure("Empty input must refuse") }
        catch { checks += 1 }
        print("Passed \(checks) input noise reduction checks. Actual effect only; no capture or playback.")
    }

    private static func render(_ samples: [Float], rate: Double, blocks: [Int], processor: InputNoiseReductionProcessor) async throws -> (samples: [Float], latency: Double) {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        var offset = 0, index = 0, output: [Float] = [], latency = 0.0
        while offset < samples.count {
            let count = min(blocks[index % blocks.count], samples.count - offset)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count))!
            buffer.frameLength = UInt32(count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + offset, count: count) }
            let result = try await processor.process(buffer)
            precondition(result.buffer.frameLength == buffer.frameLength && result.buffer.format == format)
            output += Array(UnsafeBufferPointer(start: result.buffer.floatChannelData![0], count: count))
            latency = result.latency
            offset += count; index += 1
        }
        return (output, latency)
    }
}
