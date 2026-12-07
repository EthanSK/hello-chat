// "Last updated" (Ethan's request, relayed 6 December 2026): "after the build number,
// show a 'Last updated' label followed by the date and time so he can tell when this
// Mac actually got the update ... Keep it stable across restarts; do not substitute the
// app launch time or upstream build timestamp ... a truthful unavailable state for older
// installs without verifiable timestamps. Include both local warm and normal updater
// installation paths."
//
// Review findings this file answers (7 December 2026):
// - P2 (Codex root): "Require a proven replacement minute; show 'Unavailable'
//   otherwise." A changed code hash proves the build was replaced, but not WHEN.
// - P2 (GPT-6.2 Astra, confirmed by root): "Date can belong to an older installation."
//   Reinstalling identical code at the same path kept the first install's minute, so
//   every record is now bound to the actual app folder (its disk and file ID).
//
// How it works, with no helper process, installer change or Sparkle internals:
// 1. Handover note: "not before". When the running build exits FOR AN INSTALL (a local
//    warm update Quit, Sparkle's Install and Relaunch, or Sparkle's install-on-quit), it
//    writes one small note: its own identity, including the app folder it runs from,
//    the build the installer said it will install, and the moment it exits. Both
//    installers swap only after the old process has gone, so the swap cannot be earlier
//    than this time. If the app folder was already replaced while this build ran, no
//    note is written, because something else installed it.
// 2. On local APFS use the incoming directory’s status-change timestamp for
//    the replacement. This stamp occurs inside the syscall, not necessarily after
//    it returns. Process start and observation provide other bounds. — GPT-6.2 Astra
//    - the app folder's change time (ctime), only on a local APFS disk, where the warm
//      installer's rename and Sparkle's atomic swap both set it at the swap (measured
//      on 7 December 2026: 60 of 60 swaps and 60 of 60 renames by Astra, plus Opus);
//    - this process's start time, kept by the kernel;
//    - the current time, read after the other two.
//    Compare the earliest placement evidence with the outgoing minute. Any of
//    these samples in the future makes the result unreliable.
//    The exit also records the boot session and a clock that keeps counting through
//    sleep. In the same boot, the wall clock must have advanced with it (within 0.5 s
//    even after a long delay), or the clock was changed and nothing is proven. After a restart there
//    is no shared clock, so only the folder stamp taken before this boot can close
//    the interval; the process start and current time after a restart never do.
// 3. Proof. A minute is recorded only when ALL of these hold; anything else reads
//    "Unavailable":
//    - a different app folder (a new installation) now sits at the same path on the
//      same Mac, running different code;
//    - its build is the one the installer named, strictly newer than the old one, and
//      for a local warm install its version and signed code are exactly the prepared
//      candidate's;
//    - "not before" and "not after" are in order and fall in the same minute.
//    The same folder and code means the install did not happen or was rolled back, so
//    the note is dropped and the earlier record stays.
// 4. Display. The record is shown only while the running build, code, path, Mac AND
//    app folder all still match, and its minute is not in the future. A same-code copy
//    of the app is a new folder, so it can never inherit an earlier install's minute.
//    Launch time and build time are never displayed, so restarts never change the value.
//
// Coverage limit, stated plainly: a build installed by something that skips step 1 (an
// older build without this file, a manual copy, a crash during install), or whose
// evidence cannot pin one minute, shows "Unavailable". It never shows a guessed minute.
// — Claude Opus 5.5
import CryptoKit
import Darwin
import Foundation
import MachO
import Security

enum InstalledBuildRecord {
    /// Which installer took over. Every method is confirmed the same way by the next
    /// build at launch.
    enum Method: String, Codable { case localWarm, sparkle }

