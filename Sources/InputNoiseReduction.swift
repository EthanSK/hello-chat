// Optional input-only Apple Sound Isolation on the existing speech-processing path.
// Ethan calls this “voice isolation”; it cleans H Chat's samples, not Codex Voice
// or Control Centre's Mic Mode. No I/O unit, device selection or audio engine is
// created here, so this feature cannot choose a microphone or playback route.
// Native format/latency setup follows the separately qualified offline prototype.
// — GPT-6.1 Sol
// Retained for a later explicit opt-in; no hidden microphone processing. — GPT-6.1 Sol
enum InputNoiseReductionAvailability { static let isAvailable = false }

import AudioToolbox
import AVFoundation
import Foundation

/// One serial, stateful effect per capture generation, outside the input callback. — GPT-6.1 Sol
actor InputNoiseReductionProcessor {
    struct Output {
        let buffer: AVAudioPCMBuffer
        let latency: Double
    }
    private var effect: AppleInputNoiseReductionEffect?

    func process(_ buffer: AVAudioPCMBuffer) throws -> Output {
        do {
            guard buffer.format.commonFormat == .pcmFormatFloat32, buffer.format.channelCount == 1,
                  buffer.frameLength > 0, buffer.floatChannelData != nil else { throw InputNoiseReductionFailure.invalidFormat }
            if effect == nil { effect = try AppleInputNoiseReductionEffect(sampleRate: buffer.format.sampleRate) }
            guard let effect else { throw InputNoiseReductionFailure.unavailable }
            return try Output(buffer: effect.process(buffer), latency: effect.latency)
        } catch {
            // A partly rendered unit cannot supply a later generation's tail.
            // Dispose here on the processing actor, not at a caller's last release.
            // Found and fixed by GPT-6.1 Sol.
            effect = nil
            throw error
        }
    }

    // Real audio gaps, explicit configuration changes and recording boundaries
    // retire buffered samples. Ordinary recognizer rollovers keep the effect.
    // No old processed tail may cross into a new command context. — GPT-6.1 Sol
    func reset() { effect = nil }
}

enum InputNoiseReductionState: Equatable {
    case off, waiting, active(latency: Double), unavailable, unsupported

    var diagnostics: [String: Any] {
        switch self {
        case .off: return ["state": "off"]
        case .waiting: return ["state": "waiting"]
        case .active(let latency): return ["state": "active", "latencyMs": latency * 1000]
        case .unavailable: return ["state": "failed"]
        case .unsupported: return ["state": "unsupported"]
        }
    }
}

enum InputNoiseReductionFailure: Error {
    case unsupported, unavailable, invalidFormat, invalidLatency, inputConsumption
    case audioUnit(OSStatus)
}

/// Standard voice model only; no VoiceProcessingIO or output-side ducking. — GPT-6.1 Sol
private final class AppleInputNoiseReductionEffect {
    private var unit: AudioUnit?
    private var source: AVAudioPCMBuffer?
    private var sourceOffset = 0
    private var sourceUnderflow = false
    private var sampleTime = 0.0
    private let sampleRate: Double
    private(set) var latency = 0.0
    private let blockFrames: UInt32 = 1024

