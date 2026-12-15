// Set the selected Mac output's native volume without selecting a device, unmuting it,
// or changing microphone/alert controls. GateModel and Agent Control share this owner. — GPT-6.1 Sol
import AudioToolbox
import CoreAudio
import Foundation

struct SystemOutputVolume {
    struct Device: Equatable {
        let id: AudioObjectID
        let uid: String
        let name: String
        var relay: RelayRoute? = nil
    }
    // Freeze the real relay incarnation and source with the destination. Rechecking only the
    // EPOS UID would miss a stopped/replaced Headset route. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    struct RelayRoute: Equatable {
        let process: AudioObjectID
        let pid: pid_t
        let launchedAt: Double
        let sourceID: AudioObjectID
        let sourceUID: String
        let sourceName: String
    }
    struct Control: Equatable {
        let selector: AudioObjectPropertySelector
        let element: AudioObjectPropertyElement
        let value: Float
    }
    struct Snapshot {
        let device: Device
        let percent: Int?
        let muted: Bool?
        // Visible finding 4: true only when this set() reached a real property write. A read,
        // and a set() that found every control already at its target, report false, so a
        // readback-only confirmation can't retire the spoken first-effect deadline. Agent
        // Control's responses don't include it. — Claude Opus 5.5
        var wrote = false
        var before: [Control] = []
        var confirmed: [Control] = []
        var adjustable: Bool { percent != nil }
    }
    // Unavailable relay proof is distinct from a changed device so feedback cannot invent a
    // route change. Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    enum Failure: Error {
        case invalidValue, noOutput, outputChanged, relayUnavailable, unsupported(String), invalidRead, read(OSStatus), write(OSStatus), unconfirmed
    }
    struct OperationFailure: Error {
        let underlying: Error
        let beforeDispatch: Bool
    }
    struct Hardware {
        var current: () throws -> Device
        var controls: (Device) throws -> [Control]
        var muted: (Device) -> Bool?
        var write: (Device, Control, Float) throws -> Void
    }
    let hardware: Hardware
    init(hardware: Hardware = .native) { self.hardware = hardware }

    func read() throws -> Snapshot {
        let device = try hardware.current()
        let controls = try hardware.controls(device)
        try validate(controls)
        guard try hardware.current() == device else { throw Failure.outputChanged }
        return Snapshot(device: device, percent: controls.map(\.value).max().map { Int(($0 * 100).rounded()) }, muted: hardware.muted(device))
    }

    // Ethan's “Set volume thirty” is absolute volume on the output selected at admission.
    // A later output change refuses instead of adjusting a different speaker. — GPT-6.1 Sol
    func set(_ percent: Int, on expected: Device) throws -> Snapshot {
        try set(.absolute(percent), on: expected)
    }
    // Refactor of existing set(Int) native writer with new relative arithmetic.
    // Relative values read this same selected device inside the native writer.
    // Unsupported controls and replacement routes retain the existing refusal.
    //
    // Visible finding 6 (GPT-6.2 Astra, 8 December 2026): the caller's early check runs before
    // this detached work, and the device and control reads below can take long enough for the
    // spoken deadline to pass. `beforeFirstWrite` is the spoken step's existing locked permit
    // (SpokenDispatchPermission.claimDispatch, passed in by GateModel; nil for Agent Control).
    // It runs immediately before the first property write that is actually needed, after that
    // property's route check: it throws if the permit expired or was cancelled, and otherwise
    // records the real first write there, at the writer (finding 4). The scheduler's in-flight
    // revision path returns before its own completion mark, so this is where it must happen.
    // A no-op set never calls it. Later stereo writes of an operation that has started are
    // not rechecked, so a half-written pair still completes; each keeps its own route check.
    // A refusal is a failure before dispatch. Found by GPT-6.2 Astra. Fixed by
    // Claude Opus 5.5. — Claude Opus 5.5
    func set(_ adjustment: VolumeAdjustment, on expected: Device,
             restore: (expected: [Control], target: [Control])? = nil,
             beforeFirstWrite: (@Sendable () throws -> Void)? = nil) throws -> Snapshot {
        var dispatched = false
        do {
            guard adjustment.isValid else { throw Failure.invalidValue }
            guard try hardware.current() == expected else { throw Failure.outputChanged }
            let controls = try hardware.controls(expected)
            guard !controls.isEmpty else { throw Failure.unsupported(expected.name) }
            try validate(controls)
            guard let peak = controls.map(\.value).max() else { throw Failure.unsupported(expected.name) }
            guard let percent = adjustment.target(from: Int((peak * 100).rounded())) else { throw Failure.invalidValue }
            let targets: [Float]
            let requested: Float
            if let restore {
                // Keep the channel balance even when undoing a change to zero.
                guard controls == restore.expected, controls.count == restore.target.count,
                      zip(controls, restore.target).allSatisfy({ $0.selector == $1.selector && $0.element == $1.element }) else {
                    throw AdjustmentHistoryError.changed
                }
                try validate(restore.target)
                targets = restore.target.map(\.value)
                guard let goal = targets.max() else { throw Failure.invalidRead }
                requested = goal
            } else {
                requested = Float(percent) / 100
                targets = controls.map { peak > 0 ? $0.value * requested / peak : requested }
            }
            for (control, value) in zip(controls, targets) {
                guard try hardware.current() == expected else { throw Failure.outputChanged }
                // A preferred stereo pair keeps its relative balance. Zeroed channels have
                // no remaining balance to preserve, so both take the requested value. — GPT-6.1 Sol
                if abs(value - control.value) > 0.0001 {
                    if !dispatched { try beforeFirstWrite?() }   // Refused: nothing has been written.
                    dispatched = true
                    try hardware.write(expected, control, value)
                }
            }
            guard try hardware.current() == expected else { throw Failure.outputChanged }
            let actual = try hardware.controls(expected)
            try validate(actual)
            guard actual.map({ ($0.selector, $0.element) }).elementsEqual(controls.map { ($0.selector, $0.element) }, by: ==),
                  zip(actual, targets).allSatisfy({ abs($0.0.value - $0.1) <= 0.005 }),
                  let readback = actual.map(\.value).max(), abs(readback - requested) <= 0.005 else { throw Failure.unconfirmed }
            return Snapshot(device: expected, percent: Int((readback * 100).rounded()), muted: hardware.muted(expected), wrote: dispatched, before: controls, confirmed: actual)
        } catch {
            throw OperationFailure(underlying: error, beforeDispatch: !dispatched)
        }
    }

    private func validate(_ controls: [Control]) throws {
        guard controls.allSatisfy({ $0.value.isFinite && (0...1).contains($0.value) }) else { throw Failure.invalidRead }
    }
}

