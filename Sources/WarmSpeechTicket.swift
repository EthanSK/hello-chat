// One private, bounded handoff receipt for the next normal app launch. It stores
// signed code/model/process identities, never preferences, phrases or audio.
// Exclusive atomic publication and exact-file removal preserve foreign/recovery
// state instead of overwriting it. — GPT-6.1 Sol
import Foundation
import Darwin

struct WarmSpeechTicket: Codable, Equatable, Sendable {
    struct DirectoryIdentity: Codable, Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        init(_ info: stat) { device = UInt64(UInt32(bitPattern: info.st_dev)); inode = UInt64(info.st_ino) }
    }
    let version: Int
    let bootSession: String
    let transaction: UUID
    let applicationCodeHash: Data
    let workerCodeHash: Data
    let worker: WarmSpeechLease.Owner
    let selection: WarmSpeechLease.Selection
    let endpointDirectory: URL
    let directoryIdentity: DirectoryIdentity
    let created: Double
    let expires: Double

    init(transaction: UUID, applicationCodeHash: Data, workerCodeHash: Data,
         worker: WarmSpeechLease.Owner, selection: WarmSpeechLease.Selection,
         endpointDirectory: URL, directoryIdentity: DirectoryIdentity, created: Double, expires: Double) {
        version = WarmSpeechProtocol.version
        bootSession = Self.currentBootSession
        self.transaction = transaction; self.applicationCodeHash = applicationCodeHash; self.workerCodeHash = workerCodeHash
        self.worker = worker; self.selection = selection; self.endpointDirectory = endpointDirectory
        self.directoryIdentity = directoryIdentity; self.created = created; self.expires = expires
    }
    func isFresh(at now: Double) -> Bool {
        bootSession == Self.currentBootSession && !bootSession.isEmpty && now.isFinite && now >= created && now < expires
    }
    // Monotonic timestamps and kernel PID versions are meaningful within one
    // boot. A saved receipt must never appear fresh after a machine restart.
    // Read native metadata only when the update/ticket path actually needs it.
    static let currentBootSession: String = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1, size <= 128 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0,
              bytes.contains(0), let uuid = UUID(uuidString: String(cString: bytes)) else { return "" }
        return uuid.uuidString
    }()
    func validate() throws {
        // Compare the producer's forward deadline directly: subtraction can
        // round an exact ten-minute interval above 600 at short uptimes.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        guard version == WarmSpeechProtocol.version, UUID(uuidString: bootSession) != nil,
              applicationCodeHash.count == 20, workerCodeHash.count == 20,
              worker.pid > 0, worker.lifetime > 0, worker.lifetime <= UInt64(UInt32.max),
              SpeechModelPath.isSafe(selection.model), !selection.model.contains("/"),
              selection.modelFingerprint.utf8.count == 64,
              selection.modelFingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              created.isFinite, expires.isFinite, created >= 0, expires > created, expires <= created + 600,
              endpointDirectory.isFileURL, endpointDirectory.deletingLastPathComponent().path == "/private/tmp",
              endpointDirectory.lastPathComponent.hasPrefix("hchat-speech-"), endpointDirectory.lastPathComponent.hasSuffix(".noindex"),
              UUID(uuidString: String(endpointDirectory.lastPathComponent.dropFirst("hchat-speech-".count).dropLast(".noindex".count))) != nil,
              directoryIdentity.inode > 0 else { throw WarmSpeechTicketStore.Failure.invalid }
    }
    func hasSameEndpointDirectory() -> Bool {
        var info = stat()
        return lstat(endpointDirectory.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == geteuid() && info.st_mode & 0o777 == 0o700 && DirectoryIdentity(info) == directoryIdentity
    }
}

struct WarmSpeechTicketStore: Sendable {
    struct Stored: Sendable {
        let ticket: WarmSpeechTicket
        fileprivate let device: dev_t
        fileprivate let inode: ino_t
        fileprivate let data: Data
    }
    enum Failure: Error { case invalid, foreign, system(Int32) }
    let directory: URL
    var path: URL { directory.appendingPathComponent("next.json") }

    // This method does not create a folder or touch signing/model state. Normal
    // starts without a ticket incur only this file-existence lookup. — GPT-6.1 Sol
    var hasTicket: Bool {
        var info = stat()
        return lstat(path.path, &info) == 0
    }

    func read() throws -> Stored {
        try locked { try readFile() }
    }

    private func readFile() throws -> Stored {
        try validateDirectory()
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.system(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o777 == 0o600, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 65_536,
              let data = try handle.read(upToCount: 65_537), data.count == info.st_size else { throw Failure.foreign }
        let ticket = try JSONDecoder().decode(WarmSpeechTicket.self, from: data)
        try ticket.validate()
        return .init(ticket: ticket, device: info.st_dev, inode: info.st_ino, data: data)
    }

    func publish(_ ticket: WarmSpeechTicket) throws -> Stored {
        try ticket.validate()
        guard ticket.hasSameEndpointDirectory(), ticket.isFresh(at: ProcessInfo.processInfo.systemUptime) else { throw Failure.invalid }
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            guard errno == ENOENT else { throw Failure.system(errno) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try validateDirectory()
        return try locked { try publishFile(ticket) }
    }

    private func publishFile(_ ticket: WarmSpeechTicket) throws -> Stored {
        let data = try JSONEncoder().encode(ticket)
        guard data.count <= 65_536 else { throw Failure.invalid }
        let temporary = directory.appendingPathComponent(".publishing-" + UUID().uuidString)
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.system(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { unlink(temporary.path) }
        try handle.write(contentsOf: data)
        guard fsync(fd) == 0 else { throw Failure.system(errno) }
        // Native exclusive rename makes publication one atomic operation and
        // refuses any existing receipt or foreign file. — GPT-6.1 Sol
        guard renamex_np(temporary.path, path.path, UInt32(RENAME_EXCL)) == 0 else { throw Failure.system(errno) }
        let result = try readFile()
        guard result.ticket == ticket else { throw Failure.invalid }
        return result
    }

    func remove(_ stored: Stored) throws {
        try locked {
            let current = try readFile()
            guard current.device == stored.device, current.inode == stored.inode, current.data == stored.data else { throw Failure.foreign }
            guard unlink(path.path) == 0 else { throw Failure.system(errno) }
        }
    }

    private func validateDirectory() throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              info.st_mode & 0o777 == 0o700 else { throw Failure.foreign }
    }

    // Serialize this managed receipt across old/new app processes. A busy lock
    // refuses promptly rather than blocking normal listening on filesystem IO.
    // The app's existing Diagnostics uses the same native flock boundary. — GPT-6.1 Sol
    private func locked<T>(_ operation: () throws -> T) throws -> T {
        try validateDirectory()
        let fd = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.system(errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o777 == 0o600, info.st_nlink == 1 else { throw Failure.foreign }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.system(errno) }
        defer { flock(fd, LOCK_UN) }
        return try operation()
    }
}
