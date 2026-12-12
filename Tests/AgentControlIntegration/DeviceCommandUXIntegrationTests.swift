// Real device-pairing fallback and plural controls, offscreen with fixture devices only.
// No capture, recognition, input selection, visible window, media or Voice. — GPT-6.1 Sol
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class DeviceCommandUXIntegrationTests: XCTestCase {
    private func requireHome() throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner")
        else { throw XCTSkip("Use the isolated control fixture") }
    }
    private func paint<V: View>(_ content: V, name: String, width: CGFloat = 480, height: CGFloat = 520,
                                scheme: ColorScheme = .dark) async throws {
        let output = try XCTUnwrap(ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"])
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: content.environment(\.colorScheme, scheme).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = .init(x: 0, y: 0, width: width, height: height)
        window.contentView = host
        for _ in 0..<8 { host.layoutSubtreeIfNeeded(); await Task.yield() }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
        XCTAssertGreaterThan(bytes.count, 1000)
        XCTAssertFalse(window.isVisible)
    }
    func testFallbackEditorConnectedAndDisconnectedOrderAndEmptyStates() async throws {
        try requireHome()
        let old = UserDefaults.standard.object(forKey: SwitchInputNamedMicrophones.defaultsKey)
        defer { UserDefaults.standard.set(old, forKey: SwitchInputNamedMicrophones.defaultsKey) }
        let model = GateModel(enableSpotifyControl: false)
        let studio = MicrophoneInput(id: 1, uid: "fixture-interface", name: "Studio interface microphone with a long name")
        let laptop = MicrophoneInput(id: 2, uid: "fixture-laptop", name: "Laptop microphone")
        let wireless = MicrophoneInput(id: 3, uid: "fixture-bluetooth", name: "Wireless headset microphone")
        final class Inventory { var devices: [MicrophoneInput] = [] }
        let inventory = Inventory(); inventory.devices = [studio, laptop, wireless]
        let suite = "HChat.FallbackUX." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let inputs = MicrophoneInputs(defaults: defaults, hardware: .init(devices: { inventory.devices }, systemDefault: { laptop.id }))
        let pair = SwitchInputMicrophone(names: ["Computer", "Desktop"], uid: studio.uid, deviceName: studio.name,
            fallbacks: [.init(uid: wireless.uid, name: wireless.name), .init(uid: laptop.uid, name: laptop.name)])
        model.switchInputNamedMicrophones = .init(microphones: [pair])
        let before = model.switchInputNamedMicrophones
        for (name, scheme, width) in [("fallback-connected-dark", ColorScheme.dark, CGFloat(520)),
                                      ("fallback-connected-light", ColorScheme.light, CGFloat(520)),
                                      ("fallback-connected-narrow", ColorScheme.dark, CGFloat(440))] {
            try await paint(SwitchInputFallbackEditor(model: model, inputs: inputs, commandInputs: inputs, id: pair.id, prefix: "Switch input"),
                            name: name, width: width, scheme: scheme)
        }
        inventory.devices = [laptop]; inputs.refresh()
        try await paint(SwitchInputFallbackEditor(model: model, inputs: inputs, commandInputs: inputs, id: pair.id, prefix: "Switch input"),
                        name: "fallback-first-away-next-active")
        XCTAssertEqual(model.switchInputNamedMicrophones, before, "Rendering cannot alter the saved order")
        model.switchInputNamedMicrophones = .init(microphones: [.init(id: pair.id, names: pair.names, uid: studio.uid, deviceName: studio.name)])
        try await paint(SwitchInputFallbackEditor(model: model, inputs: inputs, commandInputs: inputs, id: pair.id, prefix: "Switch input"), name: "fallback-empty")
        XCTAssertEqual(inputs.selected?.uid, laptop.uid)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
    func testPluralControlsShowEnabledDisabledAndGlobalOffContext() async throws {
        try requireHome()
        for (name, enabled, alternate) in [("plurals-on", true, true), ("plurals-off", false, true), ("plurals-global-off", true, false)] {
            try await paint(CommandPluralsToggle(command: .speakerOutput, choice: .constant(enabled ? nil : false), homeEnabled: true,
                example: alternate ? "Switch outputs" : nil, hasAlternateSpellings: alternate).padding(),
                name: name, width: 440, height: 180)
        }
    }
}