extension SystemOutputVolume.Hardware {
    static let native = Self(current: {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        guard status == noErr else { throw SystemOutputVolume.Failure.read(status) }
        guard id != kAudioObjectUnknown else { throw SystemOutputVolume.Failure.noOutput }
        return try device(id)
    }, controls: { device in
        // Prefer the native main control. Some stereo devices expose only their preferred
        // channels; unsupported interfaces never receive simulated keypresses or route changes. — GPT-6.1 Sol
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar] {
            if let value = try scalar(device.id, selector, kAudioObjectPropertyElementMain, writable: true) {
                return [.init(selector: selector, element: kAudioObjectPropertyElementMain, value: value)]
            }
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyPreferredChannelsForStereo,
                                                mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device.id, &address) else { return [] }
        var pair: [UInt32] = [0, 0], size = UInt32(2 * MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &pair)
        guard status == noErr else { throw SystemOutputVolume.Failure.read(status) }
        guard size == 2 * MemoryLayout<UInt32>.size, pair.allSatisfy({ $0 > 0 }) else { return [] }
        var result: [SystemOutputVolume.Control] = []
        for element in Array(Set(pair)).sorted() {
            guard let value = try scalar(device.id, kAudioDevicePropertyVolumeScalar, element, writable: true) else { return [] }
            result.append(.init(selector: kAudioDevicePropertyVolumeScalar, element: element, value: value))
        }
        return result
    }, muted: { device in
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device.id, &address) else { return nil }
        var value = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &value) == noErr ? value != 0 : nil
    }, write: { device, control, requested in
        guard try string(device.id, kAudioDevicePropertyDeviceUID) == device.uid else { throw SystemOutputVolume.Failure.outputChanged }
        var address = AudioObjectPropertyAddress(mSelector: control.selector, mScope: kAudioObjectPropertyScopeOutput, mElement: control.element)
        var value = requested
        let status = AudioObjectSetPropertyData(device.id, &address, 0, nil, UInt32(MemoryLayout<Float>.size), &value)
        guard status == noErr else { throw SystemOutputVolume.Failure.write(status) }
    })

    static func device(_ id: AudioObjectID) throws -> SystemOutputVolume.Device {
        guard id != kAudioObjectUnknown else { throw SystemOutputVolume.Failure.noOutput }
        return try .init(id: id, uid: string(id, kAudioDevicePropertyDeviceUID), name: string(id, kAudioObjectPropertyName))
    }

    private static func string(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { throw SystemOutputVolume.Failure.read(status) }
        guard let value else { throw SystemOutputVolume.Failure.invalidRead }
        // These CoreAudio string properties return an owned CF object. — GPT-6.1 Sol
        let string = value.takeRetainedValue()
        guard CFStringGetLength(string) > 0 else { throw SystemOutputVolume.Failure.invalidRead }
        return string as String
    }
    private static func scalar(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ element: AudioObjectPropertyElement, writable: Bool) throws -> Float? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: element)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var canWrite = DarwinBoolean(false)
        let permission = AudioObjectIsPropertySettable(device, &address, &canWrite)
        guard permission == noErr else { throw SystemOutputVolume.Failure.read(permission) }
        guard !writable || canWrite.boolValue else { return nil }
        var value: Float = 0, size = UInt32(MemoryLayout<Float>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { throw SystemOutputVolume.Failure.read(status) }
        guard size == MemoryLayout<Float>.size else { throw SystemOutputVolume.Failure.invalidRead }
        return value
    }
}

