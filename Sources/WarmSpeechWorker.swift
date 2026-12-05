// Ethan's approved update handoff prepares the SAME selected model while the
// existing app keeps the only microphone. This early command role never enters
// app startup, settings installation, AgentControl or command dispatch. — Codex
import Foundation
import Darwin

enum WarmSpeechWorker {
    static func specification() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": WarmSpeechProtocol.version,
            "executable": WarmSpeechProtocol.executableName], options: .sortedKeys)
    }

    static func run(root: URL) async throws {
        // Derive the containing signed bundle from our actual executable, not a
        // caller-supplied app path or a bare helper's Bundle.main resource lookup.
        let own = try WarmSpeechPeer.ownExecutable()
        guard own.lastPathComponent == WarmSpeechProtocol.executableName,
              own.deletingLastPathComponent().lastPathComponent == "Helpers" else { throw WarmSpeechService.Failure.invalidRequest }
        let bundle = own.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let trust = try WarmSpeechBundle.ownRequirement()
        let candidate = try WarmSpeechBundle.inspect(bundle, requirement: trust, identifier: "com.ethansk.HeyChat")
        let helper = try candidate.worker(requirement: trust)
        guard helper.matchesExecutable(own) else { throw WarmSpeechService.Failure.invalidRequest }
        var info = stat()
        guard root.deletingLastPathComponent().path == "/private/tmp",
              root.lastPathComponent.hasPrefix("hchat-speech-"), root.lastPathComponent.hasSuffix(".noindex"),
              UUID(uuidString: String(root.lastPathComponent.dropFirst("hchat-speech-".count).dropLast(".noindex".count))) != nil,
              lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else { throw WarmSpeechService.Failure.invalidRequest }
        let directoryIdentity = WarmSpeechTicket.DirectoryIdentity(info)
        // Remove only the exact owned endpoint directory after the service has
        // retired its own socket paths. Foreign additions are preserved by rmdir.
        let removeEmptyRoot: @Sendable () -> Void = {
            var current = stat()
            if lstat(root.path, &current) == 0, current.st_uid == geteuid(),
               WarmSpeechTicket.DirectoryIdentity(current) == directoryIdentity { rmdir(root.path) }
        }
        defer { removeEmptyRoot() }
        let bootstrap = try WarmSpeechSocket.make()
        var ownsBootstrap = true
        defer { if ownsBootstrap { close(bootstrap) } }
        try WarmSpeechSocket.connect(bootstrap, path: root.appendingPathComponent("prepare").path)
        let creator = try WarmSpeechPeer.verified(bootstrap, requirement: trust)
        guard creator.pid == getppid() else { throw WarmSpeechService.Failure.previousOwner }
        let request = try JSONDecoder().decode(WarmSpeechPreparation.self, from: WarmSpeechChannel.receive(from: bootstrap))
        guard request.version == WarmSpeechProtocol.version,
              request.applicationCodeHash == candidate.codeHash,
              request.selection == (try candidate.selection(model: request.selection.model)),
              let model = SpeechModel(rawValue: request.selection.model), model != .appleLocal else { throw WarmSpeechService.Failure.invalidRequest }
        let store = SpeechModelStore(catalog: candidate.catalog,
            bundleRoot: candidate.bundle.appendingPathComponent("Contents/Resources/LocalSpeech", isDirectory: true),
            cacheRoot: AppPaths.support.appendingPathComponent("SpeechModels", isDirectory: true))
        let backend = NeuralSpeech(model: model)
        let replacement = try WarmSpeechPeer.codeRequirement(hash: candidate.codeHash)
        let hash = candidate.codeHash.map { String(format: "%02x", $0) }.joined()
        let service = WarmSpeechService(selection: request.selection, bootstrap: bootstrap, root: root,
            preparationExpires: request.expires, previousRequirement: trust, replacementRequirement: replacement,
            replacementHash: hash, retire: { removeEmptyRoot(); _exit(0) })
        ownsBootstrap = false // The service now owns this descriptor through retirement.
        // Start the independent native cancellation reader before even looking
        // up model files: an unavailable external cache must not hold Quit.
        // Found and fixed during integration by Codex.
        try await service.run(prepare: {
            guard let directory = store.location(for: model.rawValue)?.directory else { throw SpeechModelStore.Failure.missing(model.rawValue) }
            return try await backend.prepare(directory: directory)
        },
                              serve: { try await WarmSpeechServer.serve(fd: $0, backend: backend) })
    }
}
