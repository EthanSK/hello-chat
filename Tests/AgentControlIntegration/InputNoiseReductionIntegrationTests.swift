// Actual listener + Apple effect with generated file input and an inert decoder.
// No microphone, model loading, audio output, native app or Voice controls.
// — GPT-6.1 Sol
import AppKit
import AVFoundation
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class InputNoiseReductionIntegrationTests: XCTestCase {
    private func requireIsolatedHome() throws -> URL {
        guard let expected = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              expected == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: expected).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: expected + "/control-fixture-owner") else {
            throw XCTSkip("Run with the disposable control fixture home.")
        }
        return URL(fileURLWithPath: expected)
    }

    func testDefaultOffSettingsRevisionPersistenceAndDeferredApplyWithoutCapture() async throws {
        _ = try requireIsolatedHome()
        let saved = UserDefaults.standard.object(forKey: "inputNoiseReductionEnabled")
        defer { UserDefaults.standard.set(saved, forKey: "inputNoiseReductionEnabled") }
        UserDefaults.standard.removeObject(forKey: "inputNoiseReductionEnabled")
        let model = GateModel(enableSpotifyControl: false)
        defer { model.inputNoiseReductionEnabled = false }
        XCTAssertFalse(model.inputNoiseReductionEnabled)
        XCTAssertFalse(model.inputNoiseReductionFixtureApplied)
        XCTAssertEqual(model.inputNoiseReductionState, .off)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        XCTAssertNotNil(control.operations["settings.inputNoiseReductionEnabled"])
        func invoke(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: [
                "version": 1, "id": UUID().uuidString, "expiresAt": Date().timeIntervalSince1970 + 20,
                "operation": operation, "arguments": arguments])))
        }
        let before = try await invoke("settings.read")
        let catalogue = try await invoke("capabilities")
        if let path = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
            let directory = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: try XCTUnwrap(catalogue.result), options: [.sortedKeys]).write(
                to: directory.appendingPathComponent("input-isolation-capabilities.json"))
        }
        let original = try XCTUnwrap((before.result as? [String: Any])?["revision"] as? String)
        XCTAssertTrue(model.inputNoiseReductionFixtureBusy(true))
        let updated = try await invoke("settings.inputNoiseReductionEnabled", ["value": true, "revision": original])
        XCTAssertEqual(updated.state, .confirmed)
        XCTAssertTrue(model.inputNoiseReductionEnabled)
        XCTAssertTrue(model.inputNoiseReductionWaiting)
        XCTAssertFalse(model.inputNoiseReductionFixtureApplied, "Never change samples inside another owned action")
        XCTAssertEqual(UserDefaults.standard.object(forKey: "inputNoiseReductionEnabled") as? Bool, true)
        do {
            _ = try await invoke("settings.inputNoiseReductionEnabled", ["value": false, "revision": original])
            XCTFail("A stale agent revision changed the setting")
        } catch HControlFailure.conflict { }
        XCTAssertTrue(model.inputNoiseReductionFixtureBusy(false))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(model.inputNoiseReductionWaiting)
        XCTAssertTrue(model.inputNoiseReductionFixtureApplied)
        XCTAssertFalse(model.enabled, "Applying a saved effect must not start listening")
        XCTAssertEqual(model.inputNoiseReductionState, .off, "No active effect may be claimed without processed samples")
        let restarted = GateModel(enableSpotifyControl: false)
        XCTAssertTrue(restarted.inputNoiseReductionEnabled)
        XCTAssertTrue(restarted.inputNoiseReductionFixtureApplied)
        await model.notificationReplies.shutdown()
        await restarted.notificationReplies.shutdown()
    }

    func testActualListenerPreservesRawInputWhenOffAndAccountsForEnabledLatency() async throws {
        let home = try requireIsolatedHome()
        for enabled in [false, true] {
            let listener = SpeechListener(diagnostics: nil)
            let backend = NoiseFixtureBackend()
            listener.recordedBackendFixture = backend
            listener.inputDevice = { XCTFail("A file fixture must not resolve a microphone"); return 0 }
            listener.inputNoiseReductionEnabled = enabled
            var observations: [(source: Double, signal: Double, state: InputNoiseReductionState)] = []
            listener.onFrame = { _ in
                if let signal = listener.resultCapturedAt, let source = listener.handoffEvidence["result_uptime"] {
                    observations.append((source, signal, listener.inputNoiseReductionState))
                }
            }
            defer { listener.onFrame = nil; listener.stop() }
            let file = try makeRecording(in: home)
            defer { try? FileManager.default.removeItem(at: file) }
            try await listener.start(recording: file, channels: 1, recordedModelDirectory: home)
            await listener.waitForRecording()
            XCTAssertNil(listener.recordingError)
            XCTAssertTrue(listener.resultWasFlushed)
            XCTAssertGreaterThan(observations.count, 3)
            let result = await backend.snapshot()
            XCTAssertEqual(result.prepared, 1)
            XCTAssertTrue(result.closed)
            XCTAssertGreaterThan(result.samples, 24000)
            for observation in observations {
                if enabled {
                    guard case .active(let latency) = observation.state else { XCTFail("Effect did not process the actual frame"); continue }
                    XCTAssertEqual(observation.source - observation.signal, latency, accuracy: 0.000001)
                } else {
                    XCTAssertEqual(observation.source, observation.signal)
                    XCTAssertEqual(observation.state, .off)
                }
            }
            if !enabled { XCTAssertEqual(result.first, 0.25, accuracy: 0.000001, "Off must pass the selected raw samples unchanged") }
        }
    }

    func testFailureFallsBackOnceAtCleanBoundaryAndOffOnRetries() async throws {
        let home = try requireIsolatedHome()
        let listener = SpeechListener(diagnostics: nil), backend = NoiseFixtureBackend()
        listener.recordedBackendFixture = backend
        listener.inputNoiseReductionEnabled = true
        listener.inputNoiseReductionFailureFixture = .unavailable
        var states: [InputNoiseReductionState] = []
        var interruptions: [String] = []
        var retried = false
        listener.onInputNoiseReductionState = { states.append($0) }
        listener.onReplyInterruption = { interruptions.append($0) }
        listener.onFrame = { _ in
            if !retried, listener.inputNoiseReductionState == .unavailable {
                retried = true
                XCTAssertTrue(listener.inputNoiseReductionEnabled, "Failure cannot silently disable the saved request")
                listener.inputNoiseReductionFailureFixture = nil
                listener.inputNoiseReductionEnabled = false
                listener.inputNoiseReductionEnabled = true
            }
        }
        defer { listener.onFrame = nil; listener.stop() }
        let file = try makeRecording(in: home)
        defer { try? FileManager.default.removeItem(at: file) }
        try await listener.start(recording: file, channels: 1, recordedModelDirectory: home)
        await listener.waitForRecording()
        XCTAssertNil(listener.recordingError)
        XCTAssertTrue(retried)
        XCTAssertEqual(states.filter { $0 == .unavailable }.count, 1, "A failed effect must not retry every input frame")
        XCTAssertTrue(states.contains { if case .active = $0 { return true }; return false })
        XCTAssertEqual(interruptions.filter { $0 == "recognition-configuration-changed" }.count, 1)
        let result = await backend.snapshot()
        XCTAssertGreaterThanOrEqual(result.resets, 2, "Failure and explicit setting change both need clean recognition boundaries")
        XCTAssertEqual(result.prepared, 1, "Toggling the effect must not reload the speech model")
    }

    func testMissingComponentFallsBackAndNextCaptureRetriesTheSavedRequest() async throws {
        let home = try requireIsolatedHome()
        let listener = SpeechListener(diagnostics: nil)
        listener.inputNoiseReductionEnabled = true
        listener.inputNoiseReductionFailureFixture = .unsupported
        let file = try makeRecording(in: home)
        defer { listener.stop(); try? FileManager.default.removeItem(at: file) }
        let fallback = NoiseFixtureBackend()
        listener.recordedBackendFixture = fallback
        try await listener.start(recording: file, channels: 1, recordedModelDirectory: home)
        await listener.waitForRecording()
        XCTAssertEqual(listener.inputNoiseReductionState, .unsupported)
        XCTAssertTrue(listener.inputNoiseReductionEnabled)
        let raw = await fallback.snapshot()
        XCTAssertGreaterThan(raw.samples, 0, "A missing component must not stop recognition")
        XCTAssertGreaterThanOrEqual(raw.resets, 1)
        listener.stop(); await listener.waitUntilStopped()
        listener.inputNoiseReductionFailureFixture = nil
        listener.recordedBackendFixture = NoiseFixtureBackend()
        try await listener.start(recording: file, channels: 1, recordedModelDirectory: home)
        await listener.waitForRecording()
        guard case .active = listener.inputNoiseReductionState else {
            return XCTFail("A new capture must retry the still-enabled effect")
        }
        XCTAssertNil(listener.recordingError)
    }

    func testControlAndFailureLayoutsRenderWithoutAudioOrPreferenceWrites() async throws {
        _ = NSApplication.shared
        // First SwiftUI drawing registers volatile AppKit defaults (line breaks,
        // hyphenation and Metal wrapper). Those aren't saved app preferences.
        // Preserve the actual process/app persistent domains instead.
        // Found and fixed by GPT-6.1 Sol.
        let domains = Set([Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, "com.ethansk.HeyChat"])
        func savedPreferences() -> NSDictionary {
            NSDictionary(dictionary: Dictionary(uniqueKeysWithValues: domains.map {
                ($0, UserDefaults.standard.persistentDomain(forName: $0) ?? [:])
            }))
        }
        let before = savedPreferences()
        for (enabled, state, waiting, name) in [
            (false, InputNoiseReductionState.off, false, "off"),
            (true, .active(latency: 0.058), false, "on"),
            (true, .waiting, true, "pending-on"),
            (false, .active(latency: 0.058), true, "pending-off"),
            (true, .unavailable, false, "failed"),
            (true, .unsupported, false, "unsupported")
        ] {
            for (width, scheme, suffix) in [(CGFloat(500), ColorScheme.dark, "dark"), (CGFloat(380), .light, "compact-light")] {
                let root = Form {
                    Section("Settings") {
                        Text("Microphone level")
                        InputNoiseReductionSettings(enabled: .constant(enabled), state: state, waiting: waiting)
                        Text("Speech model")
                    }
                }.formStyle(.grouped).environment(\.colorScheme, scheme)
                let view = NSHostingView(rootView: root)
                let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: width, height: 420),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = view
                defer { window.close() }
                for _ in 0..<8 { view.layoutSubtreeIfNeeded(); await Task.yield() }
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let path = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                    let directory = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                        to: directory.appendingPathComponent("input-isolation-" + name + "-" + suffix + ".png"))
                }
                XCTAssertFalse(window.isVisible)
            }
        }
        XCTAssertEqual(savedPreferences(), before)
    }

    private func makeRecording(in home: URL) throws -> URL {
        let file = home.appendingPathComponent("generated-input-" + UUID().uuidString + ".caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 9600)!
        buffer.frameLength = 9600
        buffer.floatChannelData![0].initialize(repeating: 0.25, count: 9600)
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        return file
    }
}

private actor NoiseFixtureBackend: SpeechBackend {
    private var prepared = 0, resets = 0, samples = 0
    private var first: Float = 0
    private var closed = false
    private var time = 0.0
    func prepare(directory: URL) -> Double { prepared += 1; return 0 }
    func consume(_ mono: AVAudioPCMBuffer) -> SpeechUpdate {
        if samples == 0 { first = mono.floatChannelData![0][0] }
        samples += Int(mono.frameLength)
        time += Double(mono.frameLength) / mono.format.sampleRate
        return SpeechUpdate(audioTime: time, inputAudioTime: time)
    }
    func resetForDiscontinuity() { resets += 1; time = 0 }
    func finish() -> String { "" }
    func close() { closed = true }
    func snapshot() -> (prepared: Int, resets: Int, samples: Int, first: Float, closed: Bool) {
        (prepared, resets, samples, first, closed)
    }
}
