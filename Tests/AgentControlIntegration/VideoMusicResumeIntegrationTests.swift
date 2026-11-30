// Actual model, serial Spotify owner and Play gear, on a disposable app profile.
// All browser/music ports are inert. No Voice, Apple Event, cue or capture. — GPT-6.1 Sol
import AppKit
import Combine
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class VideoMusicResumeIntegrationTests: XCTestCase {
    private final class Transport: VideoBridgeTransport {
        var onReply: (@MainActor (VideoBridgeReply) -> Void)?
        var carriesMusicState = true
        let identity = VideoMusicBridgeIdentity(instance: UUID().uuidString, pid: 4242)!
        var posts: [(id: String, action: String, preserve: Bool?)] = []
        var onPost: (() -> Void)?
        func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?) {
            posts.append((requestId, action, nil))
            onPost?()
        }
        func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?, preserveMusicState: Bool?) {
            posts.append((requestId, action, preserveMusicState))
            onPost?()
        }
        @MainActor func ready() {
            let p = posts.last!
            onReply?(.init(requestId: p.id, action: p.action, state: "available", protocolVersion: 1,
                          capabilities: [VideoMusicResumeContext.capability], musicBridge: identity))
        }
        @MainActor func played(_ context: VideoMusicResumeContext) {
            let p = posts.last!
            onReply?(.init(requestId: p.id, action: p.action, state: "done", changed: true, protocolVersion: 1,
                          capabilities: [VideoMusicResumeContext.capability], musicResumeContext: context, musicBridge: identity))
        }
    }
    private func isolated() throws {
        guard let path = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: path + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
    }
    private let identity = SpotifyMusicIdentity.Facts(bundleIdentifier: "com.spotify.client", pid: 4242,
        launchUnixMicroseconds: 1_796_000_000_123_456, trackIdentifier: "spotify:track:0123456789ABCDEFGHIJKL")
    private func context() -> VideoMusicResumeContext {
        VideoMusicResumeContext(fields: ["version": 1, "videoContextId": UUID().uuidString, "contextId": UUID().uuidString,
            "policy": "pauseCurrentMusic", "spotifyFingerprint": SpotifyMusicIdentity.fingerprint(identity)!,
            "observationEpoch": 1, "observedAt": 9_000, "validUntil": 12_500])!
    }
    func testActualPlayUsesOneSerialMusicOwnerAndPublishesConfirmedReadback() async throws {
        try isolated()
        let oldSound = UserDefaults.standard.object(forKey: "soundEffects")
        let oldSetting = UserDefaults.standard.object(forKey: VideoMusicResumeContext.preferenceKey)
        defer { UserDefaults.standard.set(oldSound, forKey: "soundEffects"); UserDefaults.standard.set(oldSetting, forKey: VideoMusicResumeContext.preferenceKey) }
        UserDefaults.standard.set(false, forKey: "soundEffects")
        UserDefaults.standard.removeObject(forKey: VideoMusicResumeContext.preferenceKey)
        let transport = Transport()
        var writes = 0
        let identity = self.identity
        var state = SpotifyVideoMusicResume.State.playing
        let access = SpotifyVideoMusicResume.Access(now: { 11_000 }, read: { _ in .init(identity: identity, state: state) },
            pause: { _, _, current in XCTAssertTrue(current()); writes += 1; state = .paused })
        let model = GateModel(enableSpotifyControl: false,
            videoBridge: VideoBridge(transport: transport, now: { 10_000 }, schedule: { _, _ in {} }), spotifyMusicAccess: access, spotifyMusicBridgeValidator: { _ in true })
        XCTAssertTrue(model.restoreVideoMusicState)
        XCTAssertNil(UserDefaults.standard.object(forKey: VideoMusicResumeContext.preferenceKey))
        let finished = expectation(description: "Actual serial music result published")
        let subscription = model.$videoCommandStatus.filter { $0 == "Playing the browser video · Spotify paused" }.prefix(1).sink { _ in finished.fulfill() }
        defer { subscription.cancel() }
        model.requestVideo(.play)
        transport.ready()
        XCTAssertEqual(transport.posts.last?.preserve, true)
        let response = context()
        transport.played(response)
        transport.played(response) // Exact duplicate reply must be inert.
        await fulfillment(of: [finished], timeout: 2)
        await model.spotifyVolume.waitForPendingChanges()
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(transport.posts.map(\.action), ["status", "play"])
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
    func testSavedOffAndLegacyTransportNeverReadOrChangeMusic() async throws {
        try isolated()
        let old = UserDefaults.standard.object(forKey: VideoMusicResumeContext.preferenceKey)
        let oldSound = UserDefaults.standard.object(forKey: "soundEffects")
        defer { UserDefaults.standard.set(old, forKey: VideoMusicResumeContext.preferenceKey); UserDefaults.standard.set(oldSound, forKey: "soundEffects") }
        UserDefaults.standard.set(false, forKey: "soundEffects")
        for legacy in [false, true] {
            UserDefaults.standard.set(legacy, forKey: VideoMusicResumeContext.preferenceKey)
            let transport = Transport(); transport.carriesMusicState = !legacy
            let access = SpotifyVideoMusicResume.Access(now: { 11_000 }, read: { _ in XCTFail("Must not read Spotify"); return nil },
                pause: { _, _, _ in XCTFail("Must not dispatch music") })
            let model = GateModel(enableSpotifyControl: false,
                videoBridge: VideoBridge(transport: transport, now: { 10_000 }, schedule: { _, _ in {} }), spotifyMusicAccess: access, spotifyMusicBridgeValidator: { _ in true })
            XCTAssertEqual(model.restoreVideoMusicState, legacy)
            model.requestVideo(.play); transport.ready()
            XCTAssertNil(transport.posts.last?.preserve)
            transport.played(context())
            await model.spotifyVolume.waitForPendingChanges()
            XCTAssertEqual(model.videoCommandStatus, "Playing the browser video")
            await model.notificationReplies.shutdown()
        }
    }

    func testActualSerialOwnerRechecksBridgeAtTheMusicWriteBoundary() async throws {
        try isolated()
        let expected = identity
        for diesBeforeWrite in [false, true] {
            var live = diesBeforeWrite
            var writes = 0
            let owner = SpotifyVoiceVolume(monitor: VoiceCallMonitor(), videoMusicAccess: .init(now: { 11_000 }, read: { _ in
                live = false
                return .init(identity: expected, state: .playing)
            }, pause: { _, _, current in
                guard current() else { throw SpotifyControlError.volumeChanged }
                writes += 1
            }), musicBridgeCurrent: { _ in live })
            let bridge = VideoMusicBridgeIdentity(instance: UUID().uuidString, pid: 4242)!
            let result = await owner.restoreVideoMusic(context(), issuedAt: 10_000, ticket: owner.videoMusicGate.ticket(), bridge: bridge)
            XCTAssertEqual(writes, 0)
            XCTAssertEqual(result, diesBeforeWrite ? .unconfirmed : .stale)
        }
    }

    func testControlSettingAndPlayUseTheSameSavedPolicyOwner() async throws {
        try isolated()
        let old = UserDefaults.standard.object(forKey: VideoMusicResumeContext.preferenceKey)
        let oldSound = UserDefaults.standard.object(forKey: "soundEffects")
        defer { UserDefaults.standard.set(old, forKey: VideoMusicResumeContext.preferenceKey); UserDefaults.standard.set(oldSound, forKey: "soundEffects") }
        UserDefaults.standard.removeObject(forKey: VideoMusicResumeContext.preferenceKey)
        UserDefaults.standard.set(false, forKey: "soundEffects")
        let transport = Transport()
        var writes = 0, state = SpotifyVideoMusicResume.State.playing
        defer { transport.onPost = nil }
        let expected = identity
        let model = GateModel(enableSpotifyControl: false,
            videoBridge: VideoBridge(transport: transport, now: { 10_000 }, schedule: { _, _ in {} }),
            spotifyMusicAccess: .init(now: { 11_000 }, read: { _ in .init(identity: expected, state: state) },
                pause: { _, _, current in XCTAssertTrue(current()); writes += 1; state = .paused }),
            spotifyMusicBridgeValidator: { _ in true })
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func request(_ operation: String, _ arguments: [String: Any] = [:]) throws -> HControlRequest {
            try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments]))
        }
        func read() async throws -> [String: Any] {
            let outcome = try await control.handle(request("settings.read"))
            return try XCTUnwrap(outcome.result as? [String: Any])
        }
        for value in [false, true] {
            let before = try await read()
            XCTAssertEqual((before["settings"] as? [String: Any])?["restoreVideoMusicState"] as? Bool, !value)
            _ = try await control.handle(request("settings.restoreVideoMusicState", ["value": value, "revision": try XCTUnwrap(before["revision"] as? String)]))
            XCTAssertEqual(model.restoreVideoMusicState, value)
            XCTAssertEqual(UserDefaults.standard.object(forKey: VideoMusicResumeContext.preferenceKey) as? Bool, value)
            let posted = expectation(description: "Same normal video status entry")
            transport.onPost = { if transport.posts.last?.action == "status" { posted.fulfill() } }
            let operation = try request("video.control", ["command": "play"])
            let musicFinished = value ? expectation(description: "Enabled music result published") : nil
            let subscription = model.$videoCommandStatus.filter { $0 == "Playing the browser video · Spotify paused" }.prefix(1).sink { _ in musicFinished?.fulfill() }
            defer { subscription.cancel() }
            let pending = Task { try await control.handle(operation) }
            await fulfillment(of: [posted], timeout: 2)
            transport.ready()
            XCTAssertEqual(transport.posts.last?.preserve, value ? true : nil)
            transport.played(context())
            let result = try await pending.value
            XCTAssertEqual(result.state, .confirmed)
            if let musicFinished { await fulfillment(of: [musicFinished], timeout: 2) }
            await model.spotifyVolume.waitForPendingChanges()
        }
        XCTAssertEqual(writes, 1, "Only the enabled actual command path pauses once")
        XCTAssertEqual(transport.posts.map(\.action), ["status", "play", "status", "play"])
        await model.notificationReplies.shutdown()
    }
    func testActualPlayGearRendersFreshAndSavedChoiceWithoutVisibleWindow() async throws {
        try isolated()
        _ = NSApplication.shared
        let model = GateModel(enableSpotifyControl: false)
        let old = model.restoreVideoMusicState
        defer { model.restoreVideoMusicState = old }
        for enabled in [true, false] {
            model.restoreVideoMusicState = enabled
            let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 580, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: CommandPhrasesView(model: model, slots: [.playVideoPhrase])
                .environment(\.colorScheme, .dark).background(Color(nsColor: .windowBackgroundColor)))
            window.contentView = view
            for _ in 0..<12 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertFalse(window.isVisible)
            if let folder = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("play-video-previous-music-\(enabled ? "on" : "off").png"))
            }
            XCTAssertEqual(model.restoreVideoMusicState, enabled)
            XCTAssertFalse(model.enabled)
            window.close()
        }
        await model.notificationReplies.shutdown()
    }
}
