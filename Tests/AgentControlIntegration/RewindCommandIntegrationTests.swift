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
        // Preserve this fixture’s literal admission checks; timing has paired owner tests.
        UserDefaults.standard.set(false, forKey: CommandTimingSettings.enabledPreferenceKey)
        UserDefaults.standard.removeObject(forKey: CommandTimingSettings.preferenceKey)
    }
    private final class SilentCue: FeedbackPlayback {
        var currentTime = 0.0
        var volume: Float = 0
        var duration = 0.3
        let onPlay: () -> Void
        init(_ onPlay: @escaping () -> Void) { self.onPlay = onPlay }
        func play() -> Bool { onPlay(); return true }
        func stop() {}
    }

    func testRewindPulseAfterMeasuredMovementOnly() async throws {
        try isolated()
        let transport = Transport()
        var timers: [@MainActor () -> Void] = []
        let bridge = VideoBridge(transport: transport, schedule: { _, fire in timers.append(fire); return {} })
        var messages: [String] = [], sounds: [String] = []
        let old = UserDefaults.standard.object(forKey: "soundEffects")
        defer { UserDefaults.standard.set(old, forKey: "soundEffects") }
        UserDefaults.standard.set(true, forKey: "soundEffects")
        let feedback = FeedbackSounds(locate: { URL(fileURLWithPath: "/fixture/" + $0.rawValue) },
            createPlayer: { url in SilentCue { sounds.append(url.lastPathComponent) } },
            playbackExecutor: FeedbackPlaybackExecutor(submit: { $0() }))
        let model = GateModel(enableSpotifyControl: false, videoBridge: bridge,
                              showRewind: { messages.append($0) }, feedback: feedback)
        func decoded(changed: Any, moved: Any) throws -> VideoBridgeReply {
            try XCTUnwrap(VideoBridgeReply(notificationFields: [
                "requestId": "fixture", "action": "rewind", "state": "done",
                "protocolVersion": 1, "changed": changed, "movedSeconds": moved
            ]))
        }
        XCTAssertNil(try decoded(changed: true, moved: true).movedSeconds)
        XCTAssertNil(try decoded(changed: 1, moved: 20).changed)
        XCTAssertEqual(try decoded(changed: true, moved: 20).movedSeconds, 20)
        let now = Diagnostics.now
        XCTAssertTrue(model.commandFixtureFrame("Rewind video twenty seconds", reset: true,
            finalized: true, capturedAt: now, liveDeadline: now + 2))
        XCTAssertEqual(transport.posts.map(\.action), ["seekStatus"])
        guard transport.posts.count == 1 else { return }
        transport.reply(0, reason: "custom-seek-supported")
        XCTAssertTrue(messages.isEmpty && sounds.isEmpty)
        let sent = try XCTUnwrap(transport.posts.last)
        XCTAssertEqual(sent.seconds, 20)
        transport.onReply?(.init(requestId: sent.id, action: "rewindFive", state: "done", changed: true,
                                 protocolVersion: 1, movedSeconds: 5))
        XCTAssertTrue(messages.isEmpty && sounds.isEmpty)
        transport.reply(1, reason: "rewound", moved: 20)
        transport.reply(1, reason: "rewound", moved: 20)
        XCTAssertEqual(messages, ["Rewound 20 seconds"])
        XCTAssertEqual(sounds, ["Rewind"])
        for (command, amount, moved, message, cue) in [
            (VideoCommand.rewindFive, 0, 1.0, "Rewound 1 second", "RewindFive"),
            (.rewindTen, 0, 3.5, "Rewound 3.5 seconds", "RewindTen"),
            (.rewind, 5, 5.0, "Rewound 5 seconds", "Rewind"),
            (.rewind, 10, 10.0, "Rewound 10 seconds", "Rewind")
        ] {
            let start = transport.posts.count
            model.requestVideo(command, seconds: amount)
            transport.reply(start, reason: "rewind-supported")
            transport.reply(start + 1, reason: "rewound", moved: moved)
            XCTAssertEqual(messages.last, message)
            XCTAssertEqual(sounds.last, cue)
        }
        for moved in [nil, 0, -1, 6, Double.nan, Double.infinity] as [Double?] {
            let start = transport.posts.count
            model.requestVideo(.rewindFive)
            transport.reply(start, reason: "rewind-supported")
            transport.reply(start + 1, reason: moved == nil ? "at-start" : nil, moved: moved)
        }
        let conflict = transport.posts.count
        model.requestVideo(.rewindTen)
        transport.reply(conflict, reason: "rewind-supported")
        transport.reply(conflict + 1, reason: "at-start", moved: 10)
        let start = transport.posts.count
        model.requestVideo(.rewindFive)
        transport.reply(start, reason: "rewind-supported")
        let timeout = try XCTUnwrap(timers.last)
        timeout()
        transport.reply(start + 1, reason: "rewound", moved: 5)
        XCTAssertEqual(messages.count, 5)
        XCTAssertEqual(sounds.count, 5)
        UserDefaults.standard.set(false, forKey: "soundEffects")
        let final = transport.posts.count
        model.requestVideo(.rewind, seconds: 27)
        transport.reply(final, reason: "custom-seek-supported")
        transport.reply(final + 1, reason: "rewound", moved: 8.2)
        XCTAssertEqual(messages.last, "Rewound 8.2 seconds")
        XCTAssertEqual(sounds.count, 5)
        await model.notificationReplies.shutdown()
    }

    func testRewindPulseIsTransientAndDoesNotTakeInput() async throws {
        try isolated()
        let pulse = RewindPulse()
        let screen = NSRect(x: -20000, y: -20000, width: 1280, height: 720)
        let oldKey = NSApp?.keyWindow
        XCTAssertEqual(RewindPulse.message(for: 0.01), "Rewound less than a second")
        for reduced in [false, true] {
            let message = reduced ? "Rewound 3.5 seconds" : "Rewound 20 seconds"
            pulse.show(message, in: screen, reduced: reduced) { panel in
                XCTAssertFalse(panel.canBecomeKey || panel.canBecomeMain || panel.isVisible)
                XCTAssertTrue(panel.ignoresMouseEvents && panel.styleMask.contains(.nonactivatingPanel))
                XCTAssertEqual(panel.frame.midX, screen.midX, accuracy: 1)
                XCTAssertTrue(screen.contains(panel.frame))
            }
            let panel = try XCTUnwrap(pulse.panel)
            let view = try XCTUnwrap(panel.contentView)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(480))
            XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.01)
            XCTAssertGreaterThan(view.bounds.width, 165)
            XCTAssertLessThan(view.bounds.width, 312)
            XCTAssertLessThan(view.bounds.height, 64)
            if let folder = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let path = URL(fileURLWithPath: folder).appendingPathComponent("pulse-\(reduced).png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: path)
            }
            if !reduced {
                pulse.show("Rewound 1 second", in: screen, reduced: false) { XCTAssertTrue($0 === panel) }
                try await Task.sleep(for: .milliseconds(900))
                XCTAssertTrue(pulse.panel === panel)
            }
            try await Task.sleep(for: .milliseconds(1350))
            XCTAssertNil(pulse.panel)
            XCTAssertTrue(NSApp?.keyWindow === oldKey)
        }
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
    func testUnitlessDurationBoundedByRealWordSpansReachesTheActualBridgeOnce() async throws {
        try isolated()
        let sound = UserDefaults.standard.object(forKey: "soundEffects")
        defer { UserDefaults.standard.set(sound, forKey: "soundEffects") }
        UserDefaults.standard.set(false, forKey: "soundEffects")
        let transport = Transport()
        let actual = VideoBridge(transport: transport, schedule: { _, _ in {} })
        let model = GateModel(enableSpotifyControl: false, videoBridge: actual)
        let text = "narration continues rewind video twenty unrelated narration"
        let words = PhraseMatcher.words(text)
        let timings = words.enumerated().map { index, word in
            let shift = (index >= 2 ? 0.5 : 0) + (index >= 5 ? 0.5 : 0)
            return (word: word, start: Double(index) * 0.1 + shift, end: Double(index) * 0.1 + shift + 0.08)
        }
        var detector = VideoPhraseDetectors(); detector.audio(level: 0.2, seconds: 0.1)
        detector.update(text, at: 1, timings: timings)
        let patterns = model.patterns(for: .rewindVideoPhrase)
        let accepted = try XCTUnwrap(detector.poll(at: 1, aliases: [.rewind: patterns], directOnly: true).first)
        let duration = try XCTUnwrap(patterns.compactMap { pattern -> Int? in
            if case .seconds(let seconds, _, _) = pattern.rewindArgument(in: words, range: accepted.range) { return seconds }
            return nil
        }.first)
        XCTAssertEqual(duration, 20)
        model.requestVideo(.rewind, seconds: duration)
        XCTAssertEqual(transport.posts.map(\.action), ["seekStatus"])
        transport.reply(0, reason: "custom-seek-supported")
        XCTAssertEqual(transport.posts.map(\.action), ["seekStatus", "rewind"])
        XCTAssertEqual(transport.posts[1].seconds, 20)
        transport.reply(1, reason: nil, moved: 20)
        XCTAssertTrue(detector.poll(at: 2, aliases: [.rewind: patterns], directOnly: true).isEmpty)
        XCTAssertEqual(transport.posts.count, 2)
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
