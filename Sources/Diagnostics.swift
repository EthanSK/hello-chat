import Foundation
import os
import Darwin

// Small, serialized event logs. Never pass recognized words or audio here.
final class Diagnostics: @unchecked Sendable {
    static let shared = Diagnostics()
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    let directory: URL
    private let queue = DispatchQueue(label: "com.ethansk.HeyChat.diagnostics", qos: .utility)
    private let logger = Logger(subsystem: "com.ethansk.HeyChat", category: "timing")
    private let limit: Int
    private let dateFormatter = ISO8601DateFormatter()
    private let recentLock = NSLock()
    private var recent: [String] = []
    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/HelloChat"), limit: Int = 512 * 1024) {
        self.directory = directory; self.limit = limit
    }
#if DEBUG
    // REGRESSION-ISOLATION R10 (Astra r10-review): while a command regression fixture scope is open,
    // its synthetic app.started, command.history and shortcut events stay in the owned profile's
    // file log only and are not copied to the system-wide H Chat category, so they can't be
    // mistaken for installed-app evidence. Decided per event at record time. Absent from Release.
    // — Claude Opus 5.5
    private final class SystemLogScope: @unchecked Sendable {
        private let lock = NSLock()
        private var suppressed = 0
        func enter() { lock.lock(); suppressed += 1; lock.unlock() }
        func leave() { lock.lock(); suppressed = max(0, suppressed - 1); lock.unlock() }
        var emits: Bool { lock.lock(); defer { lock.unlock() }; return suppressed == 0 }
    }
    private static let systemLogScope = SystemLogScope()
    static func beginCommandFixtureScope() { systemLogScope.enter() }
    static func endCommandFixtureScope() { systemLogScope.leave() }
    // A disposable control profile is process-wide, including before the first armed
    // model and after teardown. An invalid profile may only deny access, never grant it.
    // Found by GPT-6.1 Sol. Fixed by GPT-6.2 Astra. — GPT-6.2 Astra
    static let hasControlFixtureEnvironment = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"] != nil
    static var emitsSystemLog: Bool { !hasControlFixtureEnvironment && systemLogScope.emits }
#else
    static var emitsSystemLog: Bool { true }