    init(sampleRate: Double) throws {
        guard sampleRate.isFinite, sampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw InputNoiseReductionFailure.invalidFormat
        }
        self.sampleRate = sampleRate
        var description = AudioComponentDescription(componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { throw InputNoiseReductionFailure.unsupported }
        var created: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &created))
        guard let created else { throw InputNoiseReductionFailure.unavailable }
        do {
            var stream = format.streamDescription.pointee
            for scope in [kAudioUnitScope_Input, kAudioUnitScope_Output] {
                try Self.check(AudioUnitSetProperty(created, kAudioUnitProperty_StreamFormat, scope, 0,
                                                   &stream, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)))
            }
            var maximum = blockFrames
            try Self.check(AudioUnitSetProperty(created, kAudioUnitProperty_MaximumFramesPerSlice,
                kAudioUnitScope_Global, 0, &maximum, UInt32(MemoryLayout<UInt32>.size)))
            var callback = AURenderCallbackStruct(inputProc: Self.supplyInput,
                inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            try Self.check(AudioUnitSetProperty(created, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input,
                0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)))
            // Apple defines Standard voice as1 and HQ voice as0. HQ was slower
            // and did not consistently improve the supplied noise fixtures.
            // The initially-off feature therefore has one qualified mode. — GPT-6.1 Sol
            try Self.check(AudioUnitSetParameter(created, kAUSoundIsolationParam_SoundToIsolate,
                                                kAudioUnitScope_Global, 0, 1, 0))
            try Self.check(AudioUnitSetParameter(created, kAUSoundIsolationParam_WetDryMixPercent,
                                                kAudioUnitScope_Global, 0, 100, 0))
            try Self.check(AudioUnitInitialize(created))
            var seconds: Float64 = 0, size = UInt32(MemoryLayout<Float64>.size)
            try Self.check(AudioUnitGetProperty(created, kAudioUnitProperty_Latency,
                kAudioUnitScope_Global, 0, &seconds, &size))
            guard seconds.isFinite, seconds >= 0, seconds < 1 else { throw InputNoiseReductionFailure.invalidLatency }
            var mode: AudioUnitParameterValue = -1
            try Self.check(AudioUnitGetParameter(created, kAUSoundIsolationParam_SoundToIsolate,
                                                kAudioUnitScope_Global, 0, &mode))
            guard mode == 1 else { throw InputNoiseReductionFailure.unavailable }
            latency = seconds
            unit = created
        } catch {
            AudioUnitUninitialize(created); AudioComponentInstanceDispose(created)
            throw error
        }
    }

    deinit {
        if let unit { AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) }
    }

    func process(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard let unit, input.format.commonFormat == .pcmFormatFloat32,
              input.format.channelCount == 1, input.format.sampleRate == sampleRate,
              input.frameLength > 0, input.floatChannelData != nil,
              let output = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength),
              let block = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: blockFrames),
              let destination = output.floatChannelData?[0], let rendered = block.floatChannelData?[0] else {
            throw InputNoiseReductionFailure.invalidFormat
        }
        source = input; sourceOffset = 0; sourceUnderflow = false
        defer { source = nil }
        var offset: UInt32 = 0
        while offset < input.frameLength {
            let count = min(blockFrames, input.frameLength - offset)
            block.frameLength = count
            var timestamp = AudioTimeStamp()
            timestamp.mFlags = .sampleTimeValid; timestamp.mSampleTime = sampleTime
            var flags = AudioUnitRenderActionFlags()
            try Self.check(AudioUnitRender(unit, &flags, &timestamp, 0, count, block.mutableAudioBufferList))
            destination.advanced(by: Int(offset)).update(from: rendered, count: Int(count))
            sampleTime += Double(count); offset += count
        }
        guard !sourceUnderflow, sourceOffset == Int(input.frameLength) else {
            throw InputNoiseReductionFailure.inputConsumption
        }
        output.frameLength = input.frameLength
        return output
    }

    // Render calls are synchronous and serialized by the processor actor. This
    // callback only supplies that call's owned mono buffer, never a live device.
    // Unexpected pull sizes fail the whole frame instead of silently losing audio.
    // — GPT-6.1 Sol
    private static let supplyInput: AURenderCallback = { reference, _, _, _, frames, data in
        let effect = Unmanaged<AppleInputNoiseReductionEffect>.fromOpaque(reference).takeUnretainedValue()
        guard let data, let input = effect.source?.floatChannelData?[0], let source = effect.source else { return kAudio_ParamError }
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        guard buffers.count == 1, let destination = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return kAudio_ParamError }
        let available = max(0, min(Int(frames), Int(source.frameLength) - effect.sourceOffset))
        if available > 0 { destination.update(from: input.advanced(by: effect.sourceOffset), count: available) }
        if available < Int(frames) {
            effect.sourceUnderflow = true
            destination.advanced(by: available).initialize(repeating: 0, count: Int(frames) - available)
        }
        effect.sourceOffset += available
        return noErr
    }

    private static func check(_ status: OSStatus) throws {
        if status != noErr { throw InputNoiseReductionFailure.audioUnit(status) }
    }
}
