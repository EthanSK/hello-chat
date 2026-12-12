// Connected-output routing for a fresh H Chat install, using macOS's distinct
// ordinary-output property. No helper, Bluetooth connection, volume, input or
// alert write is performed here. The existing private reconnect helper remains
// a separate supported path when installed. — GPT-6.1 Sol
import CoreAudio
import Foundation

struct NativeOutputRouting {
    struct Device: Equatable {
        let id: AudioObjectID
        let uid: String
        let name: String
    }
    struct Identity: Equatable { let id: AudioObjectID; let uid: String }
    struct Snapshot: Equatable {
        let output: Identity
        let input: Identity?
        let alerts: Identity?
    }
    struct Hardware {
        var devices: () throws -> [Device]
        var snapshot: () throws -> Snapshot
        var setOutput: (Device) throws -> Void
    }
    enum Failure: Error { case unavailable, read(OSStatus), write(OSStatus) }
    let hardware: Hardware
    let now: () -> Double
    init(hardware: Hardware = .native, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.hardware = hardware; self.now = now
    }
    // `gate` (speaker owner, review r2 follow-up) is admitted after every device read, right
    // before the one write, and before claiming an already-selected output as Confirmed. A
    // request cancelled while devices were being listed therefore writes nothing. — Claude Opus 5.5
    func switchTo(_ name: String, dispatchBefore: Double? = nil, gate: SpeakerLaunchGate? = nil) -> SpeakerSwitchOutcome {
        var attempted = false
        do {
            guard dispatchBefore.map({ $0.isFinite && now() <= $0 }) != false else {
                return .failure("The speaker request expired.", beforeDispatch: true)
            }
            let candidates = try hardware.devices().filter { $0.name == name }
            guard candidates.count == 1, let target = candidates.first else {
                return .failure(candidates.isEmpty ? SpeakerSwitchText.unavailable : SpeakerSwitchText.duplicate, beforeDispatch: true)
            }
            let before = try hardware.snapshot()
            if before.output == Identity(id: target.id, uid: target.uid) {
                // No write is needed, but a cancelled request must not be reported Confirmed.
                if let gate, !gate.admit() { return .failure("The speaker request expired.", beforeDispatch: true) }
                // Nothing is written, so only the participants live at this check own the
                // Confirmed result (review r3, F2). — Claude Opus 5.5
                gate?.observed()
                return .init(phase: .confirmed, message: "Mac output already uses \(name).")
            }
            // Device IDs can be reused after a disconnect. Freeze the UID too;
            // never overwrite a newer input, alert or output choice while preparing.
            guard try hardware.devices().filter({ $0.name == name }) == [target],
                  try hardware.snapshot() == before else {
                return .failure("Audio devices changed. Check Sound settings, then try again.", beforeDispatch: true)
            }
            guard dispatchBefore.map({ $0.isFinite && now() <= $0 }) != false else {
                return .failure("The speaker request expired.", beforeDispatch: true)
            }
            if let gate, !gate.admit() { return .failure("The speaker request expired.", beforeDispatch: true) }
            attempted = true
            gate?.started()
            try hardware.setOutput(target) // One write to ordinary default output only.
            let after = try hardware.snapshot()
            guard after.output == Identity(id: target.id, uid: target.uid) else {
                return .failure("Couldn't confirm the requested output. Check macOS Sound settings.")
            }
            guard after.input == before.input, after.alerts == before.alerts else {
                // A concurrent user/system change is not permission to restore old
                // routes. Keep it and report uncertainty; do not retry any write.
                return .failure("Output selected, but microphone or alert routing changed during the request. Check macOS Sound settings.")
            }
            return .init(phase: .confirmed, message: "Mac output set to \(name).")
        } catch {
            return .failure("Couldn't \(attempted ? "confirm" : "read") the audio output. Check macOS Sound settings.", beforeDispatch: !attempted)
        }
    }
}

extension NativeOutputRouting.Hardware {
    static var native: Self {
        Self(devices: connected, snapshot: {
            guard let output = try identity(kAudioHardwarePropertyDefaultOutputDevice) else { throw NativeOutputRouting.Failure.unavailable }
            return .init(output: output, input: try identity(kAudioHardwarePropertyDefaultInputDevice),
                         alerts: try identity(kAudioHardwarePropertyDefaultSystemOutputDevice))
        }, setOutput: { device in
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let system = AudioObjectID(kAudioObjectSystemObject)
            // Like SystemOutputVolume's writer, dispatch directly after the
            // owner's fresh identity/deadline check; no blocking property read
            // may reopen an interval between that check and this one write.
            var id = device.id
            let result = AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
            guard result == noErr else { throw NativeOutputRouting.Failure.write(result) }
        })
    }
    private static func identity(_ selector: AudioObjectPropertySelector) throws -> NativeOutputRouting.Identity? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        var id: AudioObjectID = 0, size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        guard status == noErr else { throw NativeOutputRouting.Failure.read(status) }
        if id == 0 { return nil } // A Mac with no default microphone or alert device is valid.
        guard let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { throw NativeOutputRouting.Failure.unavailable }
        return .init(id: id, uid: uid)
    }
    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    private static func integer(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
    private static func connected() throws -> [NativeOutputRouting.Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size)
        guard status == noErr, size > 0, size <= 4096 * MemoryLayout<AudioObjectID>.size,
              size % UInt32(MemoryLayout<AudioObjectID>.size) == 0 else { throw NativeOutputRouting.Failure.unavailable }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let result = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids)
        guard result == noErr else { throw NativeOutputRouting.Failure.read(result) }
        return ids.compactMap { id in
            guard integer(id, kAudioDevicePropertyDeviceIsAlive) == 1,
                  integer(id, kAudioDevicePropertyIsHidden) != 1 else { return nil }
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  let name = string(id, kAudioObjectPropertyName), !name.isEmpty,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
            return .init(id: id, uid: uid, name: name)
        }
    }
}

// A trip away and back invalidates the logical Previous speaker even if the
// current CoreAudio IDs look identical. Listen only while a return is possible.
extension NativeOutputRouting {
    private final class SelectionWatch: @unchecked Sendable {
        private let lock = NSLock()
        private var changed = false
        private var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        private let system = AudioObjectID(kAudioObjectSystemObject)
        private let queue = DispatchQueue(label: "HChat.speaker.selection")
        private var listener: AudioObjectPropertyListenerBlock?
        init?() {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                self.lock.lock(); self.changed = true; self.lock.unlock()
            }
            guard AudioObjectAddPropertyListenerBlock(system, &address, queue, block) == noErr else { return nil }
            listener = block
        }
        var unchanged: Bool {
            lock.lock(); defer { lock.unlock() }
            return !changed
        }
        deinit {
            if let listener { AudioObjectRemovePropertyListenerBlock(system, &address, queue, listener) }
        }
    }
    static func watchSelection() -> () -> Bool {
        let selection = SelectionWatch()
        return { selection?.unchanged == true }
    }
}
