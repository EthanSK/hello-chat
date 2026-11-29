// Exercise the real video request/editor with an inert transport on an isolated profile.
// No browser request, microphone, audible cue or live player is used. — GPT-6.1 Sol
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class RewindCommandIntegrationTests: XCTestCase {
    private final class Transport: VideoBridgeTransport {
        var onReply: (@MainActor (VideoBridgeReply) -> Void)?
        var posts: [(id: String, action: String, seconds: Int?)] = []
        func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?) {
            posts.append((requestId, action, seconds))
        }
        @MainActor func reply(_ index: Int, reason: String?, moved: Double? = nil) {
            let p = posts[index]
            onReply?(.init(requestId: p.id, action: p.action, state: "done", changed: moved != nil,
                reason: reason, protocolVersion: 1, movedSeconds: moved))
        }
    }
    private func isolated() throws {
        guard let path = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: path + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
    }
    func testSpokenAmountReachesOneActualBridgeRequestWithoutChangingSavedDefault() async throws {
        try isolated()
        let saved = UserDefaults.standard.object(forKey: "soundEffects")
        let oldSeconds = UserDefaults.standard.object(forKey: VideoCommand.rewindSecondsPreference)
        defer { UserDefaults.standard.set(saved, forKey: "soundEffects"); UserDefaults.standard.set(oldSeconds, forKey: VideoCommand.rewindSecondsPreference) }
        UserDefaults.standard.set(false, forKey: "soundEffects")
        let transport = Transport()
        let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} })
        let model = GateModel(enableSpotifyControl: false, videoBridge: bridge)
        model.rewindVideoSeconds = 17
        model.requestVideo(.rewind, seconds: 37)
        XCTAssertEqual(transport.posts.map(\.action), ["seekStatus"])
        transport.reply(0, reason: "custom-seek-supported")
        XCTAssertEqual(transport.posts.map(\.action), ["seekStatus", "rewind"])
        XCTAssertEqual(transport.posts[1].seconds, 37)
        transport.reply(1, reason: nil, moved: 37)
        transport.reply(1, reason: nil, moved: 37)
        XCTAssertEqual(transport.posts.count, 2)
        XCTAssertEqual(model.rewindVideoSeconds, 17)
        XCTAssertEqual(model.videoCommandStatus, "Rewound the video by 37 seconds")
        model.requestVideo(.rewind, seconds: 0)
        XCTAssertEqual(transport.posts.count, 2)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
    func testActualDurationEditorKeepsCustomPhrasesAndRendersWithoutLiveControls() async throws {
        try isolated()
        _ = NSApplication.shared
        let model = GateModel(enableSpotifyControl: false)
        let oldPhrase = model.rewindVideoPhrase, oldSeconds = model.rewindVideoSeconds
        defer { model.rewindVideoPhrase = oldPhrase; model.rewindVideoSeconds = oldSeconds }
        model.rewindVideoPhrase = "Back up clip"
        model.rewindVideoSeconds = 27
        let command = try XCTUnwrap(HomeCommand.containing(.rewindVideoPhrase))
        XCTAssertEqual(command.phrases(in: model.phraseConfiguration).first, "Back up clip")
        XCTAssertTrue(command.phrases(in: model.phraseConfiguration).contains(PhraseSlot.rewindFivePhrase.defaultText))
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 620, height: 680), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: CommandPhrasesView(model: model, slots: command.slots)
            .environment(\.colorScheme, .dark).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = view
        for _ in 0..<12 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000) }
        if let folder = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("rewind-variable-seconds.png"))
        }
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(model.enabled)
        window.close()
        await model.notificationReplies.shutdown()
    }
    func testSavedCustomDurationCommandRetainsItsNormalOwnershipAfterReload() async throws {
        try isolated()
        let file = CustomScriptPhrases.file, old = try? Data(contentsOf: CustomScriptPhrases.file)
        defer { if let old { try? old.write(to: file) } else { try? FileManager.default.removeItem(at: file) } }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let command = CustomScriptPhrases.Command(name: "Saved duration command", phrases: ["Rewind video thirty seven seconds"], executable: "/usr/bin/true", arguments: [], workingDirectory: nil)
        try JSONEncoder().encode([command]).write(to: file)
        let model = GateModel(enableSpotifyControl: false)
        model.loadCustomScriptPhrases()
        XCTAssertFalse(model.reservesCustomPhrase(command.phrases[0]))
        XCTAssertEqual(model.customCommands, [command])
        XCTAssertTrue(model.patterns(for: .rewindVideoPhrase).allSatisfy { $0.matches(in: PhraseMatcher.words(command.phrases[0])).isEmpty })
        XCTAssertTrue(model.patterns(for: .rewindVideoPhrase).contains { !$0.matches(in: PhraseMatcher.words("Rewind video thirty eight seconds")).isEmpty })
        XCTAssertTrue(model.reservesCustomPhrase("Rewind video five seconds"), "Legacy fixed command ownership stays intact")
        await model.notificationReplies.shutdown()
    }
}
