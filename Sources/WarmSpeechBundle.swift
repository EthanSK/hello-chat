/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechBundle.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Validate a staged H Chat before executing its no-capture warm worker. The
// existing app's native designated requirement supplies signing trust across
// versions; an exact code hash and filesystem identity bind the chosen candidate.
// Inspect only; execution belongs to the guarded update owner. — GPT-6.1 Sol
import Foundation
import CryptoKit
import Security
import Darwin

enum WarmSpeechBundle {
    struct Identity {
        let bundle: URL
        let executable: URL
        let codeHash: Data
        let device: dev_t
        let inode: ino_t
        let identifier: String
        let version: String
        let build: Int64
        let catalog: SpeechModelCatalog

        func worker(requirement: SecRequirement) throws -> WorkerIdentity {
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            let values = try PropertyListSerialization.propertyList(from: boundedFile(contents.appendingPathComponent("Info.plist"), maximumBytes: 1_048_576), format: nil) as? [String: Any]
            guard values?["HChatSpeechProtocol"] as? Int == WarmSpeechProtocol.version,
                  values?["HChatSpeechExecutable"] as? String == WarmSpeechProtocol.executableName else { throw Failure.metadata }
            let helpers = contents.appendingPathComponent("Helpers", isDirectory: true)
            try realDirectory(helpers)
            let executable = helpers.appendingPathComponent(WarmSpeechProtocol.executableName)
            var info = stat()
            guard lstat(executable.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & 0o111 != 0 else { throw Failure.filesystem }
            let code = try staticCode(executable)
            let result = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement)
            guard result == errSecSuccess else { throw Failure.signature(result) }
            var signing: CFDictionary?
            let read = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signing)
            guard read == errSecSuccess, let fields = signing as? [CFString: Any],
                  fields[kSecCodeInfoIdentifier] as? String == identifier,
                  let hash = fields[kSecCodeInfoUnique] as? Data, hash.count == 20,
                  (fields[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]).isEmpty else { throw Failure.signature(read) }
            let worker = WorkerIdentity(executable: executable, codeHash: hash, device: info.st_dev, inode: info.st_ino)
            guard worker.stillAtSameExecutable(), stillAtSameExecutable() else { throw Failure.filesystem }
            return worker
        }

        func selection(model: String) throws -> WarmSpeechLease.Selection {
            try WarmSpeechBundle.selection(model: model, catalog: catalog)
        }

