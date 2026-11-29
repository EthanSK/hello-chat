// Use the actual settings, phrase owners and editor on an isolated profile. No recognition,
// native geometry capture, window resize, audio cue or script dispatch occurs. — GPT-6.1 Sol
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class CodexWidthIntegrationTests: XCTestCase {
    private func isolated() throws {
        guard let path = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: path + "/control-fixture-owner") else { throw XCTSkip("Needs an isolated control fixture profile.") }
    }
    func testPresetsKeepSavedPhraseOrderAndCommandAvailabilityAcrossRestart() async throws {
        try isolated()
        let model = GateModel(enableSpotifyControl: false)
        model.codexWidthHalfPhrase = "Codex half size"
        model.codexWidePhrase = "Codex reading size"
        model.codexWidthSettings = .init(display: "fixture-display", wideFraction: 1987.0 / 3440)
        let command = try XCTUnwrap(HomeCommand.containing(.codexWidthHalfPhrase))
        XCTAssertEqual(command.slots, [.codexWidthHalfPhrase, .codexWidePhrase])
        // Editing the main phrase keeps the independently editable shipped alias. — GPT-6.1 Sol
        let savedPhrases = ["Codex half size", "Codex reading size", "Codex width wide"]
        XCTAssertEqual(command.phrases(in: model.phraseConfiguration), savedPhrases)
        XCTAssertEqual(model[keyPath: model.phraseKeyPath(for: .codexWidePhrase)], "Codex reading size")
        model.openCommandSettings(command, from: .home)
        XCTAssertEqual(model.commandEditor?.command, command)
        model.closeCommandSettings(from: .home)
        model.setCommandEnabled(false, command: command)
        XCTAssertTrue(model.patterns(for: .codexWidthHalfPhrase).isEmpty)
        XCTAssertTrue(model.patterns(for: .codexWidePhrase).isEmpty)
        let restarted = GateModel(enableSpotifyControl: false)
        XCTAssertEqual(restarted.codexWidthSettings, model.codexWidthSettings)
        XCTAssertEqual(command.phrases(in: restarted.phraseConfiguration), savedPhrases)
        XCTAssertFalse(restarted.commandAvailability.isEnabled(command))
        model.setCommandEnabled(true, command: command)
        XCTAssertFalse(model.patterns(for: .codexWidthHalfPhrase).isEmpty)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown(); await restarted.notificationReplies.shutdown()
        UserDefaults.standard.removeObject(forKey: PhraseSlot.codexWidthHalfPhrase.rawValue)
        UserDefaults.standard.removeObject(forKey: PhraseSlot.codexWidePhrase.rawValue)
        UserDefaults.standard.removeObject(forKey: CodexWidthSettings.defaultsKey)
    }
    func testNewBuiltInsDoNotTakeOverExistingCustomWidthCommands() async throws {
        try isolated()
        let file = CustomScriptPhrases.file, previous = try? Data(contentsOf: CustomScriptPhrases.file)
        defer { if let previous { try? previous.write(to: file) } else { try? FileManager.default.removeItem(at: file) } }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let saved = CustomScriptPhrases.Command(name: "Saved width", phrases: ["Codex wide", "Codex width half"], executable: "/usr/bin/true", arguments: [], workingDirectory: nil)
        try JSONEncoder().encode([saved]).write(to: file)
        let model = GateModel(enableSpotifyControl: false)
        model.loadCustomScriptPhrases()
        XCTAssertTrue(model.patterns(for: .codexWidthHalfPhrase).isEmpty)
        // Only the exact saved phrases belong to the script; the new unclaimed alias remains usable.
        XCTAssertEqual(model.patterns(for: .codexWidePhrase).map(\.text), ["Codex width wide"])
        XCTAssertEqual(model.customCommands, [saved])
        XCTAssertEqual(try JSONDecoder().decode([CustomScriptPhrases.Command].self, from: Data(contentsOf: file)), [saved])
        await model.notificationReplies.shutdown()
    }
    func testActualPresetGearRendersFreshAndCapturedWithoutApplyingEitherSize() async throws {
        try isolated()
        _ = NSApplication.shared
        let model = GateModel(enableSpotifyControl: false)
        defer { UserDefaults.standard.removeObject(forKey: CodexWidthSettings.defaultsKey) }
        for (name, settings) in [("fresh", CodexWidthSettings()), ("captured", CodexWidthSettings(display: "fixture-display", wideFraction: 1987.0 / 3440))] {
            model.codexWidthSettings = settings
            let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 620, height: 680), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: CommandPhrasesView(model: model, slots: [.codexWidthHalfPhrase, .codexWidePhrase])
                .environment(\.colorScheme, .dark).background(Color(nsColor: .windowBackgroundColor)))
            window.contentView = view
            for _ in 0..<12 { view.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 10_000_000) }
            if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let folder = URL(fileURLWithPath: directory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("codex-width-" + name + ".png"))
            }
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(model.enabled)
            window.close()
        }
        await model.notificationReplies.shutdown()
    }
}
