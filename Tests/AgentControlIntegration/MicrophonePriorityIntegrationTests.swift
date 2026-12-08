// Exercise the real microphone settings API and paint its views in an isolated profile,
// without opening capture, showing windows or changing system audio. — GPT-6.1 Sol
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class MicrophonePriorityIntegrationTests: XCTestCase {
    func testChangingInputDestinationCancelsOnlyQueuedInputCommands() async throws {
        try requireIsolatedHome()
        let keys = [SystemInputSwitch.useCommandMicrophoneKey, "switchInputDeviceUID", "switchInputDevicePriority"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        for change in ["mode", "device", "unchanged"] {
            for key in keys { UserDefaults.standard.removeObject(forKey: key) }
            let queue = RepeatedCommands()
            let model = GateModel(enableSpotifyControl: false, repetitions: queue)
            var started: [String] = []
            var blocking: [UUID] = []
            // Only explicit repeats hold later commands; single actions deliberately stay independent.
            // Exercise a real queued input without changing that behavior. Found and fixed by GPT-6.1 Sol.
            queue.update(["block", "two", "times", "input", "after"], timings: nil)
            _ = try XCTUnwrap(queue.begin(id: UUID(), range: 0..<1, repeats: true, command: "fixtureBlock") { step in
                started.append("block"); blocking.append(step)
            })
            _ = queue.begin(id: UUID(), range: 3..<4, repeats: false, command: PhraseSlot.switchInputPhrase.rawValue) { _ in started.append("input") }
            _ = queue.begin(id: UUID(), range: 4..<5, repeats: false, command: "fixtureAfter") { _ in started.append("after") }
            XCTAssertEqual(started, ["block"])
            switch change {
            case "mode": model.switchInputUseCommandMicrophone = false
            case "device": model.switchInputMicrophones.selectSingle(uid: "fixture-changed")
            default: model.switchInputUseCommandMicrophone = true
            }
            while !blocking.isEmpty { queue.finish(blocking.removeFirst(), .confirmed) }
            XCTAssertEqual(started, change == "unchanged" ? ["block", "block", "input", "after"] : ["block", "block", "after"],
                "A changed input setting cancels its queued work, preserving unrelated commands; a no-op does not cancel")
            XCTAssertFalse(model.enabled)
            await model.notificationReplies.shutdown()
        }
    }

    func testInputCommandConfigurationPreservesCaptureAndRevision() async throws {
        try requireIsolatedHome()
        let keys = [SystemInputSwitch.useCommandMicrophoneKey, "switchInputDeviceUID", "switchInputDevicePriority"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        let model = GateModel(enableSpotifyControl: false)
        let beforeUID = model.inputs.selectedUID, beforePriority = model.inputs.priority
        XCTAssertTrue(model.switchInputUseCommandMicrophone)
        XCTAssertFalse(model.enabled)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1,
                "id": UUID().uuidString, "expiresAt": Date().timeIntervalSince1970 + 20,
                "operation": operation, "arguments": arguments])))
        }
        func snapshot() async throws -> [String: Any] {
            let result = try await perform("settings.read")
            return try XCTUnwrap(result.result as? [String: Any])
        }
        let original = try await snapshot()
        let revision = try XCTUnwrap(original["revision"] as? String)
        model.switchInputMicrophones.addToPriority(.init(id: 9988, uid: "fixture-input", name: "Fixture headset"))
        model.switchInputMicrophones.setPriorityEnabled(true)
        do {
            _ = try await perform("settings.inputMicrophone", ["uid": "", "revision": revision])
            XCTFail("A changed priority list must reject stale writes")
        } catch HControlFailure.conflict { }
        let current = try await snapshot()
        _ = try await perform("settings.inputMicrophone", ["uid": "", "revision": try XCTUnwrap(current["revision"] as? String)])
        XCTAssertFalse(model.switchInputUseCommandMicrophone)
        XCTAssertFalse(model.switchInputMicrophones.priority.enabled)
        XCTAssertEqual(model.switchInputMicrophones.priority.entries.map(\.uid), ["fixture-input"])
        XCTAssertEqual(model.inputs.selectedUID, beforeUID)
        XCTAssertEqual(model.inputs.priority, beforePriority)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }

    // A new priority edit invalidates the existing agent revision. An explicit single choice
    // then takes over through the same owner. Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol.
    func testExplicitSelectionAndPriorityRevision() async throws {
        try requireIsolatedHome()
        let keys = [MicrophonePriority.defaultsKey, "inputDeviceUID"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        let model = GateModel(enableSpotifyControl: false)
        XCTAssertFalse(model.enabled, "The isolated profile must not open microphone capture")
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ name: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: [
                "version": 1, "id": UUID().uuidString, "expiresAt": Date().timeIntervalSince1970 + 20,
                "operation": name, "arguments": arguments])))
        }
        func snapshot() async throws -> [String: Any] {
            let outcome = try await perform("settings.read")
            return try XCTUnwrap(outcome.result as? [String: Any])
        }
        let initial = try await snapshot()
        model.inputs.addToPriority(.init(id: 999999, uid: "fixture-disconnected", name: "Disconnected fixture"))
        let edited = try await snapshot()
        XCTAssertNotEqual(initial["revision"] as? String, edited["revision"] as? String)
        let oldRevision = try XCTUnwrap(edited["revision"] as? String)
        model.inputs.setPriorityEnabled(true)
        do {
            _ = try await perform("settings.microphone", ["uid": "", "revision": oldRevision])
            XCTFail("A newer priority-mode edit must reject a stale write")
        } catch HControlFailure.conflict { }
        XCTAssertTrue(model.inputs.priority.enabled)
        let current = try await snapshot()
        let settings = try XCTUnwrap(current["settings"] as? [String: Any])
        let priority = try XCTUnwrap(settings["microphonePriority"] as? [String: Any])
        XCTAssertEqual(priority["enabled"] as? Bool, true)
        let revision = try XCTUnwrap(current["revision"] as? String)
        do {
            _ = try await perform("settings.microphone", ["uid": "fixture-invalid", "revision": revision])
            XCTFail("An unavailable requested microphone must not disable priority mode")
        } catch HControlFailure.unavailable { }
        XCTAssertTrue(model.inputs.priority.enabled)
        _ = try await perform("settings.microphone", ["uid": "", "revision": revision])
        XCTAssertFalse(model.inputs.priority.enabled)
        XCTAssertEqual(model.inputs.selectedUID, "")
        XCTAssertEqual(model.inputs.priority.entries.map(\.uid), ["fixture-disconnected"])
        let final = try await snapshot()
        XCTAssertNotEqual(current["revision"] as? String, final["revision"] as? String)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }

    // The native flag and the hit area can be checked without a real hover or opening a URL.
    func testSetupStarInAnInactiveWindow() throws {
        try requireIsolatedHome()
        _ = NSApplication.shared
        let url = try XCTUnwrap(MicrophoneSettings.recommendedSetupURL)
        XCTAssertEqual(url.absoluteString, "https://ethansk.github.io/ethan-setup/#microphone")
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 80, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: RecommendedSetupStar(url: url))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(host.fittingSize.width, 22)
        XCTAssertGreaterThanOrEqual(host.fittingSize.height, 22)
        InactiveWindowToolTips.install()
        window.allowsToolTipsWhenApplicationIsInactive = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        XCTAssertTrue(window.allowsToolTipsWhenApplicationIsInactive)
        XCTAssertFalse(window.isVisible)
    }

    // The same production views paint empty, selected, disconnected and fallback states at the
    // narrow Home width and larger text, with fake devices and no visible window. — GPT-6.1 Sol
    func testMicrophoneViewsRenderOffscreen() throws {
        try requireIsolatedHome()
        guard let output = ProcessInfo.processInfo.environment["HCHAT_MICROPHONE_RENDER_DIR"] else {
            throw XCTSkip("Supply the task-owned render destination")
        }
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let oldAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = oldAppearance }
        final class Inventory { var devices: [MicrophoneInput] = [] }
        let hardware = Inventory()
        let builtIn = MicrophoneInput(id: 1, uid: "fixture-built-in", name: "MacBook Pro Microphone")
        let usb = MicrophoneInput(id: 2, uid: "fixture-usb", name: "Studio USB microphone with a long descriptive name")
        let suite = "HelloChat.MicrophoneRenders." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        hardware.devices = [builtIn, usb]
        let inputs = MicrophoneInputs(defaults: defaults, hardware: .init(devices: { hardware.devices }, systemDefault: { builtIn.id }))
        func paint<V: View>(_ root: V, name: String, width: CGFloat, height: CGFloat, scheme: ColorScheme = .dark) throws {
            let frame = NSRect(x: -20000, y: -20000, width: width, height: height)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: root.environment(\.colorScheme, scheme).background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: frame.size)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent(name + ".png"))
            XCTAssertFalse(window.isVisible)
            XCTAssertGreaterThan(data.count, 1000)
        }
        try paint(Form { MicrophoneSettings(inputs: inputs) { } }.formStyle(.grouped),
                  name: "home-single-narrow", width: 380, height: 130)
        try paint(Form { MicrophoneSettings(inputs: inputs) { } }.formStyle(.grouped),
                  name: "home-single-normal", width: 480, height: 130)
        // Ethan, 7 December 2026: the recommended setup link is a star on Home, replacing its own
        // full-width row; 8 December 2026: a circled star under the info icon (not the gear), with a
        // tooltip. Paint the real row with Home's URL at the narrow width, larger text and in light
        // appearance; Mac input passes no URL. The URL and the existing tooltip stay unchanged.
        // — Claude Opus 5.5
        let setup = MicrophoneSettings.recommendedSetupURL
        XCTAssertEqual(setup?.absoluteString, "https://ethansk.github.io/ethan-setup/#microphone")
        XCTAssertEqual(MicrophoneSettings.recommendedSetupHelp,
                       "Open Ethan’s Setup to see the recommended microphone and how it’s mounted.")
        try paint(Form { MicrophoneSettings(inputs: inputs, setupURL: setup) { } }.formStyle(.grouped),
                  name: "home-setup-star-narrow", width: 380, height: 130)
        try paint(Form { MicrophoneSettings(inputs: inputs, setupURL: setup) { } }.formStyle(.grouped),
                  name: "home-setup-star-light", width: 480, height: 130, scheme: .light)
        try paint(Form { MicrophoneSettings(inputs: inputs, setupURL: setup) { } }.formStyle(.grouped)
                    .font(.system(size: 16.9)).controlSize(.large),
                  name: "home-setup-star-large-text", width: 440, height: 150)
        try paint(Form { MicrophoneSettings(inputs: inputs, title: "Mac input", showsInfo: false) { } }.formStyle(.grouped),
                  name: "mac-input-no-star", width: 380, height: 130)
        try paint(MicrophonePriorityEditor(inputs: inputs), name: "priority-empty", width: 440, height: 420)
        inputs.addToPriority(usb)
        inputs.addToPriority(.init(id: 3, uid: "fixture-headset", name: "Travel Headset"))
        inputs.setPriorityEnabled(true)
        try paint(MicrophonePriorityEditor(inputs: inputs), name: "priority-connected", width: 520, height: 420)
        try paint(MicrophonePriorityEditor(inputs: inputs).font(.system(size: 16.9)).controlSize(.large),
                  name: "priority-large-text-narrow", width: 440, height: 480)
        try paint(Form { MicrophoneSettings(inputs: inputs) { } }.formStyle(.grouped),
                  name: "home-priority-narrow", width: 380, height: 130)
        try paint(Form { MicrophoneSettings(inputs: inputs, setupURL: setup) { } }.formStyle(.grouped),
                  name: "home-priority-setup-star-narrow", width: 380, height: 130)
        hardware.devices = [builtIn]; inputs.refresh()
        try paint(MicrophonePriorityEditor(inputs: inputs), name: "priority-fallback", width: 520, height: 420)
        XCTAssertEqual(inputs.selected?.uid, builtIn.uid)
    }

    private func requireIsolatedHome() throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: home).appendingPathComponent("control-fixture-owner").path)
        else { throw XCTSkip("Use the isolated control fixture") }
    }
}