        func stillAtSameExecutable() -> Bool {
            var info = stat()
            return lstat(executable.path, &info) == 0 && info.st_dev == device && info.st_ino == inode
                && info.st_mode & S_IFMT == S_IFREG
        }
    }
    struct WorkerIdentity {
        let executable: URL
        let codeHash: Data
        let device: dev_t
        let inode: ino_t
        func stillAtSameExecutable() -> Bool {
            matchesExecutable(executable)
        }
        func matchesExecutable(_ path: URL) -> Bool {
            var info = stat()
            return path.isFileURL && lstat(path.path, &info) == 0 && info.st_dev == device && info.st_ino == inode
                && info.st_mode & S_IFMT == S_IFREG
        }
    }
    enum Failure: Error { case metadata, filesystem, signature(OSStatus) }

    // MOVED FROM Identity.selection. Preparation and next-launch adoption use
    // one fingerprint, without hashing model weights again during the handoff.
    static func selection(model: String, catalog: SpeechModelCatalog) throws -> WarmSpeechLease.Selection {
        guard let asset = catalog.assets[model] else { throw Failure.metadata }
        let pins: [String: Any] = ["id": asset.id, "repository": asset.repository,
            "revision": asset.revision, "subdirectory": asset.subdirectory,
            "files": asset.files, "sourcePaths": asset.sourcePaths]
        let bytes = try JSONSerialization.data(withJSONObject: pins, options: [.sortedKeys])
        let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return .init(model: model, modelFingerprint: fingerprint, computePolicy: .cpuAndNeuralEngine)
    }

    static func inspect(_ bundle: URL, requirement: SecRequirement, identifier: String) throws -> Identity {
        guard bundle.isFileURL, bundle.pathExtension == "app" else { throw Failure.filesystem }
        var directory = stat()
        guard lstat(bundle.path, &directory) == 0, directory.st_mode & S_IFMT == S_IFDIR else { throw Failure.filesystem }
        let canonical = bundle.resolvingSymlinksInPath().standardizedFileURL
        let contents = canonical.appendingPathComponent("Contents", isDirectory: true)
        let macros = contents.appendingPathComponent("MacOS", isDirectory: true)
        try realDirectory(contents); try realDirectory(macros)
        let metadataURL = contents.appendingPathComponent("Info.plist")
        let metadata = try boundedFile(metadataURL, maximumBytes: 1_048_576)
        guard let values = try PropertyListSerialization.propertyList(from: metadata, format: nil) as? [String: Any],
              values["CFBundleIdentifier"] as? String == identifier,
              let name = values["CFBundleExecutable"] as? String, !name.isEmpty, name != ".", name != "..",
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-")).contains($0) }),
              let version = values["CFBundleShortVersionString"] as? String, !version.isEmpty,
              let buildText = values["CFBundleVersion"] as? String,
              !buildText.isEmpty, buildText.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let build = Int64(buildText), build > 0 else { throw Failure.metadata }
        let executable = macros.appendingPathComponent(name)
        var info = stat()
        guard lstat(executable.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o111 != 0 else { throw Failure.filesystem }
        let code = try staticCode(canonical)
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        let result = SecStaticCodeCheckValidity(code, flags, requirement)
        guard result == errSecSuccess else { throw Failure.signature(result) }
        var signing: CFDictionary?
        let read = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signing)
        guard read == errSecSuccess, let fields = signing as? [CFString: Any],
              let hash = fields[kSecCodeInfoUnique] as? Data, hash.count == 20 else { throw Failure.signature(read) }
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try realDirectory(resources)
        let catalog = try SpeechModelCatalog(data: boundedFile(resources.appendingPathComponent("SpeechModels.json"), maximumBytes: 1_048_576))
        let identity = Identity(bundle: canonical, executable: executable, codeHash: hash, device: info.st_dev, inode: info.st_ino,
            identifier: identifier, version: version, build: build, catalog: catalog)
        guard identity.stillAtSameExecutable() else { throw Failure.filesystem }
        return identity
    }

    // Production callers derive this from their own running code, not a path
    // supplied through the agent-control request. The path form is for read-only
    // fixtures of the already installed app. — GPT-6.1 Sol
    static func ownRequirement() throws -> SecRequirement {
        var own: SecCode?, code: SecStaticCode?
        var result = SecCodeCopySelf(SecCSFlags(), &own)
        guard result == errSecSuccess, let own else { throw Failure.signature(result) }
        result = SecCodeCopyStaticCode(own, SecCSFlags(), &code)
        guard result == errSecSuccess, let code else { throw Failure.signature(result) }
        return try designatedRequirement(code)
    }
    static func referenceRequirement(_ bundle: URL) throws -> SecRequirement {
        try designatedRequirement(staticCode(bundle))
    }

    private static func staticCode(_ url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        let result = SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code)
        guard result == errSecSuccess, let code else { throw Failure.signature(result) }
        return code
    }
    private static func designatedRequirement(_ code: SecStaticCode) throws -> SecRequirement {
        var requirement: SecRequirement?
        let result = SecCodeCopyDesignatedRequirement(code, SecCSFlags(), &requirement)
        guard result == errSecSuccess, let requirement else { throw Failure.signature(result) }
        return requirement
    }
    private static func realDirectory(_ path: URL) throws {
        var info = stat()
        guard lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.filesystem }
    }
    private static func boundedFile(_ path: URL, maximumBytes: Int) throws -> Data {
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.filesystem }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= maximumBytes,
              let data = try handle.read(upToCount: maximumBytes + 1), data.count == info.st_size else { throw Failure.filesystem }
        return data
    }
}
