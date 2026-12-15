// Exercise real Home rows and device reports without selecting a physical input. — GPT-6.3 Astra
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class MicrophoneBatteryTests: XCTestCase {
    func testBluetoothRequiresOneExactConnectedMicrophoneAndOverallBattery() async throws {
        let address = "11:22:33:44:55:66"
        let uid = "11-22-33-44-55-66:input"
        func value(_ reports: [[String: Any]], connected: Bool = true) throws -> Int? {
            let key = connected ? "device_connected" : "device_not_connected"
            let data = try JSONSerialization.data(withJSONObject: [
                "SPBluetoothDataType": [[key: reports.map { ["Same display name": $0] }]]
            ])
            return MicrophoneBattery.bluetoothPercent(uid: uid, profile: data)
        }
        let main = ["device_address": address, "device_batteryLevelMain": "73%", "device_batteryLevelCase": "92%"]
        let other = ["device_address": "11:22:33:44:55:67", "device_batteryLevelMain": "12%"]
        XCTAssertEqual(try value([other, main]), 73)
        XCTAssertEqual(try value([["device_address": address, "device_batteryLevel": "0 %"]]), 0)
        XCTAssertNil(try value([other]))
        XCTAssertNil(try value([main, main]))
        XCTAssertNil(try value([main], connected: false))
        XCTAssertNil(try value([["device_address": address, "device_batteryLevelLeft": "78%"]]))
        XCTAssertNil(try value([["device_address": address, "device_batteryLevelCase": "78%"]]))
        XCTAssertNil(try value([["device_address": address, "device_batteryLevelMain": "35%", "device_batteryLevel": "77%"]]))
        for invalid in ["", "30", "101%", "-1%", "?", "unknown", "37% more"] {
            XCTAssertNil(try value([["device_address": address, "device_batteryLevel": invalid]]))
        }
        XCTAssertNil(MicrophoneBattery.bluetoothAddress("AppleUSBAudioEngine:11-22-33-44-55-66:input"))
        XCTAssertNil(MicrophoneBattery.bluetoothAddress("00:00:00:00:00:00"))
    }

    func testUSBRejectsUnsupportedUnrelatedAndAmbiguousReports() async throws {
        let current: [String: Any] = ["SerialNumber": "test-device", "Transport": "USB", "BatteryPercent": 100]
        func percent(_ reports: [[String: Any]]) -> Int? {
            MicrophoneBattery.usbPercent(serial: "test-device", reports: reports)
        }
        XCTAssertEqual(percent([current]), 100)
        XCTAssertNil(percent([]))
        XCTAssertNil(percent([current, current]))
        XCTAssertNil(percent([current, ["SerialNumber": "test-device", "Transport": "USB"]]))
        XCTAssertNil(MicrophoneBattery.usbPercent(serial: "0000", reports: [
            ["SerialNumber": "0000", "Transport": "USB", "BatteryPercent": 30]
        ]))
        XCTAssertNil(percent([["SerialNumber": "test-device", "Transport": "USB"]]))
        XCTAssertNil(percent([["SerialNumber": "wrong", "Transport": "USB", "BatteryPercent": 66]]))
        XCTAssertNil(percent([["SerialNumber": "test-device", "Transport": "Bluetooth", "BatteryPercent": 66]]))
        for bad in [101, -1, 88.2, true, "89"] as [Any] {
            XCTAssertNil(percent([["SerialNumber": "test-device", "Transport": "USB", "BatteryPercent": bad]]))
        }
    }

    func testHomeBatteryDoesNotIncreaseRowHeight() async throws {
        _ = NSApplication.shared
        let item = MicrophoneInput(id: 999997, uid: "test-device", name: "Wireless microphone")
        let suite = "HelloChat.BatteryTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let inputs = MicrophoneInputs(defaults: defaults, hardware: .init(devices: { [item] }, systemDefault: { item.id }))
        func render(_ percent: Int?, width: CGFloat, dark: Bool, priority: Bool) throws -> CGFloat {
            let row = MicrophoneSettings(inputs: inputs, setupURL: MicrophoneSettings.recommendedSetupURL,
                                         batteryPreview: percent) {}
            let view = row.padding(10).frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            XCTAssertEqual(size.width, width, accuracy: 0.5)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible)
            if let target = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let path = "battery-\(Int(width))-\(dark ? "dark" : "light")-\(priority ? "priority" : "picker")-\(percent ?? -1).png"
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: target).appendingPathComponent(path))
            }
            return size.height
        }
        for priority in [false, true] {
            if priority { inputs.addToPriority(item); inputs.setPriorityEnabled(true) }
            XCTAssertEqual(inputs.priority.enabled, priority)
            for width: CGFloat in [360, 500] {
                for dark in [true, false] {
                    let height = try render(nil, width: width, dark: dark, priority: priority)
                    for value in [0, 73, 100] {
                        XCTAssertEqual(try render(value, width: width, dark: dark, priority: priority), height, accuracy: 0.2)
                    }
                }
            }
        }
    }
}
