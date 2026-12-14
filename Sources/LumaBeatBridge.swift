// LumaBeat owns music capture, light effects and Hue access. H Chat is an optional
// control surface. A Voice hint cannot confirm speech or authorize an effect.
import AppKit
import Security
import SwiftUI

struct LumaBeatReport: Codable, Equatable {
    let ok: Bool
    let version: Int
    let available, music, replies, mic, active, speaking, callActive, musicActive: Bool
    let source, status, room: String
    let leadMs: Int
    var rooms: [MicLightRoom]?
    // Mic Light can run two effects at once. Its primary source can be music
    // while a separate group of lamps follows the microphone or a Voice reply.
    var musicApps: [String]?
    var musicApp, musicAppName, voiceSource: String?
    var musicLamps, voiceLamps: Int?
    private var validDetails: Bool {
        let apps = musicApps ?? []
        let labels = apps + [musicApp, musicAppName].compactMap { $0 }
        return apps.count <= 128 &&
            labels.allSatisfy { !$0.isEmpty && $0.utf8.count <= 512 && $0.rangeOfCharacter(from: .controlCharacters) == nil } &&
            [musicLamps, voiceLamps].compactMap { $0 }.allSatisfy { $0 >= 0 } &&
            (voiceSource.map { ["idle", "mic", "replies"].contains($0) } ?? true)
    }

    static func read(_ data: Data, request: [String: Any]) throws -> Self {
        guard data.count < 65536, let report = try? JSONDecoder().decode(Self.self, from: data),
              report.ok, report.version == 1, report.validDetails, (0...400).contains(report.leadMs),
              report.status.utf8.count <= 384,
              ["off","mic","music","replies","idle"].contains(report.source),
              !report.speaking || report.callActive,
              report.room == "all" || UUID(uuidString: report.room) != nil else { throw LumaBeatBridge.Failure.unconfirmed }
        if request["op"] as? String == "rooms" {
            guard let rooms = report.rooms, rooms.count <= 128, Set(rooms.map(\.id)).count == rooms.count,
                  rooms.allSatisfy({ !$0.name.isEmpty && $0.name.utf8.count <= 128 }) else { throw LumaBeatBridge.Failure.unconfirmed }
        }
        for (field,value) in [("mic",report.mic),("music",report.music),("replies",report.replies)] {
            if let wanted = request[field] as? Bool, value != wanted { throw LumaBeatBridge.Failure.unconfirmed }
        }
        if let room = request["room"] as? String, room.lowercased() != report.room.lowercased() { throw LumaBeatBridge.Failure.unconfirmed }
        if let lead = request["leadMs"] as? Int, lead != report.leadMs { throw LumaBeatBridge.Failure.unconfirmed }
        if request["op"] as? String == "stop", report.active { throw LumaBeatBridge.Failure.unconfirmed }
        return report
    }
}

@MainActor final class LumaBeatBridge: ObservableObject {
    enum Failure: Error { case unavailable, expired, unconfirmed }
    typealias Exchange = (Data,Double) async throws -> Data
    nonisolated static let identifier = "com.ethansk.LumaBeat"
    nonisolated static let location = URL(fileURLWithPath: "/Applications/Mic Light.app", isDirectory: true)
    private let exchange: Exchange
    @Published private(set) var report: LumaBeatReport?
    @Published private(set) var busy = false
    @Published private(set) var detail = "Open the Mic Light app to use music lighting."
    private var call: String?
    private var observed = -Double.infinity
    private var lastHint: Bool?
    private var sendingHint = false
    var canEnable: Bool { report?.available == true }
    init(exchange: Exchange? = nil) {
        self.exchange = exchange ?? { data, deadline in
            try await Task.detached(priority: .utility) { try Self.run(data, before: deadline) }.value
        }
    }

    nonisolated private static func run(_ data: Data, before deadline: Double) throws -> Data {
        let path = location.appendingPathComponent("Contents/MacOS/MicLight")
        guard !Task.isCancelled, path.resolvingSymlinksInPath().path == path.path else { throw Failure.unavailable }
        let owners = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { !$0.isTerminated && $0.executableURL?.path == path.path }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and identifier \"com.ethansk.LumaBeat\" and certificate leaf[subject.OU] = \"T34G959ZG8\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard owners.count == 1, let owner = owners.first,
              SecStaticCodeCreateWithPath(location as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              !owner.isTerminated else { throw Failure.unavailable }
        let process = Process()
        process.executableURL = path
        process.arguments = ["--control", String(decoding: data, as: UTF8.self)]
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let remaining = min(4, deadline - Date().timeIntervalSince1970)
        guard remaining > 0, !Task.isCancelled else { throw Failure.expired }
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now()+remaining, execute: timeout)
        defer { timeout.cancel() }
        let bytes = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !owner.isTerminated else { throw Failure.unconfirmed }
        return bytes
    }

    // Coalesce only presence transitions. LumaBeat verifies the call and isolates
    // Codex output itself. No continuous CLI polling, audio or conversation IDs.
    func observe(call: String?) {
        self.call = call?.isEmpty == false ? call : nil
        observed = ProcessInfo.processInfo.systemUptime
        submitHint()
    }
    private func submitHint() {
        guard report?.replies == true, !sendingHint else { return }
        let hint = call != nil && ProcessInfo.processInfo.systemUptime - observed < 3
        guard lastHint != hint else { return }
        sendingHint = true
        lastHint = hint
        Task {
            if let bytes = try? JSONSerialization.data(withJSONObject: ["op":"voice","active":hint]) {
                _ = try? await exchange(bytes, Date().timeIntervalSince1970+2)
            }
            sendingHint = false
            if (call != nil) != hint { submitHint() }
        }
    }
    func disconnected() {
        report = nil
        lastHint = nil
        detail = "Open the Mic Light app to use music lighting."
    }
    @discardableResult func send(_ operation: String, arguments: [String:Any] = [:],
                                    before: Double = Date().timeIntervalSince1970+5) async -> HControlOutcome {
        guard !busy else { return .init(.conflict, message: "The Mic Light app is still responding.") }
        guard before > Date().timeIntervalSince1970 else { return .init(.invalid, message: "The request expired.") }
        if operation == "set" {
            guard !arguments.isEmpty, Set(arguments.keys).isSubset(of: ["music","mic","replies","room","leadMs"]) else {
                return .init(.invalid, message: "Choose a setting for the Mic Light app.")
            }
            if let room = arguments["room"] as? String, room != "all", UUID(uuidString: room) == nil {
                return .init(.invalid, message: "Use a room ID from the Mic Light app or all.")
            }
        }
        busy = true
        defer { busy = false }
        do {
            var request = arguments
            request["op"] = operation
            let bytes = try JSONSerialization.data(withJSONObject: request)
            let result = try LumaBeatReport.read(await exchange(bytes,before),request: request)
            if !result.replies { lastHint = nil }
            report = result
            detail = result.status
            submitHint()
            var values = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String:Any] ?? [:]
            if operation != "rooms" { values.removeValue(forKey: "rooms") }
            return .init(.confirmed, values)
        } catch Failure.unavailable {
            disconnected()
            return .init(.unavailable, ["available":false], message: detail)
        } catch Failure.expired {
            return .init(.invalid, message: "The request expired before it was sent.")
        } catch {
            report = nil
            lastHint = nil
            detail = "Couldn’t confirm the Mic Light app’s settings. Check the app."
            return .init(.unknown, message: detail)
        }
    }
}
