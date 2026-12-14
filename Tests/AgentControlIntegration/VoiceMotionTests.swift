import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class VoiceMotionTests: XCTestCase {
    private func tone(_ frequency: Double, rate: Double = 48_000) -> InputAudioLevel {
        var accumulator = InputAudioLevelAccumulator(sampleRate: rate)
        for n in 0..<Int(rate / 20) {
            accumulator.add(Float(0.15 * sin(2 * .pi * frequency * Double(n) / rate)), capturedAt: 2)
        }
        return accumulator.take(capturedAt: 2)
    }

    func testBandEnergyFollowsSoundWithoutChangingInputMeter() throws {
        let meter = AudioMeter()
        let motion = HChatMotion()
        meter.artworkLevel = motion.read
        for rate in [16_000.0, 44_100, 48_000] {
            for (index, hz) in [100.0, 940, 6_500].enumerated() {
                let sample = tone(hz, rate: rate)
                XCTAssertEqual(sample.rmsAmplitude, 0.15/sqrt(2), accuracy: 0.000001)
                let higherPeak = InputAudioLevel(rmsAmplitude: 0.20, peakAmplitude: 1, capturedAt: 1.8)
                let merged = sample.preservingPeak(from: higherPeak)
                XCTAssertEqual(merged.bandPower, sample.bandPower)
                XCTAssertEqual(merged.peakAmplitude, 1)
                XCTAssertEqual(merged.bandPower[index], merged.bandPower.max())
                meter.show(merged, now: 2)
                XCTAssertEqual(meter.display.rmsDBFS, merged.rmsDBFS)
                XCTAssertGreaterThan(motion.current[index], 0.6)
                meter.reset()
                XCTAssertEqual(motion.current, .zero)
            }
        }
        meter.show(tone(940), now: 3)
        XCTAssertEqual(motion.current, .zero, "Expired readings cannot move the wave")
        motion.read(tone(100).bandPower)
        let high = motion.current
        motion.read(.zero)
        XCTAssertGreaterThan(motion.current.x, 0)
        XCTAssertLessThan(motion.current.x, high.x)
        for _ in 0..<15 { motion.read(.zero) }
        XCTAssertEqual(motion.current, .zero)
        let rest = HChatFrame()
        let speaking = HChatFrame(bands: SIMD3(repeating: 1))
        for h: CGFloat in [6, 29, 40, 69, 92] {
            XCTAssertEqual(rest.height(h, position: 0.5), h)
            XCTAssertGreaterThan(speaking.height(h, position: 0.5), h)
            XCTAssertLessThanOrEqual(speaking.height(h, position: 0.5), 96)
        }
    }

    func testEachCommandUsesItsOwnSavedColourIncludingGroupsAndCustoms() throws {
        let domain = "com.ethansk.HelloChat.test.colour." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var keys = Set<String>()
        for command in HomeCommand.all {
            let entry = CommandPulse.home(command)
            XCTAssertTrue(keys.insert(entry.key).inserted)
            for slot in command.slots {
                XCTAssertEqual(CommandPulse.spoken(slot.rawValue, cue: .slot(slot)), entry)
            }
        }
        XCTAssertEqual(CommandPulse.spoken("speakerOutput", cue: .dedicated(.speakerOutput)), .home(.speakerOutput))
        XCTAssertEqual(CommandPulse.spoken(MicLightAction.key, cue: nil), .micLight)
        XCTAssertTrue(keys.insert(CommandPulse.micLight.key).inserted)
        XCTAssertEqual(CommandPulse.spoken("notificationOpenChat", cue: .dedicated(.notificationChat)), .notification(.openChat))
        for control in NotificationReplyControl.allCases { XCTAssertTrue(keys.insert(CommandPulse.notification(control).key).inserted) }
        for argument in ["one","two"] {
            let identity = CustomCommandSound.Identity(name: "Same", executable: "/usr/bin/true", arguments: [argument], workingDirectory: "")
            let entry = CommandPulse.custom(identity)
            XCTAssertTrue(keys.insert(entry.key).inserted)
            XCTAssertEqual(CommandPulse.spoken("customScript", cue: .custom(identity)), entry)
        }
        let one = CommandPulse.home(.speakerOutput)
        XCTAssertEqual(one.selected(in: defaults), one.suggested)
        defaults.set("jade", forKey: one.key)
        XCTAssertEqual(CommandPulse.home(.speakerOutput).selected(in: defaults), .jade)
        XCTAssertEqual(CommandPulse.micLight.selected(in: defaults), .amber)
        defaults.set("unknown", forKey: one.key)
        XCTAssertEqual(one.selected(in: defaults), one.suggested)
    }

    func testShouldersCurveBackAtBothEnds() {
        let size = CGSize(width: 480, height: 390)
        XCTAssertEqual(HallDepth.parallax(nil, size: size), .zero)
        XCTAssertEqual(HallDepth.parallax(CGPoint(x: 240, y: 195), size: size), .zero)
        XCTAssertEqual(HallDepth.parallax(CGPoint(x: 500, y: -1), size: size), CGSize(width: 1.5, height: -2.5))
        let box = CGRect(x: 0, y: 0, width: 20, height: 90)
        let outline = HChatPillar(lean: 0.2).path(in: box)
        XCTAssertTrue(outline.contains(CGPoint(x: 2, y: 2)))
        XCTAssertFalse(outline.contains(CGPoint(x: 16, y: 2)))
        XCTAssertTrue(outline.contains(CGPoint(x: 2, y: 88)))
        XCTAssertFalse(outline.contains(CGPoint(x: 16, y: 88)))
        XCTAssertFalse(outline.contains(CGPoint(x: 18, y: 18)))
        XCTAssertTrue(outline.contains(CGPoint(x: 18, y: 70)))
    }

    // Optional native preview. Synthetic tones drive the actual capture-level
    // accumulator and the same event stream as the installed views. — GPT-6.3 Astra
    func testMovingArtworkWithoutOpeningAWindow() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"],
              let root = env["HCHAT_CONTROL_FIXTURE_HOME"], root == env["CFFIXED_USER_HOME"],
              FileManager.default.fileExists(atPath: root + "/control-fixture-owner") else { return }
        _ = NSApplication.shared
        let motion = HChatMotion()
        let meter = AudioMeter()
        meter.artworkLevel = motion.read
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 390),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: VStack(spacing: 0) {
            HChatWindowHeader(title: "Hello Chat", settings: { XCTFail() })
            Form {
                Section {
                    TranscriptionPanel {
                        TranscriptionHeading(playing: false) {
                            Text("Legend").foregroundStyle(HChatInk.cobalt)
                            Image(systemName: "arrow.clockwise").foregroundStyle(HChatInk.cobalt)
                        }
                    } transcript: {
                        Text("Switch audio headset").frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)
                    }
                    LastCommandRow(message: "Switch audio", detail: nil, openHistory: { XCTFail() })
                }
                Section("Commands", symbol: "waveform") {
                    HStack {
                        Text("Switch audio")
                        Spacer()
                        CommandColourBadge(.home(.speakerOutput), title: "Switch audio")
                        CommandSettingsButton(title: "Switch audio") { XCTFail() }
                    }
                }
            }.hchatForm()
        }.environment(\.hchatMotion, motion).environment(\.colorScheme, .light))
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        let low = tone(110), middle = tone(940), high = tone(6100)
        for i in 0..<48 {
            let sample: InputAudioLevel
            switch i {
            case 4...9: sample = low
            case 10...12, 20...24: sample = middle
            case 16...19, 25...29: sample = high
            default: sample = .silence(at: 2)
            }
            meter.show(sample, now: 2)
            if i == 30 { motion.flashes.send(CommandPulse.home(.speakerOutput).suggested.color) }
            try await Task.sleep(for: .milliseconds(49))
            view.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let destination = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "motion-%02d.png", i))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: destination)
        }
    }
}