// Speech and typed agent actions share one drainable native writer. Quit rejects
// queued requests and waits for a write already in progress, including stereo writes.
// Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
@MainActor final class SystemOutputVolumeCommands {
    private let control: SystemOutputVolume
    private var tail: Task<Void, Never>?
    private var stopping = false
    private var spokenHistory = AdjustmentHistory<SystemOutputVolume.Device, [SystemOutputVolume.Control]>()
    init(control: SystemOutputVolume = .init()) { self.control = control }

    func set(_ percent: Int, on device: SystemOutputVolume.Device,
             beforeWrite: (() throws -> Void)? = nil, beforeFirstWrite: (@Sendable () throws -> Void)? = nil) async throws -> SystemOutputVolume.Snapshot {
        try await set(.absolute(percent), on: device, beforeWrite: beforeWrite, beforeFirstWrite: beforeFirstWrite)
    }
    // `beforeWrite` runs here on the main actor. `beforeFirstWrite` runs inside the detached
    // writer (visible finding 6), so it must only touch a locked permit, never scheduler or
    // request state. — Claude Opus 5.5
    func set(_ adjustment: VolumeAdjustment, on device: SystemOutputVolume.Device,
             step: AdjustmentStep? = nil, occurrence: UUID? = nil,
             beforeWrite: (() throws -> Void)? = nil, beforeFirstWrite: (@Sendable () throws -> Void)? = nil) async throws -> SystemOutputVolume.Snapshot {
        let previous = tail
        let operation = Task { [self] in
            await previous?.value
            guard !stopping else {
                throw SystemOutputVolume.OperationFailure(underlying: CancellationError(), beforeDispatch: true)
            }
            try beforeWrite?()
            let restore = step.flatMap { spokenHistory.transition($0, on: device) }
            if step != nil && restore == nil {
                throw SystemOutputVolume.OperationFailure(underlying: AdjustmentHistoryError.empty, beforeDispatch: true)
            }
            let result = try await Task.detached { [control] in
                try control.set(adjustment, on: device, restore: restore, beforeFirstWrite: beforeFirstWrite)
            }.value
            if result.wrote {
                if let step {
                    spokenHistory.confirm(step, on: device, from: result.before, to: result.confirmed)
                } else if let occurrence {
                    spokenHistory.record(device, from: result.before, to: result.confirmed, occurrence: occurrence)
                }
            }
            return result
        }
        tail = Task { _ = try? await operation.value }
        return try await operation.value
    }
    func stopAccepting() { stopping = true }
    func finish() async { stopping = true; await tail?.value }
    func resume() { stopping = false }
}
