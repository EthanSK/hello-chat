import Foundation
import Darwin

@main enum DiagnosticsTests {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = Diagnostics(directory: directory, limit: 1024)
        for index in 0..<100 { log.record("fixture.event", numbers: ["index": Double(index)], info: ["scope": "test"]) }
        log.flush()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(files.count == 3, "Keep only current/previous bounded logs and the shared lock")
        for file in files where file.pathExtension == "jsonl" {
            let data = try Data(contentsOf: file)
            precondition(data.count <= 1024)
            for line in data.split(separator: 10) { _ = try JSONSerialization.jsonObject(with: Data(line)) }
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
        let tail = log.tail().split(separator: "\n")
        precondition(tail.count == 8)
        let last = try JSONSerialization.jsonObject(with: Data(tail.last!.utf8)) as! [String: Any]
        precondition(last["index"] as? Double == 99)
        func descriptorCount() -> Int { (0..<getdtablesize()).reduce(0) { $0 + (fcntl($1, F_GETFD) >= 0 ? 1 : 0) } }
        let descriptorsBefore = descriptorCount()
        // App and headless reader may log at the same time. Their appends and
        // rotations must remain whole JSON lines, with one bounded lock file.
        let other = Diagnostics(directory: directory, limit: 1024)
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            (index.isMultiple(of: 2) ? log : other).record("parallel.fixture", numbers: ["index": Double(index)])
        }
        log.flush(); other.flush()
        precondition(descriptorCount() <= descriptorsBefore, "Diagnostic lock descriptors must close after each write")
        let finalFiles = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(finalFiles.count == 3)
        for file in finalFiles where file.pathExtension == "jsonl" {
            let data = try Data(contentsOf: file)
            precondition(data.count <= 1024)
            for line in data.split(separator: 10) { _ = try JSONSerialization.jsonObject(with: Data(line)) }
        }
        log.record("command.history", numbers: ["spoken_at": 4], info: ["receipt": "a", "command": "Rewind video", "result": "Heard", "summary": "Rewind video · Heard"])
        log.record("command.history", numbers: ["spoken_at": 5], info: ["receipt": "b", "command": "Switch speakers", "result": "Confirmed", "summary": "Switch speakers · Confirmed"])
        log.record("command.history", numbers: ["spoken_at": 4], info: ["receipt": "a", "command": "Rewind video", "result": "Confirmed", "summary": "Rewound the video by 6 seconds"])
        log.record("command.history", numbers: ["spoken_at": 3], info: ["receipt": "c", "command": "Pause music", "result": "Sent", "summary": "Pause music · Sent"])
        let history = try String(contentsOf: log.exportCommandHistory(), encoding: .utf8)
        precondition(history.contains("Rewound the video by 6 seconds") && history.contains("Pause music · Sent"))
        precondition(!history.contains("parallel.fixture"))
        precondition(log.latestCommandSummary() == "Switch speakers · Confirmed")
        let exported = try String(contentsOf: log.exportCommandHistory(), encoding: .utf8)
        precondition(!exported.contains("Rewind video · Heard") && exported.contains("Rewound the video by 6 seconds"))
        let readable = Diagnostics.recentEvents(in: """
        {"time":"2026-12-02T15:56:48Z","event":"voice_clarity.engine.failed","reason":"callback","callbacks":11,"enabled":false,"nested":{"value":1}}
        {"time":"2026-12-02T15:56:48.123Z","event":"command.history","summary":"Spotify volume · Couldn’t run"}
        {"event":"partial
        {"event":"unknown.event","time":"not-a-date","value":null}
        """)
        precondition(readable.count == 4 && readable[0].title == "Voice clarity engine failed")
        precondition(readable[0].time != nil && readable[1].time != nil && readable[3].time == nil)
        precondition(readable[0].summary == "callback" && readable[1].summary == "Spotify volume · Couldn’t run")
        precondition(readable[0].details.first { $0.id == "callbacks" }?.value == "11")
        precondition(readable[0].details.first { $0.id == "enabled" }?.value == "false")
        precondition(readable[0].details.first { $0.id == "nested" }?.value == "{\"value\":1}")
        precondition(readable[2].title == "Incomplete event" && readable[3].details.first { $0.id == "value" }?.value == "null")
        let duplicate = "{\"event\":\"same.event\"}"
        let duplicates = Diagnostics.recentEvents(in: duplicate + "\n" + duplicate)
        precondition(duplicates.count == 2 && duplicates[0].id != duplicates[1].id)
        precondition(Diagnostics.recentEvents(in: "\n   \n").isEmpty)
        let shifted = Diagnostics.recentEvents(in: "{\"event\":\"earlier\"}\n" + duplicate)
        precondition(shifted.last?.id == duplicates.first?.id, "Refresh preserves the exact event disclosure identity")
        print("Passed diagnostics checks: valid ordered JSON, bounded rotation, private file permissions, readable events and malformed-entry recovery.")
    }
}
