// Voice Clarity's shipped equalizer, real-time renderer, session engine, discovery and policy,
// all on synthetic audio and injected hardware. No tap, device, permission or user audio is
// touched. Prints the measured evidence it checks. — Claude Opus 5.5
import AudioToolbox
import CoreAudio
import Foundation

@main enum VoiceClarityTests {
    nonisolated(unsafe) static var checks = 0
    static func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1 }

    static func main() async throws {
        equalizerResponse()
        curveShape()
        speechOverMusic()
        extremeInputs()
        channelsSilenceAndTime()
        rampsAndBlocks()
        renderer()
        inputUsageDiagnostics()
        try engine()
        otherAudioLevel()
        cleanupFailures()
        await engineQueue()
        discovery()
        policy()
        print("VoiceClarityTests: \(checks) checks passed")
    }

    // MARK: Equalizer

    static let ceiling = Float(pow(10, VoiceClarityProfile.speech.ceilingDecibels / 20))

    /// Measured steady-state tone gain equals the analytic response of the same coefficients.
    static func equalizerResponse() {
        let profile = VoiceClarityProfile.speech
        let frequencies: [Double] = [40, 80, 150, 280, 500, 1_000, 1_500, 2_000, 2_800, 4_000, 6_000, 8_000, 12_000, 16_000]
        for rate in [44_100.0, 48_000, 96_000] {
            var row: [String] = []
            for frequency in frequencies where frequency < rate * 0.45 {
                let input = sine(frequency, rate: rate, frames: Int(rate), amplitude: 0.25)
                let output = processed(input, rate: rate, channels: 1)
                let tail = Int(rate * 0.5)
                let measured = decibels(rms(output[tail...]) / rms(input[tail...]))
                let expected = profile.responseDecibels(at: frequency, sampleRate: rate)
                check(abs(measured - expected) < 0.15, "Tone \(frequency) Hz at \(rate) Hz matches the analytic response")
                row.append("\(Int(frequency)):\(String(format: "%+.2f", measured))")
            }
            print("EQ response @\(Int(rate)) Hz (dB): " + row.joined(separator: " "))
        }
    }

    /// Subtle by design: at most +3 dB, centred on consonant frequencies, no deep cuts in the
    /// speech range, rumble removed, and the same curve at every common sample rate.
    static func curveShape() {
        let profile = VoiceClarityProfile.speech
        var peak = (gain: -Double.infinity, frequency: 0.0)
        var frequency = 20.0
        while frequency <= 20_000 {
            let gain = profile.responseDecibels(at: frequency, sampleRate: 48_000)
            if gain > peak.gain { peak = (gain, frequency) }
            if frequency >= 120, frequency <= 10_000 { check(gain > -1.5, "No deep cut at \(Int(frequency)) Hz") }
            if frequency >= 6_000 { check(gain < 1, "No sibilance-band lift at \(Int(frequency)) Hz") }
            frequency *= 1.02
        }
        check(peak.gain <= 3.0 && peak.gain >= 2.0, "Presence lift stays between +2 and +3 dB")
        check(peak.frequency >= 2_000 && peak.frequency <= 3_500, "Largest lift is in the consonant region")
        check(profile.responseDecibels(at: 1_500, sampleRate: 48_000) >= 0.8, "Clarity region starts by 1.5 kHz")
        for band in [2_000.0, 2_800, 4_000] {
            check(profile.responseDecibels(at: band, sampleRate: 48_000) >= 1.5, "Clarity band \(Int(band)) Hz is lifted")
        }
        let boxiness = profile.responseDecibels(at: 300, sampleRate: 48_000)
        check(boxiness < -0.8 && boxiness > -1.5, "Low-mid boxiness is trimmed gently")
        check(profile.responseDecibels(at: 40, sampleRate: 48_000) < -6, "Rumble below voice is removed")
        for frequency in [100.0, 300, 1_000, 2_800, 6_000, 10_000] {
            let spread = [22_050.0, 44_100, 48_000, 96_000].map { profile.responseDecibels(at: frequency, sampleRate: $0) }
            check(spread.max()! - spread.min()! < (frequency > 4_000 ? 0.5 : 0.15), "Curve holds across sample rates at \(Int(frequency)) Hz")
        }
        check(VoiceClarityEqualizer(sampleRate: 4_000, channels: 2) == nil, "Too-low sample rate is refused")
        check(VoiceClarityEqualizer(sampleRate: .nan, channels: 2) == nil, "Invalid sample rate is refused")
        check(VoiceClarityEqualizer(sampleRate: 48_000, channels: 0) == nil, "No channels is refused")
        check(VoiceClarityEqualizer(sampleRate: 48_000, channels: 17) == nil, "Wide layouts are refused, not narrowed")
        check(VoiceClarityEqualizer(sampleRate: 8_000, channels: 1) != nil, "Narrowband rate is accepted")
        print(String(format: "EQ peak %+.2f dB at %.0f Hz", peak.gain, peak.frequency))
    }

    /// The tap carries Voice only; music reaches the output separately and unprocessed. So the
    /// question is how much the processed speech stands out from unchanged music, per band.
    static func speechOverMusic() {
        let rate = 48_000.0, frames = Int(rate * 3)
        let speech = syntheticSpeech(rate: rate, frames: frames)
        let music = fakeMusic(rate: rate, frames: frames, matchingRMS: rms(speech[...]))
        let clear = processed(speech, rate: rate, channels: 1)
        let skip = Int(rate * 0.1) // the engagement ramp
        let bands: [(center: Double, importance: Double)] = [(250, 0.0617), (500, 0.1671), (1_000, 0.2373), (2_000, 0.2648), (4_000, 0.2142), (8_000, 0.0549)]
        var weighted = 0.0, siiBefore = 0.0, siiAfter = 0.0
        var row: [String] = []
        for band in bands {
            let s = bandEnergy(speech, band.center, rate, skip), p = bandEnergy(clear, band.center, rate, skip), m = bandEnergy(music, band.center, rate, skip)
            let before = 10 * log10(s / m), after = 10 * log10(p / m)
            weighted += band.importance * (after - before)
            siiBefore += band.importance * (min(15, max(-15, before)) + 15) / 30
            siiAfter += band.importance * (min(15, max(-15, after)) + 15) / 30
            row.append("\(Int(band.center)):\(String(format: "%+.2f", after - before))")
            if band.center == 2_000 { check(after - before >= 1.5, "2 kHz speech-to-music ratio improves") }
            if band.center == 4_000 { check(after - before >= 1.0, "4 kHz speech-to-music ratio improves") }
            if band.center == 250 { check(after - before <= 0, "Low-mid speech isn't lifted") }
        }
        let level = decibels(rms(clear[skip...]) / rms(speech[skip...]))
        let loudness = kWeightedLoudness(clear, skip) - kWeightedLoudness(speech, skip)
        let peak = clear.map { abs($0) }.max()!, inputPeak = speech.map { abs($0) }.max()!
        check(weighted > 0.8, "Importance-weighted speech-to-music ratio improves")
        check(siiAfter > siiBefore, "Band-audibility proxy improves")
        check(abs(level) <= 1.5, "Broadband speech level stays within 1.5 dB")
        check(abs(loudness) <= 1.0, "K-weighted speech loudness stays within 1 dB: clearer, not louder")
        check(peak <= ceiling, "Processed speech never exceeds the ceiling")
        check(clear.allSatisfy(\.isFinite), "Processed speech is finite")
        print("Speech over music, per-octave ratio change (dB): " + row.joined(separator: " "))
        print(String(format: "Weighted ratio change %+.2f dB; audibility proxy %.3f -> %.3f; RMS %+.2f dB; K-weighted loudness %+.2f dB; peak %.3f -> %.3f (ceiling %.3f)",
                     weighted, siiBefore, siiAfter, level, loudness, inputPeak, peak, ceiling))
    }

    /// Full-scale tones, squares, impulses, noise and non-finite samples stay finite, never
    /// exceed the ceiling, and leave the filter usable afterwards.
    static func extremeInputs() {
        let rate = 48_000.0, frames = 24_000
        var cases: [(String, [Float])] = [
            ("full-scale 2.8 kHz", sine(2_800, rate: rate, frames: frames, amplitude: 1)),
            ("full-scale square", (0..<frames).map { ($0 / 24) % 2 == 0 ? 1 : -1 }),
            ("impulse train", (0..<frames).map { $0 % 4_800 == 0 ? 1 : 0 }),
            ("full-scale noise", noise(frames, seed: 9, amplitude: 1))
        ]
        var poisoned = sine(1_000, rate: rate, frames: frames, amplitude: 0.5)
        for index in stride(from: 1_000, to: 2_000, by: 7) { poisoned[index] = [Float.nan, .infinity, -.infinity][index % 3] }
        cases.append(("non-finite burst", poisoned))
        for (name, input) in cases {
            let output = processed(input, rate: rate, channels: 1)
            check(output.allSatisfy { $0.isFinite && abs($0) <= ceiling }, "\(name) stays finite and under the ceiling")
            print(String(format: "Extreme %@: peak %.4f", name, output.map { abs($0) }.max()!))
        }
        // After non-finite input the curve is back to its normal gain.
        let tone = sine(1_000, rate: rate, frames: frames, amplitude: 0.2)
        let after = processed(poisoned + tone, rate: rate, channels: 1)
        let gain = decibels(rms(after[(frames + 12_000)...]) / rms(tone[12_000...]))
        check(abs(gain - VoiceClarityProfile.speech.responseDecibels(at: 1_000, sampleRate: rate)) < 0.2, "Filter recovers after non-finite input")
        // The ceiling releases: a quiet tone after a loud burst returns to its normal gain.
        let loud = sine(2_800, rate: rate, frames: 4_800, amplitude: 1)
        let quiet = sine(1_000, rate: rate, frames: 48_000, amplitude: 0.2)
        let recovered = processed(loud + quiet, rate: rate, channels: 1)
        let level = decibels(rms(recovered[(4_800 + 24_000)...]) / rms(quiet[24_000...]))
        check(abs(level - VoiceClarityProfile.speech.responseDecibels(at: 1_000, sampleRate: rate)) < 0.2, "Ceiling releases within half a second")
    }

    /// Channels never mix, silence is exact, and the response starts at once and decays.
    static func channelsSilenceAndTime() {
        let rate = 48_000.0, frames = 48_000
        let left = sine(700, rate: rate, frames: frames, amplitude: 0.2), right = sine(3_100, rate: rate, frames: frames, amplitude: 0.15)
        let stereo = interleave([left, right])
        let both = processed(stereo, rate: rate, channels: 2)
        let alone = [processed(left, rate: rate, channels: 1), processed(right, rate: rate, channels: 1)]
        var difference: Float = 0
        for frame in 0..<frames { for channel in 0..<2 { difference = max(difference, abs(both[frame * 2 + channel] - alone[channel][frame])) } }
        check(difference < 1e-6, "Stereo channels are processed independently")
        let halfSilent = processed(interleave([left, [Float](repeating: 0, count: frames)]), rate: rate, channels: 2)
        check(stride(from: 1, to: halfSilent.count, by: 2).allSatisfy { halfSilent[$0] == 0 }, "A silent channel stays exactly silent")
        let sixChannels = processed(interleave((0..<6).map { $0 == 3 ? left : [Float](repeating: 0, count: frames) }), rate: rate, channels: 6)
        check((0..<frames).allSatisfy { frame in (0..<6).allSatisfy { $0 == 3 || sixChannels[frame * 6 + $0] == 0 } }, "Every channel of a 5.1 layout stays separate")
        check(processed([Float](repeating: 0, count: frames), rate: rate, channels: 1).allSatisfy { $0 == 0 }, "Silence in is exact silence out")
        let tail = processed(left + [Float](repeating: 0, count: 96_000), rate: rate, channels: 1)
        check(tail[(frames + 48_000)...].allSatisfy { $0 == 0 }, "Decay settles to exact zeros")
        // Impulse: output at the very first sample (no lookahead or latency) and bounded decay.
        let equalizer = VoiceClarityEqualizer(sampleRate: rate, channels: 1)!
        let impulse = [Float(0.5)] + [Float](repeating: 0, count: 9_599)
        let warmed = run(equalizer, [Float](repeating: 0, count: 2_000), wet: 1) // reach full wet first
        check(warmed.allSatisfy { $0 == 0 }, "Ramping on silence stays silent")
        let response = run(equalizer, impulse, wet: 1)
        check(response[0] != 0, "No added latency: the impulse appears at sample 0")
        check(response[2_400...].allSatisfy { abs($0) < 1e-4 }, "Impulse response decays within 50 ms")
        check(response.reduce(0) { $0 + abs($1) } < 5, "Impulse response is bounded")
    }

    /// Engaging and releasing are ramps; block boundaries don't change the output.
    static func rampsAndBlocks() {
        let rate = 48_000.0
        let input = sine(1_000, rate: rate, frames: 4_800, amplitude: 0.3)
        let bypass = VoiceClarityEqualizer(sampleRate: rate, channels: 1)!
        check(run(bypass, input, wet: 0) == input, "Wet 0 is bit-exact passthrough")
        let ramping = VoiceClarityEqualizer(sampleRate: rate, channels: 1)!
        let steps = Int(VoiceClarityProfile.speech.rampSeconds * rate)
        _ = run(ramping, Array(input[0..<(steps / 2)]), wet: 1)
        check(abs(ramping.wet - 0.5) < 0.01, "Engaging is halfway after half the ramp")
        _ = run(ramping, Array(input[(steps / 2)..<(steps + 1)]), wet: 1)
        check(ramping.wet == 1, "Engaging completes after \(VoiceClarityProfile.speech.rampSeconds) s")
        _ = run(ramping, Array(input[0..<(steps + 1)]), wet: 0)
        check(ramping.wet == 0, "Releasing completes after the same ramp")
        ramping.reset()
        check(ramping.wet == 0 && run(ramping, [0, 0, 0], wet: 0) == [0, 0, 0], "Reset restarts flat")
        let long = syntheticSpeech(rate: rate, frames: 9_600)
        let whole = run(VoiceClarityEqualizer(sampleRate: rate, channels: 1)!, long, wet: 1)
        for block in [1, 37, 512, 4_096] {
            let equalizer = VoiceClarityEqualizer(sampleRate: rate, channels: 1)!
            var pieces: [Float] = []
            var start = 0
            while start < long.count { let end = min(long.count, start + block); pieces += run(equalizer, Array(long[start..<end]), wet: 1); start = end }
            check(pieces == whole, "Block size \(block) gives identical output")
        }
        // Budget evidence only: one second of 48 kHz stereo.
        let equalizer = VoiceClarityEqualizer(sampleRate: rate, channels: 2)!
        let stereo = interleave([long + long + long + long + long, long + long + long + long + long])
        let began = Date()
        _ = run(equalizer, stereo, wet: 1, channels: 2)
        let seconds = Date().timeIntervalSince(began)
        check(seconds < 1, "One second of stereo processes well within real time")
        print(String(format: "EQ cost: %.2f ms per second of 48 kHz stereo", seconds * 1_000))
    }

    // MARK: Renderer

    static func renderer() {
        let route = sampleRoute(inputs: 1)
        let renderer = VoiceClarityRenderer(route: route)!
        let audible = sine(2_000, rate: 48_000, frames: 256, amplitude: 0.2)
        func cycle(_ tap: [Float]?, tapChannels: Int = 2, outputs: Int = 1, inputs: Int = 2, outputChannels: Int = 2,
                   tapBytes: Int? = nil, physicalInput: Bool = false, physicalBytes: UInt32 = 4,
                   using testRenderer: VoiceClarityRenderer? = nil) -> (OSStatus, [Float]) {
            let frames = 256
            let input = AudioBufferList.allocate(maximumBuffers: inputs)
            // The device's own input is switched off: Core Audio passes a NULL buffer.
            for index in 0..<inputs { input[index] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil) }
            var tapData: UnsafeMutablePointer<Float>?
            if let tap {
                let samples = interleave(Array(repeating: tap, count: tapChannels))
                tapData = .allocate(capacity: samples.count); tapData!.initialize(from: samples, count: samples.count)
                input[inputs - 1] = AudioBuffer(mNumberChannels: UInt32(tapChannels), mDataByteSize: UInt32(tapBytes ?? samples.count * 4), mData: tapData)
            }
            if physicalInput, let tapData {
                input[0] = AudioBuffer(mNumberChannels: 20, mDataByteSize: physicalBytes, mData: tapData)
            }
            let output = AudioBufferList.allocate(maximumBuffers: outputs)
            let outputData = UnsafeMutablePointer<Float>.allocate(capacity: frames * outputChannels * outputs)
            outputData.initialize(repeating: 9, count: frames * outputChannels * outputs)
            for index in 0..<outputs {
                output[index] = AudioBuffer(mNumberChannels: UInt32(outputChannels), mDataByteSize: UInt32(frames * outputChannels * 4),
                                            mData: outputData + index * frames * outputChannels)
            }
            let status = (testRenderer ?? renderer).render(input: input.unsafePointer, output: output.unsafeMutablePointer)
            let result = Array(UnsafeBufferPointer(start: outputData, count: frames * outputChannels))
            tapData?.deallocate(); outputData.deallocate(); free(input.unsafeMutablePointer); free(output.unsafeMutablePointer)
            return (status, result)
        }
        // Checking: silence out, audible tap samples counted.
        var (status, output) = cycle(audible)
        check(status == noErr && output.allSatisfy { $0 == 0 }, "Checking writes silence")
        check(renderer.audible == 1 && renderer.callbacks == 1 && renderer.faults == 0, "Checking counts audible tap audio")
        (_, output) = cycle([Float](repeating: 0, count: 256))
        check(output.allSatisfy { $0 == 0 } && renderer.audible == 1, "Denied or idle (zero) tap audio isn't counted")
        // Processing: exactly the shipped equalizer's output.
        renderer.setProcessing(true)
        (_, output) = cycle(audible)
        let expected = run(VoiceClarityEqualizer(sampleRate: 48_000, channels: 2)!, interleave([audible, audible]), wet: 1, channels: 2)
        check(output == expected, "Processing writes the equalized tap")
        // Unexpected shapes: silence and a recorded fault, never a guess.
        let before = renderer.faults
        for (name, shape) in [("two outputs", cycle(audible, outputs: 2)), ("narrow tap", cycle(audible, tapChannels: 1)),
                              ("extra input", cycle(audible, inputs: 3)), ("missing tap", cycle(nil)),
                              ("short tap", cycle(audible, tapBytes: 400)), ("narrow output", cycle(audible, outputChannels: 1))] {
            check(shape.0 == noErr && shape.1.allSatisfy { $0 == 0 }, "\(name) writes silence")
        }
        check(renderer.faults == before + 6, "Every unexpected shape is a fault")
        check(renderer.callbackFault == "output_channel_count", "The saved callback reason identifies the rejected channel guard")

        // Reproduce the Scarlett's eight-channel output with one disabled 20-channel input.
        // The callback must keep all output lanes and refuse an unexpected physical input.
        let scarlett = VoiceClarityRenderer(route: sampleRoute(inputs: 1, channels: 8))!
        scarlett.setProcessing(true)
        let full = cycle(audible, tapChannels: 8, outputChannels: 8, using: scarlett)
        let fullExpected = run(VoiceClarityEqualizer(sampleRate: 48_000, channels: 8)!,
                               interleave(Array(repeating: audible, count: 8)), wet: 1, channels: 8)
        check(full.0 == noErr && full.1 == fullExpected && scarlett.faults == 0, "Scarlett layout preserves all eight output lanes")
        let unexpectedInput = cycle(audible, tapChannels: 8, outputChannels: 8, physicalInput: true, using: scarlett)
        check(unexpectedInput.1.allSatisfy { $0 == 0 } && scarlett.faults == 1, "A live physical input faults even when the tap format is valid")
        check(scarlett.callbackFault == "physical_input_active", "Physical-input rejection stays distinct from a tap format failure")
        check(scarlett.physicalInputFault?.index == 0 && scarlett.physicalInputFault?.channels == 20
              && scarlett.physicalInputFault?.bytes == 4, "The fault records bounded layout metadata without reading physical samples")
        let zeroSizedInput = cycle(audible, tapChannels: 8, outputChannels: 8, physicalInput: true,
                                  physicalBytes: 0, using: scarlett)
        check(zeroSizedInput.1.allSatisfy { $0 == 0 } && scarlett.faults == 2
              && scarlett.physicalInputFault?.bytes == 0,
              "A nonnull zero-byte physical buffer remains rejected and is distinguishable in diagnostics")
        check(VoiceClarityRenderer(route: sampleRoute(channels: 32)) == nil, "Unsupported layout has no renderer")
    }

    // MARK: Engine

    final class FakeHAL: @unchecked Sendable {
        private let lock = NSLock()
        private var operations: [String] = []
        private(set) var events: [String] = []
        var clock: TimeInterval = 100
        var failing: String?
        var rejectingShape: String?
        var cleanupFailure: String?
        var missingDevice = false
        var blockStop: DispatchSemaphore?
        weak var renderer: VoiceClarityRenderer?
        var states: [VoiceClarityEngineState] = []
        var levels: [VoiceClarityPlaybackReading?] = []

        func log(_ operation: String) throws {
            lock.lock(); operations.append(operation); lock.unlock()
            if let failing, operation.hasPrefix(failing) { throw VoiceClarityHALError(failure: .setup, step: failing, status: -50) }
        }
        func take() -> [String] { lock.lock(); defer { operations = []; lock.unlock() }; return operations }

        func release(_ operation: String) -> VoiceClarityRelease {
            lock.lock(); operations.append(operation); lock.unlock()
            if operation == "stop", let blockStop { blockStop.wait() }
            if operation == cleanupFailure { return .unconfirmed(-50) }
            if operation == "stop", missingDevice { return .gone }
            return .released
        }

        var hardware: VoiceClarityHardware {
            VoiceClarityHardware(
                now: { self.clock },
                createTap: { _, muted in try self.log(muted ? "tap muted" : "tap unmuted"); return .init(id: 41, uid: "tap-41") },
                validateTap: { _, _ in
                    if self.rejectingShape == "tap" { throw VoiceClarityHALError(failure: .format, step: "tap_format", status: nil) }
                },
                destroyTap: { self.release("destroy tap \($0.id)") },
                createAggregate: { _, uid in try self.log("aggregate \(uid)"); return .init(id: 42, uid: "aggregate-42") },
                validateAggregate: { _, _, _ in
                    if self.rejectingShape == "aggregate" { throw VoiceClarityHALError(failure: .streams, step: "aggregate_shape", status: nil) }
                },
                destroyAggregate: { self.release("destroy aggregate \($0.id)") },
                createIOProc: { _, renderer in try self.log("ioproc"); self.renderer = renderer; return { _, _, _, _, _, _, _ in noErr } },
                useOnlyTapInput: { _, _, count in try self.log("streams \(count)") },
                start: { _, _ in try self.log("start") },
                stop: { _, _ in self.release("stop") },
                destroyIOProc: { _, _ in self.release("destroy ioproc") },
                sleep: { _ in try? self.log("fade") },
                record: { event, _, info in self.events.append("\(event) \(info["reason"] ?? info["phase"] ?? "")") })
        }

        /// One IO cycle of the current session with an audible or silent tap.
        func callback(audible: Bool, route: VoiceClarityRoute, capturedAt: TimeInterval? = nil,
                      physicalInputBytes: UInt32? = nil) {
            guard let renderer else { return }
            let frames = 128, channels = route.channels
            let input = AudioBufferList.allocate(maximumBuffers: route.deviceInputStreams + 1)
            for index in 0..<route.deviceInputStreams { input[index] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil) }
            let tap = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels)
            tap.initialize(repeating: audible ? 0.1 : 0, count: frames * channels)
            input[route.deviceInputStreams] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: tap)
            if let physicalInputBytes, route.deviceInputStreams > 0 {
                input[0] = AudioBuffer(mNumberChannels: 20, mDataByteSize: physicalInputBytes, mData: tap)
            }
            let output = AudioBufferList.allocate(maximumBuffers: 1)
            let data = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels)
            output[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: data)
            _ = renderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, capturedAt: capturedAt ?? clock)
            tap.deallocate(); data.deallocate(); free(input.unsafeMutablePointer); free(output.unsafeMutablePointer)
        }
    }

    static let teardown = ["stop", "destroy ioproc", "destroy aggregate 42", "destroy tap 41"]
    static let unmutedSetup = ["tap unmuted", "aggregate tap-41", "ioproc", "streams 2", "start"]
    static let mutedSetup = ["tap muted", "aggregate tap-41", "ioproc", "streams 2", "start"]

    static func inputUsageDiagnostics() {
        // A post-start mask reset and a nonnull zero-byte buffer are different
        // hypotheses. Observe both without relaxing rejection or adding native IO.
        let masks: [[UInt32]] = [[1, 1], [0, 1]]
        for faultMask in masks {
            let hal = FakeHAL(), route = sampleRoute(inputs: 1, channels: 8)
            var reads = 0
            var events: [(String, [String: Double], [String: String])] = []
            var hardware = hal.hardware
            hardware.inspectInputUsage = { object, _, count in
                check(object == .init(id: 42, uid: "aggregate-42") && count == 2, "Inspection remains bound to the owned aggregate and stream count")
                try hal.log("inspect")
                reads += 1
                return reads == 1 ? [0, 1] : faultMask
            }
            hardware.record = { events.append(($0, $1, $2)) }
            let engine = VoiceClarityEngine(hardware: hardware, automaticTicks: false) { state, _ in hal.states.append(state) }
            engine.applyNow(route)
            check(hal.take() == unmutedSetup + ["inspect"], "First mask observation is after the unchanged one Start")
            let initial = events.first { $0.0 == "voice_clarity.engine.input_usage" }
            check(initial?.2["phase"] == "after_start" && initial?.2["enabled_flags"] == "0,1",
                  "Post-start telemetry preserves the actual observed mask")
            hal.callback(audible: true, route: route, physicalInputBytes: 0)
            check(reads == 1, "The realtime callback performs no property read or logging")
            engine.tickNow()
            check(hal.take() == ["inspect"] + teardown, "Fault inspection precedes ordinary ordered release and performs no extra setter/Start")
            let fault = events.last { $0.0 == "voice_clarity.engine.input_usage" }
            let expectedFlags = faultMask.map { $0 == 0 ? "0" : "1" }.joined(separator: ",")
            check(fault?.2["phase"] == "before_fault_release"
                  && fault?.2["enabled_flags"] == expectedFlags,
                  "A changed mask is retained, never inferred from the prepared value")
            let stopped = events.last { $0.0 == "voice_clarity.engine.stopped" }
            check(stopped?.1["fault_input_channels"] == 20 && stopped?.1["fault_input_bytes"] == 0
                  && stopped?.2["callback_fault"] == "physical_input_active" && hal.states.last == .failed,
                  "Zero-byte fault metadata survives Stop without treating the rejected route as processing")
        }
        let unavailable = FakeHAL()
        var hardware = unavailable.hardware
        var readings: [[String: String]] = []
        hardware.inspectInputUsage = { _, _, _ in throw VoiceClarityHALError(failure: .streams, step: "stream_usage_owner", status: -50) }
        hardware.record = { event, _, info in if event == "voice_clarity.engine.input_usage" { readings.append(info) } }
        let engine = VoiceClarityEngine(hardware: hardware, automaticTicks: false) { state, _ in unavailable.states.append(state) }
        engine.applyNow(sampleRoute())
        check(readings.first?["result"] == "unavailable" && readings.first?["step"] == "stream_usage_owner"
              && unavailable.states.last == .checking(waitingLong: false), "Unavailable diagnostics remain unknown and preserve the dry checking path")
        engine.applyNow(nil)
        check(unavailable.take() == unmutedSetup + teardown, "Unknown diagnostic evidence cannot introduce another tap or setter")
        let failedStart = FakeHAL()
        var failedHardware = failedStart.hardware
        var earlyReads = 0
        failedHardware.inspectInputUsage = { _, _, _ in earlyReads += 1; return [0, 1] }
        failedStart.failing = "start"
        let refused = VoiceClarityEngine(hardware: failedHardware, automaticTicks: false) { _, _ in }
        refused.applyNow(sampleRoute())
        check(earlyReads == 0, "A failed Start never reports a post-start observation")
        let noInputs = FakeHAL()
        var outputHardware = noInputs.hardware
        outputHardware.inspectInputUsage = { _, _, _ in earlyReads += 1; return [] }
        let outputOnly = VoiceClarityEngine(hardware: outputHardware, automaticTicks: false) { _, _ in }
        outputOnly.applyNow(sampleRoute(inputs: 0)); outputOnly.applyNow(nil)
        check(earlyReads == 0, "Output-only devices do not acquire an unnecessary input-property query")
        let processing = FakeHAL(), route = sampleRoute()
        var activeHardware = processing.hardware
        var dryReads = 0
        activeHardware.inspectInputUsage = { _, _, _ in dryReads += 1; return [0, 1] }
        let engaged = VoiceClarityEngine(hardware: activeHardware, automaticTicks: false) { state, _ in processing.states.append(state) }
        engaged.applyNow(route)
        processing.callback(audible: true, route: route); processing.callback(audible: true, route: route)
        engaged.tickNow()
        check(dryReads == 1 && processing.states.last == .processing(deviceName: route.deviceName),
              "Verified muted processing adds no diagnostic HAL read")
        processing.callback(audible: true, route: route, physicalInputBytes: 4); engaged.tickNow()
        check(dryReads == 1 && processing.states.last == .failed,
              "Engaged failure cleanup is never held behind a diagnostic HAL query")
    }

    static func otherAudioLevel() {
        let hostClock = VoiceClarityHAL.callbackTime()
        check(abs(hostClock - ProcessInfo.processInfo.systemUptime) < 0.1,
              "The bounded Core Audio callback clock shares the policy's uptime domain")
        let voice = sampleRoute(inputs: 1, channels: 8)
        let own = VoiceClarityDiscovery.AudioProcess(object: 9, pid: 900, parent: 1,
            executable: "/fixture/HChat", arguments: nil, runningOutput: false, outputDevices: [])
        check(VoiceClarityDiscovery.otherAudioRoute(voice, observerPID: 900, processes: []) == nil,
              "No exact local audio identity means no broad level tap")
        check(VoiceClarityDiscovery.otherAudioRoute(voice, observerPID: 200, processes: [own]) == nil,
              "Never treat Codex as the observing process")
        check(VoiceClarityDiscovery.otherAudioRoute(voice, observerPID: 900, processes: [own, own]) == nil,
              "Ambiguous duplicate process objects do not become an exclusion scope")
        let route = VoiceClarityDiscovery.otherAudioRoute(voice, observerPID: 900, processes: [own])!
        check(route.excludedProcesses == [.init(object: 2, pid: 200), .init(object: 9, pid: 900)],
              "Broad sample check excludes both Codex Voice and all known local IO")
        check(route.channels == 8 && route.deviceID == voice.deviceID && route.deviceUID == voice.deviceUID,
              "The check keeps all eight channels on the same output")
        let hal = FakeHAL()
        let engine = VoiceClarityEngine(hardware: hal.hardware, automaticTicks: false,
            purpose: .otherAudioLevel, playback: { value, _ in hal.levels.append(value) }) { state, _ in hal.states.append(state) }
        engine.applyNow(route, validUntil: hal.clock + 3)
        check(hal.take() == unmutedSetup, "Other audio uses the existing unmuted setup and physical-input exclusion")
        hal.callback(audible: true, route: route); engine.tickNow()
        check(hal.levels.last! == nil, "One callback does not establish fresh capture")
        hal.clock += 0.1
        hal.callback(audible: true, route: route); engine.tickNow()
        check(hal.levels.last.flatMap({ $0 })?.confirms(voice, now: hal.clock) == true, "Nonzero non-Codex samples establish playback")
        check(hal.take().isEmpty, "The level monitor never takes over or processes another app")
        hal.clock += 0.4
        hal.callback(audible: false, route: route); engine.tickNow()
        check(hal.levels.last.flatMap({ $0 })?.confirms(voice, now: hal.clock) == true, "One half-second evidence bound bridges short silent audio blocks")
        hal.clock += 0.2
        hal.callback(audible: false, route: route); engine.tickNow()
        check(hal.levels.last! == nil, "Continuing zero samples expire the playback evidence")
        engine.applyNow(nil)
        check(hal.take() == teardown && hal.levels.last! == nil, "Bypass clears level evidence and confirms ordinary cleanup")

        // Each uncertain cleanup stage keeps its exact owner; no new tap starts.
        for operation in teardown {
            let fake = FakeHAL()
            let monitor = VoiceClarityEngine(hardware: fake.hardware, automaticTicks: false,
                purpose: .otherAudioLevel) { state, _ in fake.states.append(state) }
            monitor.applyNow(route); _ = fake.take()
            fake.cleanupFailure = operation
            monitor.applyNow(nil); _ = fake.take()
            monitor.applyNow(route)
            check(fake.states.last == .cleanupPending && fake.take().isEmpty,
                  "Level cleanup at \(operation) refuses a replacement session")
            fake.cleanupFailure = nil; fake.clock += 1; monitor.tickNow()
            check(fake.states.last == .idle, "Level cleanup at \(operation) recovers")
        }
        let wrong = FakeHAL()
        let voiceEngine = VoiceClarityEngine(hardware: wrong.hardware, automaticTicks: false) { _, _ in }
        voiceEngine.applyNow(route)
        check(wrong.take().isEmpty, "A broad exclusion route can never enter the processing engine")
        let delayed = FakeHAL()
        let delayedMonitor = VoiceClarityEngine(hardware: delayed.hardware, automaticTicks: false, purpose: .otherAudioLevel,
            playback: { value, _ in delayed.levels.append(value) }) { _, _ in }
        delayedMonitor.applyNow(route); _ = delayed.take()
        delayed.callback(audible: true, route: route)
        delayed.callback(audible: true, route: route)
        delayed.clock += 0.6
        delayedMonitor.tickNow()
        check(delayed.levels.last! == nil, "Delayed watchdog consumption never stamps old audio as fresh playback")
        delayed.callback(audible: true, route: route, capturedAt: delayed.clock + 1)
        delayedMonitor.tickNow()
        check(delayed.levels.last! == nil, "A future callback stamp cannot establish current playback")
        delayed.callback(audible: true, route: route)
        delayedMonitor.tickNow()
        check(delayed.levels.last.flatMap({ $0 })?.audibleAt == delayed.clock,
              "Fresh callbacks recover with their original capture time")
        delayedMonitor.applyNow(nil)
        let silent = FakeHAL()
        let monitor = VoiceClarityEngine(hardware: silent.hardware, automaticTicks: false, purpose: .otherAudioLevel) {
            state, _ in silent.states.append(state)
        }
        monitor.applyNow(route); _ = silent.take()
        silent.clock += 21
        silent.callback(audible: false, route: route); monitor.tickNow()
        check(silent.states.last == .checking(waitingLong: true), "A silent level check preserves the existing conditional permission hint")
        monitor.applyNow(nil)
        check(silent.take() == teardown, "The permission hint never changes unmuted ownership or cleanup")
    }

    static func engine() throws {
        let route = sampleRoute(inputs: 1)
        let hal = FakeHAL()
        let engine = VoiceClarityEngine(hardware: hal.hardware, automaticTicks: false) { state, _ in hal.states.append(state) }
        func tick(_ seconds: TimeInterval = 0.1, audible: Bool? = nil) {
            hal.clock += seconds
            if let audible { hal.callback(audible: audible, route: route) }
            engine.tickNow()
        }

        // First engagement checks unmuted; nothing is muted without real Voice samples.
        engine.applyNow(route)
        check(hal.take() == unmutedSetup, "First engagement opens an unmuted check with only the tap input on")
        check(hal.states.last == .checking(waitingLong: false), "Checking is reported")
        for _ in 0..<205 { tick(audible: false) }
        check(hal.take().isEmpty, "Silent tap audio never leads to muting")
        check(hal.states.last == .checking(waitingLong: true), "A long silent check suggests the privacy setting")
        tick(audible: true)
        check(hal.take().isEmpty, "One audible cycle isn't enough")
        tick(audible: true)
        check(hal.take() == teardown + mutedSetup, "Two audible cycles rebuild with muted-when-tapped, after full teardown")
        check(hal.states.last == .processing(deviceName: route.deviceName), "Processing is reported")
        check(hal.renderer?.equalizer.wet == 0, "A new session starts flat and ramps in")

        // Unchanged route: no work. Bypass: fade, then reverse-order teardown.
        tick(audible: true)
        engine.applyNow(route)
        check(hal.take().isEmpty, "The same route is left alone")
        engine.applyNow(nil)
        check(hal.take() == ["fade"] + teardown, "Bypass fades, then stops IO before destroying anything")
        check(hal.states.last == .idle, "Bypass reports idle")

        // Every engagement proves capture. A permission can be revoked after bypass.
        engine.applyNow(route)
        check(hal.take() == unmutedSetup, "Re-enabling begins unmuted")
        tick(audible: true)
        tick(audible: true)
        check(hal.take() == teardown + mutedSetup, "Only fresh samples allow muting again")
        tick(audible: true)
        let moved = VoiceClarityRoute(processObject: route.processObject, processID: route.processID, deviceID: 8, deviceUID: "Speakers",
                                      deviceName: "Speakers", deviceTransport: "built_in", sampleRate: 44_100, channels: 2, deviceInputStreams: 0)
        engine.applyNow(moved)
        check(hal.take() == ["fade"] + teardown + ["tap unmuted", "aggregate tap-41", "ioproc", "start"], "A new output rechecks unmuted without changing physical inputs")

        // A stall after callbacks began, and before any callback at all.
        engine.applyNow(nil); _ = hal.take()
        engine.applyNow(route); _ = hal.take()
        tick(audible: true)
        tick(0.3); check(hal.take().isEmpty, "A short gap isn't a stall")
        tick(0.3)
        check(hal.take() == teardown && hal.states.last == .failed, "A stalled device returns Voice to native audio")
        hal.clock += 31
        engine.applyNow(route); _ = hal.take()
        tick(2.9); check(hal.take().isEmpty, "A device may take a moment to start")
        tick(0.2)
        check(hal.take() == teardown, "No callbacks at all is a stall")

        // A real-time fault ends the session; the same route waits out the backoff.
        hal.clock += 31
        engine.applyNow(route); _ = hal.take()
        let wrongInput = emptyList(1), wrongOutput = emptyList(2)
        _ = hal.renderer?.render(input: wrongInput.unsafePointer, output: wrongOutput.unsafeMutablePointer)
        free(wrongInput.unsafeMutablePointer); free(wrongOutput.unsafeMutablePointer)
        tick()
        check(hal.take() == teardown && hal.states.last == .failed, "A callback fault returns Voice to native audio")
        engine.applyNow(route); hal.clock += 29; engine.applyNow(route)
        check(hal.take().isEmpty, "A failed route isn't retried during the backoff")
        hal.clock += 2; engine.applyNow(route)
        check(hal.take() == unmutedSetup, "A failed route retries unmuted after the backoff")
        engine.applyNow(nil); _ = hal.take()

        // A stuck music or routing read cannot keep the last positive result alive.
        engine.applyNow(route, validUntil: hal.clock + 0.35)
        check(hal.take() == unmutedSetup, "Fresh evidence permits an unmuted check")
        tick(audible: true); tick(audible: true)
        check(hal.take() == teardown + mutedSetup, "Fresh evidence permits processing after audible samples")
        tick(0.2)
        check(hal.take() == teardown && hal.states.last == .idle, "Expired evidence restores native audio")
        engine.applyNow(route, validUntil: hal.clock - 0.1)
        check(hal.take().isEmpty, "An expired queued request never creates a tap")

        // Each setup failure destroys what was created, in reverse, and leaves IO stopped.
        let fresh = FakeHAL()
        let failing = VoiceClarityEngine(hardware: fresh.hardware, automaticTicks: false) { state, _ in fresh.states.append(state) }
        let expectations: [(String, [String])] = [
            ("tap", ["tap unmuted"]),
            ("aggregate", ["tap unmuted", "aggregate tap-41", "destroy tap 41"]),
            ("ioproc", ["tap unmuted", "aggregate tap-41", "ioproc", "destroy aggregate 42", "destroy tap 41"]),
            ("streams", ["tap unmuted", "aggregate tap-41", "ioproc", "streams 2"] + Array(teardown.dropFirst())),
            ("start", unmutedSetup + teardown)
        ]
        for (step, expected) in expectations {
            fresh.failing = step; fresh.clock += 60
            failing.applyNow(route)
            check(fresh.take() == expected, "Failure at \(step) cleans up in reverse")
            check(fresh.states.last == .failed, "Failure at \(step) is reported")
        }
        check(fresh.events.filter { $0.hasPrefix("voice_clarity.engine.failed") }.count == expectations.count, "Each failure is recorded")
    }

    static func cleanupFailures() {
        let route = sampleRoute(inputs: 1)
        let next = sampleRoute(inputs: 0)
        for (index, operation) in teardown.enumerated() {
            let hal = FakeHAL()
            let engine = VoiceClarityEngine(hardware: hal.hardware, automaticTicks: false) { state, _ in hal.states.append(state) }
            engine.applyNow(route)
            _ = hal.take()
            hal.cleanupFailure = operation
            engine.applyNow(index.isMultiple(of: 2) ? nil : next)
            check(hal.take() == Array(teardown.prefix(index + 1)), "\(operation) failure stops the release sequence")
            check(hal.states.last == .cleanupPending && hal.renderer != nil, "\(operation) retains ownership and reports uncertainty")
            check(!hal.events.contains { $0.hasPrefix("voice_clarity.engine.stopped") }, "\(operation) is not logged as stopped")
            engine.applyNow(nil, revision: 1)
            engine.applyNow(next, revision: 2)
            engine.tickNow()
            check(hal.take().isEmpty && hal.states.last == .cleanupPending, "Bypass and a new route wait for \(operation)")
            hal.clock += 1
            engine.tickNow()
            check(hal.take() == [operation] && hal.states.last == .cleanupPending, "A persistent \(operation) failure is retried alone")
            check(hal.events.filter { $0.hasPrefix("voice_clarity.engine.cleanup_unconfirmed") }.count == 1, "Repeated failure logs once")
            hal.cleanupFailure = nil
            hal.clock += 1
            engine.tickNow()
            check(hal.take() == Array(teardown.dropFirst(index)), "Recovery at \(operation) does not repeat completed steps")
            check(hal.states.last == .idle && hal.renderer == nil, "Recovery confirms release and drops the renderer")
            engine.applyNow(next, revision: 2)
            check(hal.take() == ["tap unmuted", "aggregate tap-41", "ioproc", "start"], "Fresh route can engage unmuted after recovery")
            engine.applyNow(nil)
        }

        let rollback = FakeHAL()
        let engine = VoiceClarityEngine(hardware: rollback.hardware, automaticTicks: false) { state, _ in rollback.states.append(state) }
        rollback.rejectingShape = "tap"
        rollback.cleanupFailure = "destroy tap 41"
        engine.applyNow(route)
        check(rollback.take() == ["tap unmuted", "destroy tap 41"] && rollback.states.last == .cleanupPending,
              "Setup rollback retains a tap whose format check and release both failed")
        rollback.cleanupFailure = nil
        rollback.clock += 1
        engine.tickNow()
        check(rollback.take() == ["destroy tap 41"] && rollback.states.last == .idle, "Rollback confirms release before reporting idle")

        rollback.rejectingShape = "aggregate"
        rollback.clock += 31
        engine.applyNow(route)
        check(rollback.take() == ["tap unmuted", "aggregate tap-41", "destroy aggregate 42", "destroy tap 41"],
              "An invalid aggregate is also tracked through cleanup")
        rollback.rejectingShape = nil
        rollback.clock += 31
        engine.applyNow(route)
        _ = rollback.take()
        rollback.missingDevice = true
        engine.applyNow(nil)
        check(rollback.take() == ["stop", "destroy tap 41"] && rollback.states.last == .idle, "A gone aggregate retires its IOProc and only the tap remains")

        var calls = 0
        func release(_ lookup: (OSStatus, String?), result: OSStatus = noErr) -> VoiceClarityRelease {
            VoiceClarityHAL.release(expectedUID: "owned", lookup: lookup) { calls += 1; return result }
        }
        check(release((noErr, "recycled")) == .gone, "A recycled ID is retired")
        check(release((kAudioHardwareBadObjectError, nil)) == .gone, "An invalid ID is retired")
        check(release((kAudioHardwareBadDeviceError, nil)) == .gone, "A disappeared device is retired")
        check(release((-50, nil)) == .unconfirmed(-50), "An ownership query failure remains uncertain")
        check(release((noErr, nil)) == .unconfirmed(kAudioHardwareBadPropertySizeError), "An unusable UID remains uncertain")
        check(release((noErr, "")) == .unconfirmed(kAudioHardwareBadPropertySizeError), "An empty UID remains uncertain")
        check(calls == 0, "No release call is made without verified ownership")
        check(release((noErr, "owned"), result: -50) == .unconfirmed(-50), "An owned release preserves HAL's failure")
        check(release((noErr, "owned")) == .released && calls == 2, "Only the exact UID permits a release call")
    }

    /// The async shutdown gives the engine's queue a finite time to report release. — Claude Opus 5.5; GPT-6.2 Sol
    static func engineQueue() async {
        let hal = FakeHAL()
        let engine = VoiceClarityEngine(hardware: hal.hardware, automaticTicks: false,
                                        queue: DispatchQueue(label: "VoiceClarityTests.engine")) { state, _ in hal.states.append(state) }
        engine.apply(sampleRoute(inputs: 0))
        let released = await engine.shutdown()
        check(released && hal.take() == ["tap unmuted", "aggregate tap-41", "ioproc", "start", "stop", "destroy ioproc", "destroy aggregate 42", "destroy tap 41"],
              "Shutdown waits for every native object to be destroyed")

        let fault = FakeHAL()
        fault.cleanupFailure = "stop"
        fault.blockStop = DispatchSemaphore(value: 0)
        var timing = VoiceClarityEngine.Timing()
        timing.shutdownWait = .milliseconds(100)
        let blocked = VoiceClarityEngine(hardware: fault.hardware, timing: timing, automaticTicks: false) { state, _ in fault.states.append(state) }
        blocked.apply(sampleRoute(inputs: 0))
        let start = ContinuousClock.now
        let confirmed = await blocked.shutdown()
        check(!confirmed && start.duration(to: .now) < .seconds(1), "A blocked HAL stop leaves shutdown finite and unconfirmed")
        fault.blockStop?.signal()
        await withCheckedContinuation { continuation in blocked.queue.async { continuation.resume() } }
        check(fault.states.last == .cleanupPending && fault.renderer != nil, "A native failure still owns the renderer after timeout")
        fault.blockStop = nil
        let persistent = await blocked.shutdown()
        check(!persistent && fault.states.last == .cleanupPending, "A failed final release never reports idle")
        fault.cleanupFailure = nil
        let recovered = await blocked.shutdown()
        check(recovered && fault.states.last == .idle && fault.renderer == nil, "Final cleanup can confirm eventual release")
    }

    // MARK: Discovery

    static func discovery() {
        let codex = "/Applications/Fixture Codex.app"
        let helperPath = codex + "/Contents/Frameworks/Codex Framework.framework/Versions/150.0/Helpers/Codex (Service).app/Contents/MacOS/Codex (Service)"
        let audio = ["Codex (Service)", "--type=utility", VoiceClarityDiscovery.audioServiceArgument, "--lang=en-GB"]
        func process(_ object: AudioObjectID, pid: pid_t, parent: pid_t? = 100, path: String? = helperPath, arguments: [String]? = audio,
                     running: Bool = true, devices: [AudioObjectID] = [7]) -> VoiceClarityDiscovery.AudioProcess {
            VoiceClarityDiscovery.AudioProcess(object: object, pid: pid, parent: parent, executable: path, arguments: arguments,
                                               runningOutput: running, outputDevices: devices)
        }
        let float = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1,
            mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        func device(_ id: AudioObjectID = 7, transport: UInt32 = kAudioDeviceTransportTypeUSB, alive: Bool = true, rate: Double = 48_000,
                    streams: [AudioStreamBasicDescription]? = nil, inputs: Int = 1) -> VoiceClarityDiscovery.OutputDevice {
            VoiceClarityDiscovery.OutputDevice(id: id, uid: "Scarlett-\(id)", name: "Scarlett", transport: transport, alive: alive,
                                               sampleRate: rate, outputStreams: streams ?? [float], inputStreams: inputs)
        }
        func find(_ processes: [VoiceClarityDiscovery.AudioProcess], _ output: VoiceClarityDiscovery.OutputDevice? = nil) -> VoiceClarityRouteResult {
            let output = output ?? device()
            return VoiceClarityDiscovery.voiceRoute(codexPID: 100, codexBundlePath: codex, processes: processes) { $0 == output.id ? output : nil }
        }
        let gpu = process(3, pid: 201, arguments: ["Codex (GPU)", "--type=gpu-process"])
        let other = process(4, pid: 300, parent: 1, path: "/Applications/Other.app/Contents/MacOS/Other", arguments: ["Other"])
        guard case .route(let route) = find([gpu, process(2, pid: 200), other]) else { return check(false, "The audio helper is found") }
        check(route == VoiceClarityRoute(processObject: 2, processID: 200, deviceID: 7, deviceUID: "Scarlett-7", deviceName: "Scarlett",
                                         deviceTransport: "usb", sampleRate: 48_000, channels: 2, deviceInputStreams: 1), "Route carries the exact device format")
        check(find([gpu, other]) == .unavailable(.voiceAudioNotFound), "No audio helper: native audio")
        check(find([process(2, pid: 200), process(5, pid: 202)]) == .unavailable(.voiceAudioAmbiguous), "Two audio helpers: native audio")
        check(find([process(2, pid: 200, parent: 999)]) == .unavailable(.voiceAudioNotFound), "A helper of another Codex process is ignored")
        check(find([process(2, pid: 200, parent: nil)]) == .unavailable(.voiceAudioNotFound), "Unknown ancestry is ignored")
        check(find([process(2, pid: 200, path: "/Applications/Fixture Codex.app.copy/Contents/MacOS/Codex (Service)")]) == .unavailable(.voiceAudioNotFound),
              "An executable outside the verified bundle is ignored")
        check(find([process(2, pid: 200, path: nil)]) == .unavailable(.voiceAudioNotFound), "An unreadable executable is ignored")
        check(find([process(2, pid: 200, arguments: nil)]) == .unavailable(.voiceAudioNotFound), "Unreadable arguments are ignored")
        check(find([process(2, pid: 200, running: false, devices: [])]) == .unavailable(.voiceAudioIdle), "An idle helper waits")
        check(find([process(2, pid: 200, devices: [7, 8])]) == .unavailable(.outputUnsupported), "Two outputs at once: native audio")
        check(find([process(2, pid: 200, devices: [9])]) == .unavailable(.outputUnsupported), "An unreadable device: native audio")
        var interleavedInt = float; interleavedInt.mFormatFlags = kAudioFormatFlagIsSignedInteger; interleavedInt.mBitsPerChannel = 16
        var planar = float; planar.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        var wide = float; wide.mChannelsPerFrame = 24
        for (name, output) in [("aggregate", device(transport: kAudioDeviceTransportTypeAggregate)), ("gone", device(alive: false)),
                               ("two output streams", device(streams: [float, float])), ("integer", device(streams: [interleavedInt])),
                               ("non-interleaved", device(streams: [planar])), ("too many channels", device(streams: [wide])),
                               ("rate mismatch", device(rate: 44_100)), ("no streams", device(streams: []))] {
            check(find([process(2, pid: 200)], output) == .unavailable(.outputUnsupported), "Unsupported output (\(name)): native audio")
        }
        guard case .route(let mono) = find([process(2, pid: 200)], device(streams: [{ var m = float; m.mChannelsPerFrame = 1; m.mBytesPerFrame = 4; m.mBytesPerPacket = 4; return m }()], inputs: 0)) else {
            return check(false, "Mono output is supported")
        }
        check(mono.channels == 1 && mono.deviceInputStreams == 0, "Mono output keeps its one channel")

        let spotify = "/Applications/Fixture Spotify.app"
        let spotifyProcesses = [
            process(10, pid: 500, parent: 1, path: spotify + "/Contents/MacOS/Spotify", arguments: nil, devices: [7]),
            process(11, pid: 501, parent: 500, path: spotify + "/Contents/Frameworks/Spotify Helper.app/Contents/MacOS/Spotify Helper", arguments: nil, devices: [8]),
            process(12, pid: 502, parent: 500, path: "/Applications/Elsewhere.app/Contents/MacOS/x", arguments: nil, devices: [9]),
            process(13, pid: 503, parent: 500, path: spotify + "/Contents/MacOS/Spotify", arguments: nil, running: false, devices: [10]),
            process(2, pid: 200, devices: [11])
        ]
        let devices = Dictionary(uniqueKeysWithValues: ([7, 8, 9, 10, 11] as [AudioObjectID]).map { ($0, device($0)) })
        let outputs = VoiceClarityDiscovery.spotifyOutputs(spotifyPID: 500, spotifyBundlePath: spotify, processes: spotifyProcesses) { devices[$0] }
        check(outputs == ["Scarlett-7", "Scarlett-8"], "Spotify output: its own process and helpers inside its bundle, only while running")
        check(VoiceClarityDiscovery.transportName(kAudioDeviceTransportTypeBluetoothLE) == "bluetooth", "Transport names are metadata only")
    }

    // MARK: Policy

    static func policy() {
        let route = sampleRoute(inputs: 1)
        func reading(_ route: VoiceClarityRouteResult = .route(sampleRoute(inputs: 1)), music: VoiceClarityMusicRead? = nil, at: TimeInterval = 100) -> VoiceClarityReading {
            VoiceClarityReading(route: route, music: music, readAt: at)
        }
        func decide(enabled: Bool = true, music: Bool = false, call: VoiceClarityCallGate.Verdict = .active, _ read: VoiceClarityReading? = reading(),
                    now: TimeInterval = 101) -> VoiceClarityDecision {
            VoiceClarityPolicy.decide(enabled: enabled, duringMusicOnly: music, call: call, reading: read, now: now)
        }
        check(decide(enabled: false) == VoiceClarityDecision(route: nil, status: .off), "Off is native audio")
        check(decide(call: .none) == VoiceClarityDecision(route: nil, status: .waitingForCall), "No live call is native audio")
        check(decide(nil).route == nil && decide(nil).status == .checking, "No read yet is native audio")
        check(decide(now: 107).route == nil, "A stale read is native audio")
        check(decide(reading(at: 103)).route == nil, "A read from the future is native audio")
        check(decide() == VoiceClarityDecision(route: route, status: .engaging), "Live call and verified route engage")
        check(decide(reading(.unavailable(.voiceAudioIdle))).status == .waitingForVoiceAudio, "Idle Voice audio waits")
        check(decide(reading(.unavailable(.outputUnsupported))).status == .outputUnsupported, "Unsupported output is reported")
        for reason in [VoiceClarityUnavailable.codexNotIdentified, .voiceAudioNotFound, .voiceAudioAmbiguous] {
            check(decide(reading(.unavailable(reason))) == VoiceClarityDecision(route: nil, status: .voiceAudioUnidentified), "\(reason) is native audio")
        }

        func music(_ playback: SpotifyPlaybackRead, _ outputs: Set<String> = ["Scarlett-7"]) -> VoiceClarityMusicRead {
            VoiceClarityMusicRead(playback: playback, outputDeviceUIDs: outputs)
        }
        check(decide(music: true, reading(music: music(.player(.playing, volume: 40)))).route == route, "Local Spotify playback engages")
        let audible = VoiceClarityPlaybackReading(deviceID: route.deviceID, deviceUID: route.deviceUID, audibleAt: 100.8)
        func broader(_ evidence: VoiceClarityPlaybackReading?, now: TimeInterval = 101,
                     call: VoiceClarityCallGate.Verdict = .active, enabled: Bool = true) -> VoiceClarityDecision {
            VoiceClarityPolicy.decide(enabled: enabled, duringMusicOnly: true, call: call,
                reading: reading(music: music(.closed)), now: now, otherAudio: evidence)
        }
        check(broader(audible).route == route, "Another player's actual same-output audio works without Spotify")
        check(broader(nil).route == nil, "Active metadata or no sample proof never enables Clarity")
        check(broader(audible, now: 101.31).route == nil, "Stale audio samples cannot keep processing alive")
        check(broader(audible, now: 100.7).route == nil, "Future sample times are refused")
        check(broader(audible, call: .none).route == nil && broader(audible, enabled: false).route == nil,
              "Broad samples do not override call identity or the master bypass")
        check(broader(.init(deviceID: 8, deviceUID: route.deviceUID, audibleAt: 100.8)).route == nil
              && broader(.init(deviceID: route.deviceID, deviceUID: "Other", audibleAt: 100.8)).route == nil,
              "Neither a different device nor a reused UID alone can prove the same output")
        let cases: [(VoiceClarityMusicRead?, VoiceClarityStatus)] = [
            (nil, .waitingForMusic(.unreadable)),
            (music(.closed), .waitingForMusic(.spotifyClosed)),
            (music(.permissionRequired), .spotifyAccessNeeded),
            (music(.unreadable), .waitingForMusic(.unreadable)),
            (music(.player(.paused, volume: 40)), .waitingForMusic(.paused)),
            (music(.player(.stopped, volume: 40)), .waitingForMusic(.paused)),
            (music(.player(.other, volume: 40)), .waitingForMusic(.paused)),
            (music(.player(.playing, volume: 0)), .waitingForMusic(.muted)),
            (music(.player(.playing, volume: 40), ["Speakers"]), .waitingForMusic(.otherOutput)),
            (music(.player(.playing, volume: 40), []), .waitingForMusic(.otherOutput)) // Spotify Connect: nothing local
        ]
        for (read, status) in cases {
            check(decide(music: true, reading(music: read)) == VoiceClarityDecision(route: nil, status: status), "Music \(status) is native audio")
        }
        check(SpotifyPlayerState(code: 0x6b50_5350) == .playing && SpotifyPlayerState(code: 0x6b50_5370) == .paused
              && SpotifyPlayerState(code: 0x6b50_5353) == .stopped && SpotifyPlayerState(code: 0) == .other, "Spotify player codes")

        var gate = VoiceClarityCallGate()
        check(gate.verdict == .none, "No live evidence leaves Voice native")
        gate.observe(.init(presence: .active, callIdentifier: "saved-call"))
        check(gate.verdict == .none, "Saved-only presence never takes over the helper")
        gate.observe(.init(presence: .active, callIdentifier: "saved-call", verifiedCallIdentifier: "saved-call"))
        check(gate.verdict == .active, "A verified live call is eligible")
        gate.observe(.init(presence: .unknown, callIdentifier: "saved-call"))
        check(gate.verdict == .none, "Unknown evidence restores native audio")
        gate.observe(.init(presence: .active, callIdentifier: "call-2", verifiedCallIdentifier: "call-2"))
        check(gate.callIdentifier == "call-2", "Replacement call carries its own identity")
        gate.observe(.init(presence: .inactive, callIdentifier: nil))
        check(gate.verdict == .none, "An ended call leaves Voice native")

        check(VoiceClarityStatus.combined(.engaging, engine: .idle) == .starting(waitingLong: false), "Engaging before the engine reports")
        check(VoiceClarityStatus.combined(.engaging, engine: .checking(waitingLong: true)) == .starting(waitingLong: true), "Checking shows starting")
        check(VoiceClarityStatus.combined(.engaging, engine: .processing(deviceName: "Scarlett")) == .on(deviceName: "Scarlett"), "Processing shows on")
        check(VoiceClarityStatus.combined(.engaging, engine: .failed) == .failed, "Failure shows")
        check(VoiceClarityStatus.combined(.waitingForCall, engine: .processing(deviceName: "x")) == .waitingForCall, "A bypass decision wins over a late engine report")
    }

    // MARK: Fixtures

    static func emptyList(_ count: Int) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: count)
        for index in 0..<count { list[index] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil) }
        return list
    }

    static func sampleRoute(inputs: Int = 1, channels: Int = 2) -> VoiceClarityRoute {
        VoiceClarityRoute(processObject: 2, processID: 200, deviceID: 7, deviceUID: "Scarlett-7", deviceName: "Scarlett",
                          deviceTransport: "usb", sampleRate: 48_000, channels: channels, deviceInputStreams: inputs)
    }

    static func processed(_ input: [Float], rate: Double, channels: Int) -> [Float] {
        let equalizer = VoiceClarityEqualizer(sampleRate: rate, channels: channels)!
        var output: [Float] = []
        var start = 0
        let block = 512 * channels // Core Audio-sized cycles
        while start < input.count {
            let end = min(input.count, start + block)
            output += run(equalizer, Array(input[start..<end]), wet: 1, channels: channels)
            start = end
        }
        return output
    }

    static func run(_ equalizer: VoiceClarityEqualizer, _ input: [Float], wet: Float, channels: Int = 1) -> [Float] {
        var output = [Float](repeating: 0, count: input.count)
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                equalizer.process(source.baseAddress!, into: target.baseAddress!, frames: input.count / channels, wetTarget: wet)
            }
        }
        return output
    }

    static func sine(_ frequency: Double, rate: Double, frames: Int, amplitude: Double) -> [Float] {
        (0..<frames).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    static func interleave(_ channels: [[Float]]) -> [Float] {
        var result = [Float](repeating: 0, count: channels[0].count * channels.count)
        for frame in 0..<channels[0].count { for (index, channel) in channels.enumerated() { result[frame * channels.count + index] = channel[frame] } }
        return result
    }

    static func rms(_ samples: ArraySlice<Float>) -> Double {
        (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    static func decibels(_ ratio: Double) -> Double { 20 * log10(ratio) }

    static func noise(_ frames: Int, seed: UInt64, amplitude: Float) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        return (0..<frames).map { _ in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return amplitude * (Float(state >> 40) / Float(1 << 24) * 2 - 1)
        }
    }

    /// Voiced speech-like sound: a gliding 110–170 Hz source with harmonics shaped by three
    /// formants and a spectral tilt, a 4 Hz syllable envelope, and high-band fricative bursts.
    static func syntheticSpeech(rate: Double, frames: Int) -> [Float] {
        let formants: [(Double, Double)] = [(500, 120), (1_500, 180), (2_500, 250)]
        var phases = [Double](repeating: 0, count: 40)
        let hiss = noise(frames, seed: 3, amplitude: 1)
        var previous: Float = 0
        var result = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            let time = Double(index) / rate
            let f0 = 140 + 30 * sin(2 * .pi * 0.7 * time)
            let syllable = 0.5 * (1 - cos(2 * .pi * 4 * time))
            var voiced = 0.0
            for harmonic in 1...40 where Double(harmonic) * f0 < 6_000 {
                let frequency = Double(harmonic) * f0
                phases[harmonic - 1] += 2 * .pi * frequency / rate
                let envelope = formants.reduce(0.0) { $0 + 1 / (1 + pow((frequency - $1.0) / $1.1, 2)) } * pow(frequency / 140, -0.5)
                voiced += envelope * sin(phases[harmonic - 1])
            }
            // A first difference turns noise into a rising, consonant-like hiss.
            let fricative = (Double(index) / rate).truncatingRemainder(dividingBy: 0.25) < 0.05 ? Double(hiss[index] - previous) * 0.15 : 0
            previous = hiss[index]
            result[index] = Float(voiced * syllable * 0.12 + fricative)
        }
        let peak = result.map { abs($0) }.max()!
        return result.map { $0 / peak * 0.5 }
    }

    /// Music-like masker: a sustained A major chord with harmonics, a 55 Hz kick and hi-hats.
    static func fakeMusic(rate: Double, frames: Int, matchingRMS target: Double) -> [Float] {
        let notes = [110.0, 164.8, 220, 277.2, 329.6]
        let hats = noise(frames, seed: 11, amplitude: 1)
        var previous: Float = 0
        var result = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            let time = Double(index) / rate
            var chord = 0.0
            for note in notes { for harmonic in 1...8 { chord += sin(2 * .pi * note * Double(harmonic) * time) / Double(harmonic) } }
            let beat = time.truncatingRemainder(dividingBy: 0.5)
            let kick = sin(2 * .pi * 55 * beat) * exp(-beat * 18) * 3
            let hat = time.truncatingRemainder(dividingBy: 0.25) < 0.03 ? Double(hats[index] - previous) * 2 : 0
            previous = hats[index]
            result[index] = Float(chord * 0.2 + kick + hat)
        }
        let scale = Float(target / rms(result[...]))
        return result.map { $0 * scale }
    }

    /// Ungated ITU-R BS.1770 loudness at 48 kHz (its published K-weighting coefficients), in LU.
    static func kWeightedLoudness(_ samples: [Float], _ skip: Int) -> Double {
        let stages: [([Double], [Double])] = [
            ([1.53512485958697, -2.69169618940638, 1.19839281085285], [-1.69065929318241, 0.73248077421585]),
            ([1, -2, 1], [-1.99004745483398, 0.99007225036621])
        ]
        var signal = samples.map(Double.init)
        for (b, a) in stages {
            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            for index in signal.indices {
                let x = signal[index]
                let y = b[0] * x + b[1] * x1 + b[2] * x2 - a[0] * y1 - a[1] * y2
                x2 = x1; x1 = x; y2 = y1; y1 = y
                signal[index] = y
            }
        }
        let power = signal[skip...].reduce(0) { $0 + $1 * $1 } / Double(signal.count - skip)
        return -0.691 + 10 * log10(power)
    }

    /// Energy in one octave band: an RBJ band-pass (0 dB peak), applied twice for steeper skirts.
    static func bandEnergy(_ samples: [Float], _ center: Double, _ rate: Double, _ skip: Int) -> Double {
        let omega = 2 * .pi * center / rate, alpha = sin(omega) / (2 * 1.414)
        let a0 = 1 + alpha
        let b = [alpha / a0, 0, -alpha / a0], a = [-2 * cos(omega) / a0, (1 - alpha) / a0]
        var signal = samples.map(Double.init)
        for _ in 0..<2 {
            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            for index in signal.indices {
                let x = signal[index]
                let y = b[0] * x + b[1] * x1 + b[2] * x2 - a[0] * y1 - a[1] * y2
                x2 = x1; x1 = x; y2 = y1; y1 = y
                signal[index] = y
            }
        }
        return signal[skip...].reduce(0) { $0 + $1 * $1 }
    }
}
