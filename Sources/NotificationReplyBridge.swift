import Darwin
import Foundation

/// Agent Bridge owns native relay creation, delivery and retention. This
/// client submits one local request; the signed H Chat process still grants
/// its own exact notification reply at the native send boundary.
enum NotificationReplyBridge {
    struct Request: Sendable {
        let id: UUID
        let event: UUID
        let instance: UUID
        let thread: UUID
        let prompt: String
        let expires: Double

        var data: Data {
            get throws {
                try JSONSerialization.data(withJSONObject: [
                    "eventID": event.uuidString.lowercased(), "instance": instance.uuidString.lowercased(),
                    "request": ["version": 1, "id": id.uuidString.lowercased(), "expiresAt": expires,
                                "operation": "desktop.submit",
                                "arguments": ["threadId": thread.uuidString.lowercased(), "prompt": prompt]]
                ])
            }
        }
    }

    struct Receipt: Sendable {
        enum State: String, Sendable { case confirmed, accepted, unknown, unavailable, invalid, conflict }
        let id: UUID
        let state: State
        let thread: UUID?
        let relay: UUID?
        var acceptedAt: Double?

        init(id: UUID, state: State, thread: UUID? = nil, relay: UUID? = nil, acceptedAt: Double? = nil) {
            self.id = id; self.state = state; self.thread = thread; self.relay = relay; self.acceptedAt = acceptedAt
        }

        init(data: Data, request: Request) throws {
            guard data.count <= 65536, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["version"] as? Int == 1,
                  (object["id"] as? String).flatMap(UUID.init(uuidString:)) == request.id,
                  let state = (object["state"] as? String).flatMap(State.init(rawValue:)) else { throw Failure.unknown }
            let result = object["result"] as? [String: Any]
            let thread = (result?["threadId"] as? String).flatMap(UUID.init(uuidString:))
            let relay = (result?["relayId"] as? String).flatMap(UUID.init(uuidString:))
            if state == .confirmed || state == .accepted {
                guard thread == request.thread, let relay, relay != thread else { throw Failure.unknown }
            }
            let acceptedAt = result?["acceptedAt"] as? Double
            if state == .accepted {
                guard let acceptedAt, acceptedAt.isFinite, acceptedAt > 0, acceptedAt <= request.expires else { throw Failure.unknown }
            }
            self.init(id: request.id, state: state, thread: thread, relay: relay, acceptedAt: acceptedAt)
        }
    }

    enum Failure: Error { case dependencyUnavailable, unknown }

    static func submit(_ request: Request) throws -> Receipt {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [home.appendingPathComponent("bin/agent-bridge"), home.appendingPathComponent(".local/bin/agent-bridge"),
                          URL(fileURLWithPath: "/usr/local/bin/agent-bridge"), URL(fileURLWithPath: "/opt/homebrew/bin/agent-bridge")]
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw Failure.dependencyUnavailable
        }
        return try run(request, executable: executable, home: home)
    }

    static func run(_ request: Request, executable: URL, home: URL) throws -> Receipt {
        let process = Process(), input = Pipe(), output = Pipe()
        let data = try request.data
        process.executableURL = executable
        process.arguments = ["control", "--notification-followup"]
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["PATH"] = [home.appendingPathComponent("bin").path, home.appendingPathComponent(".local/bin").path,
                               "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        process.environment = environment
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.dependencyUnavailable }
        let deadline = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        deadline.schedule(deadline: .now() + 58)
        // Only this short-lived CLI child is stopped. Agent Bridge's payload
        // expiry and exclusive send claim remain effective after an interrupted call.
        deadline.setEventHandler { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        deadline.resume()
        defer { deadline.cancel() }
        do {
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
        } catch {
            try? input.fileHandleForWriting.close()
            throw Failure.unknown
        }
        let response = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 2 || process.terminationStatus == 127 { throw Failure.dependencyUnavailable }
        guard process.terminationStatus == 0 else { throw Failure.unknown }
        return try Receipt(data: response, request: request)
    }
}
