// Actual Home/Settings views and spoken Spotify failures on an isolated profile.
// Consent/player ports are inert; no window is shown, call started or audio touched. — GPT-6.1 Sol
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class VoiceSettingsFeedbackIntegrationTests: XCTestCase {
    private final class Player: @unchecked Sendable {
        private let lock = NSLock()
        var denied = true
        var unavailable = false
        var allowConsent = false
        private var requests = 0
        var permissionRequests: Int { lock.withLock { requests } }
        var writes: [Int] = []
        var volume = 20
        var access: SpotifyVolumeSession.Access {
            .init(read: {
                if self.unavailable { throw SpotifyControlError.unavailable }
                if self.denied { throw SpotifyControlError.permissionRequired }
                return self.volume
            }, write: { value, _, _ in self.volume = value; self.writes.append(value); return value },
                load: { nil }, save: { _ in })
        }
        func authorize() throws {
            lock.lock(); defer { lock.unlock() }
            requests += 1
            if !allowConsent { throw SpotifyControlError.permissionRequired }
            denied = false
        }
    }
    private func isolatedHome() throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
    }
    private func model(_ player: Player) throws -> GateModel {
        try isolatedHome()
        let feedback = FeedbackSounds(locate: { _ in nil }, createPlayer: { _ in XCTFail("No cue playback"); throw CancellationError() }, record: { _, _, _ in })
        let model = GateModel(enableSpotifyControl: false, spotifyVolumeAccess: player.access,
            spotifyAuthorization: { try player.authorize() }, feedback: feedback)
        model.openHome = {}; model.bringHomeForward = false
        return model
    }
    private func settle(until predicate: () -> Bool) async {
        let deadline = Diagnostics.now + 3
        while !predicate(), Diagnostics.now < deadline { await Task.yield() }
        XCTAssertTrue(predicate(), "Expected asynchronous model publication")
    }
    private func host<V: View>(_ content: V, name: String, width: CGFloat = 500, height: CGFloat = 520,
                               inspect: (NSView) async throws -> Void = { _ in }) async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: width, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        let view = NSHostingView(rootView: content.environment(\.colorScheme, .dark)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = view
        for _ in 0..<10 { view.layoutSubtreeIfNeeded(); await Task.yield() }
        try await inspect(view)
        if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
            let output = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(name + ".png"))
        }
        XCTAssertFalse(window.isVisible, "Offscreen fixture must never be ordered in")
    }

#if DEBUG
    func testPermissionFailureRendersConsentAndNeverReplays() async throws {
        for allowed in [false, true] {
            let player = Player(); player.allowConsent = allowed
            let model = try model(player)
            XCTAssertTrue(model.commandFixtureFrame("Spotify volume minus ten", reset: true, finalized: true))
            await settle { model.lastCommandNeedsSpotifyPermission }
            XCTAssertEqual(player.permissionRequests, 0, "A failed command never prompts automatically")
            XCTAssertTrue(player.writes.isEmpty)
            try await host(Form { Section { LastCommandRow(message: model.lastCommandMessage, detail: model.lastCommandDetail,
                spotifyPermission: model.spotifyVolume, openHistory: { XCTFail("No history launch") }) } }.formStyle(.grouped),
                name: allowed ? "last-command-allowed" : "last-command-denied", height: 180) { view in
                XCTAssertTrue(model.lastCommandNeedsSpotifyPermission)
                XCTAssertTrue(model.spotifyVolume.permissionRequired)
                // The hidden host has no public AX children. Exercise the exact existing
                // consent action bound by SpotifyPermissionButton; physical click/TCC UI
                // remains a separate installed check. — GPT-6.1 Sol
                model.spotifyVolume.requestPermission()
                await self.settle { player.permissionRequests == 1 }
                await model.spotifyVolume.waitForPendingChanges()
                for _ in 0..<10 { view.layoutSubtreeIfNeeded(); await Task.yield() }
                if allowed { await self.settle { !model.spotifyVolume.permissionRequired } }
                XCTAssertEqual(model.spotifyVolume.permissionRequired, !allowed)
                XCTAssertTrue(player.writes.isEmpty, "Consent must not replay the missed relative reduction")
            }
            XCTAssertTrue(model.commandFixtureFrame("Show live transcription", reset: true, finalized: true))
            XCTAssertFalse(model.lastCommandNeedsSpotifyPermission, "A different command must not inherit the button")
            await model.notificationReplies.shutdown()
            await model.spotifyVolume.shutdown(preservingVolume: true)
        }
    }
    func testOtherFailureCannotReuseAnOldSpotifyPermissionRecovery() async throws {
        let player = Player()
        let current = try self.model(player)
        XCTAssertTrue(current.commandFixtureFrame("Spotify volume fifty", reset: true, finalized: true))
        await settle { current.lastCommandNeedsSpotifyPermission }
        XCTAssertNotNil(current.spotifyPermissionReceiptID)
        player.unavailable = true
        XCTAssertTrue(current.commandFixtureFrame("Spotify volume sixty", reset: true, finalized: true))
        await settle { current.lastCommandDetail == "Open Spotify, then try again." }
        XCTAssertNil(current.spotifyPermissionReceiptID, "A newly started attempt clears the prior recovery owner")
        XCTAssertFalse(current.lastCommandNeedsSpotifyPermission)
        XCTAssertTrue(player.writes.isEmpty)
        await current.notificationReplies.shutdown()
        await current.spotifyVolume.shutdown(preservingVolume: true)
    }
