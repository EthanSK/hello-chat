// Switch input selects the Mac's default microphone through Core Audio. The command's
// destination defaults to H Chat's current command microphone; device choices remain private.
// The injected boundary verifies routing without opening audio or changing a live call. — GPT-6.1 Sol
import CoreAudio
import Foundation

struct SystemInputSwitch {
    enum Outcome: Equatable {
        case confirmed, unavailable, expired, failed, unconfirmed
        var message: String {
            switch self {
            case .confirmed: return "Mac microphone selected"
            case .unavailable: return "Selected microphone isn't connected"
            case .expired: return "Input command arrived too late"
            case .failed: return "Couldn't change Mac microphone"
            case .unconfirmed: return "Mac microphone change couldn't be confirmed"
            }
        }
    }
    struct Hardware {
        var devices: () -> [MicrophoneInput]
        var current: () -> AudioDeviceID
        var select: (AudioDeviceID) -> OSStatus
    }
    let hardware: Hardware
    init(hardware: Hardware = .native) { self.hardware = hardware }

    // Ethan's “switch input headset” is directional: the saved microphone or first connected
    // priority entry, never a guessed headset. Do not change speakers or capture configuration.
    // Device numbers may be reused, so the current UID must still match at the write. — GPT-6.1 Sol
    func select(_ target: MicrophoneInput?, permitted: () -> Bool) -> Outcome {
        guard let target, hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return .unavailable }
        guard permitted() else { return .expired }
        if hardware.current() == target.id {
            return hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) ? .confirmed : .unavailable
        }
        guard hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return .unavailable }
        guard permitted() else { return .expired }
        guard hardware.select(target.id) == noErr else { return .failed }
        guard hardware.current() == target.id,
              hardware.devices().contains(where: { MicrophoneRoute.sameInput($0, target) }) else { return .unconfirmed }
        return .confirmed
    }

    static let useCommandMicrophoneKey = "switchInputUseCommandMicrophone"
}

extension SystemInputSwitch.Hardware {
    static let native = Self(devices: MicrophoneInputs.available, current: MicrophoneInputs.defaultInputDevice, select: { device in
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = device
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &value)
    })
}
