import CoreAudio
import Foundation
import XCTest
@testable import HelloChat

@MainActor final class AdjustmentHistoryTests: XCTestCase {
    func testHistoryKeepsOccurrencesAndControlTargetsSeparate() {
        var history = AdjustmentHistory<String, Int>()
        let occurrence = UUID()
        history.record("headset", from: 55, to: 50, occurrence: occurrence)
        history.record("headset", from: 50, to: 65, occurrence: occurrence)
        history.record("headset", from: 65, to: 65)
        history.record("kitchen", from: 3, to: 0)
        XCTAssertEqual(history.transition(.undo, on: "headset")?.target, 55)
        XCTAssertFalse(history.confirm(.undo, on: "headset", from: 60, to: 55))
        XCTAssertTrue(history.confirm(.undo, on: "headset", from: 65, to: 55))
        XCTAssertNil(history.transition(.undo, on: "headset"))
        XCTAssertEqual(history.transition(.redo, on: "headset")?.target, 65)
        history.record("headset", from: 55, to: 0)
        XCTAssertNil(history.transition(.redo, on: "headset"))
        XCTAssertEqual(history.transition(.undo, on: "kitchen")?.target, 3)
        history.record("headset", from: 23, to: 42)
        XCTAssertTrue(history.confirm(.undo, on: "headset", from: 42, to: 23))
        XCTAssertNil(history.transition(.undo, on: "headset"))
        for i in 0..<37 { history.record("other", from: i, to: i+1) }
        for i in (6...37).reversed() { XCTAssertTrue(history.confirm(.undo, on: "other", from: i, to: i-1)) }
        XCTAssertNil(history.transition(.undo, on: "other"))
        for i in 0..<33 { history.record("route-\(i)", from: 0, to: i+1) }
        XCTAssertNil(history.transition(.undo, on: "route-0"))
    }

    func testCommandSuffixesBelongToTheirOwnPrefixes() {
        func verify<T>(_ recognizer: SpokenValuePhrase<T>, _ slot: PhraseSlot, _ phrase: String) {
            let config = PhraseConfiguration(rows: [slot: [phrase]])
            let prefix = PhrasePattern(slot: slot, text: phrase, similar: true,
                                       dictionaries: PhraseDictionaries(savedByTrigger: [:], active: config))
            for step in [AdjustmentStep.undo, .redo] {
                var detector = recognizer.includingHistory()
                detector.audio(level: 0.2, seconds: 0.1, at: 0)
                detector.update(phrase + " " + step.rawValue, at: 1, timings: nil)
                let commands = detector.poll(at: 1, prefixes: [prefix], utteranceEnded: true)
                XCTAssertEqual(commands.map(\.value), [.step(step)], phrase)
                XCTAssertTrue(detector.poll(at: 1.2, prefixes: [prefix], utteranceEnded: true).isEmpty)
            }
            for misleading in ["undo", phrase + " undone", phrase + " redoing"] {
                var detector = recognizer.includingHistory()
                detector.update(misleading, at: 1, timings: nil)
                XCTAssertTrue(detector.poll(at: 1, prefixes: [prefix], utteranceEnded: true).isEmpty, misleading)
            }
        }
        verify(VolumeCommandPhrase(), .youtubeVolumePhrase, "YouTube volume")
        verify(VolumeCommandPhrase(), .youtubeVolumePhrase, "Video volume")
        verify(SpotifyCommandVolumePhrase(), .spotifyVolumePhrase, "Spotify volume")
        verify(OutputCommandVolumePhrase(), .outputVolumePhrase, "Volume")
        verify(SetZoomPhrase(), .setZoomPhrase, "Zoom")
        verify(ChatSpeedPhrase(), .setSpeedPhrase, "Set speed")
    }

    func testStereoUndoRestoresBalanceThroughZeroAndHandlesExternalChanges() async throws {
        final class Device {
            var levels: [Float] = [0.3, 0.6]
            var writes = 0
            var refuse = false
            let descriptor = SystemOutputVolume.Device(id: 7, uid: "fake", name: "Fixture")
        }
        let d = Device()
        let control = SystemOutputVolume(hardware: .init(current: { d.descriptor }, controls: { _ in
            d.levels.enumerated().map { .init(selector: kAudioDevicePropertyVolumeScalar, element: UInt32($0.offset+1), value: $0.element) }
        }, muted: { _ in false }, write: { _, ch, v in
            if d.refuse { throw SystemOutputVolume.Failure.write(-1) }
            d.levels[Int(ch.element)-1] = v
            d.writes += 1
        }))
        let commands = SystemOutputVolumeCommands(control: control)
        func apply(_ value: VolumeAdjustment, _ step: AdjustmentStep? = nil) async throws {
            _ = try await commands.set(value, on: d.descriptor, step: step, occurrence: UUID())
        }
        try await apply(.absolute(0))
        try await apply(.relative(100))
        try await apply(.relative(20))
        XCTAssertEqual(d.levels, [1, 1])
        try await apply(.relative(0), .undo)
        XCTAssertEqual(d.levels, [0, 0])
        try await apply(.relative(0), .undo)
        XCTAssertEqual(d.levels, [0.3, 0.6])
        let writes = d.writes
        d.refuse = true
        do { try await apply(.relative(0), .redo); XCTFail("A failed write cannot move the cursor") } catch {}
        d.refuse = false
        try await apply(.relative(0), .redo)
        XCTAssertEqual(d.levels, [0, 0])
        d.levels = [0.2, 0.2]
        do { try await apply(.relative(0), .redo); XCTFail("An external edit wins") } catch {}
        XCTAssertEqual(d.writes, writes + 2)
        await commands.finish()
    }

    func testSpotifyHistoryRefusesAnotherPlayerAndManualEdits() throws {
        var volume = 37, player = "one"
        var changes = [Int]()
        let owner = SpotifyVolumeSession(access: .init(read: { volume }, write: { target, expected, _ in
            XCTAssertEqual(expected, volume)
            volume = target
            changes.append(target)
            return volume
        }, load: { nil }, save: { _ in }, player: { player }))
        func apply(_ value: Int, _ step: AdjustmentStep? = nil) throws {
            _ = try owner.setVolume(value, preservingForCall: false, callIdentifier: nil,
                                    spoken: .init(claim: {}, admitPlayer: { $0 == player }, step: step, occurrence: UUID()))
        }
        try apply(0)
        try apply(20)
        try apply(20)
        player = "two"
        XCTAssertThrowsError(try apply(0, .undo))
        player = "one"
        try apply(0, .undo)
        try apply(0, .undo)
        try apply(0, .redo)
        try apply(0, .redo)
        volume = 60
        XCTAssertThrowsError(try apply(0, .undo))
        XCTAssertEqual(changes, [0, 20, 0, 37, 0, 20])
    }
}
