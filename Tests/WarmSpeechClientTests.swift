// Actual update client against a disposable signed bundle and the actual native
// ownership service. Its helper supplies a constant model-ready result only;
// no neural model, microphone, GUI, command or installed app is touched. — Codex
import Foundation
import Darwin
import Security

@main enum WarmSpeechClientTests {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--speech-worker" {
            do { try await helper(root: URL(fileURLWithPath: CommandLine.arguments[2])); exit(0) }
            catch { FileHandle.standardError.write(Data("fixture-worker: \(error)\n".utf8)); exit(7) }
        }
        if CommandLine.arguments.dropFirst().first == "--fixture-creator" {
            try await creator(bundle: URL(fileURLWithPath: CommandLine.arguments[2]),
                              driver: URL(fileURLWithPath: CommandLine.arguments[3]))
            return
        }
        if CommandLine.arguments.dropFirst().first == "--fixture-adopter" {
            try await adopter(bundle: URL(fileURLWithPath: CommandLine.arguments[2]),
                              ticketPath: URL(fileURLWithPath: CommandLine.arguments[3]),
                              report: URL(fileURLWithPath: CommandLine.arguments[4]))
            return
        }
        if CommandLine.arguments.dropFirst().first == "--fixture-foreign" {
            try foreign(root: URL(fileURLWithPath: CommandLine.arguments[2]), driver: URL(fileURLWithPath: CommandLine.arguments[3]))
            return
        }
        let root = URL(fileURLWithPath: "/private/tmp/hc-client-" + String(UUID().uuidString.prefix(10)) + ".noindex")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        var count = 0
        func check(_ value: Bool, _ reason: String) { precondition(value, reason); count += 1 }
        var committed = false, boundaryChecks = 0
        let boundaryStarted = AsyncStream<Void>.makeStream()
        let boundary = WarmSpeechBoundaryObservation(deadline: ProcessInfo.processInfo.systemUptime + 10) {
            boundaryChecks += 1
            boundaryStarted.continuation.yield(())
            return committed ? .accepted : .waiting
        }
        let boundaryTask = Task { await boundary.value() }
        var boundaryEvents = boundaryStarted.stream.makeAsyncIterator()
        _ = await boundaryEvents.next()
        check(boundaryChecks == 1, "one initial boundary check; no timer polling")
        committed = true; boundary.signal()
        check(await boundaryTask.value, "actual producer notification completes the pending boundary")
        boundary.signal(); boundary.cancel()
        check(boundaryChecks == 2, "completed boundary cannot run its claim twice")
        let expired = WarmSpeechBoundaryObservation(deadline: ProcessInfo.processInfo.systemUptime - 1) {
            preconditionFailure("expired request must not evaluate or capture")
        }
        check(!(await expired.value()), "original request expiry refuses before capture")
        let stopped = WarmSpeechBoundaryObservation(deadline: ProcessInfo.processInfo.systemUptime + 10) { .waiting }
        let stoppedTask = Task { await stopped.value() }
        await Task.yield(); stopped.cancel()
        check(!(await stoppedTask.value), "capture stop immediately releases a pending boundary")
        let cancelledBoundary = WarmSpeechBoundaryObservation(deadline: ProcessInfo.processInfo.systemUptime + 10) { .waiting }
        let cancelledBoundaryTask = Task { await cancelledBoundary.value() }
        await Task.yield(); cancelledBoundaryTask.cancel()
        check(!(await cancelledBoundaryTask.value), "caller cancellation releases the boundary without capture")
        let noProducer = WarmSpeechBoundaryObservation(deadline: ProcessInfo.processInfo.systemUptime + 0.01) { .waiting }
        check(!(await noProducer.value()), "a silent absent producer cannot hang past the original request expiry")
        let before = endpointRoots()
        let bundle = try fixture(root: root, name: "ready", earlyExit: false)
        let transaction = UUID()
        let prepared = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: transaction)
        check(prepared.transaction == transaction, "exact transaction retained")
        check(prepared.share == 0.75, "actual worker ready response retained")
        let worker = prepared.worker
        check(worker.pid != getpid() && worker.owner.lifetime > 0, "kernel-authenticated separate helper")
        check(worker.executable.lastPathComponent == WarmSpeechProtocol.executableName, "recognisable helper identity")
        var processName = [CChar](repeating: 0, count: 128)
        let nameBytes = proc_name(worker.pid, &processName, UInt32(processName.count))
        check(nameBytes > 0 && String(cString: processName) == WarmSpeechProtocol.executableName, "actual kernel helper name is recognisable: \(String(cString: processName))")
        let ticket = try await prepared.reserve()
        check(ticket.transaction == transaction && ticket.worker == worker.owner, "reservation binds actual worker")
        check(ticket.hasSameEndpointDirectory(), "reservation binds private endpoint inode")
        check(ticket.applicationCodeHash == prepared.candidate.codeHash, "reservation binds main code rather than helper")
        check(ticket.workerCodeHash == worker.codeHash && ticket.workerCodeHash != ticket.applicationCodeHash, "main/helper hashes remain distinct")
        let duplicate = try await prepared.reserve()
        check(duplicate == ticket, "same reservation is idempotent")
        check(await prepared.cancel(), "reserved cancellation confirms real retirement")
        check(!ticket.hasSameEndpointDirectory(), "reserved helper retires with its exact sockets")
        await prepared.cancel()
        do { _ = try await prepared.reserve(); preconditionFailure("cancelled helper rearmed") }
        catch { count += 1 }

        let unreserved = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: UUID())
        await unreserved.cancel()
        check(endpointRoots() == before, "ready-but-unreserved cancellation leaves no owned endpoint")
        let concurrent = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: UUID())
        let values = await withTaskGroup(of: WarmSpeechTicket?.self) { group in
            for _ in 0..<8 { group.addTask { try? await concurrent.reserve() } }
            var values = [WarmSpeechTicket]()
            for await value in group { if let value { values.append(value) } }
            return values
        }
        check(!values.isEmpty && values.allSatisfy { $0 == values.first }, "concurrent reserve either reuses the receipt or promptly refuses")
        await concurrent.cancel()
        check(endpointRoots() == before, "concurrent reserve/cancel has no orphan endpoint")
        let retirePrepared = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: UUID())
        let retireTicket = try await retirePrepared.reserve()
        var wrongObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(retireTicket)) as! [String: Any]
        wrongObject["transaction"] = UUID().uuidString
        let wrongTicket = try JSONDecoder().decode(WarmSpeechTicket.self, from: JSONSerialization.data(withJSONObject: wrongObject))
        let refusedRetirement = await WarmSpeechAttachment.retire(ticket: wrongTicket)
        check(refusedRetirement == .unconfirmed && retireTicket.hasSameEndpointDirectory(), "a wrong retirement transaction leaves the real worker useful")
        let retirement = await WarmSpeechAttachment.retire(ticket: retireTicket)
        check(retirement == .exited, "exact recovery cancellation has real kernel-exit proof")
        await retirePrepared.cancel()
        check(endpointRoots() == before, "recovered reservation has no orphan endpoint")
        let failed = try fixture(root: root, name: "early-exit", earlyExit: true)
        do { _ = try await WarmSpeechPrepared.prepare(bundle: failed, model: "nemotron560", transaction: UUID()); preconditionFailure("early worker exit accepted") }
        catch { count += 1 }
        check(endpointRoots() == before, "early-exit bootstrap is cleaned without an accept hang")
        do { _ = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "unsupported", transaction: UUID()); preconditionFailure("unlisted model accepted") }
        catch { count += 1 }
        let cancelled = Task { try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: UUID()) }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("cancelled preparation granted") }
        catch { count += 1 }
        check(endpointRoots() == before, "preparation cancellation leaves no helper endpoint")
        let driverListener = try WarmSpeechSocket.make()
        defer { close(driverListener) }
        let driverPath = root.appendingPathComponent("driver")
        try WarmSpeechSocket.bind(driverListener, path: driverPath.path)
        let old = Process(); old.executableURL = try WarmSpeechPeer.ownExecutable()
        old.arguments = ["--fixture-creator", bundle.path, driverPath.path]
        old.standardInput = FileHandle.nullDevice; old.standardOutput = FileHandle.nullDevice
        try old.run()
        defer { if old.isRunning { old.terminate() }; old.waitUntilExit() }
        let driver = accept(driverListener, nil, nil)
        guard driver >= 0 else { throw WarmSpeechService.Failure.invalidRequest }
        defer { close(driver) }
        let creatorIdentity = try WarmSpeechPeer.verified(driver, requirement: WarmSpeechBundle.ownRequirement())
        check(creatorIdentity.pid == old.processIdentifier, "actual creator process owns the receipt")
        let reservedData = try WarmSpeechChannel.receive(from: driver)
        let handoff = try JSONDecoder().decode(WarmSpeechTicket.self, from: reservedData)
        let exited = DispatchSemaphore(value: 0)
        let exitObserver = DispatchSource.makeProcessSource(identifier: handoff.worker.pid, eventMask: .exit, queue: .global())
        exitObserver.setEventHandler { exited.signal() }; exitObserver.resume()
        defer { exitObserver.cancel() }
        let ticketPath = root.appendingPathComponent("handoff.json"), report = root.appendingPathComponent("adopted.json")
        try reservedData.write(to: ticketPath)
        let next = Process(); next.executableURL = bundle.appendingPathComponent("Contents/MacOS/HelloChat")
        next.arguments = ["--fixture-adopter", bundle.path, ticketPath.path, report.path]
        next.standardInput = FileHandle.nullDevice; next.standardOutput = FileHandle.nullDevice
        try next.run()
        defer { if next.isRunning { next.terminate() }; next.waitUntilExit() }
        try WarmSpeechChannel.send(Data("exit".utf8), to: driver)
        old.waitUntilExit(); next.waitUntilExit()
        check(old.terminationReason == .exit && old.terminationStatus == 0, "creator exited normally")
        check(next.terminationReason == .exit && next.terminationStatus == 0, "actual candidate main attached and exchanged frames")
        check(try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [String: Bool] == ["passed": true], "candidate retained channel ownership after attachment construction")
        let helperDidExit = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: exited.wait(timeout: .now() + 2) == .success) }
        }
        check(helperDidExit, "real helper kernel exit after independent lifetime EOF")
        check(endpointRoots() == before, "cross-process handoff leaves no helper endpoint")
        // Another signed recovery process may cancel before the creator quits.
        // Only attachment waits for old-process exit; cancellation grants no frames.
        let recoveryCreator = Process(); recoveryCreator.executableURL = try WarmSpeechPeer.ownExecutable()
        recoveryCreator.arguments = ["--fixture-creator", bundle.path, driverPath.path]
        recoveryCreator.standardInput = FileHandle.nullDevice; recoveryCreator.standardOutput = FileHandle.nullDevice
        try recoveryCreator.run()
        defer { if recoveryCreator.isRunning { recoveryCreator.terminate() }; recoveryCreator.waitUntilExit() }
        let recoveryDriver = accept(driverListener, nil, nil)
        guard recoveryDriver >= 0 else { throw WarmSpeechService.Failure.invalidRequest }
        defer { close(recoveryDriver) }
        let recoveryPeer = try WarmSpeechPeer.verified(recoveryDriver, requirement: WarmSpeechBundle.ownRequirement())
        check(recoveryPeer.pid == recoveryCreator.processIdentifier, "separate recovery fixture binds its exact creator")
        let recoveryTicket = try JSONDecoder().decode(WarmSpeechTicket.self, from: WarmSpeechChannel.receive(from: recoveryDriver))
        let recovery = await WarmSpeechAttachment.retire(ticket: recoveryTicket)
        check(recovery == .exited && recoveryCreator.isRunning, "signed exact cancellation does not wait for or stop the old creator")
        try WarmSpeechChannel.send(Data("exit".utf8), to: recoveryDriver)
        recoveryCreator.waitUntilExit()
        check(recoveryCreator.terminationReason == .exit && recoveryCreator.terminationStatus == 0, "cancelled update leaves creator's normal lifetime intact")
        check(endpointRoots() == before, "separate recovery owner leaves no endpoints")
        do {
            _ = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: UUID(), minimumBuild: 1)
            preconditionFailure("same/older build prepared")
        } catch { count += 1 }
        do {
            _ = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: UUID(),
                permit: { throw WarmSpeechService.Failure.expired })
            preconditionFailure("expired launch permit ignored")
        } catch { count += 1 }
        check(endpointRoots() == before, "build/expiry refusals do not launch helpers")

        var boundaryReady = false
        let controllerStore = WarmSpeechTicketStore(directory: root.appendingPathComponent("controller.noindex"))
        let controller = WarmSpeechUpdate(store: controllerStore, isCurrent: { $0 == "nemotron560" }, canHandoff: { boundaryReady })
        let controlled = UUID()
        check(controller.begin(stagedApp: bundle, model: "nemotron560", transaction: controlled, minimumBuild: 0), "controller accepts one preparation")
        check(controller.begin(stagedApp: bundle, model: "nemotron560", transaction: controlled, minimumBuild: 0), "same prepare transaction is idempotent")
        check(!controller.begin(stagedApp: bundle, model: "nemotron560", transaction: UUID(), minimumBuild: 0), "different update cannot race the active preparation")
        let controlledReady = await controller.waitForPreparation(transaction: controlled)
        check(controlledReady.phase == .ready && !controllerStore.hasTicket, "preparation publishes readiness without reserving or stopping old work")
        let controlledArm = await controller.arm(transaction: controlled, permit: {})
        check(controlledArm && controllerStore.hasTicket && controller.isArmed, "reservation does not stop capture or depend on a transient frame snapshot")
        check(!controller.beginQuit(transaction: controlled) && controller.isArmed,
              "a reserved worker still cannot begin Quit at an unsafe command boundary")
        boundaryReady = true
        check(controller.beginQuit(transaction: controlled), "only a fresh safe boundary can commit Quit")
        controller.refuseQuit()
        let wrongCancel = await controller.cancel(transaction: UUID())
        check(!wrongCancel && controller.isArmed && controllerStore.hasTicket, "wrong cancellation preserves the active update")
        let cancellations = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask { await controller.cancel(transaction: controlled) } }
            var results = [Bool]()
            for await result in group { results.append(result) }
            return results
        }
        check(cancellations.count == 8 && cancellations.allSatisfy { $0 }, "concurrent cancellation callers share the completed cleanup")
        check(controller.snapshot.phase == .idle && !controllerStore.hasTicket && endpointRoots() == before, "no new update is admitted before the old helper and receipt retire")
        // Replace only this fixture's socket path with a different live peer.
        // Unconfirmed cancellation must RETURN failure and retain the model +
        // receipt, then recover once its exact real endpoint is restored.
        let guardedStore = WarmSpeechTicketStore(directory: root.appendingPathComponent("guarded-controller.noindex"))
        let guarded = WarmSpeechUpdate(store: guardedStore, isCurrent: { $0 == "nemotron560" }, canHandoff: { true })
        let guardedID = UUID()
        check(guarded.begin(stagedApp: bundle, model: "nemotron560", transaction: guardedID, minimumBuild: 0), "guarded cancellation fixture begins")
        let guardedReady = await guarded.waitForPreparation(transaction: guardedID)
        let guardedArmed = await guarded.arm(transaction: guardedID, permit: {})
        check(guardedReady.phase == .ready && guardedArmed, "guarded cancellation fixture reserves")
        let guardedTicket = try guardedStore.read().ticket
        let endpoint = guardedTicket.endpointDirectory.appendingPathComponent("owner")
        let held = guardedTicket.endpointDirectory.appendingPathComponent("fixture-held-owner")
        try FileManager.default.moveItem(at: endpoint, to: held)
        let falseListener = try WarmSpeechSocket.make()
        try WarmSpeechSocket.bind(falseListener, path: endpoint.path)
        let falseReader = Task.detached { () -> Bool in
            let fd = accept(falseListener, nil, nil)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var byte: UInt8 = 0
            return recv(fd, &byte, 1, 0) == 0
        }
        let uncertainCancel = await guarded.cancel(transaction: guardedID)
        check(!uncertainCancel && guarded.snapshot.reason == "retirement-unconfirmed", "untrusted endpoint refuses cleanup rather than waiting a reservation or claiming success")
        check(guardedStore.hasTicket && guardedTicket.hasSameEndpointDirectory(), "uncertain cleanup preserves the receipt and mapped source")
        check(await falseReader.value, "no cancellation bytes sent to the replacement peer")
        close(falseListener); unlink(endpoint.path)
        try FileManager.default.moveItem(at: held, to: endpoint)
        check(await guarded.cancel(transaction: guardedID), "exact restored endpoint permits real retirement")
        check(!guardedStore.hasTicket && guarded.snapshot.phase == .idle && endpointRoots() == before, "recovered cancellation cleans only its own resources")
        // A syntactically valid private ticket must not turn its recorded hash
        // into signing authority. Exercise BOTH real attachment/recovery readers
        // against another signing identity and prove they send zero bytes.
        let foreignRoot = URL(fileURLWithPath: "/private/tmp/hchat-speech-" + UUID().uuidString + ".noindex")
        try FileManager.default.createDirectory(at: foreignRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: foreignRoot) }
        let foreignBinary = root.appendingPathComponent("ForeignWorker")
        try FileManager.default.copyItem(at: WarmSpeechPeer.ownExecutable(), to: foreignBinary)
        let signer = Process(); signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signer.arguments = ["--force", "--sign", "-", "--identifier", "org.example.ForeignSpeech", foreignBinary.path]
        try signer.run(); signer.waitUntilExit()
        check(signer.terminationStatus == 0, "foreign fixture has its distinct actual signature")
        let outsider = Process(); outsider.executableURL = foreignBinary
        outsider.arguments = ["--fixture-foreign", foreignRoot.path, driverPath.path]
        try outsider.run()
        defer { if outsider.isRunning { outsider.terminate() }; outsider.waitUntilExit() }
        let foreignDriver = accept(driverListener, nil, nil)
        guard foreignDriver >= 0 else { throw WarmSpeechService.Failure.invalidRequest }
        defer { close(foreignDriver) }
        var foreignRequirement: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"org.example.ForeignSpeech\"" as CFString, [], &foreignRequirement) == errSecSuccess,
              let foreignRequirement else { throw WarmSpeechPeer.Failure.untrusted }
        let peer = try WarmSpeechPeer.verified(foreignDriver, requirement: foreignRequirement)
        guard try WarmSpeechChannel.receive(from: foreignDriver) == Data("ready".utf8) else { throw WarmSpeechService.Failure.invalidRequest }
        var info = stat(); guard lstat(foreignRoot.path, &info) == 0 else { throw WarmSpeechService.Failure.invalidRequest }
        let forged = try WarmSpeechTicket(transaction: UUID(), applicationCodeHash: WarmSpeechPeer.ownCodeHash(),
            workerCodeHash: peer.codeHash, worker: peer.owner, selection: ticket.selection,
            endpointDirectory: foreignRoot, directoryIdentity: .init(info),
            created: ProcessInfo.processInfo.systemUptime, expires: ProcessInfo.processInfo.systemUptime + 60)
        try forged.validate()
        do {
            _ = try await WarmSpeechAttachment.attach(ticket: forged, selection: forged.selection,
                applicationCodeHash: forged.applicationCodeHash, workerExecutable: foreignBinary)
            preconditionFailure("foreign signer acquired attachment authority")
        } catch { count += 1 }
        let foreignRetirement = await WarmSpeechAttachment.retire(ticket: forged)
        check(foreignRetirement == .unconfirmed, "foreign signer receives no recovery authority")
        let foreignReport = try WarmSpeechChannel.receive(from: foreignDriver)
        check(foreignReport == Data("zero-control-bytes".utf8), "both real readers closed before sending any attach/cancel control")
        try WarmSpeechChannel.send(Data("exit".utf8), to: foreignDriver)
        outsider.waitUntilExit()
        check(outsider.terminationReason == .exit && outsider.terminationStatus == 0, "refused peer remains alive until its own normal exit")
        print("Warm update client: \(count) checks passed; signed disposable helper/readiness/reserve/cancel/early-exit; zero model/audio/installed-app actions")
    }

    static func endpointRoots() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: "/private/tmp")) ?? []).filter { $0.hasPrefix("hchat-speech-") && $0.hasSuffix(".noindex") })
    }
    static func fixture(root: URL, name: String, earlyExit: Bool) throws -> URL {
        let app = root.appendingPathComponent(name + ".app"), contents = app.appendingPathComponent("Contents")
        for subdirectory in ["MacOS", "Helpers", "Resources"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(subdirectory), withIntermediateDirectories: true)
        }
        let own = try WarmSpeechPeer.ownExecutable(), worker = contents.appendingPathComponent("Helpers/" + WarmSpeechProtocol.executableName)
        try FileManager.default.copyItem(at: own, to: contents.appendingPathComponent("MacOS/HelloChat"))
        try FileManager.default.copyItem(at: own, to: worker)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/Resources/SpeechModels.json"),
            to: contents.appendingPathComponent("Resources/SpeechModels.json"))
        let metadata: [String: Any] = ["CFBundleIdentifier": "com.ethansk.HeyChat", "CFBundleExecutable": "HelloChat",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "HChatSpeechProtocol": WarmSpeechProtocol.version,
            "HChatSpeechExecutable": WarmSpeechProtocol.executableName, "FixtureEarlyExit": earlyExit]
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        for path in [worker, app] {
            let signer = Process(); signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            signer.arguments = ["--force", "--sign", "-", "--identifier", "com.ethansk.HeyChat",
                "--requirements", "=designated => identifier \"com.ethansk.HeyChat\"", path.path]
            signer.standardInput = FileHandle.nullDevice; signer.standardOutput = FileHandle.nullDevice
            try signer.run(); signer.waitUntilExit()
            guard signer.terminationReason == .exit, signer.terminationStatus == 0 else { throw WarmSpeechBundle.Failure.metadata }
        }
        return app
    }
    static func helper(root: URL) async throws {
        let own = try WarmSpeechPeer.ownExecutable()
        let app = own.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
        if values["FixtureEarlyExit"] as? Bool == true { exit(7) }
        let trust = try WarmSpeechBundle.ownRequirement()
        let identity = try WarmSpeechBundle.inspect(app, requirement: trust, identifier: "com.ethansk.HeyChat")
        let fd = try WarmSpeechSocket.make()
        try WarmSpeechSocket.connect(fd, path: root.appendingPathComponent("prepare").path)
        let parent = try WarmSpeechPeer.verified(fd, requirement: trust)
        guard parent.pid == getppid() else { throw WarmSpeechPeer.Failure.untrusted }
        let request = try JSONDecoder().decode(WarmSpeechPreparation.self, from: WarmSpeechChannel.receive(from: fd))
        guard request.version == WarmSpeechProtocol.version, request.applicationCodeHash == identity.codeHash,
              request.selection == (try identity.selection(model: request.selection.model)) else { throw WarmSpeechService.Failure.invalidRequest }
        var info = stat(); guard lstat(root.path, &info) == 0 else { throw WarmSpeechService.Failure.invalidRequest }
        let inode = WarmSpeechTicket.DirectoryIdentity(info)
        let cleanup: @Sendable () -> Void = {
            var current = stat()
            if lstat(root.path, &current) == 0, WarmSpeechTicket.DirectoryIdentity(current) == inode { rmdir(root.path) }
        }
        let service = WarmSpeechService(selection: request.selection, bootstrap: fd, root: root, preparationExpires: request.expires,
            previousRequirement: trust, replacementRequirement: try WarmSpeechPeer.codeRequirement(hash: identity.codeHash),
            replacementHash: identity.codeHash.map { String(format: "%02x", $0) }.joined(), retire: { cleanup(); _exit(0) })
        try await service.run(prepare: { 0.75 }, serve: { fd in
            while let data = try? WarmSpeechChannel.receive(from: fd) { try WarmSpeechChannel.send(data, to: fd) }
        })
        cleanup()
    }

    static func creator(bundle: URL, driver: URL) async throws {
        let prepared = try await WarmSpeechPrepared.prepare(bundle: bundle, model: "nemotron560", transaction: UUID())
        let ticket = try await prepared.reserve()
        let fd = try WarmSpeechSocket.make()
        defer { close(fd) }
        try WarmSpeechSocket.connect(fd, path: driver.path)
        _ = try WarmSpeechPeer.verified(fd, requirement: WarmSpeechBundle.ownRequirement())
        try WarmSpeechChannel.send(JSONEncoder().encode(ticket), to: fd)
        guard try WarmSpeechChannel.receive(from: fd) == Data("exit".utf8) else { throw WarmSpeechService.Failure.invalidRequest }
        await prepared.relinquishForQuit()
    }

    static func foreign(root: URL, driver: URL) throws {
        let listener = try WarmSpeechSocket.make(); defer { close(listener) }
        let endpoint = root.appendingPathComponent("owner")
        try WarmSpeechSocket.bind(listener, path: endpoint.path); defer { unlink(endpoint.path) }
        let report = try WarmSpeechSocket.make(); defer { close(report) }
        try WarmSpeechSocket.connect(report, path: driver.path)
        try WarmSpeechChannel.send(Data("ready".utf8), to: report)
        for _ in 0..<2 {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { throw WarmSpeechService.Failure.invalidRequest }
            defer { close(client) }
            var byte: UInt8 = 0
            guard recv(client, &byte, 1, 0) == 0 else { throw WarmSpeechService.Failure.invalidRequest }
        }
        try WarmSpeechChannel.send(Data("zero-control-bytes".utf8), to: report)
        guard try WarmSpeechChannel.receive(from: report) == Data("exit".utf8) else { throw WarmSpeechService.Failure.invalidRequest }
    }

    static func adopter(bundle: URL, ticketPath: URL, report: URL) async throws {
        let ticket = try JSONDecoder().decode(WarmSpeechTicket.self, from: Data(contentsOf: ticketPath))
        let catalog = try SpeechModelCatalog(data: Data(contentsOf: bundle.appendingPathComponent("Contents/Resources/SpeechModels.json")))
        let selection = try WarmSpeechBundle.selection(model: "nemotron560", catalog: catalog)
        let attachment = try await WarmSpeechAttachment.attach(ticket: ticket, selection: selection,
            applicationCodeHash: WarmSpeechPeer.ownCodeHash(),
            workerExecutable: bundle.appendingPathComponent("Contents/Helpers/" + WarmSpeechProtocol.executableName))
        let frames = attachment.frames, lifetime = attachment.lifetime
        let returned = try await frames.perform { fd in
            try WarmSpeechChannel.send(Data("fixture-frames".utf8), to: fd)
            return try WarmSpeechChannel.receive(from: fd)
        }
        guard returned == Data("fixture-frames".utf8), attachment.share == 0.75 else { throw WarmSpeechService.Failure.invalidRequest }
        lifetime.disconnect(); frames.disconnect()
        try JSONSerialization.data(withJSONObject: ["passed": true]).write(to: report)
    }
}