#endif

    func testAvailableClarityInfoKeepsSavedSettingAndNeverStartsAudio() async throws {
        try isolatedHome()
        let defaults = VoiceClaritySettingsIntegrationTests.MemoryDefaults(suiteName: "ClarityInfoInert")!
        defaults.values[VoiceClarity.enabledKey] = true
        let clarity = VoiceClarity(defaults: defaults, reader: .init(read: { _ in
            XCTFail("Reading info cannot inspect or capture audio")
            return .init(route: .unavailable(.codexNotIdentified), music: nil, readAt: 0)
        }), isAvailable: true, record: { _, _, _ in })
        try await host(Form { VoiceClaritySettingsSection(clarity: clarity) }.formStyle(.grouped), name: "clarity-info")
        
        XCTAssertTrue(clarity.enabled)
        XCTAssertEqual(defaults.values[VoiceClarity.enabledKey] as? Bool, true)
        XCTAssertTrue(VoiceClaritySettingsSection.explanation.contains("Only during music playback"))
        XCTAssertTrue(VoiceClaritySettingsSection.explanation.contains("Screen & System Audio Recording"))
        await clarity.shutdown()
    }
    func testSharedSpotifySettingsExplainCeilingWithoutChangingSavedValues() async throws {
        let player = Player()
        let model = try self.model(player)
        let oldLimit = model.spotifyVolumeLimit, oldEnabled = model.lowerSpotifyDuringChat
        for width in [CGFloat(500), 360] {
            try await host(Form { Section("Spotify") { SpotifyVolumeSettings(model: model) } }.formStyle(.grouped),
                name: "spotify-settings-\(Int(width))", width: width)
            
        }
        XCTAssertEqual(model.spotifyVolumeLimit, oldLimit); XCTAssertEqual(model.lowerSpotifyDuringChat, oldEnabled)
        XCTAssertTrue(player.writes.isEmpty)
        await model.notificationReplies.shutdown()
    }
    func testReadableDiagnosticsRenderGoodAndPartialEntriesWithoutChangingLogs() async throws {
        try isolatedHome()
        let source = "{\"event\":\"speech.input.route_changed\",\"time\":\"2026-12-02T15:56:48Z\",\"result\":\"confirmed\",\"device_id\":300}\n{\"event\":\"partial"
        let events = Diagnostics.recentEvents(in: source)
        XCTAssertEqual(events.count, 2)
        for width in [CGFloat(500), 360] {
            try await host(Form { Section("Diagnostics") { DisclosureGroup("Recent events", isExpanded: .constant(true)) {
                DiagnosticEventHistory(events: events)
            } } }.formStyle(.grouped), name: "diagnostics-events-\(Int(width))", width: width)
            
        }
        XCTAssertEqual(Diagnostics.recentEvents(in: source).map(\.id), events.map(\.id))
    }
}
