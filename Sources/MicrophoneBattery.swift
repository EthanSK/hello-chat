// Ethan's "command microphone" battery belongs to the resolved Home input.
// Show only percentages reported by that device. Never estimate from runtime,
// use the Mac battery or identify equipment by its display name. — GPT-6.3 Astra
import CoreAudio
import Foundation
import IOKit
import SwiftUI

enum MicrophoneBattery {
    static func bluetoothAddress(_ value: String) -> String? {
        var text = value.uppercased()
        if text.hasSuffix(":INPUT") { text.removeLast(6) }
        let digits = text.filter { $0 != ":" && $0 != "-" }
        guard digits.count == 12, digits.utf8.count == 12, digits.allSatisfy(\.isHexDigit),
              digits != "000000000000" else { return nil }
        return digits
    }

    // Only the connected, exact address and a single overall charge are useful.
    // A case, one earbud, a previously paired device or conflicting data can't stand in.
    static func bluetoothPercent(uid: String, profile: Data) -> Int? {
        guard let address = bluetoothAddress(uid),
              let data = try? JSONSerialization.jsonObject(with: profile) as? [String: Any],
              let controllers = data["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        let matches = controllers.flatMap { $0["device_connected"] as? [[String: [String: Any]]] ?? [] }
            .flatMap { $0.values }.filter { bluetoothAddress($0["device_address"] as? String ?? "") == address }
        guard matches.count == 1 else { return nil }
        let values = ["device_batteryLevelMain", "device_batteryLevel"].compactMap { matches[0][$0] as? String }
        let readings = values.compactMap { text -> Int? in
            guard text.last == "%", let level = Int(text.dropLast().trimmingCharacters(in: .whitespaces)),
                  (0...100).contains(level) else { return nil }
            return level
        }
        return readings.count == values.count && Set(readings).count == 1 ? readings.first : nil
    }

    static func usbPercent(serial: String, reports: [[String: Any]]) -> Int? {
        guard !serial.trimmingCharacters(in: .whitespaces).isEmpty,
              !serial.allSatisfy({ $0 == "0" }), serial.lowercased() != "unknown" else { return nil }
        let matches = reports.filter { ($0["SerialNumber"] as? String) == serial && ($0["Transport"] as? String) == "USB" }
        guard matches.count == 1, let number = matches[0]["BatteryPercent"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == Double(number.intValue), (0...100).contains(number.intValue) else { return nil }
        return number.intValue
    }

    private static func usbReports() -> [[String: Any]] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var reports: [[String: Any]] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let transport = property("Transport") as? String, transport == "USB",
                  let serial = property("SerialNumber") as? String else { continue }
            var report: [String: Any] = ["SerialNumber": serial, "Transport": transport]
            report["BatteryPercent"] = property("BatteryPercent")
            reports.append(report)
        }
        return reports
    }

    // Only the Home row asks. The bounded system report runs off the audio and UI
    // threads, and only for Bluetooth inputs. USB receivers never trigger it.
    static func read(_ input: MicrophoneInput) -> Int? {
        guard MicrophoneInputs.string(input.id, kAudioDevicePropertyDeviceUID) == input.uid else { return nil }
        var key = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                             mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(input.id, &key, 0, nil, &size, &transport) == noErr else { return nil }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            guard bluetoothAddress(input.uid) != nil,
                  case let .exited(0, data) = BoundedCommand.run(executable: "/usr/sbin/system_profiler",
                      arguments: ["SPBluetoothDataType", "-json"], workingDirectory: nil, timeout: 4) else { return nil }
            return bluetoothPercent(uid: input.uid, profile: data)
        case kAudioDeviceTransportTypeUSB:
            guard let serial = MicrophoneInputs.string(input.id, kAudioObjectPropertySerialNumber) else { return nil }
            return usbPercent(serial: serial, reports: usbReports())
        default: return nil
        }
    }
}

struct MicrophoneBatteryLabel: View {
    let percent: Int
    var body: some View {
        let step = ((percent + 12) / 25) * 25
        HStack(spacing: 4) {
            Image(systemName: "battery.\(step)percent")
            Text("\(percent)%").monospacedDigit()
        }
        .font(.caption).foregroundStyle(.primary.opacity(0.75)).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone battery")
        .accessibilityValue("\(percent)%")
        .accessibilityIdentifier("commandMicrophoneBattery")
        .help("Microphone battery remaining · \(percent)%")
    }
}