    /// One installation of the app as this Mac sees it. `codeHash` is the signed code
    /// directory hash (cdhash). `volume` and `inode` identify the app FOLDER itself, the
    /// same idea as WarmSpeechTicket.DirectoryIdentity. The volume UUID replaces st_dev
    /// because this record must survive restarts, and st_dev is assigned at mount.
    /// Every install (warm rename, Sparkle swap, manual copy) puts a new folder with a
    /// new file ID at the path; an ordinary restart keeps the same one.
    struct Identity: Codable, Equatable {
        var appPath: String
        var host: String        // SHA-256 of this Mac's host UUID; the raw UUID is never stored
        var version: String     // CFBundleShortVersionString
        var build: String       // CFBundleVersion
        var codeHash: String    // lowercase hex cdhash
        var volume: String = "" // UUID of the disk holding the app folder
        var inode: UInt64 = 0   // the app folder's file ID on that disk

        /// Empty values come only from older fixtures or failed reads; they never prove anything.
        var hasFolder: Bool { !volume.isEmpty && inode != 0 }
        func sameInstallation(as other: Identity) -> Bool { hasFolder && self == other }
    }

    /// Written by the EXITING build. `exitedAt` is UTC seconds since 1970.
    struct Handover: Codable, Equatable {
        var previous: Identity
        var exitedAt: Double
        var method: Method
        var expectedBuild: String?    // the build the installer said it will install
        var expectedVersion: String?  // known for local warm installs; nil for Sparkle
        var expectedCodeHash: String? // the prepared warm candidate's cdhash; nil for Sparkle
        var bootSession: String?      // kern.bootsessionuuid at the exit
        var exitedMonotonic: Double?  // CLOCK_MONOTONIC seconds at the exit (counts through sleep)
    }

    /// The clocks at the moment of reading. `monotonic` counts through sleep but has no
    /// meaning across a restart; `bootSession` tells the two apart. `bootTime` is when
    /// this boot started, in wall-clock seconds.
    struct Clock: Equatable {
        var bootSession: String
        var monotonic: Double
        var bootTime: Double
    }

    /// APFS stamps the rename itself. A subsequent metadata change can move
    /// this stamp later. The kernel process start also bounds the placement.
    /// nil means "not observed"; the current time is always used as well.
    struct Placement: Equatable {
        var bundleChanged: Double?  // the app folder's ctime; rename and swap set it
        var processStart: Double?   // when the kernel started this process

        init(bundleChanged: Double? = nil, processStart: Double? = nil) {
            self.bundleChanged = bundleChanged
            self.processStart = processStart
        }
    }

    /// Written by the NEW build once it has proved the install minute at launch.
    /// The swap happened between `notBefore` and `notAfter`, and both lie in one minute.
    struct Installed: Codable, Equatable {
        var identity: Identity
        var notBefore: Double   // the old build's exit
        var notAfter: Double    // the earliest placement evidence
        var method: Method
    }

    struct File: Codable, Equatable {
        var schema = 2          // 2: identities include the app folder
        var installed: Installed?
        var handover: Handover?
    }

    static let schema = 2

    static var defaultURL: URL { AppPaths.support.appendingPathComponent("installed-build.json") }

    // MARK: Pure rules (unit tested with injected identity, clock, evidence and file)

    /// Runs once at launch, before anything is displayed. Consumes a handover note
    /// that belongs to this app path and Mac, and returns a time inside the proven
    /// install minute for the running installation, or nil for "Unavailable".
    @discardableResult
    static func reconcile(running: Identity, now: Double, placement: Placement = Placement(),
                          clock: Clock? = nil, url: URL) -> Double? {
        guard running.hasFolder else { return nil }
        var file = load(url) ?? File()
        // A note from another path or Mac (for example a development build run from a
        // build folder) is left for its own app and never consumed here.
        if let note = file.handover, note.previous.appPath == running.appPath,
           note.previous.host == running.host {
            file.handover = nil
            if note.previous.sameInstallation(as: running) {
                // The installer did not replace this folder, or rolled back to it.
                // Keep whatever earlier record still matches.
            } else if isExpectedInstall(of: running, after: note),
                      let proven = provenInterval(notBefore: note.exitedAt, now: now, placement: placement),
                      clockHeld(from: note, to: clock, now: now, closedBy: proven.notAfter, placement: placement) {
                file.installed = Installed(identity: running, notBefore: proven.notBefore,
                                           notAfter: proven.notAfter, method: note.method)
            } else {
                // A different folder or code arrived without evidence that pins one
                // minute (including a same-code reinstall). Never guess a time.
                file.installed = nil
            }
            // A failed write would leave the note for the next launch, whose later
            // clock could give a different answer. Show nothing rather than a value
            // that may not survive a restart.
            do { try save(file, to: url) } catch { return nil }
        }
        return confirmedTime(in: file, running: running, now: now)
    }

