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
    func testRetiredPresetsKeepSavedDataWithoutBuiltInOwnership() async throws {
        try isolated()
        let model = GateModel(enableSpotifyControl: false)
        model.codexWidthHalfPhrase = "Codex half size"
        model.codexWidePhrase = "Codex reading size"
        model.codexWidthSettings = .init(display: "fixture-display", wideFraction: 1987.0 / 3440)
        XCTAssertNil(HomeCommand.containing(.codexWidthHalfPhrase))
        XCTAssertNil(HomeCommand.containing(.codexWidePhrase))
        XCTAssertEqual(model[keyPath: model.phraseKeyPath(for: .codexWidePhrase)], "Codex reading size")
        XCTAssertTrue(model.patterns(for: .codexWidthHalfPhrase).isEmpty)
        XCTAssertTrue(model.patterns(for: .codexWidePhrase).isEmpty)
        let restarted = GateModel(enableSpotifyControl: false)
        XCTAssertEqual(restarted.codexWidthSettings, model.codexWidthSettings)
        XCTAssertEqual(restarted.codexWidePhrase, "Codex reading size")
        XCTAssertFalse(restarted.commandAvailability.isEnabled(.codexWidePhrase))
        XCTAssertTrue(restarted.patterns(for: .codexWidthHalfPhrase).isEmpty)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown(); await restarted.notificationReplies.shutdown()
        UserDefaults.standard.removeObject(forKey: PhraseSlot.codexWidthHalfPhrase.rawValue)
        UserDefaults.standard.removeObject(forKey: PhraseSlot.codexWidePhrase.rawValue)
        UserDefaults.standard.removeObject(forKey: CodexWidthSettings.defaultsKey)
    }
    func testRetiredWidthPhrasesBelongToSavedCustomCommands() async throws {
        try isolated()
        let file = CustomScriptPhrases.file, previous = try? Data(contentsOf: CustomScriptPhrases.file)
        defer { if let previous { try? previous.write(to: file) } else { try? FileManager.default.removeItem(at: file) } }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let saved = CustomScriptPhrases.Command(name: "Saved width", phrases: ["Codex wide", "Codex width half"], executable: "/usr/bin/true", arguments: [], workingDirectory: nil)
        try JSONEncoder().encode([saved]).write(to: file)
        let model = GateModel(enableSpotifyControl: false)
        model.loadCustomScriptPhrases()
        XCTAssertTrue(model.patterns(for: .codexWidthHalfPhrase).isEmpty)
        XCTAssertTrue(model.patterns(for: .codexWidePhrase).isEmpty)
        XCTAssertFalse(model.reservesCustomPhrase("Codex width half"))
        XCTAssertFalse(model.reservesCustomPhrase("Codex width wide"))
        XCTAssertEqual(model.customCommands, [saved])
        XCTAssertEqual(try JSONDecoder().decode([CustomScriptPhrases.Command].self, from: Data(contentsOf: file)), [saved])
        await model.notificationReplies.shutdown()
    }
    func testPersonalWidthAndHeightCommandsCanBeSavedNormally() async throws {
        try isolated()
        let file = CustomScriptPhrases.file, previous = try? Data(contentsOf: file)
        defer { if let previous { try? previous.write(to: file) } else { try? FileManager.default.removeItem(at: file) } }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: file)
        let model = GateModel(enableSpotifyControl: false)
        model.loadCustomScriptPhrases()
        let phraseGroups = [
            ["Codex width off", "Codex width half", "Codex with off", "Codex with half"],
            ["Codex width wide", "Codex wide", "Codex with wide"],
            ["Codex height full"], ["Codex height tall"]
        ]
        for phrases in phraseGroups {
            let command = CustomScriptPhrases.Command(name: phrases[0], phrases: phrases, executable: "/usr/bin/true", arguments: [], workingDirectory: nil)
            try model.saveCustomCommand(command, at: nil, replacing: XCTUnwrap(model.customCommands))
            XCTAssertEqual(model.customCommands?.last, command)
            for phrase in phrases {
                XCTAssertFalse(model.reservesCustomPhrase(phrase))
                XCTAssertEqual(try CustomScriptPhrases.load().command(for: phrase), command)
            }
        }
        XCTAssertEqual(try CustomScriptPhrases.load().entries, model.customCommands)
        await model.notificationReplies.shutdown()
    }
}
