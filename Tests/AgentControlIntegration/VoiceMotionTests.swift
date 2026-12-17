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
            let tones: [Double] = [100, 160, 220, 280, 360, 440, 520, 620, 720, 840, 960, 1090,
                                   1230, 1390, 1560, 1750, 1950, 2200, 2490, 2790, 3170, 3680, 4300]
            for (index, hz) in tones.enumerated() {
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
                let frame = HChatFrame(bands: motion.current)
                let heights = (0..<23).map { frame.height(40, position: CGFloat($0) / 22) }
                let strongest = try XCTUnwrap(heights.firstIndex(of: heights.max()!))
                XCTAssertEqual(strongest, index, "Rate \(rate), tone \(hz)")
                XCTAssertEqual(heights[index < 11 ? 22 : 0], HChatFrame().height(40, position: 0), accuracy: 0.01)
                meter.reset()
                XCTAssertEqual(motion.current, .zero)
            }
        }
        meter.show(tone(940), now: 3)
        XCTAssertEqual(motion.current, .zero, "Expired readings cannot move the wave")
        motion.read(tone(100).bandPower)
        let high = motion.current
        motion.read(.zero)
        XCTAssertGreaterThan(motion.current[0], 0)
        XCTAssertLessThan(motion.current[0], high[0])
        for _ in 0..<15 { motion.read(.zero) }
        XCTAssertEqual(motion.current, .zero)
        let rest = HChatFrame()
        let speaking = HChatFrame(bands: VoicePowers(repeating: 1))
        for h: CGFloat in [6, 29, 40, 69, 92] {
            XCTAssertLessThan(rest.height(h, position: 0.5), 63)
            XCTAssertGreaterThan(speaking.height(h, position: 0.5), h)
            XCTAssertLessThanOrEqual(speaking.height(h, position: 0.5), 96)
        }
    }

    func testQuietBandDoesNotFollowAnUnrelatedLoudTone() throws {
        func frame(_ bass: Double) -> InputAudioLevel {
            var meter = InputAudioLevelAccumulator(sampleRate: 48_000)
            for i in 0..<2400 {
                let t = 2 * Double.pi * Double(i) / 48000
                meter.add(Float(bass * sin(160 * t) + 0.025 * sin(4400 * t)), capturedAt: 1)
            }
            return meter.take(capturedAt: 1)
        }
        let high = HChatMotion(), mixed = HChatMotion()
        high.read(frame(0).bandPower)
        mixed.read(frame(0.5).bandPower)
        XCTAssertGreaterThan(mixed.current[1], high.current[1] + 0.6)
        XCTAssertEqual(mixed.current[22], high.current[22], accuracy: 0.005)
        XCTAssertGreaterThan(high.current[22], 0.75)
        XCTAssertLessThan(mixed.current[12], 0.02)
    }

    func testRestingWaveHasTwoDistinctCrestsAndAFallingTail() {
        let bars = VoiceWave.restingLevels
        XCTAssertEqual(bars.count, 23)
        let frame = HChatFrame()
        let heights = bars.enumerated().map { i, bar in
            frame.height(bar, position: CGFloat(i) / 22)
        }
        let peaks = (1..<(heights.count - 1)).filter { i in
            heights[i] > heights[i - 1] && heights[i] > heights[i + 1]
        }
        XCTAssertEqual(peaks.count, 2)
        guard let first = peaks.first, let second = peaks.last, first < second else { return }
        XCTAssertLessThan(heights[first], heights[second])
        XCTAssertLessThan(heights[first...second].min()!, heights[first] * 0.6)
        for i in (second + 1)..<heights.count {
            XCTAssertLessThan(heights[i], heights[i - 1])
        }
    }

    func testUpperSpeechHasHeadroomAndStillReachesTheLastBar() {
        for rate in [8000.0, 16000, 44100, 48000] {
            let upper = tone(3760, rate: rate).bandPower
            let treble = tone(3950, rate: rate).bandPower
            XCTAssertEqual(upper[21], upper.max())
            XCTAssertEqual(treble[22], treble.max())
        }
        let motion = HChatMotion()
        var power = VoicePowers.zero
        power[22] = pow(10.0, -3.4)
        for _ in 0..<4 { motion.read(power) }
        XCTAssertEqual(motion.current[22], 0.92, accuracy: 0.01)
        XCTAssertEqual(motion.current[21], 0)
    }

    func testSpeakingRangeFillsHeaderWithoutLiftingSilence() {
        for (hz, amplitude, index) in [(160.0, 0.070, 1), (1390, 0.045, 13), (3950, 0.037, 22), (7000, 0.037, 22)] {
            let motion = HChatMotion()
            var meter = InputAudioLevelAccumulator(sampleRate: 48_000)
            for n in 0..<2400 {
                meter.add(Float(amplitude * sin(2 * .pi * hz * Double(n) / 48_000)), capturedAt: 1)
            }
            let reading = meter.take(capturedAt: 1)
            for _ in 0..<2 { motion.read(reading.bandPower) }
            XCTAssertEqual(reading.rmsAmplitude, amplitude / sqrt(2), accuracy: 0.0001)
            XCTAssertGreaterThan(HChatFrame(bands: motion.current).height(5, position: CGFloat(index) / 22), 92)
            XCTAssertEqual(motion.current[index == 1 ? 22 : 1], 0)
            motion.rest()
            motion.read(VoicePowers(repeating: 0.000001))
            XCTAssertEqual(motion.current, .zero)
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
        let box = CGRect(x: 3, y: 5, width: 16, height: 320)
        let outline = HChatPillar().path(in: box)
        // Sample both shoulders over tens of points. Short round tabs and
        // straight-sided triangles each miss part of this profile. — GPT-6.3 Astra
        func breadth(at fraction: CGFloat) -> CGFloat {
            let y = box.minY + fraction * box.height
            return CGFloat((0..<160).prefix {
                outline.contains(CGPoint(x: box.minX + CGFloat($0) / 10 + 0.05, y: y))
            }.count) / 10
        }
        XCTAssertLessThan(breadth(at: 0.01), 1.4)
        XCTAssertLessThan(breadth(at: 0.99), 1)
        XCTAssertTrue((7...11).contains(breadth(at: 0.1)))
        XCTAssertGreaterThan(breadth(at: 0.36), 15.8)
        XCTAssertGreaterThan(breadth(at: 0.6), 13)
        XCTAssertTrue((4...8).contains(breadth(at: 0.9)))
    }

    func testScrollParallaxClampsBounceAndWrapsWithoutAccumulatingTravel() {
        func phase(_ y: CGFloat, height: CGFloat = 3600, enabled: Bool = true) -> CGFloat {
            VoiceMargin.Scroll.distance(for: ScrollGeometry(contentOffset: CGPoint(x: 0, y: y),
                contentSize: CGSize(width: 480, height: height),
                contentInsets: EdgeInsets(top: 12, leading: 0, bottom: 8, trailing: 0),
                containerSize: CGSize(width: 480, height: 620)), enabled: enabled)
        }
        XCTAssertEqual(phase(-42), 0)
        XCTAssertEqual(phase(-12), 0)
        XCTAssertEqual(phase(188), 200, accuracy: 0.01)
        XCTAssertEqual(phase(188, enabled: false), 0)
        XCTAssertEqual(phase(188, height: 300), 0)
        XCTAssertEqual(phase(3100), 3000, accuracy: 0.01)
        XCTAssertEqual(phase(2988), phase(3100))
    }

    // Measure the actual blue tips, not just a scroll callback. A grouped form
    // can contain a second scroll view for the transcript. — GPT-6.3 Astra
    func testOnlyOuterFormScrollMovesBothPaintedMargins() async throws {
        _ = NSApplication.shared
        let workspace = NSWorkspace.shared
        try XCTSkipIf(workspace.accessibilityDisplayShouldIncreaseContrast ||
                      workspace.accessibilityDisplayShouldReduceMotion, "Decorative motion is disabled")
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 620),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: Form {
            ScrollView { Color.clear.frame(height: 450) }.frame(height: 100)
            ForEach(0..<18) { _ in Color.clear.frame(height: 192) }
        }.hchatForm().environment(\.colorScheme, .light))
        window.contentView = view
        func settle() async throws {
            for _ in 0..<6 {
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(12))
            }
        }
        func boxes(_ node: NSView) -> [NSScrollView] {
            [node as? NSScrollView].compactMap { $0 } + node.subviews.flatMap(boxes)
        }
        func tips() throws -> [Int] {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return try [(3, 360), (476, 530)].map { x, end in
                try XCTUnwrap((0..<end).last { y in
                    guard let color = bitmap.colorAt(x: bitmap.pixelsWide * x / 480,
                        y: bitmap.pixelsHigh * y / 620)?.usingColorSpace(.sRGB) else { return false }
                    return color.blueComponent - color.redComponent > 0.32
                })
            }
        }
        func move(_ box: NSScrollView, to y: CGFloat) async throws {
            box.contentView.scroll(to: CGPoint(x: 0, y: y))
            box.reflectScrolledClipView(box.contentView)
            try await settle()
            XCTAssertEqual(box.documentVisibleRect.minY, y, accuracy: 1)
        }
        try await settle()
        let scrolls = boxes(view)
        let outer = try XCTUnwrap(scrolls.first { $0.bounds.height > 550 })
        let inner = try XCTUnwrap(scrolls.first { $0.bounds.height < 150 })
        let start = try tips()
        try await move(inner, to: 100)
        XCTAssertEqual(try tips(), start)
        for distance: CGFloat in [100, 200, 100, 0] {
            try await move(outer, to: distance)
            let after = try tips()
            for (idx, rate) in [0.46, 0.52].enumerated() {
                XCTAssertEqual(CGFloat(start[idx] - after[idx]), distance * rate, accuracy: 2)
            }
        }
        XCTAssertFalse(window.isVisible)
    }

    // Use each blade's real animation extrema, even if those extrema would
    // never coincide. Check its neighbour on either side of the repeat seam.
    func testBlueQueueKeepsBreathingRoomAtEveryScrollPhase() throws {
        for right in [false, true] {
            let stream = right ? VoiceMargin.right : VoiceMargin.left
            let host = RisingMargin.Host(stream: stream, trailing: right)
            let far = stream.pieces[0], near = stream.pieces[1]
            let bounds = try zip(stream.pieces, host.lanes).map { piece, lane -> ClosedRange<CGFloat> in
                XCTAssertNil(lane.animation(forKey: "rise"))
                let blade = try XCTUnwrap(lane.sublayers?.first)
                func peak(_ key: String) throws -> CGFloat {
                    let animation = try XCTUnwrap(blade.animation(forKey: key) as? CAKeyframeAnimation)
                    let values = try XCTUnwrap(animation.values as? [NSNumber])
                    return CGFloat(try XCTUnwrap(values.map { abs($0.doubleValue) }.max()))
                }
                let cursor = HallDepth.parallax(.zero, size: CGSize(width: 480, height: 640))
                let motion = try peak("surge") + abs(piece.travel) + abs(cursor.height * piece.sway)
                let swell = try (peak("swell") - 1) * piece.height
                let top = piece.y - swell * blade.anchorPoint.y - motion
                let bottom = piece.y + piece.height + swell * (1 - blade.anchorPoint.y) + motion
                XCTAssertLessThan(bottom, VoiceMargin.period)
                return top...bottom
            }
            var minimum = VoiceMargin.period
            for i in 0...4096 {
                let distance = VoiceMargin.period * CGFloat(i) / (4096 * stream.depth)
                let lead = stream.shift(distance, for: near) - stream.shift(distance, for: far)
                minimum = min(minimum, bounds[0].lowerBound - bounds[1].upperBound + lead,
                              VoiceMargin.period + bounds[1].lowerBound - bounds[0].upperBound - lead)
            }
            print("HCHAT_QUEUE", right ? "right" : "left", "minimum_gap", minimum)
            XCTAssertGreaterThan(minimum, 40)
        }
    }

    func testDepthAndRiseKeepTheSameOutlineWithoutRebuildingOnScroll() throws {
        for right in [false, true] {
            let stream = right ? VoiceMargin.right : VoiceMargin.left
            let pieces = stream.pieces
            let host = RisingMargin.Host(stream: stream, trailing: right)
            host.frame = NSRect(x: 0, y: 0, width: 24, height: 759)
            host.layout()
            func move(_ distance: CGFloat, active: Bool = true) {
                host.update(RisingMargin(stream: stream, distance: distance, trailing: right,
                                        active: active, signal: HChatFrame(), pointer: .zero, dark: false))
            }
            move(0)
            XCTAssertNil(host.hitTest(.zero))
            XCTAssertEqual(host.lanes.count, 2)
            let lanes = host.lanes
            let rise = try XCTUnwrap(host.flow.animation(forKey: "rise") as? CABasicAnimation)
            XCTAssertTrue(rise.isAdditive && rise.repeatCount.isInfinite)
            XCTAssertEqual(VoiceMargin.period / rise.duration, stream.rise, accuracy: 0.001)
            XCTAssertLessThan(stream.shift(200, for: pieces[0]), stream.shift(200, for: pieces[1]))
            move(200)
            for (lane, piece) in zip(lanes, pieces) {
                XCTAssertEqual(lane.position.y, -stream.shift(200, for: piece), accuracy: 0.0001)
                XCTAssertEqual(lane.instanceCount, 3)
                XCTAssertEqual(try XCTUnwrap(rise.toValue as? CGFloat), -lane.instanceTransform.m42)
                let blade = try XCTUnwrap(lane.sublayers?.first as? CAGradientLayer)
                let path = try XCTUnwrap((blade.mask as? CAShapeLayer)?.path)
                XCTAssertEqual(path, HChatPillar().path(in: blade.bounds).cgPath)
                XCTAssertEqual(blade.anchorPoint, CGPoint(x: 0, y: 0.36))
                XCTAssertEqual(blade.colors?.count, 3)
                let scale = try XCTUnwrap(blade.animation(forKey: "swell") as? CAKeyframeAnimation)
                let sizes = try XCTUnwrap(scale.values as? [NSNumber]).map(\.doubleValue)
                XCTAssertEqual(sizes[0], sizes.last!, accuracy: 0.00001)
                XCTAssertLessThan(sizes.min()!, 0.92)
                XCTAssertGreaterThan(sizes.max()!, 1.10)
                XCTAssertLessThan(sizes.max()! * piece.width * 1.07, VoiceMargin.breadth)
                let bob = try XCTUnwrap(blade.animation(forKey: "surge") as? CAKeyframeAnimation)
                let positions = try XCTUnwrap(bob.values as? [NSNumber]).map(\.doubleValue)
                let drift = stream.rise * bob.duration / Double(positions.count - 1)
                XCTAssertTrue(zip(positions, positions.dropFirst()).allSatisfy { $1 - $0 < drift })
                XCTAssertEqual(positions.first!, positions.last!, accuracy: 0.00001)
                XCTAssertNotNil(blade.sublayers?.first?.animation(forKey: "stream"))
                move(VoiceMargin.period / stream.depth + 200)
                XCTAssertEqual(lane.position.y, -stream.shift(200, for: piece), accuracy: 0.0001)
                XCTAssertTrue(lane.sublayers?.first === blade)
                move(200)
            }
            move(0, active: false)
            XCTAssertEqual(host.flow.speed, 0)
            XCTAssertTrue(host.lanes.allSatisfy { $0.position.y == 0 })
            move(0)
            XCTAssertEqual(host.flow.speed, 1)
            XCTAssertEqual(host.lanes, lanes)
        }
    }

    func testDownwardGleamSharesTheBladeAndRepeatsThroughScrollWrap() throws {
        let host = MarginGleam.Host()
        let blade = CGRect(x: 0, y: 24, width: 14, height: 302)
        let rects = [blade, blade.offsetBy(dx: 0, dy: 450), blade.offsetBy(dx: 0, dy: VoiceMargin.period)]
        host.update(rects, trailing: false)
        let layers = try XCTUnwrap(host.layer?.sublayers)
        XCTAssertEqual(layers.count, 3)
        XCTAssertNil(host.hitTest(.init(x: 3, y: 56)))
        let waves = try layers.map { part -> CAKeyframeAnimation in
            let mask = try XCTUnwrap(part.mask as? CAShapeLayer)
            XCTAssertEqual(mask.path, HChatPillar().path(in: part.bounds).cgPath)
            let band = try XCTUnwrap(part.sublayers?.first as? CAGradientLayer)
            XCTAssertEqual(band.animationKeys(), ["stream"])
            let wave = try XCTUnwrap(band.animation(forKey: "stream") as? CAKeyframeAnimation)
            XCTAssertEqual(wave.keyPath, "transform.translation.y")
            XCTAssertGreaterThan(wave.duration, 8)
            XCTAssertTrue(wave.repeatCount.isInfinite)
            let points = try XCTUnwrap(wave.values as? [NSNumber]).map { CGFloat($0.doubleValue) }
            XCTAssertEqual(points.sorted(), points)
            XCTAssertGreaterThan(try XCTUnwrap(points.last), blade.height * 2)
            return wave
        }
        XCTAssertEqual(waves[0].timeOffset, waves[2].timeOffset)
        XCTAssertNotEqual(waves[0].timeOffset, waves[1].timeOffset)
        host.update([blade.offsetBy(dx: 0, dy: 3)], trailing: false)
        XCTAssertTrue(host.layer?.sublayers?.first === layers[0])
        XCTAssertEqual(host.layer?.sublayers?.count, 1)
    }

    func testReplyUsesTwoSharedStreamsOutsideTheControls() async throws {
        _ = NSApplication.shared
        let panel = NotificationReplyCoordinator.Presentation(event: UUID(), phase: .waiting, reason: "",
            spokenText: "The export is ready.", replyText: "", replyAccepted: false, media: .none)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 440, height: 176),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for dark in [false, true] {
            let view = NSHostingView(rootView: NotificationReplyHUDContent(presentation: panel)
                .padding(12).frame(width: 440, height: 176).hchatPanel().environment(\.colorScheme, dark ? .dark : .light))
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(125))
            func streams(_ node: NSView) -> [MarginGleam.Host] {
                if let stream = node as? MarginGleam.Host { return [stream] }
                return node.subviews.flatMap { streams($0) }
            }
            let reduced = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ||
                          NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            XCTAssertEqual(streams(view).count, reduced ? 0 : 2)
            for stream in streams(view) {
                XCTAssertNil(stream.hitTest(.zero))
                XCTAssertLessThanOrEqual(stream.bounds.width, 6)
                XCTAssertNotNil(stream.layer?.sublayers?.first?.sublayers?.first?.animation(forKey: "stream"))
            }
            XCTAssertFalse(window.isVisible)
            let env = ProcessInfo.processInfo.environment
            if let dir = env["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"], let root = env["HCHAT_CONTROL_FIXTURE_HOME"],
               root == env["CFFIXED_USER_HOME"], FileManager.default.fileExists(atPath: root + "/control-fixture-owner") {
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to:
                    URL(fileURLWithPath: dir).appendingPathComponent(dark ? "panel-night.png" : "panel-day.png"))
            }
        }
    }

    func testWaveformOnlyDeliversOneBoundedFallingBurst() throws {
        XCTAssertTrue(BubbleBurst.contour(0).contains(.zero))
        let split = BubbleBurst.contour(1)
        XCTAssertTrue(split.contains(CGPoint(x: -0.7, y: 0)))
        XCTAssertTrue(split.contains(CGPoint(x: 1.68, y: 0)))
        XCTAssertFalse(split.contains(CGPoint(x: 0.75, y: 0)))
        for width: CGFloat in [380, 565, 930] {
            let host = BubbleBurst.Host(frame: NSRect(x: 0, y: 0, width: width, height: 580))
            XCTAssertNil(host.hitTest(.zero))
            XCTAssertTrue(host.layer?.sublayers?.isEmpty ?? true)
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
            let drops = try XCTUnwrap(host.layer?.sublayers)
            XCTAssertEqual(drops.count, 6)
            for item in drops {
                let fall = try XCTUnwrap(item.animation(forKey: "descend") as? CAKeyframeAnimation)
                let points = try XCTUnwrap(fall.values as? [NSValue]).map(\.pointValue)
                XCTAssertLessThan(points.first!.y, 0)
                XCTAssertGreaterThan(points.last!.y, host.bounds.height)
                XCTAssertEqual(points.map(\.y), points.map(\.y).sorted())
                XCTAssertTrue(points.allSatisfy { abs($0.x - width / 2) < width * 0.16 })
                XCTAssertNotNil(item.mask?.animation(forKey: "divide"))
                XCTAssertEqual(fall.repeatCount, 0)
                XCTAssertTrue(fall.isRemovedOnCompletion)
                XCTAssertLessThan(fall.duration, BubbleBurst.duration)
            }
            host.still = true
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.layer?.sublayers?.count, 3)
            for item in host.layer?.sublayers ?? [] {
                XCTAssertNil(item.animationKeys())
                XCTAssertNil(item.mask?.animationKeys())
            }
        }
    }

    func testBackgroundMotionHasOneCompositorAnimationPerSquare() throws {
        _ = NSApplication.shared
        let host = HallDepth.Host(frame: CGRect(x: 0, y: 0, width: 480, height: 640))
        let blue = NSColor.blue.cgColor
        host.update(color: blue, offset: .zero, drift: false)
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        let squares = try XCTUnwrap(host.layer?.sublayers)
        XCTAssertEqual(squares.count, 12)
        XCTAssertNil(host.hitTest(CGPoint(x: 4, y: 90)))
        for square in squares { XCTAssertNil(square.animation(forKey: "drift")) }
        let anchor = try XCTUnwrap(squares.first).position
        host.update(color: blue, offset: .zero, drift: true)
        let next = CGSize(width: 1, height: -1)
        host.update(color: NSColor.orange.cgColor, offset: next, drift: true)
        for square in squares {
            let animation = try XCTUnwrap(square.animation(forKey: "drift") as? CAAnimationGroup)
            XCTAssertEqual(square.animationKeys(), ["drift"])
            XCTAssertEqual(animation.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath },
                           ["transform.translation.y", "opacity"])
            XCTAssertTrue(animation.autoreverses)
            XCTAssertTrue(animation.repeatCount.isInfinite)
            XCTAssertEqual(square.backgroundColor, NSColor.orange.cgColor)
        }
        XCTAssertGreaterThan(squares[0].position.x, anchor.x)
        XCTAssertLessThan(squares[0].position.y, anchor.y)
        host.update(color: blue, offset: .zero, drift: false)
        XCTAssertEqual(squares[0].position, anchor)
        for square in squares { XCTAssertNil(square.animation(forKey: "drift")) }
    }

    // Optional native preview. Synthetic tones drive the actual capture-level
    // accumulator and the same event stream as the installed views. — GPT-6.3 Astra
    func testMovingArtworkWithoutOpeningAWindow() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"],
              let root = env["HCHAT_CONTROL_FIXTURE_HOME"], root == env["CFFIXED_USER_HOME"],
              FileManager.default.fileExists(atPath: root + "/control-fixture-owner") else { return }
        _ = NSApplication.shared
        try await captureArtwork(directory: dir, dark: false)
        try await captureArtwork(directory: dir, dark: true)
    }

    private func captureArtwork(directory dir: String, dark: Bool) async throws {
        let motion = HChatMotion()
        let meter = AudioMeter()
        meter.artworkLevel = motion.read
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 390),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: Group {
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
            }.hchatForm().modifier(HChatHeaderBar(title: "Hello Chat", settings: { XCTFail() }))
        }.environment(\.hchatMotion, motion).environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.appearsActive, true))
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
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
            let destination = URL(fileURLWithPath: dir).appendingPathComponent(String(format: dark ? "night-%02d.png" : "motion-%02d.png", i))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: destination)
        }
    }
}