    /// The running installation is the one the installer said it would install: a new
    /// folder with different code at the same path and Mac, the named build (and
    /// version, when known), strictly newer than the build that exited. A downgrade, a
    /// re-signed build with the same number or an unnamed target reads "Unavailable".
    static func isExpectedInstall(of running: Identity, after note: Handover) -> Bool {
        let previous = note.previous
        guard previous.hasFolder, running.hasFolder,
              running.volume != previous.volume || running.inode != previous.inode,
              running.codeHash != previous.codeHash,
              let expected = note.expectedBuild, expected == running.build,
              note.expectedVersion.map({ $0 == running.version }) ?? true,
              // A local warm install always knows its exact code; Sparkle's feed does not.
              note.expectedCodeHash.map({ $0 == running.codeHash }) ?? (note.method == .sparkle),
              let new = Int64(running.build), let old = Int64(previous.build), new > old else { return false }
        return true
    }

    /// The swap happened no earlier than the old build's exit and no later than the
    /// earliest placement evidence. Returns that interval only when it is consistent
    /// and lies inside one minute.
    static func provenInterval(notBefore: Double, now: Double, placement: Placement) -> (notBefore: Double, notAfter: Double)? {
        let samples = [placement.bundleChanged, placement.processStart].compactMap { $0 }
        guard notBefore.isFinite, notBefore > 0, now.isFinite,
              samples.allSatisfy({ $0.isFinite && $0 <= now }),
              // `now` is read after the other samples. A sample later than it means the
              // clock stepped backwards while reading, so none of them can be trusted.
              case let notAfter = (samples + [now]).min()!,
              // Evidence earlier than the exit contradicts the order of events: the
              // clock moved backwards, or something swapped the app while the old
              // build was still running. Either way the minute is not proven.
              notAfter >= notBefore,
              sameMinute(notBefore, notAfter) else { return nil }
        return (notBefore, notAfter)
    }

    /// The wall clock behind the interval was not changed (review finding 4, GPT-6.2
    /// Astra). Same boot: the wall clock advanced with the sleep-inclusive monotonic
    /// clock since the exit. Darwin CLOCK_MONOTONIC tracks the same normal
    /// slew as wall time. Bound sample skew independently of elapsed days.
    /// Different boot: the monotonic clock
    /// restarted, so only the folder stamp from before this boot may close the
    /// interval, keeping both ends inside the earlier boot. Missing clocks prove nothing.
    static func clockHeld(from note: Handover, to clock: Clock?, now: Double, closedBy notAfter: Double,
                          placement: Placement) -> Bool {
        guard let clock, let exitBoot = note.bootSession, !exitBoot.isEmpty, !clock.bootSession.isEmpty,
              let exitMonotonic = note.exitedMonotonic, exitMonotonic.isFinite, clock.monotonic.isFinite,
              clock.bootTime.isFinite else { return false }
        if exitBoot == clock.bootSession {
            let elapsed = clock.monotonic - exitMonotonic
            return elapsed >= 0 && abs((now - note.exitedAt) - elapsed) <= 0.5
        }
        guard let stamp = placement.bundleChanged else { return false }
        return stamp == notAfter && stamp < clock.bootTime
    }

    /// Minute boundaries are the same instants in UTC and in every local time zone in
    /// use, because all current zone offsets are whole minutes (in fact multiples of
    /// 15). So one UTC minute is exactly one displayed local minute.
    static func sameMinute(_ a: Double, _ b: Double) -> Bool {
        (a / 60).rounded(.down) == (b / 60).rounded(.down)
    }

