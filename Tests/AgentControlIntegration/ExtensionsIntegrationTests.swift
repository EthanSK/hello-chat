import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class ExtensionsIntegrationTests: XCTestCase {
    private func room(_ name: String, protected: Bool = false, available: Bool = true) -> MicLightRoom {
        .init(id: UUID(), name: name, protected: protected, available: available)
    }
    private func fixture() throws -> GateModel {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["HCHAT_CONTROL_FIXTURE_HOME"], env["CFFIXED_USER_HOME"] == home,
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Requires isolated profile") }
        _ = NSApplication.shared
        return GateModel(enableSpotifyControl: false, speechModels: SpeechModelLibrary(preview: [.nemotron560: .init(availability: .bundled)]))
    }

    // Ethan: “keep the same scroll position”. Checking only the scroll bar missed
    // a whole panel disappearing *above* the clicked header. — GPT-6.3 Astra
    func testKeepPlaceWhenOpeningAnotherExtension() async throws {
        let model = try fixture()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "extensionsExpanded")
        defer { defaults.set(previous, forKey: "extensionsExpanded") }
        defaults.set(true, forKey: "extensionsExpanded")
        let window = NSPanel(contentRect: NSRect(x: -20000, y: -20000, width: 474, height: 600),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: Form {
            Section { Color.clear.frame(height: 650) }
            HomeExtensions(model: model, settings: { XCTFail("Unexpected settings action") })
        }.hchatForm())
        window.contentView = view
        window.orderBack(nil)
        func descendants<T>(_ v: NSView, _: T.Type) -> [T] {
            [v as? T].compactMap { $0 } + v.subviews.flatMap { descendants($0, T.self) }
        }
        func settle() async throws {
            for _ in 0..<8 {
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(16))
            }
        }
        try await settle()
        let box = try XCTUnwrap(descendants(view, NSScrollView.self).first)
        let doc = try XCTUnwrap(box.documentView)
        func bottom() async throws {
            box.contentView.scroll(to: CGPoint(x: 0, y: doc.bounds.height - box.contentView.bounds.height))
            box.reflectScrolledClipView(box.contentView)
            try await settle()
        }
        func switchFrames() -> [NSRect] {
            descendants(doc, NSSwitch.self).map { $0.convert($0.bounds, to: view) }.sorted { $0.midY < $1.midY }
        }
        // Deliver clicks only to this offscreen panel, beside the actual row
        // switches. Never use the system cursor or actuate a switch.
        func gear(beside frame: NSRect) async throws {
            let point = view.convert(NSPoint(x: frame.maxX + 26, y: frame.midY), to: nil)
            guard window.contentLayoutRect.contains(point) else { return XCTFail("Gear outside window") }
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await settle()
        }
        try await bottom()
        let closed = switchFrames()
        let original = doc.frame.height
        // Mic Light and Music lights precede the integration groups. Replies follows.
        let groups = HomeIntegration.allCases
        let bridge = 2 + (try XCTUnwrap(groups.firstIndex(of: .video)))
        guard closed.count == HomeIntegration.allCases.count + 3 else { return XCTFail("Unexpected extension rows") }
        try await gear(beside: closed[bridge])
        let taller = doc.frame.height
        XCTAssertGreaterThan(taller, original)
        let bridgeOpen = switchFrames()
        guard bridgeOpen.count == closed.count + HomeIntegration.video.commands.count else { return XCTFail("Bridge didn't open") }
        XCTAssertEqual(bridgeOpen[bridge].midY, closed[bridge].midY, accuracy: 1)
        try await bottom()
        let voice = 2 + (try XCTUnwrap(groups.firstIndex(of: .codex))) + HomeIntegration.video.commands.count
        let rows = switchFrames()
        guard rows.indices.contains(voice) else { return XCTFail("Missing Voice row") }
        let header = rows[voice]
        let scrollY = box.contentView.bounds.minY
        try await gear(beside: header)
        XCTAssertEqual(box.contentView.bounds.minY, scrollY, accuracy: 1)
        let both = switchFrames()
        guard both.count == bridgeOpen.count + HomeIntegration.codex.commands.count else {
            return XCTFail("Opening Voice removed rows above it")
        }
        XCTAssertEqual(both[voice].midY, header.midY, accuracy: 1)
        try await gear(beside: header)
        XCTAssertEqual(doc.frame.height, taller, accuracy: 1)
        XCTAssertEqual(box.contentView.bounds.minY, scrollY, accuracy: 1)
        let remaining = switchFrames()
        guard remaining.count == bridgeOpen.count else { return XCTFail("Closing Voice affected another panel") }
        XCTAssertEqual(remaining[voice].midY, header.midY, accuracy: 1)
        try await gear(beside: remaining[bridge])
        XCTAssertEqual(doc.frame.height, original, accuracy: 1)
        XCTAssertEqual(box.contentView.bounds.maxY, original, accuracy: 1)
        await model.notificationReplies.shutdown()
    }

    func testNamesFromHueHandleDuplicatesProtectedRoomsAndSavedPhrases() async throws {
        let a = room("Front room"), b = room("Study"), c = room("Front-Room")
        let list = MicLightAction.commands([a,b,c,room("Hall", protected: true)], reserved: [])
        XCTAssertEqual(list.filter { if case .room = $0.target { true } else { false } }.map(\.target), [.room(b.id)])
        XCTAssertFalse(MicLightAction.commands([b], reserved: [PhraseList.key("set mic light study")]).contains { $0.target == .room(b.id) })
        XCTAssertTrue(list.contains { $0.target == .all })
        XCTAssertTrue(list.contains { $0.target == .off })
        let missing = try fixture()
        XCTAssertNil(MicLightHelper.installed())
        XCTAssertTrue(missing.micLight.actions.isEmpty)
        XCTAssertNil(missing.meter.micLightLevel)
        XCTAssertFalse(missing.phrasePatterns.contains { $0.ownerKey == MicLightAction.key })
        await missing.notificationReplies.shutdown()
    }
    func testAgentFlowRestoresOnlyEnabledCommandsAndLeavesOtherChoicesAlone() async throws {
        let model = try fixture()
        let prefs = UserDefaults.standard
        let saved = prefs.object(forKey: CommandAvailability.preferenceKey)
        defer { prefs.set(saved, forKey: CommandAvailability.preferenceKey) }
        let start = try XCTUnwrap(HomeCommand.containing(.agentFlowPhrase))
        let stop = try XCTUnwrap(HomeCommand.containing(.stopAgentFlowPhrase))
        model.setCommandEnabled(true, command: start)
        model.setCommandEnabled(false, command: stop)
        let initial = model.commandAvailability
        model.setIntegration(.agentFlow, enabled: false)
        XCTAssertFalse(model.commandAvailability.isEnabled(start))
        XCTAssertFalse(model.commandAvailability.isEnabled(stop))
        model.setIntegration(.agentFlow, enabled: true)
        XCTAssertEqual(initial, model.commandAvailability)
        XCTAssertEqual(CommandAvailability.load(), initial)
        let ids = HomeIntegration.allCases.flatMap { $0.commands.map(\.id) }
        XCTAssertEqual(ids.count, Set(ids).count)
        XCTAssertTrue(HomeIntegration.allCases.allSatisfy { !$0.commands.isEmpty })
        await model.notificationReplies.shutdown()
    }

    func testSingleLocalChildOnlyReceivesLevelAndRefusesStaleStop() async throws {
        let model = try fixture()
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(UUID().uuidString)
        let script = base.appendingPathComponent("test.sh")
        let helper = MicLightHelper(script: script, node: URL(fileURLWithPath: "/bin/sh"), home: base)
        try FileManager.default.createDirectory(at: helper.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // Inert controller under a disposable home. No bridge, microphone or keychain.
        let id = UUID()
        let code = #"""
        set -eu
        cd "$HOME/Library/Application Support/HueMicTrial"
        case "$1" in
          --hchat-rooms) echo '{"version":1,"rooms":[{"id":"\#(id)","name":"A room","available":true,"protected":false}]}' ;;
          --hchat-meter)
            trap 'rm -f active.json ready-445' EXIT
            read -r db
            printf '%s' "$db" > db
            printf '{"pid":%s,"start":445,"runner":"%s","continuous":true,"roomID":"%s"}' "$$" "$0" "$MIC_LIGHT_ROOM" > active.json
            touch ready-445
            i=0
            while [ ! -f stop ]; do i=$((i+1)); [ "$i" -lt 120 ] || exit 2; sleep 0.05; done ;;
          --hchat-stop)
            [ "$MIC_LIGHT_START" = 445 ]
            touch stop
            i=0
            while [ -f active.json ]; do i=$((i+1)); [ "$i" -lt 100 ] || exit 2; sleep 0.05; done
            echo MIC_LIGHT_RESTORED ;;
          *) exit 3 ;;
        esac
        """#
        try code.write(to: script, atomically: true, encoding: .utf8)
        let rooms = try await helper.discover()
        XCTAssertEqual(rooms.first?.id, id)
        // A standalone Spotify session may coexist with read-only Hue discovery.
        let marker = helper.directory.appendingPathComponent("active.json")
        let external = MicLightSession(pid: getpid(), start: 443, runner: LumaBeatBridge.identifier, continuous: true)
        let lease = try JSONEncoder().encode(external)
        try lease.write(to: marker)
        let listed = try await helper.discover()
        XCTAssertEqual(listed, rooms)
        do { _ = try helper.session(); XCTFail("Must never adopt another light controller") }
        catch MicLightHelper.Failure.occupied { }
        do { try await helper.restore(external); XCTFail("Must never stop the music lights") }
        catch MicLightHelper.Failure.occupied { }
        XCTAssertEqual(try Data(contentsOf: marker), lease)
        try FileManager.default.removeItem(at: marker)
        let meter = model.meter
        func tick() {
            let now = ProcessInfo.processInfo.systemUptime
            meter.show(.init(rmsAmplitude: 0.1, peakAmplitude: 0.4, capturedAt: now), now: now)
        }
        tick()
        let feed = Task { @MainActor in
            for _ in 0..<65 {
                try await Task.sleep(for: .milliseconds(20))
                tick()
            }
        }
        defer { feed.cancel(); meter.micLightLevel = nil }
        let (child, session) = try await helper.begin(.room(id), meter: meter)
        XCTAssertTrue(child.isRunning)
        XCTAssertEqual(session.target, .room(id))
        XCTAssertEqual(try String(contentsOf: helper.directory.appendingPathComponent("db"), encoding: .utf8), "-20")
        do {
            _ = try await helper.begin(.all, meter: meter)
            XCTFail("Must never start a second run")
        } catch MicLightHelper.Failure.unavailable { }
        do {
            try await helper.restore(.init(pid: session.pid, start: 444, runner: script.path, continuous: true))
            XCTFail("Wrong owner must not stop a run")
        } catch MicLightHelper.Failure.changed { }
        XCTAssertTrue(child.isRunning)
        try await helper.restore(session)
        XCTAssertNil(try helper.session())
        await model.notificationReplies.shutdown()
    }

    private final class Lights {
        var state: [String:Any] = ["ok":true, "version":1, "room":"all", "status":"Waiting for audio", "mic":false,
            "music":false, "replies":false, "active":false, "callActive":false, "musicActive":false, "source":"idle",
            "speaking":false, "leadMs":120, "available":true]
        var requests = [[String:Any]]()
        var writes: [[String:Any]] { requests.filter { $0["op"] as? String == "set" } }
        var error: LumaBeatBridge.Failure?
        var override = false
        func reply(_ bytes: Data, _ deadline: Double) async throws -> Data {
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String:Any])
            requests.append(request)
            await Task.yield()
            if request["op"] as? String == "set" {
                if let error { throw error }
                for (key, value) in request where key != "op" { state[key] = value }
                state["active"] = ["mic","music","replies"].contains { state[$0] as? Bool == true }
            } else if override { state["mic"] = false }
            var response = state
            if request["op"] as? String != "rooms" { response.removeValue(forKey: "rooms") }
            return try JSONSerialization.data(withJSONObject: response)
        }
    }

    func testSpokenLightSwitchesOwnOneSourceIncludingWhenMicIsOff() async throws {
        let app = Lights(), light = MicLight()
        let bridge = LumaBeatBridge(exchange: app.reply)
        light.bind(bridge)
        XCTAssertEqual(Set(light.actions.map(\.words)).count, 24)
        let paused = ["mic":true, "music":true, "replies":false]
        app.state["paused"] = true
        app.state["resumeSources"] = paused
        let off = await light.apply(.source(.music, false))
        XCTAssertTrue(off)
        XCTAssertTrue(app.writes.isEmpty)
        XCTAssertEqual(app.state["resumeSources"] as? [String:Bool], paused)
        app.state["paused"] = false
        for (phrase, field) in [("Mod Mic Spotify", "music"), ("Mic Light mic", "mic"), ("Mod Mic speaker", "replies")] {
            for _ in 0..<2 {
                let item = try XCTUnwrap(light.actions.first { $0.words == phrase + " on" })
                XCTAssertNotNil(light.owner(for: item.target))
                let changed = await light.apply(item.target)
                XCTAssertTrue(changed)
                XCTAssertEqual(app.writes.last?[field] as? Bool, true)
                XCTAssertEqual(app.writes.last?.count, 2)
            }
        }
        XCTAssertEqual(app.writes.count, 3)
        let stop = await light.apply(.source(.mic, false))
        XCTAssertTrue(stop)
        XCTAssertEqual(bridge.report?.mic, false)
        XCTAssertEqual(bridge.report?.music, true)
        XCTAssertEqual(bridge.report?.replies, true)
        app.state["available"] = false
        let refused = await light.apply(.source(.music, false))
        XCTAssertFalse(refused)
        XCTAssertEqual(app.writes.count, 4)
        XCTAssertEqual(app.state["music"] as? Bool, true)
    }

    func testInterruptedLightsKeepTheirReasonWithoutTurningAnythingOn() async throws {
        let app = Lights(), light = MicLight()
        let bridge = LumaBeatBridge(exchange: app.reply)
        light.bind(bridge)
        // A real interruption leaves every switch off. Only previously active
        // effects paused. A deliberate Stop can retain that same list.
        let reason = "Paused. Lost the Hue connection."
        app.state["status"] = reason
        app.state["source"] = "off"
        app.state["paused"] = true
        app.state["resumeSources"] = ["mic": true, "replies": true, "music": false]
        await bridge.send("status")
        XCTAssertFalse(light.enabled)
        XCTAssertEqual(light.status, reason)
        XCTAssertEqual(bridge.explanation("replies"), reason)
        XCTAssertEqual(bridge.explanation("music"), "Off")
        app.state["resumeSources"] = ["mic": false, "replies": false, "music": true]
        await bridge.send("status")
        XCTAssertEqual(bridge.explanation("music"), reason)
        XCTAssertEqual(light.status, "Off")
        app.state["paused"] = false
        app.state["status"] = "Off"
        await bridge.send("status")
        XCTAssertEqual(bridge.explanation("music"), "Off")
        app.state.removeValue(forKey: "paused")
        app.state.removeValue(forKey: "resumeSources")
        await bridge.send("status")
        XCTAssertEqual(light.status, "Off")
        XCTAssertEqual(bridge.explanation("music"), "Off")
        XCTAssertTrue(app.writes.isEmpty)
        XCTAssertNil(light.active)
    }

    func testSharedLightSwitchesInEitherOrderShowProgressThenFollowTheApp() async throws {
        for order in [["music","mic"], ["mic","music"]] {
            let app = Lights(), light = MicLight()
            let bridge = LumaBeatBridge(exchange: app.reply)
            light.bind(bridge)
            await bridge.send("status")
            let first = try XCTUnwrap(bridge.change(order[0], to:true))
            let second = try XCTUnwrap(bridge.change(order[1], to:true))
            XCTAssertTrue(bridge.loading("mic") && bridge.loading("music"))
            XCTAssertEqual(bridge.explanation("music"),"Turning on…")
            XCTAssertNil(bridge.change("music", to:true))
            await first.value
            await second.value
            XCTAssertTrue(light.enabled && light.shared)
            XCTAssertNil(light.active)
            XCTAssertEqual(bridge.report?.music,true)
            XCTAssertTrue(bridge.pending.isEmpty && bridge.errors.isEmpty)
            XCTAssertEqual(app.writes.map { $0.keys.filter { $0 != "op" }.first! }, order)
            XCTAssertEqual(app.requests.compactMap { $0["op"] as? String }, ["status","set","status","set","status"])
            XCTAssertTrue(app.writes.allSatisfy { $0.count == 2 })
            app.state["musicStatus"] = "waiting"
            app.state["voiceSource"] = "mic"
            await bridge.send("status")
            XCTAssertEqual(bridge.explanation("music"),"Waiting for audio")
            XCTAssertEqual(bridge.explanation("mic"),"Following your mic")
            app.state["musicStatus"] = "held"
            app.state["held"] = true
            await bridge.send("status")
            XCTAssertTrue(bridge.explanation("music").contains("paused"))
            let stopped = await light.apply(.off, requireMic:true)
            XCTAssertTrue(stopped)
            XCTAssertEqual(bridge.report?.music,true)
            XCTAssertFalse(light.enabled)
            XCTAssertEqual(app.writes.last?["mic"] as? Bool,false)
            XCTAssertEqual(app.writes.last?.count,2)
        }
    }

    func testSharedLightRoomAndExternalStopNeverReactivateOrTakeOver() async throws {
        let app = Lights(), light = MicLight()
        let bridge = LumaBeatBridge(exchange: app.reply)
        let good = room("Study"), denied = room("Hall", protected:true)
        app.state["rooms"] = try HControlField.json([good,denied])
        app.state["mic"] = true
        app.state["active"] = true
        light.bind(bridge)
        await light.checkCompanion()
        XCTAssertTrue(light.actions.contains { $0.target == .room(good.id) })
        XCTAssertFalse(light.actions.contains { $0.target == .room(denied.id) })
        let rejected = await light.apply(.room(denied.id), requireMic:true)
        XCTAssertFalse(rejected)
        XCTAssertTrue(app.writes.isEmpty)
        let changed = await light.apply(.room(good.id), requireMic:true)
        XCTAssertTrue(changed)
        XCTAssertEqual(light.selected,.room(good.id))
        XCTAssertEqual(app.writes.count,1)
        XCTAssertEqual(app.writes.first?.count,2)
        XCTAssertNil(app.writes.first?["mic"])
        app.override = true
        let stale = await light.apply(.all, requireMic:true)
        XCTAssertFalse(stale)
        XCTAssertEqual(app.writes.count,1)
        // Stopping the mic removes its room commands. The running companion
        // still owns the explicit source switches, including “Mod Mic mic on”.
        XCTAssertNil(light.owner(for: .room(good.id)))
        XCTAssertNil(light.owner(for: .all))
        XCTAssertEqual(light.actions, MicLightAction.switches)
        XCTAssertNotNil(light.owner(for: .source(.mic, true)))
        await bridge.change("mic",to:true)?.value
        XCTAssertNotNil(bridge.errors["mic"])
        XCTAssertFalse(light.enabled)
        XCTAssertNil(light.active)
        XCTAssertEqual(app.writes.count,2)
    }

    func testLightTimeoutAndForeignWriterDoNotStartLocalMeterOrReplay() async throws {
        let app = Lights(), light = MicLight()
        let bridge = LumaBeatBridge(exchange: app.reply)
        light.bind(bridge)
        app.error = .timeout
        await bridge.change("music",to:true)?.value
        XCTAssertTrue(bridge.explanation("music").contains("too long"))
        XCTAssertEqual(app.writes.count,1)
        XCTAssertFalse(bridge.loading("music"))
        XCTAssertFalse(light.enabled)
        app.state["available"] = false
        app.state["status"] = "Another controller has the lights"
        await bridge.recheck()
        XCTAssertFalse(bridge.canEnable)
        XCTAssertEqual(bridge.explanation("music"),"Another controller has the lights")
        XCTAssertTrue(light.shared)
        XCTAssertNil(light.active)
        XCTAssertEqual(app.writes.count,1)
        app.state["musicStatus"] = "bogus"
        let bad = await bridge.send("status")
        XCTAssertEqual(bad.state,.unknown)
    }

    func testLumaBeatAbsentAndRefusedCommandsNeverActivateLights() async throws {
        XCTAssertEqual(LumaBeatBridge.location.path, "/Applications/Mic Light.app")
        XCTAssertEqual(LumaBeatBridge.identifier, "com.ethansk.LumaBeat")
        var calls = 0
        let client = LumaBeatBridge { _,_ in calls += 1; throw LumaBeatBridge.Failure.unavailable }
        let expired = await client.send("set", arguments: ["music":true], before: 0)
        XCTAssertEqual(expired.state,.invalid)
        let malformed = await client.send("set", arguments: ["room":"all the lights"])
        XCTAssertEqual(malformed.state,.invalid)
        let empty = await client.send("set")
        XCTAssertEqual(empty.state,.invalid)
        XCTAssertEqual(calls,0)
        let missing = await client.send("status")
        XCTAssertEqual(missing.state,.unavailable)
        XCTAssertFalse(client.canEnable)
        client.observe(call:"call")
        await Task.yield()
        XCTAssertEqual(calls,1)
    }

    func testLumaBeatMusicSwitchAndCallTransitionsAreIndependent() async throws {
        var issued = [[String:Any]]()
        var response: [String:Any] = ["ok":true,"version":1,"room":"all","status":"Waiting for music","mic":false,
            "music":true,"replies":true,"active":false,"callActive":false,"musicActive":false,"source":"idle",
            "speaking":false,"leadMs":120,"available":true]
        let client = LumaBeatBridge { bytes,_ in
            issued.append(try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String:Any]))
            return try JSONSerialization.data(withJSONObject: response)
        }
        client.observe(call:"never exported")
        let music = await client.send("set", arguments: ["music":true])
        XCTAssertEqual(music.state,.confirmed)
        XCTAssertEqual(issued.first?["music"] as? Bool,true)
        XCTAssertNil(issued.first?["mic"])
        XCTAssertNil(issued.first?["replies"])
        for _ in 0..<8 { await Task.yield() }
        client.observe(call:"never exported")
        client.observe(call:nil)
        for _ in 0..<8 { await Task.yield() }
        XCTAssertEqual(issued.compactMap { $0["active"] as? Bool },[true,false])
        XCTAssertTrue(issued.dropFirst().allSatisfy { Set($0.keys) == ["op","active"] })
        XCTAssertNil(client.report?.musicApps) // Earlier v1 companions still work.
        response.merge(["musicApps": ["com.spotify.client", "com.apple.Music"],
                        "musicApp": "com.apple.Music", "musicAppName": "Music",
                        "musicLamps": 8, "voiceLamps": 4, "voiceSource": "mic",
                        "mic": true, "source": "music", "musicActive": true, "active": true]) { _, new in new }
        let simultaneous = await client.send("status")
        XCTAssertEqual(simultaneous.state, .confirmed)
        let fields = try XCTUnwrap(simultaneous.result as? [String: Any])
        XCTAssertEqual(fields["musicApps"] as? [String], ["com.spotify.client", "com.apple.Music"])
        XCTAssertEqual(fields["musicApp"] as? String, "com.apple.Music")
        XCTAssertEqual(fields["musicAppName"] as? String, "Music")
        XCTAssertEqual(fields["voiceLamps"] as? Int, 4)
        XCTAssertEqual(fields["musicLamps"] as? Int, 8)
        XCTAssertEqual(fields["voiceSource"] as? String, "mic")
        XCTAssertEqual(fields["source"] as? String, "music")
        for (key, bad) in [("musicLamps", -1 as Any), ("voiceSource", "other"), ("musicApps", [23])] {
            let old = response.updateValue(bad, forKey: key)
            let malformed = await client.send("status")
            XCTAssertEqual(malformed.state, .unknown)
            response[key] = old
        }
        response["available"] = false
        let busy = await client.send("status")
        XCTAssertEqual(busy.state,.confirmed)
        XCTAssertFalse(client.canEnable)
        response["speaking"] = true
        let unproved = await client.send("status")
        XCTAssertEqual(unproved.state,.unknown)
        response["speaking"] = false
        let disagreement = await client.send("set", arguments:["music":false])
        XCTAssertEqual(disagreement.state,.unknown)
        XCTAssertNil(client.report)
        let missingRooms = await client.send("rooms")
        XCTAssertEqual(missingRooms.state,.unknown)
        response["rooms"] = [["id":UUID().uuidString,"name":"My room","available":true,"protected":false]]
        let rooms = await client.send("rooms")
        XCTAssertEqual(rooms.state,.confirmed)
        client.disconnected()
        XCTAssertFalse(client.canEnable)
    }

    func testSharedLightsRenderProgressAndWaitingOnSmallHome() async throws {
        let model = try fixture()
        let light = model.micLight, app = Lights()
        var resume: CheckedContinuation<Void,Never>?
        let bridge = LumaBeatBridge { data, deadline in
            if let obj = try JSONSerialization.jsonObject(with: data) as? [String:Any], obj["op"] as? String == "set" {
                await withCheckedContinuation { resume = $0 }
            }
            return try await app.reply(data,deadline)
        }
        light.bind(bridge)
        app.state["mic"] = true
        app.state["active"] = true
        app.state["voiceSource"] = "mic"
        app.state["musicStatus"] = "waiting"
        await bridge.send("status")
        let pending = try XCTUnwrap(bridge.change("music",to:true))
        defer { resume?.resume() }
        for stage in ["loading","waiting"] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 365, height: 250), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = NSHostingView(rootView: Form {
                Section("Extensions", symbol: "puzzlepiece.extension") {
                    MicLightRow(light: light, model: model, bridge: bridge)
                    MusicLightingRow(bridge: bridge, light: light)
                }
            }.hchatForm().environment(\.colorScheme, stage == "loading" ? .light : .dark))
            window.contentView = view
            for _ in 0..<5 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(16)) }
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(bridge.explanation("music"),stage == "loading" ? "Turning on…" : "Waiting for audio")
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let dir = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("both-lights-"+stage+".png"))
            }
            if stage == "loading" {
                let continuation = try XCTUnwrap(resume)
                resume = nil
                continuation.resume()
                await pending.value
            }
        }
        XCTAssertEqual(app.writes.count,1)
        await model.notificationReplies.shutdown()
    }

    func testLightAndDarkRoomSettingsFitSmallHome() async throws {
        let model = try fixture()
        let active = model.micLight
        active.preview([room("Living room"), room("Bathroom"), room("Hallway", protected: true)])
        XCTAssertTrue(active.canUse(.all))
        XCTAssertFalse(active.canUse(.room(active.rooms[2].id)))
        XCTAssertNil(model.meter.micLightLevel)
        for dark in [false,true] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = NSHostingView(rootView: Form {
                Section("Extensions", symbol: "puzzlepiece.extension") {
                    MicLightRow(light: active, model: model, expanded: true)
                }
            }.hchatForm().environment(\.colorScheme, dark ? .dark : .light))
            window.contentView = view
            for _ in 0..<5 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(16)) }
            XCTAssertFalse(window.isVisible)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(data.count, 5000)
            if let dir = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("mic-light-\(dark ? "dark" : "light").png"))
            }
        }
        await model.notificationReplies.shutdown()
    }
}
