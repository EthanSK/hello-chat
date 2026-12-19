import Foundation
import XCTest
@testable import HelloChat

// Only a disposable stdin/stdout peer, no configured tool, app, shortcut or network.
final class CustomActionTests: XCTestCase {
    func testLocalToolAnswersOnceAndTimesOut() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for scenario in ["ok", "error", "badID", "unsupported", "timeout", "noOutput"] {
            let log = root.appendingPathComponent(scenario)
            let fixture = #"""
            IFS= read -r line
            printf '%s\n' "$line" >> "$1"
            case "$2" in
              unsupported) echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"other","capabilities":{}}}'; exit 0 ;;
              timeout) exec /bin/sleep 2 ;;
              noOutput) exit 0 ;;
            esac
            echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}}}}'
            IFS= read -r line
            printf '%s\n' "$line" >> "$1"
            IFS= read -r line
            printf '%s\n' "$line" >> "$1"
            echo '{"jsonrpc":"2.0","method":"notifications/message","params":{}}'
            case "$2" in
              error) echo '{"jsonrpc":"2.0","id":2,"result":{"content":[],"isError":true}}' ;;
              badID) echo '{"jsonrpc":"2.0","id":8,"result":{"content":[]}}' ;;
              ok) echo '{"jsonrpc":"2.0","id":2,"result":{"content":[]}}' ;;
            esac
            """#
            let call = CustomToolCall(name: "fixture_action", input: #"{"name":"two words","value":0}"#)
            let command = CustomScriptPhrases.Command(name: "Fixture", phrases: ["Run fixture"],
                executable: "/bin/sh", arguments: ["-c", fixture, "fixture", log.path, scenario], workingDirectory: root.path, mcp: call)
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                do {
                    if scenario == "timeout" {
                        let process = Process()
                        process.executableURL = URL(fileURLWithPath: command.executable)
                        process.arguments = command.arguments
                        _ = try call.start(process, timeout: 0.25) { continuation.resume(returning: $0) }
                    } else {
                        _ = try command.launch { continuation.resume(returning: $0) }
                    }
                } catch { continuation.resume(throwing: error) }
            }
            XCTAssertEqual(status == 0, scenario == "ok", scenario)
            let requests = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { try XCTUnwrap(CustomToolCall.object(String($0))) }
            if ["unsupported", "timeout", "noOutput"].contains(scenario) {
                XCTAssertEqual(requests.count, 1)
            } else {
                XCTAssertEqual(requests.compactMap { $0["method"] as? String }, ["initialize", "notifications/initialized", "tools/call"])
                let params = try XCTUnwrap(requests.last?["params"] as? [String: Any])
                XCTAssertEqual(params["name"] as? String, call.name)
                XCTAssertEqual((params["arguments"] as? [String: Any])?["name"] as? String, "two words")
            }
        }
    }
}
