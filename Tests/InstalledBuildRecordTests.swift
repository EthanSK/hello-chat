// "Last updated" rules with injected identity, clock, placement evidence and file. No
// app, installer or Sparkle is launched. Each case names the user-visible promise it
// protects. The label may show a minute only when that minute is proven for THIS
// installation of the app (review findings P2, 7 December 2026); otherwise it reads
// "Unavailable". Cases marked [Astra] port GPT-6.2 Astra's retained R2 review checks
// (last-updated-r2-astra-review.noindex/Review.swift) to folder-bound identities.
// Unless a case says otherwise, every exit and launch reads one consistent clock in
// one boot session, so the clock-continuity rule passes. — Claude Opus 5.5
import Darwin
import Foundation

@main struct InstalledBuildRecordTests {
    typealias R = InstalledBuildRecord

    /// One installation: `folder` is the app folder's file ID, which every install changes.
    static func identity(_ build: String, hash: String, folder: UInt64, path: String = "/Applications/HelloChat.app",
                         host: String = "host-a", version: String? = nil) -> R.Identity {
        .init(appPath: path, host: host, version: version ?? "1.11.\(build)", build: build, codeHash: hash,
              volume: "VOLUME-A", inode: folder)
    }

    static func placed(_ changed: Double?, started: Double? = nil) -> R.Placement {
        .init(bundleChanged: changed, processStart: started)
    }

    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("HelloChatLastUpdated-\(UUID())")
        defer { try? fm.removeItem(at: folder) }
        var caseNumber = 0
        func freshURL() -> URL { caseNumber += 1; return folder.appendingPathComponent("case\(caseNumber)/installed-build.json") }

        let old = identity("1247", hash: "aa", folder: 100)
        let new = identity("1248", hash: "bb", folder: 200)
        let exit = 1_796_660_000.0          // the old build's exit: 20 s into a UTC minute
        let days = 3 * 86_400.0
        // One boot that started well before these times; the monotonic clock counts from it.
        let bootTime = 1_790_000_000.0
        func clock(_ wall: Double, boot: String = "BOOT-A", drift: Double = 0, started: Double = bootTime) -> R.Clock {
            .init(bootSession: boot, monotonic: wall - started + drift, bootTime: started)
        }
        func handOver(_ url: URL, from previous: R.Identity = old, at time: Double = exit,
                      _ method: R.Method = .sparkle, build: String? = "1248", version: String? = nil,
                      code: String? = nil, clock exitClock: R.Clock? = nil) {
            R.noteHandover(running: previous, method: method, expectedBuild: build, expectedVersion: version,
                           expectedCodeHash: code, clock: exitClock ?? clock(time), now: time, url: url)
        }
        func reconcile(running: R.Identity, now: Double, placement: R.Placement = .init(),
                       clock launchClock: R.Clock? = nil, url: URL) -> Double? {
            R.reconcile(running: running, now: now, placement: placement, clock: launchClock ?? clock(now), url: url)
        }

        // No record at all: older installs read "Unavailable", never a guessed time.
        var url = freshURL()
        precondition(reconcile(running: new, now: exit, url: url) == nil)
        precondition(R.displayText(nil) == "Unavailable")
        precondition(!fm.fileExists(atPath: url.path), "nothing to consume, so nothing is written")

