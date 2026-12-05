/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechTicketTests.swift.
 Moved 5 December 2026 into Tests for the canonical runtime components.
 These fixtures add no live app, microphone or installed-runtime action.
 — GPT-6.1 Sol
 ========================================
 */
// Disposable receipt/ownership fixtures for the canonical WarmSpeechTicketStore.
// No model, app, microphone, worker or real preferences are used. — GPT-6.1 Sol
import Foundation
import Darwin

@main enum WarmSpeechTicketTests {
    static func main() throws {
        var count = 0
        func check(_ value: Bool, _ reason: String) { precondition(value, reason); count += 1 }
        func rejects(_ reason: String, _ operation: () throws -> Void) {
            do { try operation(); preconditionFailure(reason) }
            catch { count += 1 }
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/hc-ticket-" + UUID().uuidString + ".noindex")
        let endpoint = URL(fileURLWithPath: "/private/tmp/hchat-speech-" + UUID().uuidString + ".noindex")
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: endpoint, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: endpoint) }
        let store = WarmSpeechTicketStore(directory: root.appendingPathComponent("state.noindex"))
        check(!store.hasTicket && !fm.fileExists(atPath: store.directory.path), "normal absent lookup creates nothing")
        var directoryInfo = stat()
        guard lstat(endpoint.path, &directoryInfo) == 0 else { throw WarmSpeechTicketStore.Failure.invalid }
        let now = ProcessInfo.processInfo.systemUptime
        let ticket = WarmSpeechTicket(transaction: UUID(), applicationCodeHash: Data(repeating: 1, count: 20),
            workerCodeHash: Data(repeating: 2, count: 20), worker: .init(pid: 1234, lifetime: 1),
            selection: .init(model: "nemotron560", modelFingerprint: String(repeating: "a", count: 64), computePolicy: .cpuAndNeuralEngine),
            endpointDirectory: endpoint, directoryIdentity: .init(directoryInfo), created: now, expires: now + 60)
        try ticket.validate()
        // Reproduce the producer's exact ten-minute deadline at short and long
        // uptimes. The immediately following representable deadline must still
        // be refused. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for created in [0.0, 1.0 / 17, 424.3529411764706, 512.0, 1023.5, 65_536.25] {
            func candidate(expires: Double) -> WarmSpeechTicket {
                WarmSpeechTicket(transaction: UUID(), applicationCodeHash: ticket.applicationCodeHash,
                    workerCodeHash: ticket.workerCodeHash, worker: ticket.worker,
                    selection: ticket.selection, endpointDirectory: endpoint,
                    directoryIdentity: ticket.directoryIdentity, created: created, expires: expires)
            }
            let limit = created + 600
            try candidate(expires: limit).validate()
            check(true, "producer's exact deadline validates at uptime \(created)")
            rejects("next representable deadline beyond the ten-minute limit is refused") {
                try candidate(expires: limit.nextUp).validate()
            }
        }
        check(ticket.isFresh(at: now) && !ticket.isFresh(at: now - 1) && !ticket.isFresh(at: now + 60), "monotonic expiry cannot revive across time reversal")
        check(ticket.hasSameEndpointDirectory(), "exact private socket directory")
        let stored = try store.publish(ticket)
        let roundtrip = try store.read()
        check(store.hasTicket && stored.ticket == ticket && roundtrip.ticket == ticket, "atomic publication and real decode roundtrip")
        let published = try Data(contentsOf: store.path)
        rejects("duplicate publication refuses existing receipt") { _ = try store.publish(ticket) }
        check(try Data(contentsOf: store.path) == published, "duplicate did not overwrite bytes")
        let entries = try fm.contentsOfDirectory(atPath: store.directory.path)
        check(Set(entries) == [".lock", "next.json"], "exclusive temporary publication removed its scratch")
        check((try fm.attributesOfItem(atPath: store.path.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "private file mode")

        guard let originalObject = try JSONSerialization.jsonObject(with: published) as? [String: Any] else { throw WarmSpeechTicketStore.Failure.invalid }
        func invalid(_ key: String, _ value: Any) throws {
            var object = originalObject; object[key] = value
            let candidate = try JSONDecoder().decode(WarmSpeechTicket.self, from: JSONSerialization.data(withJSONObject: object))
            try candidate.validate()
        }
        rejects("required protocol version is decoded, not silently defaulted") { try invalid("version", 99) }
        rejects("missing protocol version refused") {
            var object = originalObject; object.removeValue(forKey: "version")
            _ = try JSONDecoder().decode(WarmSpeechTicket.self, from: JSONSerialization.data(withJSONObject: object))
        }
        check(UUID(uuidString: WarmSpeechTicket.currentBootSession) != nil, "actual native boot identity is available")
        rejects("malformed boot identity refused") { try invalid("bootSession", "unbound") }
        var rebooted = originalObject; rebooted["bootSession"] = UUID().uuidString
        let otherBoot = try JSONDecoder().decode(WarmSpeechTicket.self, from: JSONSerialization.data(withJSONObject: rebooted))
        try otherBoot.validate()
        check(!otherBoot.isFresh(at: now), "same numeric monotonic time in another boot cannot revive a receipt")
        rejects("missing boot binding refused") {
            var object = originalObject; object.removeValue(forKey: "bootSession")
            _ = try JSONDecoder().decode(WarmSpeechTicket.self, from: JSONSerialization.data(withJSONObject: object))
        }
        rejects("wrong application code hash refused") { try invalid("applicationCodeHash", Data([1]).base64EncodedString()) }
        rejects("missing worker identity refused") { try invalid("worker", ["pid": 0, "lifetime": 1]) }
        rejects("unbounded reservation refused") { try invalid("expires", now + 601) }
        rejects("negative clock refused") { try invalid("created", -1) }
        rejects("unknown compute policy refused by actual enum decoder") {
            var object = originalObject
            guard var selection = object["selection"] as? [String: Any] else { throw WarmSpeechTicketStore.Failure.invalid }
            selection["computePolicy"] = "cpuAndGPU"; object["selection"] = selection
            _ = try JSONDecoder().decode(WarmSpeechTicket.self, from: JSONSerialization.data(withJSONObject: object))
        }
        var changed = originalObject
        changed["transaction"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: changed).write(to: store.path)
        rejects("stale remover preserves a replaced valid transaction") { try store.remove(stored) }
        check(try store.read().ticket.transaction != ticket.transaction, "replacement remains readable")
        try store.remove(store.read())
        check(!store.hasTicket, "exact replacement can retire its own receipt")

        let foreign = Data("keep this unrelated file".utf8)
        try foreign.write(to: store.path); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path.path)
        rejects("malformed foreign data refused") { _ = try store.read() }
        rejects("publication preserves malformed foreign data") { _ = try store.publish(ticket) }
        check(try Data(contentsOf: store.path) == foreign, "foreign bytes unchanged")
        try fm.removeItem(at: store.path)
        let outside = root.appendingPathComponent("foreign.txt"); try foreign.write(to: outside)
        try fm.createSymbolicLink(at: store.path, withDestinationURL: outside)
        rejects("symlink receipt refused") { _ = try store.read() }
        rejects("publication does not replace a symlink") { _ = try store.publish(ticket) }
        check(try Data(contentsOf: outside) == foreign, "symlink target unchanged")
        try fm.removeItem(at: store.path)
        let again = try store.publish(ticket)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.path.path)
        rejects("public receipt mode refused without changing it") { _ = try store.read() }
        check((try fm.attributesOfItem(atPath: store.path.path)[.posixPermissions] as? NSNumber)?.intValue == 0o644, "invalid mode preserved")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path.path)
        let link = root.appendingPathComponent("hardlink")
        try fm.linkItem(at: store.path, to: link)
        rejects("multiply linked receipt refused") { _ = try store.read() }
        try fm.removeItem(at: link)

        let lock = open(store.directory.appendingPathComponent(".lock").path, O_RDWR | O_CLOEXEC)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw WarmSpeechTicketStore.Failure.invalid }
        rejects("busy native lock refuses without waiting") { _ = try store.read() }
        flock(lock, LOCK_UN); close(lock)
        check(try store.read().ticket == ticket, "read resumes after actual lock release")
        try store.remove(again)
        check(!store.hasTicket, "owned receipt removed after hardlink/lock checks")
        let lockPath = store.directory.appendingPathComponent(".lock")
        try fm.removeItem(at: lockPath)
        try fm.createSymbolicLink(at: lockPath, withDestinationURL: outside)
        rejects("foreign lock symlink refused") { _ = try store.publish(ticket) }
        check(try Data(contentsOf: outside) == foreign, "foreign lock target unchanged")
        try fm.removeItem(at: lockPath)
        try fm.removeItem(at: endpoint)
        try fm.createDirectory(at: endpoint, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        check(!ticket.hasSameEndpointDirectory(), "same pathname with a new inode is not the old worker root")
        rejects("replaced endpoint directory cannot be published") { _ = try store.publish(ticket) }
        print("Warm ticket store: \(count) checks passed; atomic/private/version/expiry/foreign/lock/identity; zero app/audio/model actions")
    }
}
