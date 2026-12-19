/*
 ============================================================================
 **MOVED FROM — MOVE HISTORY**
 2026-11-28, task 01a1f046-3f24-76c2-833d-80f22ec44dab — GPT-6.1 Sol.
 Swift port of the hit envelope, partials and loudness math in
 scripts/make-feedback-sounds.py. That producer still owns bundled WAV assets.
 New here: named-command identity, private stable recipe assignments and bounded
 in-memory runtime WAV generation; CustomPhrases.json is never rewritten.
 ============================================================================
 */
import Foundation
import CryptoKit
import SQLite3
import Darwin

enum CustomCommandSound {
    struct Identity: Equatable, Sendable {
        let name: String
        let executable: String
        let arguments: [String]
        let workingDirectory: String
        var control: String { "customScript." + name }
        // Keep the old per-name control for receipts and preference fallback. A separate namespace
        // lets two same-name script definitions own independent explicit choices. — GPT-6.1 Sol
        func preferenceControl() throws -> String { "customScriptIdentity.v1." + (try key()) }
        func key() throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["name": name, "executable": executable,
                "arguments": arguments, "workingDirectory": workingDirectory], options: [.sortedKeys, .withoutEscapingSlashes])
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }
    enum Failure: Error { case unsafeStore, unsupportedStore, database(Int32), exhausted }

    // One serial, private assignment owner. SQLite's unique identity and monotonic
    // ID avoid waveform-hash collisions and keep old defaults stable as scripts
    // are added/reordered. Existing mappings are read without another write.
    final class Store: @unchecked Sendable {
        private static let tableDefinition = "CREATE TABLE sounds(recipe INTEGER PRIMARY KEY AUTOINCREMENT CHECK(recipe BETWEEN 1 AND 4294967295), identity TEXT NOT NULL UNIQUE CHECK(length(identity)=64))"
        private let url: URL
        private let lock = NSLock()
        private var database: OpaquePointer?
        init(url: URL = AppPaths.support.appendingPathComponent("CustomCommandSounds/defaults-v1.sqlite3")) { self.url = url }
        deinit { if let database { sqlite3_close(database) } }

        func recipe(for identity: Identity) throws -> UInt32 {
            let key = try identity.key()
            lock.lock(); defer { lock.unlock() }
            try open()
            if let known = try lookup(key) { return known }
            try execute("BEGIN IMMEDIATE")
            var committed = false
            defer { if !committed { try? execute("ROLLBACK") } }
            if let known = try lookup(key) {
                try execute("COMMIT"); committed = true; return known
            }
            let statement = try prepare("INSERT INTO sounds(identity) VALUES (?)")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_bind_text(statement, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw Failure.database(sqlite3_errcode(database)) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.database(sqlite3_errcode(database)) }
            let value = sqlite3_last_insert_rowid(database)
            guard value > 0, value <= Int64(UInt32.max) else { throw Failure.exhausted }
            try execute("COMMIT"); committed = true
            return UInt32(value)
        }

        private func open() throws {
            if database != nil { return }
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var directoryInfo = stat()
            guard lstat(directory.path, &directoryInfo) == 0, directoryInfo.st_mode & S_IFMT == S_IFDIR,
                  directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o077 == 0 else { throw Failure.unsafeStore }
            let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw Failure.unsafeStore }
            var original = stat()
            let safe = fstat(fd, &original) == 0 && original.st_mode & S_IFMT == S_IFREG && original.st_uid == getuid()
                && original.st_mode & 0o077 == 0 && original.st_nlink == 1
            close(fd)
            guard safe else { throw Failure.unsafeStore }
            var handle: OpaquePointer?
            let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
            guard code == SQLITE_OK, let handle else {
                if let handle { sqlite3_close(handle) }; throw Failure.database(code)
            }
            database = handle
            do {
                var current = stat()
                guard lstat(url.path, &current) == 0, current.st_dev == original.st_dev, current.st_ino == original.st_ino else { throw Failure.unsafeStore }
                // This is feedback after an accepted command, never a reason to
                // hold recognition/UI behind another process's database lock.
                sqlite3_busy_timeout(handle, 0)
                let version = try scalar("PRAGMA user_version")
                if version == 0 {
                    guard try scalar("SELECT count(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'") == 0 else { throw Failure.unsupportedStore }
                    try execute("BEGIN IMMEDIATE")
                    do {
                        try execute(Self.tableDefinition)
                        try execute("PRAGMA user_version=1")
                        try execute("COMMIT")
                    } catch { try? execute("ROLLBACK"); throw error }
                } else if version != 1 { throw Failure.unsupportedStore }
                let schema = try prepare("SELECT sql FROM sqlite_master WHERE type='table' AND name='sounds'")
                defer { sqlite3_finalize(schema) }
                guard sqlite3_step(schema) == SQLITE_ROW, let text = sqlite3_column_text(schema, 0),
                      String(cString: text) == Self.tableDefinition,
                      try scalar("SELECT count(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' AND name!='sounds'") == 0 else { throw Failure.unsupportedStore }
            } catch {
                sqlite3_close(handle); database = nil; throw error
            }
        }
        private func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            let code = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
            guard code == SQLITE_OK, let statement else {
                if let statement { sqlite3_finalize(statement) }; throw Failure.database(code)
            }
            return statement
        }
        private func scalar(_ sql: String) throws -> Int64 {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw Failure.database(sqlite3_errcode(database)) }
            return sqlite3_column_int64(statement, 0)
        }
        private func execute(_ sql: String) throws {
            let code = sqlite3_exec(database, sql, nil, nil, nil)
            guard code == SQLITE_OK else { throw Failure.database(code) }
        }
        private func lookup(_ key: String) throws -> UInt32? {
            let statement = try prepare("SELECT recipe FROM sounds WHERE identity=?")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_bind_text(statement, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw Failure.database(sqlite3_errcode(database)) }
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return nil }
            guard code == SQLITE_ROW else { throw Failure.database(code) }
            let value = sqlite3_column_int64(statement, 0)
            guard value > 0, value <= Int64(UInt32.max) else { throw Failure.unsupportedStore }
            return UInt32(value)
        }
    }

    // A bijection preserves unique allocated IDs while spreading adjacent IDs
    // into different notes/rhythms. Each byte chooses pitch, length and timbre.
    static func notes(for recipe: UInt32) -> [UInt8] {
        var value = recipe
        value ^= value >> 16; value &*= 0x7feb352d
        value ^= value >> 15; value &*= 0x846ca68b
        value ^= value >> 16
        return (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    // Refactor of existing make-feedback-sounds.py hits/envelope/loudness math;
    // newly applied to stable four-note runtime recipes. Native Swift port of its
    // pattern. The Python producer remains the original for bundled cues;
    // runtime custom recipes are a separate, bounded no-file-output contract.
    static func wave(recipe: UInt32, level: Double) -> Data {
        let rate = 44_100
        let partials: [[(Double, Double)]] = [[(1, 1), (3, 0.3), (5, 0.12)],
            [(1, 1), (2.76, 0.45), (5.4, 0.15)], [(1, 1), (2, 0.35), (3, 0.1)], [(1, 1), (1.5, 0.24)]]
        var samples: [Double] = []
        for byte in notes(for: recipe) {
            let frequency = 261.63 * pow(2, Double(byte & 15) / 12)
            let duration = 0.055 + Double((byte >> 4) & 3) * 0.012
            let shape = partials[Int(byte >> 6)]
            for index in 0..<Int(Double(rate) * duration) {
                let age = Double(index) / Double(rate)
                let envelope = min(1, age / 0.002, (duration - age) / 0.012) * exp(-age * 18)
                let value = shape.reduce(0.0) { $0 + $1.1 * sin(2 * Double.pi * frequency * $1.0 * age) }
                samples.append(envelope * value)
            }
            samples.append(contentsOf: repeatElement(0, count: Int(Double(rate) * 0.012)))
        }
        let measured = loudness(samples, rate: rate)
        let peak = samples.map(abs).max() ?? 1
        let requested = level.isFinite && level > 0 ? level : 0.1
        let scale = min(requested / max(measured, 0.0001), 0.6 / max(peak, 0.0001))
        var pcm = samples.map { Int16((max(-1, min(1, $0 * scale)) * 32767).rounded()).littleEndian }
        let count = UInt32(pcm.count * 2)
        var output = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { var little = value.littleEndian; withUnsafeBytes(of: &little) { output.append(contentsOf: $0) } }
        append(count + 36); output.append(Data("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16)); output.append(Data("data".utf8)); append(count)
        pcm.withUnsafeMutableBytes { output.append(contentsOf: $0) }
        return output
    }
    static func loudness(_ samples: [Double], rate: Int = 44_100) -> Double {
        let window = rate / 10
        return stride(from: 0, to: max(1, samples.count - window + 1), by: window / 4).map { start in
            (samples[start..<min(samples.count, start + window)].reduce(0) { $0 + $1 * $1 } / Double(window)).squareRoot()
        }.max() ?? 0
    }
    static func referenceLevel(_ data: Data?) -> Double {
        guard let data, data.count > 44, String(decoding: data.prefix(4), as: UTF8.self) == "RIFF",
              String(decoding: data[8..<12], as: UTF8.self) == "WAVE",
              String(decoding: data[36..<40], as: UTF8.self) == "data" else { return 0.1 }
        let bytes = [UInt8](data.dropFirst(44))
        let samples = stride(from: 0, to: bytes.count - 1, by: 2).map {
            Double(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32767
        }
        let measured = loudness(samples)
        return measured.isFinite && measured > 0 ? measured : 0.1
    }
}

// The existing command schema stays unchanged; its saved name and action own the cue.
extension CustomScriptPhrases.Command {
    // Group placement and aliases are excluded: spelling edits retain the named action's cue.
    // A changed executable/argument definition is a different action.
    var soundIdentity: CustomCommandSound.Identity {
        // A tool and its fixed input distinguish actions on the same server.
        let role = mcp.map { ["mcp", $0.name, $0.input] } ?? []
        return .init(name: name, executable: mcp == nil ? executable : "mcp:" + executable,
                     arguments: role + (arguments ?? []), workingDirectory: workingDirectory ?? "")
    }
}
