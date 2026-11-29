// Exercise the production permission/start coordinator with inert TCC, capture and Voice.
// Never request permission, open an audio device, emit a cue or control a live call. — GPT-6.1 Sol
import AppKit
import AVFoundation
import XCTest
@testable import HelloChat

@MainActor final class MicrophonePermissionRecoveryTests: XCTestCase {
    private func isolatedHome() throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else {
            throw XCTSkip("Use the isolated control fixture")
        }
    }
    @MainActor private final class Fixture {
        var permission = AVAuthorizationStatus.notDetermined
        var authorizations = 0, starts = 0, ends = 0, sends = 0
        var failStart = false
        lazy var voice = NativeVoice(transport: .init(snapshot: {
            .init(pid: 123, inputRunning: true, recorderRunning: false, microphone: .listening, accessibilityAllowed: true)
        }, send: { _, _ in self.sends += 1 }, activate: { _ in XCTFail("No activation") },
            requestEnd: { self.ends += 1; return nil }))
        var access: GateModel.ListeningAccess {
            .init(permission: { self.permission }, authorize: {
                self.authorizations += 1
                guard self.permission == .authorized else {
                    self.permission = .denied
                    throw BridgeError.message("Fixture permission denied")
                }
            }, start: {
                self.starts += 1
                if self.failStart { throw BridgeError.message("Fixture capture unavailable") }
            })
        }
    }
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { await Task.yield() }
    }
    private func withListeningIntent(_ work: () async throws -> Void) async throws {
        let defaults = UserDefaults.standard, keys = ["listeningEnabled", "automaticListening"]
        let old = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { defaults.set(value, forKey: key) } }
        defaults.set(true, forKey: "listeningEnabled"); defaults.set(false, forKey: "automaticListening")
        try await work()
    }
    func testDeniedStartRefreshesUIAndGrantResumesRetainedIntentOnce() async throws {
        try isolatedHome()
        try await withListeningIntent {
            let f = Fixture()
            _ = await f.voice.refresh()
            let model = GateModel(enableSpotifyControl: false, voice: f.voice, listeningAccess: f.access)
            XCTAssertFalse(model.micPermissionDenied)
            await model.turnOn()
            XCTAssertTrue(model.micPermissionDenied, "The failed authorization must refresh Home immediately")
            XCTAssertFalse(model.micAllowed)
            XCTAssertTrue(model.listeningToggleOn, "Denial must retain explicit On intent")
            XCTAssertEqual(f.starts, 0)
            // Regrant immediately, including when the failed-start cleanup has not yet settled.
            f.permission = .authorized
            model.refreshPermissions(); model.refreshPermissions()
            await settle { model.enabled && !model.busy }
            XCTAssertTrue(model.enabled)
            XCTAssertTrue(model.detectionRunning)
            XCTAssertFalse(model.micPermissionDenied)
            XCTAssertTrue(model.micAllowed)
            XCTAssertEqual(f.authorizations, 2)
            XCTAssertEqual(f.starts, 1)
            for _ in 0..<5 { model.refreshPermissions(); await Task.yield() }
            XCTAssertEqual(f.starts, 1, "A grant is one recovery, not a retry on every refresh")
            XCTAssertTrue(f.voice.connected)
            XCTAssertEqual(f.ends + f.sends, 0, "Local permission failure/recovery never controls Voice")
            model.toggle(preservingCall: true)
            await settle { !model.busy }
            await model.notificationReplies.shutdown()
        }
    }
    func testTurningOffBeforeGrantCancelsPermissionRecovery() async throws {
        try isolatedHome()
        try await withListeningIntent {
            let f = Fixture()
            let subject = GateModel(enableSpotifyControl: false, voice: f.voice, listeningAccess: f.access)
            await subject.turnOn()
            await settle { !subject.busy }
            subject.toggle(preservingCall: true)
            await settle { !subject.busy }
            f.permission = .authorized; subject.refreshPermissions()
            for _ in 0..<20 { await Task.yield() }
            XCTAssertFalse(subject.listeningToggleOn)
            XCTAssertFalse(subject.enabled)
            XCTAssertEqual(f.authorizations, 1)
            XCTAssertEqual(f.starts + f.ends + f.sends, 0)
            await subject.notificationReplies.shutdown()
        }
    }
    func testRecoveryFailurePreservesExistingVoiceAndDoesNotLoop() async throws {
        try isolatedHome()
        try await withListeningIntent {
            let f = Fixture(); f.failStart = true
            _ = await f.voice.refresh()
            let model = GateModel(enableSpotifyControl: false, voice: f.voice, listeningAccess: f.access)
            await model.turnOn()
            await settle { !model.busy }
            f.permission = .authorized; model.refreshPermissions()
            await settle { f.starts == 1 && !model.busy }
            for _ in 0..<5 { model.refreshPermissions(); await Task.yield() }
            XCTAssertFalse(model.enabled)
            XCTAssertEqual(model.status, "Needs attention")
            XCTAssertEqual(f.authorizations, 2)
            XCTAssertEqual(f.starts, 1, "An unrelated capture failure cannot revive a consumed grant")
            XCTAssertTrue(f.voice.connected)
            XCTAssertEqual(f.ends + f.sends, 0)
            await model.notificationReplies.shutdown()
        }
    }
    func testCancelledLocalStartDoesNotRequestPermission() async throws {
        try isolatedHome()
        try await withListeningIntent {
            let f = Fixture(); f.permission = .authorized
            let model = GateModel(enableSpotifyControl: false, voice: f.voice, listeningAccess: f.access)
            // Task cancellation is what Off/Quit sends to a queued listening start. Cancel
            // before this main-actor task gets its first turn, without a real permission call.
            let start = Task { await model.turnOn(preservingCallOnFailure: true) }
            start.cancel()
            await start.value
            XCTAssertFalse(model.enabled)
            XCTAssertEqual(model.status, "Off")
            XCTAssertEqual(f.authorizations, 0, "Cancellation must precede the permission request")
            XCTAssertEqual(f.starts, 0, "The injected start must not be reached")
            XCTAssertEqual(f.ends + f.sends, 0)
            if model.enabled { model.toggle(preservingCall: true); await settle { !model.busy } }
            await model.notificationReplies.shutdown()
        }
    }
}