    /// Called only from the termination path, and only when this exit hands over to
    /// an installer. Replaces any older note; the newest exit is the one that installed.
    static func noteHandover(running: Identity, method: Method, expectedBuild: String?,
                             expectedVersion: String? = nil, expectedCodeHash: String? = nil,
                             clock: Clock? = nil, now: Double, url: URL) {
        guard running.hasFolder else { return }
        var file = load(url) ?? File()
        file.handover = Handover(previous: running, exitedAt: now, method: method,
                                 expectedBuild: expectedBuild, expectedVersion: expectedVersion,
                                 expectedCodeHash: expectedCodeHash, bootSession: clock?.bootSession,
                                 exitedMonotonic: clock?.monotonic)
        try? save(file, to: url)
    }

    /// Rechecks the stored proof when the launch reconciles it, so a copied or older file,
    /// or one read on a clock that is now behind it, can never display an unproven minute.
    static func confirmedTime(in file: File?, running: Identity, now: Double) -> Double? {
        guard let installed = file?.installed, installed.identity.sameInstallation(as: running),
              installed.notBefore.isFinite, installed.notBefore > 0, installed.notAfter.isFinite,
              installed.notAfter >= installed.notBefore, now.isFinite, installed.notAfter <= now,
              sameMinute(installed.notBefore, installed.notAfter) else { return nil }
        return installed.notBefore
    }

    /// One formatter for every surface: local date and time in the user's locale and
    /// time zone, to the minute, for example "7 Dec 2026 at 15:43" on a UK Mac.
    static func displayText(_ installedAt: Double?, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        guard let installedAt else { return "Unavailable" }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = timeZone
        style.locale = locale
        return Date(timeIntervalSince1970: installedAt).formatted(style)
    }

    // MARK: Storage (private 0600 file in the 0700 support folder)

