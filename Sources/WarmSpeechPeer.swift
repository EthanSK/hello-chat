/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechPeer.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Native peer identity for an app-owned local speech worker. The kernel's
// audit token binds code validation to a process lifetime, rather than a reusable
// PID or a caller-supplied path. No capability or audit token is logged. — GPT-6.1 Sol
import Foundation
import Security
import Darwin

enum WarmSpeechPeer {
    struct Identity {
        let pid: Int32
        let processVersion: UInt32
        let uid: uid_t
        let executable: URL
        let codeHash: Data
        var owner: WarmSpeechLease.Owner { .init(pid: pid, lifetime: UInt64(processVersion)) }
    }
    enum Failure: Error { case unavailable, untrusted }

    static func ownExecutable() throws -> URL {
        var code: SecCode?, staticCode: SecStaticCode?, path: CFURL?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyPath(staticCode, SecCSFlags(), &path) == errSecSuccess, let path else { throw Failure.unavailable }
        return (path as URL).standardizedFileURL
    }

    static func verified(_ socket: Int32, requirement: SecRequirement) throws -> Identity {
        var token = audit_token_t(), size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout<audit_token_t>.size else { throw Failure.unavailable }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess,
              let code, SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else { throw Failure.untrusted }
        var pid: pid_t = 0, pidSize = socklen_t(MemoryLayout<pid_t>.size)
        var uid: uid_t = 0, gid: gid_t = 0
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidSize) == 0,
              pid > 0, getpeereid(socket, &uid, &gid) == 0, uid == geteuid() else { throw Failure.untrusted }
        var path: CFURL?, info: CFDictionary?, staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyPath(staticCode, SecCSFlags(), &path) == errSecSuccess, let path,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [CFString: Any], let hash = info[kSecCodeInfoUnique] as? Data else { throw Failure.unavailable }
        // The public SDK getter extracts the kernel's process incarnation without
        // depending on the audit token's opaque internal layout. — GPT-6.1 Sol
        let version = UInt32(bitPattern: audit_token_to_pidversion(token))
        guard version != 0 else { throw Failure.unavailable }
        return Identity(pid: pid, processVersion: version, uid: uid, executable: path as URL, codeHash: hash)
    }
    static func ownRequirement() throws -> SecRequirement {
        try codeRequirement(hash: ownCodeHash())
    }
    // Extracted from ownRequirement so next-launch adoption can bind this
    // already running code without rescanning a sealed model bundle. — Codex
    static func ownCodeHash() throws -> Data {
        var code: SecCode?, info: CFDictionary?, staticCode: SecStaticCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [CFString: Any], let hash = info[kSecCodeInfoUnique] as? Data else { throw Failure.unavailable }
        return hash
    }
    static func codeRequirement(hash: Data) throws -> SecRequirement {
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        var requirement: SecRequirement?
        guard hash.count == 20, SecRequirementCreateWithString("cdhash H\"\(hex)\"" as CFString,
              SecCSFlags(), &requirement) == errSecSuccess, let requirement else { throw Failure.unavailable }
        return requirement
    }
}

enum WarmSpeechSocket {
    static func make() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw WarmSpeechChannel.Failure.system(errno) }
        var enabled: Int32 = 1
        // A later launched utility must not inherit a channel and keep a retired
        // listener alive. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            let error = errno; close(fd); throw WarmSpeechChannel.Failure.system(error)
        }
        return fd
    }
    static func bind(_ fd: Int32, path: String) throws {
        try address(path) { pointer, length in
            guard Darwin.bind(fd, pointer, length) == 0, listen(fd, 1) == 0 else { throw WarmSpeechChannel.Failure.system(errno) }
        }
    }
    static func connect(_ fd: Int32, path: String) throws {
        try address(path) { pointer, length in
            guard Darwin.connect(fd, pointer, length) == 0 else { throw WarmSpeechChannel.Failure.system(errno) }
        }
    }
    private static func address(_ path: String, perform: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw WarmSpeechChannel.Failure.invalidSize }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { try perform($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
