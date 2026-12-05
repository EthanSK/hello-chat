// The shared control/frame IO queue must serialize requests and unblock on
// cancellation without closing/reusing a descriptor beneath a reader. No model,
// microphone, app, command or installed bundle is used. — Codex
import Foundation
import Darwin

@main enum WarmSpeechConnectionTests {
    static func pair() throws -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw WarmSpeechChannel.Failure.system(errno) }
        for fd in fds {
            var one: Int32 = 1
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                let error = errno; fds.forEach { close($0) }; throw WarmSpeechChannel.Failure.system(error)
            }
        }
        return (fds[0], fds[1])
    }
    static func main() async throws {
        var checks = 0
        let (client, server) = try pair()
        let connection = WarmSpeechConnection(fd: client)
        let stopped = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { close(server); stopped.signal() }
            while let data = try? WarmSpeechChannel.receive(from: server) {
                guard (try? WarmSpeechChannel.send(data, to: server)) != nil else { break }
            }
        }
        let results = try await withThrowingTaskGroup(of: Int.self) { group in
            for i in 1...64 {
                group.addTask {
                    let packet = Data("request-\(i)".utf8)
                    let returned = try await connection.perform { fd in
                        try WarmSpeechChannel.send(packet, to: fd)
                        return try WarmSpeechChannel.receive(from: fd)
                    }
                    precondition(returned == packet, "serialized request owns its response")
                    return i
                }
            }
            var results = Set<Int>()
            for try await result in group { results.insert(result) }
            return results
        }
        precondition(results == Set(1...64)); checks += 64
        connection.disconnect(); connection.disconnect()
        precondition(stopped.wait(timeout: .now() + 2) == .success, "disconnect releases real peer IO"); checks += 1
        do { _ = try await connection.perform { _ in true }; preconditionFailure("closed connection reused") }
        catch { checks += 1 }

        let (blockedFD, quietPeer) = try pair()
        defer { close(quietPeer) }
        let blocked = WarmSpeechConnection(fd: blockedFD)
        let entered = DispatchSemaphore(value: 0)
        // The test's main actor deliberately waits for the reader to enter.
        // Start this independent fixture task without inheriting that actor.
        let pending = Task.detached {
            try await blocked.perform { fd in
                entered.signal()
                return try WarmSpeechChannel.receive(from: fd)
            }
        }
        precondition(entered.wait(timeout: .now() + 2) == .success, "reader actually entered"); checks += 1
        pending.cancel()
        do { _ = try await pending.value; preconditionFailure("cancelled reader completed normally") }
        catch { checks += 1 }
        do { _ = try await blocked.perform { _ in true }; preconditionFailure("cancelled connection reused") }
        catch { checks += 1 }
        let root = URL(fileURLWithPath: "/private/tmp/hc-incoming-" + String(UUID().uuidString.prefix(10)))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let listener = try WarmSpeechSocket.make()
        try WarmSpeechSocket.bind(listener, path: root.appendingPathComponent("ready").path)
        let incoming = try WarmSpeechIncoming(fd: listener)
        let acceptTask = Task.detached { try await incoming.value() }
        let sender = try WarmSpeechSocket.make()
        defer { close(sender) }
        try WarmSpeechSocket.connect(sender, path: root.appendingPathComponent("ready").path)
        let accepted = try await acceptTask.value
        defer { close(accepted) }
        precondition(fcntl(accepted, F_GETFD) & FD_CLOEXEC != 0, "accepted descriptor cannot leak into utilities"); checks += 1
        precondition(fcntl(accepted, F_GETFL) & O_NONBLOCK == 0, "stream reads use the dedicated IO queue"); checks += 1
        try WarmSpeechChannel.send(Data("bootstrap".utf8), to: sender)
        let bootstrap = try WarmSpeechChannel.receive(from: accepted)
        precondition(bootstrap == Data("bootstrap".utf8)); checks += 1
        do { _ = try await incoming.value(); preconditionFailure("second accept granted") }
        catch { checks += 1 }

        let cancelledFD = try WarmSpeechSocket.make()
        try WarmSpeechSocket.bind(cancelledFD, path: root.appendingPathComponent("cancelled").path)
        let cancelledIncoming = try WarmSpeechIncoming(fd: cancelledFD)
        let cancelledAccept = Task.detached { try await cancelledIncoming.value() }
        cancelledAccept.cancel()
        do { _ = try await cancelledAccept.value; preconditionFailure("cancelled accept granted") }
        catch { checks += 1 }
        cancelledIncoming.cancel(); cancelledIncoming.cancel()
        let earlyFD = try WarmSpeechSocket.make()
        try WarmSpeechSocket.bind(earlyFD, path: root.appendingPathComponent("early").path)
        let early = try WarmSpeechIncoming(fd: earlyFD)
        early.cancel()
        do { _ = try await early.value(); preconditionFailure("child exit before accept was ignored") }
        catch { checks += 1 }
        print("Warm native connection: \(checks) checks passed; real concurrent requests and blocked-read cancellation; zero model/audio/app actions")
    }
}