    /// Reads only a small regular file owned by this user that nobody else can write,
    /// opened without following a link. Anything else, or a newer schema, is absent.
    /// This is hygiene for display evidence, not protection against this user's own code.
    static func load(_ url: URL) -> File? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o022 == 0, info.st_size <= 64 * 1024,
              let data = try? handle.read(upToCount: 64 * 1024 + 1), data.count <= 64 * 1024,
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.schema == schema else { return nil }
        return file
    }

    static func save(_ file: File, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(file).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Live app wiring

    /// This process's installation, read once at launch. nil means "Unavailable".
    static let launchIdentity: Identity? = current()

    /// Computed once per process on first use. HelloChatApp.init touches it so the
    /// handover is consumed at launch even if no window shows the value. The clocks are
    /// read after the placement evidence, as provenInterval requires, and the monotonic
    /// and wall clocks back to back so their difference means something.
    static let atLaunch: Double? = {
        guard let running = launchIdentity else { return nil }
        let placement = livePlacement(appPath: running.appPath)
        let clock = liveClock()
        return reconcile(running: running, now: Date().timeIntervalSince1970,
                         placement: placement, clock: clock, url: defaultURL)
    }()

    static var atLaunchText: String { displayText(atLaunch) }

    /// Writes the note only if the app folder at the path is still the one this build
    /// launched from. If it was replaced while this build ran, this exit did not hand
    /// over to that install, so no note is written.
    static func noteHandover(method: Method, expectedBuild: String?, expectedVersion: String? = nil,
                             expectedCodeHash: Data? = nil) {
        guard let running = launchIdentity,
              let folder = folderIdentity(running.appPath),
              folder.volume == running.volume, folder.inode == running.inode else { return }
        let clock = liveClock()
        noteHandover(running: running, method: method, expectedBuild: expectedBuild,
                     expectedVersion: expectedVersion,
                     expectedCodeHash: expectedCodeHash.map { $0.map { String(format: "%02x", $0) }.joined() },
                     clock: clock, now: Date().timeIntervalSince1970, url: defaultURL)
    }

    /// The boot session, the sleep-inclusive monotonic clock and this boot's start time.
    /// nil if any read fails, which leaves the next launch unable to prove a minute.
    /// Boot identity comes from the existing warm-update reader; only the two clock
    /// observations are specific to this installation-date proof.
    static func liveClock() -> Clock? {
        // The warm handoff already owns this process-lifetime boot identity. Reuse its
        // native reader rather than maintain a second boot-UUID implementation. — GPT-6.1 Sol
        let session = WarmSpeechTicket.currentBootSession
        guard !session.isEmpty else { return nil }
        var boot = timeval(), bootSize = MemoryLayout<timeval>.size
        var request: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&request, u_int(request.count), &boot, &bootSize, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        let monotonic = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
        guard monotonic > 0 else { return nil }
        return Clock(bootSession: session, monotonic: monotonic,
                     bootTime: Double(boot.tv_sec) + Double(boot.tv_usec) / 1e6)
    }

    /// nil when the bundle has no version (a bare test binary), any identity cannot be
    /// read, the running code is not the executable inside this exact app folder, or
    /// the folder changed while it was being read. All mean "Unavailable".
    static func current(bundle: Bundle = .main) -> Identity? {
        let path = bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard let before = folderIdentity(path),
              let info = bundle.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              let executable = bundle.executableURL?.resolvingSymlinksInPath().standardizedFileURL,
              executable.path.hasPrefix(path + "/"), runningImageIs(executable.path),
              let codeHash = ownCodeHash(), let host = hostDigest(),
              let after = folderIdentity(path), after == before else { return nil }
        return Identity(appPath: path, host: host, version: version, build: build, codeHash: codeHash,
                        volume: before.volume, inode: before.inode)
    }

    /// The app folder's disk UUID and file ID; nil unless it is a real folder.
    static func folderIdentity(_ path: String) -> (volume: String, inode: UInt64)? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let volume = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
              !volume.isEmpty else { return nil }
        return (volume, UInt64(info.st_ino))
    }

    /// True when the kernel's record of the file mapped as this process's main image is
    /// the file now at `path` (same device and file ID). This ties the running code, and
    /// its kernel start time, to the app folder that holds that file.
    static func runningImageIs(_ path: String) -> Bool {
        guard let header = _dyld_get_image_header(0) else { return false }
        var region = proc_regionwithpathinfo()
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDREGIONPATHINFO, UInt64(UInt(bitPattern: header)), &region, size) == size
        else { return false }
        var disk = stat()
        let mapped = region.prp_vip.vip_vi.vi_stat
        return lstat(path, &disk) == 0 && disk.st_mode & S_IFMT == S_IFREG
            && UInt64(UInt32(bitPattern: disk.st_dev)) == UInt64(mapped.vst_dev)  // vst_dev is already unsigned
            && UInt64(disk.st_ino) == UInt64(mapped.vst_ino)
    }

    /// Reads the kernel's own records. Either value may be missing; a missing value
    /// only makes the proof harder, never easier, because `now` still bounds it.
    /// The folder's ctime is used only on a local APFS disk, where the installers'
    /// rename and swap were measured to set it; elsewhere it could be an older stamp.
    static func livePlacement(appPath: String) -> Placement {
        var volume = statfs()
        let isLocalAPFS = statfs(appPath, &volume) == 0 && volume.f_flags & UInt32(MNT_LOCAL) != 0
            && withUnsafeBytes(of: volume.f_fstypename) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) } == "apfs"
        var status = stat()
        let changed = isLocalAPFS && lstat(appPath, &status) == 0
            ? Double(status.st_ctimespec.tv_sec) + Double(status.st_ctimespec.tv_nsec) / 1e9 : nil
        var process = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var request: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let started = sysctl(&request, u_int(request.count), &process, &size, nil, 0) == 0 && size > 0
            ? Double(process.kp_proc.p_un.__p_starttime.tv_sec) + Double(process.kp_proc.p_un.__p_starttime.tv_usec) / 1e6
            : nil
        return Placement(bundleChanged: changed, processStart: started)
    }

    // Same reading as WarmSpeechPeer.ownCodeHash, kept local so this display code does
    // not depend on the speech update types.
    private static func ownCodeHash() -> String? {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let hash = (info as? [CFString: Any])?[kSecCodeInfoUnique] as? Data, !hash.isEmpty else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    private static func hostDigest() -> String? {
        var uuid = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 0, tv_nsec: 0)
        guard gethostuuid(&uuid, &wait) == 0 else { return nil }
        return SHA256.hash(data: Data(uuid)).map { String(format: "%02x", $0) }.joined()
    }
}