        // Sparkle Install and Relaunch: swap and relaunch inside the exit's minute.
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + 4, placement: placed(exit + 2, started: exit + 3), url: url) == exit)
        precondition(R.load(url)?.handover == nil, "the note is consumed once")
        precondition(R.load(url)?.installed?.notAfter == exit + 2, "the earliest evidence bounds the swap")
        // Stable across restarts of the SAME installation, days later.
        precondition(reconcile(running: new, now: exit + days, placement: placed(exit + days), url: url) == exit)
        precondition(reconcile(running: new, now: exit + 2 * days, url: url) == exit)
        // [Astra] the confirmed P2: identical code copied to the same path is a new app
        // folder, so it must not inherit the first installation's minute...
        let recopied = identity("1248", hash: "bb", folder: 300)
        precondition(reconcile(running: recopied, now: exit + 3 * days, url: url) == nil)
        // ...even when the exiting build left a note for it: same code is not an update.
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + 2, placement: placed(exit + 1), url: url) == exit)
        handOver(url, from: new, at: exit + 30, build: "1248")
        precondition(reconcile(running: recopied, now: exit + 35, placement: placed(exit + 31), url: url) == nil)
        precondition(R.load(url)?.installed == nil, "the stale record is cleared, not kept for later")

        // The root's minute-boundary probe: quit at :59.9, new build first seen at :01 of
        // the next minute, no placement evidence. Not proven.
        let minute = 1_800_000_000.0
        url = freshURL()
        handOver(url, at: minute + 59.9)
        precondition(reconcile(running: new, now: minute + 61.0, url: url) == nil)
        precondition(R.load(url)?.installed == nil && R.load(url)?.handover == nil)
        // The folder's change time shows the swap was in place by :59.95: proven.
        url = freshURL()
        handOver(url, at: minute + 59.9)
        precondition(reconcile(running: new, now: minute + 61.0, placement: placed(minute + 59.95, started: minute + 60.5), url: url) == minute + 59.9)
        // The swap stamped exactly at the boundary: not proven.
        url = freshURL()
        handOver(url, at: minute + 59.9)
        precondition(reconcile(running: new, now: minute + 61.0, placement: placed(minute + 60.0, started: minute + 60.5), url: url) == nil)

        // Sparkle install-on-quit, next launch days later: proven only by the swap stamp.
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + days, placement: placed(exit + 1, started: exit + days - 1), url: url) == exit)
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + days, placement: placed(nil, started: exit + days - 1), url: url) == nil)
        url = freshURL()   // macOS changed the folder again at the late launch
        handOver(url)
        precondition(reconcile(running: new, now: exit + days, placement: placed(exit + days - 2, started: exit + days - 1), url: url) == nil)

        // Local warm install: the prepared candidate's build and version are named.
        url = freshURL()
        handOver(url, .localWarm, build: "1248", version: "1.11.1248", code: "bb")
        precondition(reconcile(running: new, now: exit + 2, placement: placed(exit + 1, started: exit + 1.5), url: url) == exit)
        precondition(R.load(url)?.installed?.method == .localWarm)
        // [Astra] wrong targets read "Unavailable": no named build, another version, a
        // downgrade, a re-signed build with the same number, a different build, other
        // code than the prepared candidate, or no candidate code at all.
        let cases: [(build: String?, version: String?, code: String?, running: R.Identity)] = [
            (nil, nil, "bb", new),
            ("1248", "1.11.9", "bb", new),
            ("1239", nil, "cc", identity("1239", hash: "cc", folder: 201)),
            ("1247", nil, "dd", identity("1247", hash: "dd", folder: 202)),
            ("1248", nil, "ee", identity("1250", hash: "ee", folder: 203)),
            ("1248", "1.11.1248", "b0", new),
            ("1248", "1.11.1248", nil, new),
        ]
        for target in cases {
            url = freshURL()
            handOver(url, .localWarm, build: target.build, version: target.version, code: target.code)
            precondition(reconcile(running: target.running, now: exit + 2, placement: placed(exit + 1), url: url) == nil, "\(target)")
        }
        url = freshURL()   // [Astra] Sparkle named 1248 but 1250 arrived
        handOver(url)
        precondition(reconcile(running: identity("1250", hash: "ee", folder: 203), now: exit + 3, placement: placed(exit + 1), url: url) == nil)
        url = freshURL()   // new code written into the SAME folder (an in-place copy)
        handOver(url)
        precondition(reconcile(running: identity("1248", hash: "bb", folder: 100), now: exit + 3, placement: placed(exit + 1), url: url) == nil)

        // Contradictory clocks: evidence before the exit, the exit clock ahead of the
        // launch, or [Astra] a sample later than the current time.
        for evidence in [placed(exit - 1, started: exit + 2), placed(exit + 1, started: exit - 1),
                         placed(exit + 70, started: exit + 2), placed(exit + 1, started: exit + 9)] {
            url = freshURL()
            handOver(url)
            precondition(reconcile(running: new, now: exit + 5, placement: evidence, url: url) == nil, "\(evidence)")
        }
        url = freshURL()
        handOver(url, at: exit + 30)
        precondition(reconcile(running: new, now: exit, url: url) == nil)
        // [Astra] a proven record read on a clock that is now behind it, or a stored
        // future proof, is not shown; once the clock is right again it shows.
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + 2, placement: placed(exit + 1), url: url) == exit)
        precondition(reconcile(running: new, now: exit - 300, url: url) == nil)
        precondition(reconcile(running: new, now: exit + days, url: url) == exit)

        // [Astra] clock continuity in one boot: a wall clock set back or forward between
        // the exit and the launch, against the sleep-inclusive clock, proves nothing...
        for drift in [30.0, -28.0] {
            url = freshURL()
            handOver(url)
            precondition(reconcile(running: new, now: exit + 2, placement: placed(exit + 1),
                                   clock: clock(exit + 2, drift: drift), url: url) == nil, "drift \(drift)")
        }
        // Darwin normal clock slewing affects both samples. A long delay
        // cannot turn a clock step into a reliable observation. — GPT-6.2 Astra
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + days, placement: placed(exit + 1, started: exit + days - 1),
                               clock: clock(exit + days, drift: -25.9), url: url) == nil)
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + days, placement: placed(exit + 1, started: exit + days - 1),
                               clock: clock(exit + days, drift: -0.05), url: url) == exit)
        // After a restart (install-on-quit at shutdown, launch at login): only the folder
        // stamp from before this boot can close the interval.
        let rebooted = exit + 3_600
        url = freshURL()
        handOver(url)
        precondition(reconcile(running: new, now: exit + days, placement: placed(exit + 1, started: exit + days - 1),
                               clock: clock(exit + days, boot: "BOOT-B", started: rebooted), url: url) == exit)
        url = freshURL()   // no folder stamp: the process start after the restart cannot close it
        handOver(url, at: rebooted + 5)
        precondition(reconcile(running: new, now: rebooted + 20, placement: placed(nil, started: rebooted + 15),
                               clock: clock(rebooted + 20, boot: "BOOT-B", started: rebooted + 10), url: url) == nil)
        url = freshURL()   // a fast restart: the stamp lands in the same minute but after this boot began
        handOver(url)
        precondition(reconcile(running: new, now: exit + 30, placement: placed(exit + 20, started: exit + 25),
                               clock: clock(exit + 30, boot: "BOOT-B", started: exit + 10), url: url) == nil)
        // A note without clocks (or a launch that cannot read them) proves nothing.
        url = freshURL()
        R.noteHandover(running: old, method: .sparkle, expectedBuild: "1248", now: exit, url: url)
        precondition(reconcile(running: new, now: exit + 2, placement: placed(exit + 1), url: url) == nil)
        url = freshURL()
        handOver(url)
        precondition(R.reconcile(running: new, now: exit + 2, placement: placed(exit + 1), clock: nil, url: url) == nil)

        // Rollback: the warm installer moves the ORIGINAL folder back, so the same folder
        // and code keep their earlier record.
        url = freshURL()
        handOver(url, from: identity("1246", hash: "99", folder: 50), at: exit - days, .localWarm, build: "1247", version: "1.11.1247", code: "aa")
        precondition(reconcile(running: old, now: exit - days + 2, placement: placed(exit - days + 1), url: url) == exit - days)
        handOver(url, .localWarm, build: "1248", version: "1.11.1248", code: "bb")
        precondition(reconcile(running: old, now: exit + 5, placement: placed(exit + 1), url: url) == exit - days)
        precondition(R.load(url)?.handover == nil)
        // [Astra] B launched and recorded before its verification failed: rolled-back A
        // then reads "Unavailable" (one record, disclosed limitation), and the failed B
        // copied back later as a new folder never revives B's minute.
        handOver(url, .localWarm, build: "1248", version: "1.11.1248", code: "bb")
        precondition(reconcile(running: new, now: exit + 2, placement: placed(exit + 1), url: url) == exit)
        precondition(reconcile(running: old, now: exit + 3, url: url) == nil)
        precondition(reconcile(running: identity("1248", hash: "bb", folder: 400), now: exit + days, url: url) == nil)

        // A development build at another path leaves the canonical app's note untouched.
        url = freshURL()
        handOver(url)
        let devBuild = identity("1248", hash: "dd", folder: 900, path: "/Volumes/Scratch/HelloChat.app")
        precondition(reconcile(running: devBuild, now: exit + 1, url: url) == nil)
        precondition(R.load(url)?.handover?.previous == old)
        precondition(reconcile(running: new, now: exit + 9, placement: placed(exit + 2), url: url) == exit)
        // A record copied to another Mac does not match there.
        precondition(reconcile(running: identity("1248", hash: "bb", folder: 200, host: "host-b"), now: exit + 10, url: url) == nil)

        // Two install exits before a successful launch: the newest exit is the one that installed.
        url = freshURL()
        handOver(url, at: exit - 600)
        handOver(url)
        precondition(reconcile(running: new, now: exit + 2, url: url) == exit)

        // No folder identity (an older fixture or a failed read) proves nothing and writes nothing.
        url = freshURL()
        let unbound = R.Identity(appPath: old.appPath, host: old.host, version: old.version, build: old.build, codeHash: old.codeHash)
        R.noteHandover(running: unbound, method: .sparkle, expectedBuild: "1248", now: exit, url: url)
        precondition(!fm.fileExists(atPath: url.path))
        handOver(url)
        precondition(reconcile(running: R.Identity(appPath: new.appPath, host: new.host, version: new.version, build: new.build, codeHash: new.codeHash), now: exit + 2, url: url) == nil)

        // A stored record whose interval crosses a minute is never displayed.
        url = freshURL()
        try R.save(R.File(installed: .init(identity: new, notBefore: minute + 59.9, notAfter: minute + 61, method: .sparkle)), to: url)
        precondition(reconcile(running: new, now: minute + 120, url: url) == nil)

        // A failed save shows nothing, because the next launch could answer differently.
        url = freshURL()
        handOver(url)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.deletingLastPathComponent().path)
        precondition(reconcile(running: new, now: exit + 2, placement: placed(exit + 1), url: url) == nil)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.deletingLastPathComponent().path)
        precondition(reconcile(running: new, now: exit + 3, placement: placed(exit + 1), url: url) == exit, "the kept note still proves it later")

        // Corrupt, oversized, older- or newer-schema, [Astra] writable-by-others and
        // linked files are treated as absent, then replaced cleanly.
        url = freshURL()
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: url)
        precondition(reconcile(running: new, now: exit, url: url) == nil)
        for schema in [1, 3] {
            try Data(#"{"schema":\#(schema)}"#.utf8).write(to: url)
            precondition(R.load(url) == nil)
        }
        try Data(repeating: 32, count: 70_000).write(to: url)
        precondition(R.load(url) == nil)
        handOver(url)
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
        precondition(R.load(url) == nil && reconcile(running: new, now: exit + 1, url: url) == nil)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let link = url.deletingLastPathComponent().appendingPathComponent("link.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: url)
        precondition(R.load(link) == nil)
        precondition(reconcile(running: new, now: exit + 1, url: url) == exit)
        let mode = (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        precondition(mode == 0o600)

        // Local date and time in the Mac's own zone and locale, to the minute.
        let london = TimeZone(identifier: "Europe/London")!, uk = Locale(identifier: "en_GB")
        let text = R.displayText(1_796_658_180, timeZone: london, locale: uk)   // 2026-12-07 15:43 UTC
        precondition(text.contains("15:43") && text.contains("Dec") && text.contains("2026"), text)
        let tokyo = R.displayText(1_796_658_180, timeZone: TimeZone(identifier: "Asia/Tokyo")!, locale: uk)
        precondition(tokyo.contains("0:43") && tokyo.contains("8 Dec") && !tokyo.contains("15:43"), tokyo)
        let nepal = TimeZone(identifier: "Asia/Kathmandu")!   // UTC+5:45, a whole-minute offset
        precondition(R.displayText(minute + 0.1, timeZone: nepal, locale: uk) == R.displayText(minute + 59.9, timeZone: nepal, locale: uk))

        // Live readers. A bare test binary has no bundle version: no identity, no guess.
        precondition(R.current() == nil)
        let live = R.livePlacement(appPath: folder.path)
        let liveNow = Date().timeIntervalSince1970
        precondition((live.processStart ?? .infinity) <= liveNow && (live.processStart ?? 0) > liveNow - 600, "\(live)")
        precondition((live.bundleChanged ?? .infinity) <= liveNow, "\(live)")
        // The live clocks read sensibly: a boot session, a boot time in the past, and a
        // monotonic clock no longer than the time since boot (it may be shorter only by
        // ordinary clock correction).
        let liveClock = R.liveClock()!
        precondition(UUID(uuidString: liveClock.bootSession) != nil && liveClock.bootTime < liveNow, "\(liveClock)")
        precondition(liveClock.monotonic > 0 && liveClock.monotonic <= liveNow - liveClock.bootTime + 5, "\(liveClock)")
        // The kernel's record of this running executable matches its file, and no other.
        let ownExecutable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
        precondition(R.runningImageIs(ownExecutable))
        let copy = folder.appendingPathComponent("copy-of-test")
        try fm.copyItem(atPath: ownExecutable, toPath: copy.path)
        precondition(!R.runningImageIs(copy.path))

        // [Astra] a real folder replacement at the same path gives a new folder identity,
        // while reading the same folder again does not.
        let installed = folder.appendingPathComponent("HelloChat.app"), arriving = folder.appendingPathComponent("Arriving.app")
        try fm.createDirectory(at: installed, withIntermediateDirectories: false)
        try fm.createDirectory(at: arriving, withIntermediateDirectories: false)
        let first = R.folderIdentity(installed.path)!
        precondition(R.folderIdentity(installed.path)! == first, "a restart keeps the same folder")
        try fm.moveItem(at: installed, to: folder.appendingPathComponent("Previous.app"))
        try fm.moveItem(at: arriving, to: installed)
        let second = R.folderIdentity(installed.path)!
        precondition(second.volume == first.volume && second.inode != first.inode)
        url = freshURL()
        let before = R.Identity(appPath: installed.path, host: "h", version: "1", build: "2", codeHash: "bb", volume: first.volume, inode: first.inode)
        let after = R.Identity(appPath: installed.path, host: "h", version: "1", build: "2", codeHash: "bb", volume: second.volume, inode: second.inode)
        try R.save(R.File(installed: .init(identity: before, notBefore: exit, notAfter: exit + 1, method: .sparkle)), to: url)
        precondition(reconcile(running: before, now: exit + days, url: url) == exit)
        precondition(reconcile(running: after, now: exit + days, placement: placed(exit + days - 1), url: url) == nil)
        precondition(R.folderIdentity(copy.path) == nil, "a file is not an app folder")
        print("InstalledBuildRecordTests passed")
    }
}