#endif
    func record(_ event: String, numbers: [String: Double] = [:], info: [String: String] = [:]) {
        let time = Date()
        let systemLog = Self.emitsSystemLog
        queue.async { [self] in
            var value: [String: Any] = ["time": dateFormatter.string(from: time), "event": event]
            for (key, number) in numbers where number.isFinite { value[key] = number }
            for (key, text) in info { value[key] = String(text.prefix(240)) }
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
                  let line = String(data: data, encoding: .utf8) else { return }
            recentLock.lock()
            recent.append(line)
            if recent.count > 40 { recent.removeFirst(recent.count - 40) }
            recentLock.unlock()
            if systemLog { logger.info("\(line, privacy: .public)") }
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // The headless startup reader now writes metadata too. Serialize
                // append and rotation with the app across processes, off-main.
                let lock = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
                guard lock >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                defer { close(lock) }
                guard flock(lock, LOCK_EX) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                defer { flock(lock, LOCK_UN) }
                let file = directory.appendingPathComponent("events.jsonl")
                let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
                if size + data.count + 1 > limit {
                    let old = directory.appendingPathComponent("events.previous.jsonl")
                    if fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
                    if fm.fileExists(atPath: file.path) { try fm.moveItem(at: file, to: old) }
                }
                if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: data); try handle.write(contentsOf: Data([10]))
            } catch { if systemLog { logger.error("Diagnostic file write failed: \(String(describing: type(of: error)), privacy: .public)") } }
        }
    }
    func failure(_ event: String, _ error: Error) {
        let error = error as NSError
        record(event, numbers: ["code": Double(error.code)], info: ["domain": error.domain])
    }
    func tail() -> String {
        recentLock.lock(); defer { recentLock.unlock() }
        return recent.suffix(8).joined(separator: "\n")
    }

    struct RecentEvent: Identifiable {
        struct Field: Identifiable {
            let id: String
            let title: String
            let value: String
        }
        let id: String
        let time: Date?
        let title: String
        let summary: String?
        let details: [Field]
    }

    // Readable presentation of the same bounded JSONL tail, not another event store.
    // Exact lines identify disclosures across refreshes; malformed lines remain visible. — GPT-6.1 Sol
    static func recentEvents(in tail: String) -> [RecentEvent] {
        let seconds = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var occurrences: [String: Int] = [:]
        return tail.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            let occurrence = occurrences[line, default: 0]; occurrences[line] = occurrence + 1
            let id = line + "#\(occurrence)"
            guard let data = line.data(using: .utf8),
                  let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let name = fields["event"] as? String, !name.isEmpty else {
                return RecentEvent(id: id, time: nil, title: "Incomplete event",
                    summary: "Couldn’t read this event.",
                    details: [.init(id: "raw", title: "Raw entry", value: String(line.prefix(240)))])
            }
            let time = (fields["time"] as? String).flatMap { seconds.date(from: $0) ?? fractional.date(from: $0) }
            let summary = ["summary", "result", "status", "reason"].compactMap { fields[$0] as? String }.first
            let details: [RecentEvent.Field] = fields.keys.sorted().compactMap { key in
                guard let rawValue = fields[key] else { return nil }
                let value: String
                if let string = rawValue as? String { value = string }
                else if let data = try? JSONSerialization.data(withJSONObject: rawValue, options: [.fragmentsAllowed, .sortedKeys]),
                        let encoded = String(data: data, encoding: .utf8) { value = encoded }
                else { value = "Unavailable" }
                return RecentEvent.Field(id: key, title: readableEventLabel(key), value: value)
            }
            return RecentEvent(id: id, time: time, title: readableEventLabel(name), summary: summary, details: details)
        }
    }

    private static func readableEventLabel(_ value: String) -> String {
        let words = value.components(separatedBy: CharacterSet(charactersIn: "._")).filter { !$0.isEmpty }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private struct CommandRecord {
        var at: Double
        var time: String
        var label: String
        var summary: String
        // OI199: false only when explicitly logged so (a root that never started, a near-miss
        // note). Older history lines have no flag and stay eligible.
        var displayed: Bool
        // Actual attempt order is separate from speech order: an older queued phrase can
        // start after a newer one. Carry the first value through later phases and rotation.
        var startedAt: Double?
        var displayOrder: Int
        // An attempt whose latest record is still its start was interrupted (quit or crash).
        var pending: Bool
    }

    // Called on the log queue. A receipt can finish after a newer command, including
    // after log rotation. Keep the latest outcome for each receipt in speech order; equal
    // spoken times keep their original admission order, never completion order (OI199).
    private func commandRecords() throws -> [CommandRecord] {
        var records: [CommandRecord] = []
        var index: [String: Int] = [:]
        var eventOrder = 0
        for name in ["events.previous.jsonl", "events.jsonl"] {
            let source = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let data = try Data(contentsOf: source)
            for line in data.split(separator: 10) {
                guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      event["event"] as? String == "command.history",
                      let time = event["time"] as? String, let command = event["command"] as? String,
                      let result = event["result"] as? String, let summary = event["summary"] as? String else { continue }
                let at = event["spoken_at"] as? Double ?? dateFormatter.date(from: time)?.timeIntervalSince1970 ?? 0
                eventOrder += 1
                let startedAt = (event["start_order"] as? Double).flatMap { $0.isFinite ? $0 : nil }
                let record = CommandRecord(at: at, time: time, label: "\(command) · \(result)", summary: summary,
                                           displayed: event["display"] as? String != "false",
                                           startedAt: startedAt, displayOrder: eventOrder,
                                           pending: ["Running", "Heard"].contains(result))
                if let receipt = event["receipt"] as? String {
                    if let i = index[receipt] {
                        // Export remains in speech order. Last Command follows the first real
                        // start, even if another phase is logged later with display:false.
                        var latest = record
                        if records[i].displayed {
                            latest.at = records[i].at
                            latest.displayed = true
                            latest.displayOrder = records[i].displayOrder
                        }
                        latest.startedAt = records[i].startedAt ?? latest.startedAt
                        records[i] = latest; continue
                    }
                    index[receipt] = records.count
                }
                records.append(record)
            }
        }
        return records.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map { $0.element }
    }

    // OI199: after a restart, Last Command is the latest command that was actually shown and
    // finished. A rejected or never-started root, a near-miss note and an interrupted attempt
    // (still Running or Heard) are not restored; they remain in the exported history.
    // Actual start order decides the restored row; speech order still owns exported history.
    // Older records have no start_order and retain their prior speech-order behavior.
    // Owning test: DiagnosticsTests. — Claude Opus 5.5; GPT-6.1 Sol
    func latestCommandSummary() -> String? {
        queue.sync {
            try? commandRecords().filter { $0.displayed && !$0.pending }.max {
                ($0.startedAt ?? $0.at, $0.displayOrder) < ($1.startedAt ?? $1.at, $1.displayOrder)
            }?.summary
        }
    }

    func commandHistory(limit: Int) throws -> [[String: String]] {
        try queue.sync { try commandRecords().suffix(limit).map { ["time": $0.time, "command": $0.label, "summary": $0.summary] } }
    }

    func exportCommandHistory() throws -> URL {
        try queue.sync {
            var lines = try commandRecords().map {
                "\($0.time)  \($0.label)" + ($0.summary == $0.label ? "" : " — " + $0.summary)
            }
            if lines.isEmpty { lines.append("No spoken commands recorded in this history yet.") }
            lines.append("\nEarlier events and technical details are in the diagnostic logs at \(directory.path).")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent("Command history.txt")
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    func flush() { queue.sync {} }
}
