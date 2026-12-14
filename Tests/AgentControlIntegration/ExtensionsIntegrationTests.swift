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
