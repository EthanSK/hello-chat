// Inert checks for optional speech-model management: catalog validation, the bundle
// and verified cache, pinned downloads through an injected transport, cancellation,
// selection boundaries and installer import. Temporary folders only; no network,
// microphone, Core ML, Voice or saved preferences. — Claude Opus 5.5
import CryptoKit
import Foundation

private func check(_ condition: Bool, _ message: String, line: Int = #line) {
    precondition(condition, "line \(line): \(message)")
}
private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
private func bytes(_ text: String) -> Data { Data(text.utf8) }

// Small fixture models under the real IDs, so SpeechModel and the library interact.
private enum Fixture {
    static let root = ["decoder.mlmodelc/coremldata.bin": bytes("parakeet decoder fixture"), "vocab.json": bytes("{\"0\":\"a\"}"),
                       "streaming_encoder.mlmodelc/weights/weight.bin": bytes("parakeet 320 encoder weights fixture!")]
    static let fast = ["decoder.mlmodelc/coremldata.bin": bytes("parakeet decoder fixture"), "vocab.json": bytes("{\"0\":\"a\"}"),
                       "streaming_encoder.mlmodelc/weights/weight.bin": bytes("parakeet 160 encoder weights, different")]
    static let nemotron = ["encoder/encoder_int8.mlmodelc/model.mil": bytes("nemotron v2 graph"), "tokenizer.json": bytes("{}")]
    static let firstRootFile = "decoder.mlmodelc/coremldata.bin" // Sorted first; 24 bytes.
    static let weights = "streaming_encoder.mlmodelc/weights/weight.bin" // 37 bytes.

    static func entry(_ files: [String: Data], subdirectory: String, revision: Character, sizes: Bool,
                      sourcePaths: [String: String]? = nil) -> [String: Any] {
        var entry: [String: Any] = ["repository": "FluidInference/fixture-model", "revision": String(repeating: revision, count: 40),
                                    "subdirectory": subdirectory, "files": files.mapValues(sha)]
        if sizes { entry["sizes"] = files.mapValues(\.count) }
        if let sourcePaths { entry["sourcePaths"] = sourcePaths }
        return entry
    }
    static func json(sizes: Bool = false, rootRevision: Character = "a") -> [String: Any] {
        var object = entry(root, subdirectory: "320ms", revision: rootRevision, sizes: sizes)
        object["id"] = "parakeet320"
        object["bundled"] = ["nemotron560"]
        object["variants"] = ["parakeet160": entry(fast, subdirectory: "160ms", revision: "a", sizes: sizes),
                              "nemotron560": entry(nemotron, subdirectory: "nemotron_coreml_560ms", revision: "b", sizes: sizes,
                                                   sourcePaths: ["encoder/encoder_int8.mlmodelc/model.mil": "encoder-v2/560ms/encoder_int8_v2.mlmodelc/model.mil"])]
        return object
    }
    static func catalog(sizes: Bool = false, rootRevision: Character = "a") -> SpeechModelCatalog {
        try! SpeechModelCatalog(data: try! JSONSerialization.data(withJSONObject: json(sizes: sizes, rootRevision: rootRevision)))
    }
    static func files(_ id: String) -> [String: Data] { id == "parakeet320" ? root : id == "parakeet160" ? fast : nemotron }
    static func write(_ files: [String: Data], into folder: URL) {
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! data.write(to: url)
        }
    }
}

// One temporary app bundle plus Application Support per check. The whole base folder
// is removed at the end; nothing depends on object lifetimes.
private struct Workspace {
    let root: URL
    init(_ base: URL) {
        root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    var bundle: URL { root.appendingPathComponent("App.app/Contents/Resources/LocalSpeech", isDirectory: true) }
    var cache: URL { root.appendingPathComponent("Support/SpeechModels", isDirectory: true) }
    // Free space is injected, so results don't depend on this Mac's disk.
    func store(_ catalog: SpeechModelCatalog, capacity: Int64 = 1 << 40) -> SpeechModelStore {
        Fixture.write(Fixture.nemotron, into: bundle.appendingPathComponent("nemotron560", isDirectory: true))
        var store = SpeechModelStore(catalog: catalog, bundleRoot: bundle, cacheRoot: cache)
        store.availableCapacity = { _ in capacity }
        return store
    }
    func revision(_ id: String, _ revision: Character) -> URL {
        cache.appendingPathComponent(id, isDirectory: true).appendingPathComponent(String(repeating: revision, count: 40), isDirectory: true)
    }
    func leftovers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []).filter { $0.hasPrefix(".") }
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func update<Result>(_ change: (inout Value) -> Result) -> Result { lock.withLock { change(&value) } }
}

// Hold startup cleanup at a real asynchronous boundary without a timed pause.
// The production downloader must not create files before it is released. — GPT-6.1 Sol
private actor ModelCleanupGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        released = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

// Injected HTTP: serves the fixture files by their pinned URL, with per-test faults.
private final class MockTransport: SpeechModelTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Int) async throws -> SpeechModelHTTPResponse
    private let log = Locked<[URLRequest]>([])
    private let handler: Handler
    init(_ handler: @escaping Handler) { self.handler = handler }
    var requests: [URLRequest] { log.get() }
    var offsets: [Int] { requests.compactMap { Self.range($0)?.start } }
    func send(_ request: URLRequest) async throws -> SpeechModelHTTPResponse {
        let index = log.update { (requests: inout [URLRequest]) -> Int in
            requests.append(request)
            return requests.count - 1
        }
        return try await handler(request, index)
    }
    static func range(_ request: URLRequest) -> (start: Int, end: Int)? {
        guard let value = request.value(forHTTPHeaderField: "Range"), value.hasPrefix("bytes=") else { return nil }
        let parts = value.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
    static func stream(_ chunks: [Data], error: Error? = nil) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            chunks.forEach { continuation.yield($0) }
            if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        }
    }
    static func reply(_ status: Int, _ headers: [String: String] = [:]) -> SpeechModelHTTPResponse {
        SpeechModelHTTPResponse(status: status, headers: headers, body: stream([]))
    }
    static func data(for request: URLRequest, catalog: SpeechModelCatalog) -> Data? {
        for asset in catalog.assets.values {
            for path in asset.paths where asset.remoteURL(for: path) == request.url { return Fixture.files(asset.id)[path] }
        }
        return nil
    }
    // A correct 206 for the requested range; `mutate` can damage the bytes.
    static func serve(_ data: Data, _ request: URLRequest, mutate: (inout Data) -> Void = { _ in }) -> SpeechModelHTTPResponse {
        let (start, requested) = range(request) ?? (0, data.count - 1)
        let end = min(requested, data.count - 1)
        var slice = Data(data[start...end])
        mutate(&slice)
        return SpeechModelHTTPResponse(status: 206, headers: ["content-range": "bytes \(start)-\(end)/\(data.count)", "content-length": "\(end - start + 1)"],
                                       body: stream([slice]))
    }
    static func pinned(_ catalog: SpeechModelCatalog) -> MockTransport {
        MockTransport { request, _ in serve(data(for: request, catalog: catalog)!, request) }
    }
    // Never delivers or finishes, like a stalled connection; only cancellation ends it.
    static func stalled(total: Int) -> MockTransport {
        MockTransport { request, _ in
            let range = MockTransport.range(request)!
            return SpeechModelHTTPResponse(status: 206, headers: ["content-range": "bytes \(range.start)-\(range.end)/\(total)"],
                                           body: AsyncThrowingStream { _ in })
        }
    }
}

private func install(_ catalog: SpeechModelCatalog, _ store: SpeechModelStore, _ transport: MockTransport, id: String = "parakeet320",
                     phases: Locked<[SpeechModelProgress.Phase]>? = nil) async -> Result<URL, Error> {
    let downloader = SpeechModelDownloader(transport: transport, rangeBytes: 8)
    do {
        return .success(try await downloader.install(catalog.assets[id]!, store: store) { update in
            phases?.update { (seen: inout [SpeechModelProgress.Phase]) in
                if seen.last != update.phase { seen.append(update.phase) }
            }
        })
    } catch { return .failure(error) }
}
private func failure(_ result: Result<URL, Error>) -> SpeechModelDownloadError? {
    if case .failure(let error) = result { return error as? SpeechModelDownloadError }
    return nil
}
private func succeeded(_ result: Result<URL, Error>) -> Bool {
    if case .success = result { return true }
    return false
}

@main enum SpeechModelStoreTests {
    static func main() async {
        let arguments = CommandLine.arguments
        let base = (arguments.count > 1 ? URL(fileURLWithPath: arguments[1], isDirectory: true)
                    : FileManager.default.temporaryDirectory.appendingPathComponent("SpeechModelStoreTests", isDirectory: true))
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let manifest = URL(fileURLWithPath: arguments.count > 2 ? arguments[2] : "Resources/SpeechModels.json")
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        catalogChecks(manifest)
        storeChecks(base)
        await downloadChecks(base)
        selectionChecks()
        await libraryChecks(base)
        importChecks(base)
        try? FileManager.default.removeItem(at: base)
        print("Speech model catalog, verified cache, pinned downloads, cancellation, selection and import passed")
    }

    static func catalogChecks(_ manifest: URL) {
        // The shipped catalog bundles exactly the default and covers every neural choice.
        let real = try! SpeechModelCatalog(data: Data(contentsOf: manifest))
        check(real.bundled == [SpeechModel.defaultModel.rawValue], "Ship only the default model")
        check(real.rootID == "parakeet320", "The legacy top-level entry keeps its identity")
        for model in SpeechModel.allCases {
            check((real.assets[model.rawValue] != nil) == (model != .appleLocal), "Catalog covers \(model.rawValue); Apple Speech is OS-owned")
        }
        check(real.assets.count == 4, "Only the four qualified neural choices are catalogued")
        let remapped = real.assets["nemotron560"]!.remoteURL(for: "encoder/encoder_int8.mlmodelc/model.mil")!.absoluteString
        check(remapped == "https://huggingface.co/FluidInference/nemotron-speech-streaming-en-0.6b-coreml/resolve/717b9cfba354996f51e82f59c11e1a4d827784ac/encoder-v2/560ms/encoder_int8_v2.mlmodelc/model.mil",
              "The remapped graph keeps its exact pinned source: \(remapped)")
        // The old 3.5 graph is CPU-preferred on the M1 Max. Its upstream v2
        // graph passes the unchanged ANE guard with identical weights.
        let multilingual = real.assets["nemotron35Latin560"]!
        let compatibleEncoder = "https://huggingface.co/FluidInference/Nemotron-3.5-ASR-Streaming-Multilingual-0.6b-CoreML/resolve/a70b9d1c33594f1f4cf3f4eca9b4a0a8f44a9f59/encoder-v2/560ms/encoder_v2.mlmodelc/"
        for name in ["model.mil", "coremldata.bin"] {
            check(multilingual.remoteURL(for: "encoder.mlmodelc/" + name)?.absoluteString == compatibleEncoder + name,
                  "The 3.5 encoder graph and header both use their compatible pinned source")
        }
        check(multilingual.files["encoder.mlmodelc/model.mil"] == "ea426046c2e94f7606fb486033de010bbb01b4d86c233e1b0c4c097d36349bda",
              "The 3.5 graph checksum matches the M1-qualified v2 graph")
        check(multilingual.files["encoder.mlmodelc/coremldata.bin"] == "269d7188428298be3d0b2803c0e42bf6d44f7b4a9371030ae690beac443afbfa",
              "The 3.5 header checksum matches that same upstream bundle")
        check(real.assets["parakeet160"]!.remoteURL(for: "vocab.json")!.absoluteString.hasSuffix("/resolve/40a23f4c0b333aa17ad8c0f2ea47ec2347f2f355/160ms/vocab.json"),
              "Plain files resolve under their pinned subdirectory")
        check(real.assets["parakeet160"]!.remoteURL(for: "not-pinned.bin") == nil, "Only pinned paths have URLs")

        // Rejections match scripts/fetch-speech-models.py.
        let good = Fixture.json()
        check((try? SpeechModelCatalog(data: try! JSONSerialization.data(withJSONObject: good))) != nil, "The fixture itself is valid")
        func rejects(_ message: String, _ change: (inout [String: Any]) -> Void) {
            var object = good
            change(&object)
            let data = try! JSONSerialization.data(withJSONObject: object)
            check((try? SpeechModelCatalog(data: data)) == nil, message)
        }
        let digest = String(repeating: "a", count: 64)
        for path in ["../weights.bin", "/weights.bin", "a//b", "a\\b", "./a", "a/../b", "", "a b", "a/"] {
            rejects("Reject unsafe path \(path)") { $0["files"] = [path: digest] }
        }
        rejects("Reject non-hex hash") { $0["files"] = ["vocab.json": String(repeating: "A", count: 64)] }
        rejects("Reject a branch instead of a commit") { $0["revision"] = "main" }
        rejects("Reject repository traversal") { $0["repository"] = "owner/../x" }
        rejects("Reject subdirectory traversal") { $0["subdirectory"] = "../up" }
        rejects("Reject unknown keys, including a misspelled sizes") { $0["size"] = [String: Int]() }
        rejects("Reject an unknown bundled model") { $0["bundled"] = ["missing"] }
        rejects("A bundle needs its default") { $0["bundled"] = [String]() }
        rejects("The top-level model needs its ID") { object in object["id"] = nil }
        rejects("A remap must name a pinned file") { $0["sourcePaths"] = ["unknown.bin": "x"] }
        rejects("Sizes must cover every file") { $0["sizes"] = ["vocab.json": 3] }
        rejects("Booleans aren't sizes") { $0["sizes"] = Fixture.root.mapValues { _ in true } }
        rejects("Fractions aren't sizes") { $0["sizes"] = Fixture.root.mapValues { _ in 1.5 } }
        rejects("Sizes are positive") { $0["sizes"] = Fixture.root.mapValues { _ in 0 } }
        check(Fixture.catalog(sizes: true).assets["parakeet320"]!.totalBytes == Int64(Fixture.root.values.map(\.count).reduce(0, +)), "Total from recorded sizes")
        check(Fixture.catalog().assets["parakeet320"]!.totalBytes == nil, "Unrecorded sizes stay unknown")
    }

    static func storeChecks(_ base: URL) {
        let catalog = Fixture.catalog(sizes: true)
        do { // Fresh profile: the bundled default is usable offline; nothing else is.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let location = store.location(for: "nemotron560")
            check(location?.source == .bundled && location?.directory.path == workspace.bundle.appendingPathComponent("nemotron560").path, "Bundled default")
            check(store.location(for: "parakeet320") == nil && store.location(for: "parakeet160") == nil, "Optional models start missing")
            check(store.location(for: "appleLocal") == nil, "Apple Speech has no app files")
        }
        do { // A damaged or linked bundled file is not trusted.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let tokenizer = workspace.bundle.appendingPathComponent("nemotron560/tokenizer.json")
            try! bytes("short").write(to: tokenizer)
            check(store.location(for: "nemotron560") == nil, "A recorded size mismatch makes the bundled copy unusable")
            let outside = workspace.root.appendingPathComponent("outside.json")
            try! bytes("{}").write(to: outside)
            try! FileManager.default.removeItem(at: tokenizer)
            try! FileManager.default.createSymbolicLink(at: tokenizer, withDestinationURL: outside)
            check(store.location(for: "nemotron560") == nil, "Symlinked model files are refused")
        }
        do { // Install, quick check, stale pins and tampering.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let asset = catalog.assets["parakeet320"]!
            let staging = try! store.makeStaging()
            Fixture.write(Fixture.root, into: staging)
            let installed = try! store.install(asset, from: staging, sizes: try! SpeechModelStore.verify(asset, in: staging))
            check(installed.path == workspace.revision("parakeet320", "a").path, "Per-model, per-revision folder")
            check(store.location(for: "parakeet320")?.source == .downloaded, "A verified install is usable")
            check(!FileManager.default.fileExists(atPath: staging.path) && workspace.leftovers().isEmpty, "Staging was published by rename")
            let repinned = SpeechModelStore(catalog: Fixture.catalog(sizes: true, rootRevision: "c"), bundleRoot: workspace.bundle, cacheRoot: workspace.cache)
            check(repinned.location(for: "parakeet320") == nil, "A changed pin makes the old cache stale, not loadable")
            let unsized = SpeechModelStore(catalog: Fixture.catalog(), bundleRoot: workspace.bundle, cacheRoot: workspace.cache)
            check(unsized.location(for: "parakeet320") != nil, "Recording sizes later keeps an existing verified install, and vice versa")
            try! bytes("truncated").write(to: installed.appendingPathComponent(Fixture.weights))
            check(store.location(for: "parakeet320") == nil, "A truncated cached file is refused")
            check(unsized.location(for: "parakeet320") == nil, "The receipt's measured sizes still bind when the catalog has none")
            let again = try! store.makeStaging()
            Fixture.write(Fixture.root, into: again)
            try! store.install(asset, from: again, sizes: try! SpeechModelStore.verify(asset, in: again))
            check(store.location(for: "parakeet320") != nil && workspace.leftovers().isEmpty, "A fresh install replaces an invalid copy")
            try! FileManager.default.removeItem(at: installed.appendingPathComponent(SpeechModelStore.receiptName))
            check(store.location(for: "parakeet320") == nil, "Files without a receipt were never verified")
        }
        do { // A newer revision retires older ones; owned leftovers are cleaned, models kept.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let asset = catalog.assets["parakeet320"]!
            let old = workspace.revision("parakeet320", "9")
            Fixture.write(Fixture.root, into: old)
            let staging = try! store.makeStaging()
            Fixture.write(Fixture.root, into: staging)
            try! store.install(asset, from: staging, sizes: try! SpeechModelStore.verify(asset, in: staging))
            check(!FileManager.default.fileExists(atPath: old.path), "Older revision retired")
            for name in [".staging-x", ".removing-y"] {
                try! FileManager.default.createDirectory(at: workspace.cache.appendingPathComponent(name), withIntermediateDirectories: true)
            }
            let unrelated = workspace.cache.appendingPathComponent("unrelated.txt")
            try! bytes("keep").write(to: unrelated)
            store.removeAbandonedItems()
            check(workspace.leftovers().isEmpty, "Abandoned staging and removals are cleaned")
            check(FileManager.default.fileExists(atPath: unrelated.path), "Only owned temporary names are removed")
            check(store.location(for: "parakeet320") != nil, "Cleanup keeps installed models")
            let retired = try! store.retireDownloaded("parakeet320")!
            check(store.location(for: "parakeet320") == nil, "Retiring makes a model unavailable at once")
            store.purge(retired)
            check(!FileManager.default.fileExists(atPath: retired.path), "Purge deletes the retired folder")
            check(store.location(for: "nemotron560")?.source == .bundled, "The bundled default is untouched")
            check(try! store.retireDownloaded("nemotron560") == nil, "There is no downloaded copy of the bundled default to remove")
        }
    }

    static func downloadChecks(_ base: URL) async {
        let catalog = Fixture.catalog(sizes: true)
        do { // Pinned success over several bounded ranges, with honest phases.
            let workspace = Workspace(base), store = workspace.store(catalog), transport = MockTransport.pinned(catalog)
            let phases = Locked<[SpeechModelProgress.Phase]>([])
            let result = await install(catalog, store, transport, phases: phases)
            guard case .success(let folder) = result else { preconditionFailure("Pinned download failed: \(result)") }
            check(store.location(for: "parakeet320")?.directory == folder, "The downloaded model is usable")
            check(transport.requests.allSatisfy { $0.url?.scheme == "https" && $0.url?.host == "huggingface.co" && !$0.httpShouldHandleCookies },
                  "Only pinned HTTPS model files, without cookies")
            check(transport.requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil && $0.value(forHTTPHeaderField: "Authorization") == nil },
                  "Downloads never upload anything or send credentials")
            check(transport.requests.count > catalog.assets["parakeet320"]!.paths.count, "Large files use several ranges")
            check(workspace.leftovers().isEmpty, "No staging remains")
            let seen = phases.get()
            check(seen.first == .downloading && seen.contains(.verifying) && seen.last == .installing, "Progress phases \(seen)")
        }
        do { // One damaged transfer retries the same pin; repeated damage installs nothing.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let once = MockTransport { request, index in
                MockTransport.serve(MockTransport.data(for: request, catalog: catalog)!, request) { if index == 0 { $0[0] ^= 1 } }
            }
            let recovered = await install(catalog, store, once)
            check(succeeded(recovered), "A damaged file is downloaded again: \(recovered)")
            check(once.offsets.filter { $0 == 0 }.count == 4, "Only the damaged file restarts")
            let other = Workspace(base), otherStore = other.store(catalog)
            let always = MockTransport { request, _ in
                MockTransport.serve(MockTransport.data(for: request, catalog: catalog)!, request) { $0[0] ^= 1 }
            }
            check(failure(await install(catalog, otherStore, always)) == .damaged, "Repeated corruption is reported")
            check(otherStore.location(for: "parakeet320") == nil && other.leftovers().isEmpty, "Nothing installed; staging removed")
        }
        do { // A size that contradicts the recorded pin is refused at once.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let wrong = MockTransport { request, _ in
                let range = MockTransport.range(request)!
                return SpeechModelHTTPResponse(status: 206, headers: ["content-range": "bytes \(range.start)-\(range.end)/9999"], body: MockTransport.stream([Data(count: 8)]))
            }
            check(failure(await install(catalog, store, wrong)) == .incompatible && wrong.requests.count == 1, "A wrong total isn't retried")
        }
        do { // Permanent, rate-limited and redirected replies are not retried.
            let cases: [(SpeechModelHTTPResponse, SpeechModelDownloadError)] = [
                (MockTransport.reply(404), .unavailable(status: 404)),
                (MockTransport.reply(403), .unavailable(status: 403)),
                (MockTransport.reply(429), .serverBusy),
                (MockTransport.reply(503, ["retry-after": "60"]), .serverBusy),
                (MockTransport.reply(302, ["location": "http://example.test/"]), .unavailable(status: 302)),
            ]
            for (reply, expected) in cases {
                let workspace = Workspace(base), store = workspace.store(catalog)
                let transport = MockTransport { _, _ in reply }
                let outcome = failure(await install(catalog, store, transport))
                check(outcome == expected && transport.requests.count == 1, "HTTP \(reply.status) gives \(expected), not \(String(describing: outcome))")
                check(workspace.leftovers().isEmpty, "No staging after HTTP \(reply.status)")
            }
            let workspace = Workspace(base), store = workspace.store(catalog)
            let offline = MockTransport { _, _ in throw URLError(.notConnectedToInternet) }
            check(failure(await install(catalog, store, offline)) == .offline && offline.requests.count == 1, "Offline is immediate and truthful")
            let unreachable = MockTransport { _, _ in throw URLError(.cannotFindHost) }
            check(failure(await install(catalog, store, unreachable)) == .unreachable && unreachable.requests.count == 3, "Unreachable retries a bounded number of times")
            check(store.location(for: "nemotron560")?.source == .bundled && workspace.leftovers().isEmpty, "Failures leave the default and no staging")
        }
        do { // A transient error, then success, for the same range.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let transient = MockTransport { request, index in
                index == 0 ? MockTransport.reply(503) : MockTransport.serve(MockTransport.data(for: request, catalog: catalog)!, request)
            }
            check(succeeded(await install(catalog, store, transient)), "A 503 without Retry-After is retried")
            check(Array(transient.offsets.prefix(2)) == [0, 0], "The retry repeats the same range")
        }
        do { // A later range cut short retries only that range; earlier ranges are kept.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let weights = catalog.assets["parakeet320"]!.remoteURL(for: Fixture.weights)!
            let attempts = Locked(0)
            let truncated = MockTransport { request, _ in
                let data = MockTransport.data(for: request, catalog: catalog)!
                if request.url == weights, MockTransport.range(request)?.start == 8,
                   attempts.update({ (count: inout Int) -> Int in count += 1; return count }) == 1 {
                    return SpeechModelHTTPResponse(status: 206, headers: ["content-range": "bytes 8-15/\(data.count)", "content-length": "8"],
                                                   body: MockTransport.stream([Data(data[8..<11])], error: URLError(.networkConnectionLost)))
                }
                return MockTransport.serve(data, request)
            }
            check(succeeded(await install(catalog, store, truncated)), "A dropped range recovers")
            let weightOffsets = truncated.requests.filter { $0.url == weights }.compactMap { MockTransport.range($0)?.start }
            check(weightOffsets == [0, 8, 8, 16, 24, 32], "Completed ranges aren't downloaded again: \(weightOffsets)")
        }
        do { // A large file whose server ignores Range never joins pieces.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let ignored = MockTransport { request, _ in
                let data = MockTransport.data(for: request, catalog: catalog)!
                return SpeechModelHTTPResponse(status: 200, headers: ["content-length": "\(data.count)"], body: MockTransport.stream([data]))
            }
            check(failure(await install(catalog, store, ignored)) == .interrupted && ignored.requests.count == 3, "Ignored ranges fail after bounded attempts")
            check(store.location(for: "parakeet320") == nil && workspace.leftovers().isEmpty, "Nothing published")
        }
        do { // Not enough space is reported before any request, or once an unrecorded size is known.
            let workspace = Workspace(base), store = workspace.store(catalog, capacity: 10)
            let transport = MockTransport.pinned(catalog)
            guard case .notEnoughSpace? = failure(await install(catalog, store, transport)) else { preconditionFailure("Expected a disk space failure") }
            check(transport.requests.isEmpty, "No request without space")
            let unsized = Workspace(base), unsizedStore = unsized.store(Fixture.catalog(), capacity: 10)
            let late = MockTransport.pinned(Fixture.catalog())
            guard case .notEnoughSpace? = failure(await install(Fixture.catalog(), unsizedStore, late)) else { preconditionFailure("Expected a disk space failure") }
            check(late.requests.count == 1 && unsized.leftovers().isEmpty, "Unrecorded sizes check space from the server's stated size")
        }
        do { // Without recorded sizes, every file is still bound to its pinned hash.
            let workspace = Workspace(base), unsized = Fixture.catalog(), store = workspace.store(unsized)
            let result = await install(unsized, store, MockTransport.pinned(unsized))
            guard case .success(let folder) = result else { preconditionFailure("Unsized download failed: \(result)") }
            check(SpeechModelStore.receipt(in: folder)?.sizes == Fixture.root.mapValues { Int64($0.count) }, "The receipt records measured sizes")
        }
        do { // Cancellation stops the transfer, removes staging and keeps installed models.
            let workspace = Workspace(base), store = workspace.store(catalog)
            check(succeeded(await install(catalog, store, MockTransport.pinned(catalog), id: "parakeet160")), "Setup install")
            let stalled = MockTransport.stalled(total: Fixture.root[Fixture.firstRootFile]!.count)
            let downloader = SpeechModelDownloader(transport: stalled, rangeBytes: 8)
            let task = Task { try await downloader.install(catalog.assets["parakeet320"]!, store: store) { _ in } }
            while stalled.requests.isEmpty { await Task.yield() }
            task.cancel()
            switch await task.result {
            case .success: preconditionFailure("A cancelled download installed")
            case .failure(let error): check(error is CancellationError, "Cancelled, not failed: \(error)")
            }
            check(stalled.requests.count == 1, "Cancellation isn't retried")
            check(store.location(for: "parakeet320") == nil && workspace.leftovers().isEmpty, "Cancellation removes staging")
            check(store.location(for: "parakeet160") != nil && store.location(for: "nemotron560") != nil, "Other installed and bundled models are untouched")
        }
    }

    static func selectionChecks() {
        let usable: Set<SpeechModel> = [.nemotron560, .appleLocal]
        let canRun: (SpeechModel) -> Bool = { usable.contains($0) }
        // Fresh profile and existing explicit choices.
        check(SpeechModelSelection(saved: .nemotron560, canRun: canRun).running == .nemotron560, "A fresh profile uses the default")
        check(SpeechModelSelection(saved: .appleLocal, canRun: canRun).running == .appleLocal, "Apple Speech stays an explicit choice")

        // A saved model missing after a default-only update keeps its preference.
        var missing = SpeechModelSelection(saved: .parakeet160, canRun: canRun)
        check(missing.saved == .parakeet160 && missing.running == .nemotron560 && missing.waitingForSaved, "Saved choice kept; the default runs")
        let again = missing.request(.parakeet160, canRun: canRun)
        check(again == .needsDownload && missing.saved == .parakeet160, "Re-choosing it asks for its download")
        missing.awaitDownload(.parakeet160)
        check(missing.pending == nil, "The saved model needs no separate request")
        let committed = missing.installed(.parakeet160)
        let switched = missing.resolveRunning(canRun: { $0 != .parakeet320 })
        check(!committed && switched && missing.running == .parakeet160 && !missing.waitingForSaved, "Once downloaded, the saved model runs")

        // A requested download commits nothing until it's verified.
        var selection = SpeechModelSelection(saved: .nemotron560, canRun: canRun)
        let first = selection.request(.parakeet320, canRun: canRun)
        check(first == .needsDownload && selection.saved == .nemotron560 && selection.pending == nil, "Asking changes nothing")
        selection.awaitDownload(.parakeet320)
        check(selection.pending == .parakeet320 && selection.saved == .nemotron560 && selection.running == .nemotron560, "Pending stays separate")
        check(selection.protects(.parakeet320) && selection.protects(.nemotron560) && !selection.protects(.parakeet160), "Pending, saved and running are protected")
        let repeated = selection.request(.parakeet320, canRun: canRun)
        check(repeated == .unchanged && selection.pending == .parakeet320, "Choosing the pending model again changes nothing")
        let unchangedRunning = selection.resolveRunning(canRun: canRun)
        check(!unchangedRunning && selection.running == .nemotron560, "Recognition keeps working while it downloads")
        let ready = selection.installed(.parakeet320)
        check(ready && selection.saved == .parakeet320 && selection.pending == nil, "A verified install commits the request")
        let restarted = selection.resolveRunning(canRun: { _ in true })
        check(restarted && selection.running == .parakeet320, "Then recognition switches")

        // A superseded or cancelled request is never revived.
        var superseded = SpeechModelSelection(saved: .nemotron560, canRun: canRun)
        superseded.awaitDownload(.parakeet320)
        let apple = superseded.request(.appleLocal, canRun: canRun)
        check(apple == .committed && superseded.saved == .appleLocal && superseded.pending == nil, "A usable choice supersedes the download")
        let late = superseded.installed(.parakeet320)
        check(!late && superseded.saved == .appleLocal, "The old download doesn't take over")
        var cancelled = SpeechModelSelection(saved: .nemotron560, canRun: canRun)
        cancelled.awaitDownload(.parakeet160)
        cancelled.cancelPending()
        let revived = cancelled.installed(.parakeet160)
        check(!revived && cancelled.saved == .nemotron560, "Cancelled requests aren't revived")
        var back = SpeechModelSelection(saved: .nemotron560, canRun: canRun)
        back.awaitDownload(.parakeet160)
        let returned = back.request(.nemotron560, canRun: canRun)
        check(returned == .committed && back.pending == nil && back.saved == .nemotron560, "Choosing the saved model clears a request")
        let restartedBack = back.resolveRunning(canRun: canRun)
        check(!restartedBack, "No restart when nothing changes")
    }

    @MainActor static func libraryChecks(_ base: URL) async {
        let catalog = Fixture.catalog(sizes: true)
        do {
            let workspace = Workspace(base), store = workspace.store(catalog)
            let library = SpeechModelLibrary(store: store, appleSpeechSupported: false, cleanUp: false)
            check(library.status(.appleLocal).unavailableReason != nil && !library.canRun(.appleLocal), "Unsupported Apple Speech cannot replace working recognition")
            check(!library.needsDownload(.appleLocal), "An OS requirement is not an app download")
            let selection = SpeechModelSelection(saved: .appleLocal, canRun: library.canRun)
            check(selection.saved == .appleLocal && selection.running == .defaultModel, "Preserve the saved choice while using the bundled fallback")
        }
        do {
            let french = Locale(identifier: "fr-FR"), us = Locale(identifier: "en-US"), uk = Locale(identifier: "en_GB")
            check(AppleSpeechAssets.english(in: [french, us, uk]) == .ready(uk), "Prefer installed British English")
            check(AppleSpeechAssets.english(in: [french, us]) == .ready(us), "Allow other installed English")
            let workspace = Workspace(base), store = workspace.store(catalog)
            let library = SpeechModelLibrary(store: store, appleSpeechSupported: true, cleanUp: false)
            var selection = SpeechModelSelection(saved: .appleLocal, canRun: library.canRun)
            check(!library.canRun(.appleLocal) && selection.running == .defaultModel, "A version check cannot establish English availability")
            var updates = [SpeechModel]()
            library.onAvailabilityChanged = { updates.append($0) }
            await library.checkAppleSpeech { .english(in: [french]) }
            library.refresh()
            check(!library.canRun(.appleLocal) && !library.needsDownload(.appleLocal), "No English assets after a library refresh")
            check(library.status(.appleLocal).unavailableReason?.contains("English") == true, "Explain the missing files")
            await library.checkAppleSpeech { .english(in: [uk]) }
            await library.checkAppleSpeech { .english(in: [uk]) }
            library.refresh()
            check(updates == [.appleLocal] && selection.resolveRunning(canRun: library.canRun) && selection.running == .appleLocal,
                  "Recheck installed languages without duplicate switches")
            await library.checkAppleSpeech { .english(in: []) }
            check(updates == [.appleLocal, .appleLocal] && selection.resolveRunning(canRun: library.canRun) &&
                  selection.running == .defaultModel && selection.saved == .appleLocal, "Removing English falls back without losing the choice")
        }
        func settle(_ library: SpeechModelLibrary, _ model: SpeechModel) async {
            for _ in 0..<5_000 where library.status(model).transfer.active { try? await Task.sleep(nanoseconds: 1_000_000) }
            check(!library.status(model).transfer.active, "\(model.rawValue) transfer settled")
        }
        func drained(_ workspace: Workspace) async -> Bool {
            for _ in 0..<1_000 where !workspace.leftovers().isEmpty { try? await Task.sleep(nanoseconds: 2_000_000) }
            return workspace.leftovers().isEmpty
        }
        do {
            let workspace = Workspace(base), store = workspace.store(catalog)
            let gate = ModelCleanupGate(), started = Locked(false)
            let transport = MockTransport.pinned(catalog)
            let library = SpeechModelLibrary(store: store,
                downloader: SpeechModelDownloader(transport: transport, rangeBytes: 8),
                cleanup: { store in
                    started.update { $0 = true }
                    await gate.wait()
                    store.removeAbandonedItems()
                })
            while !started.get() { await Task.yield() }
            library.download(.parakeet320)
            for _ in 0..<100 { await Task.yield() }
            check(transport.requests.isEmpty && workspace.leftovers().isEmpty, "No cache writer can precede startup cleanup")
            await gate.release()
            await settle(library, .parakeet320)
            check(library.status(.parakeet320).availability == .downloaded, "The first download survives startup cleanup")
            check(workspace.leftovers().isEmpty, "No active staging was erased or left behind")
        }
        do { // Download, install, then removal of an unprotected model.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let transport = MockTransport.pinned(catalog)
            let library = SpeechModelLibrary(store: store, downloader: SpeechModelDownloader(transport: transport, rangeBytes: 8), appleSpeechSupported: true, cleanUp: false)
            await library.checkAppleSpeech { .ready(Locale(identifier: "en-GB")) }
            var installed: [SpeechModel] = []
            library.onInstalled = { installed.append($0) }
            check(library.status(.nemotron560).availability == .bundled && library.canRun(.nemotron560), "The default is included")
            check(library.status(.parakeet320).availability == .notDownloaded && library.needsDownload(.parakeet320), "Optional models start missing")
            check(library.canRun(.appleLocal) && !library.needsDownload(.appleLocal), "Apple Speech is never an app download")
            check(library.status(.parakeet320).bytes == catalog.assets["parakeet320"]!.totalBytes, "The recorded size is shown")
            check(library.downloadedBytes == 0, "Nothing downloaded yet")
            library.download(.parakeet320)
            check(library.isTransferring, "The transfer is visible at once")
            library.download(.parakeet320) // A second request while one runs is ignored.
            await settle(library, .parakeet320)
            check(library.status(.parakeet320).availability == .downloaded && installed == [.parakeet320], "Installed once")
            let ranges = transport.requests.map { "\($0.url!.absoluteString) \($0.value(forHTTPHeaderField: "Range") ?? "")" }
            check(ranges.count == Set(ranges).count, "No duplicate transfer")
            check(library.downloadedBytes == catalog.assets["parakeet320"]!.totalBytes, "Storage used counts downloaded models")
            do { try library.remove(.parakeet320, protected: true); preconditionFailure("A protected model was removed") }
            catch { check(error as? SpeechModelLibrary.RemovalError == .inUse, "A selected or running model stays") }
            do { try library.remove(.nemotron560, protected: false); preconditionFailure("The bundled default was removed") }
            catch { check(error as? SpeechModelLibrary.RemovalError == .notRemovable, "The bundled default can't be removed") }
            try! library.remove(.parakeet320, protected: false)
            check(library.status(.parakeet320).availability == .notDownloaded, "Removal is immediate")
            let clean = await drained(workspace)
            check(clean && library.canRun(.nemotron560), "Removed files are deleted; the default is untouched")
        }
        do { // A failure shows a truthful message and can be retried; cancel never reports installed.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let offlineFirst = MockTransport { request, index in
                if index == 0 { throw URLError(.notConnectedToInternet) }
                return MockTransport.serve(MockTransport.data(for: request, catalog: catalog)!, request)
            }
            let library = SpeechModelLibrary(store: store, downloader: SpeechModelDownloader(transport: offlineFirst, rangeBytes: 8), cleanUp: false)
            var installed: [SpeechModel] = []
            var events: [String] = []
            library.onInstalled = { installed.append($0) }
            library.onEvent = { name, _, fields in events.append(name + ":" + (fields["reason"] ?? "")) }
            library.download(.parakeet160)
            await settle(library, .parakeet160)
            check(library.status(.parakeet160).transfer == .failed(SpeechModelDownloadError.offline.errorDescription!), "Offline is shown truthfully")
            check(!library.isTransferring && library.needsDownload(.parakeet160) && installed.isEmpty, "A failed download can be tried again")
            check(events.contains("speech.model.download.failed:offline"), "Diagnostics record a short reason: \(events)")
            library.download(.parakeet160)
            await settle(library, .parakeet160)
            check(library.status(.parakeet160).availability == .downloaded && installed == [.parakeet160], "Retry installs")

            let stalled = MockTransport.stalled(total: Fixture.root[Fixture.firstRootFile]!.count)
            let slow = SpeechModelLibrary(store: store, downloader: SpeechModelDownloader(transport: stalled, rangeBytes: 8), cleanUp: false)
            slow.onInstalled = { installed.append($0) }
            slow.download(.parakeet320)
            while stalled.requests.isEmpty { await Task.yield() }
            slow.cancel(.parakeet320)
            check(slow.status(.parakeet320).transfer == .idle && !slow.isTransferring, "Cancel is immediate")
            let clean = await drained(workspace)
            check(clean && installed == [.parakeet160], "A cancelled download reports nothing and leaves no staging")
            check(slow.status(.parakeet160).availability == .downloaded && slow.status(.parakeet320).availability == .notDownloaded, "Cancel keeps other models")
        }
        do { // Quit stops every transfer and waits for its cleanup.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let stalled = MockTransport.stalled(total: Fixture.root[Fixture.firstRootFile]!.count)
            let library = SpeechModelLibrary(store: store, downloader: SpeechModelDownloader(transport: stalled, rangeBytes: 8), cleanUp: false)
            library.download(.parakeet320)
            library.download(.parakeet160)
            while stalled.requests.isEmpty { await Task.yield() }
            await library.cancelAll()
            check(!library.isTransferring && workspace.leftovers().isEmpty, "Quit leaves no transfer or staging")
        }
        do { // Display-only fixtures never touch a store.
            let preview = SpeechModelLibrary(preview: [.parakeet320: .init(availability: .notDownloaded, transfer: .downloading(received: 1, total: 2))])
            check(preview.store == nil && preview.isTransferring, "The preview fixture is inert")
        }
    }

    static func importChecks(_ base: URL) {
        let catalog = Fixture.catalog(sizes: true)
        do { // An older full bundle: parakeet320 at LocalSpeech itself, the others in subfolders.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let legacy = workspace.root.appendingPathComponent("Old.app/Contents/Resources/LocalSpeech", isDirectory: true)
            Fixture.write(Fixture.root, into: legacy)
            Fixture.write(Fixture.fast, into: legacy.appendingPathComponent("parakeet160", isDirectory: true))
            Fixture.write(Fixture.nemotron, into: legacy.appendingPathComponent("nemotron560", isDirectory: true))
            check(try! store.importModel("parakeet320", from: legacy) == .imported, "The root-layout model is imported")
            check(try! store.importModel("parakeet160", from: legacy) == .imported, "A subfolder model is imported")
            check(try! store.importModel("parakeet160", from: legacy) == .alreadyAvailable, "Import is idempotent")
            check(try! store.importModel("nemotron560", from: legacy) == .alreadyAvailable, "The bundled default isn't copied")
            check(store.location(for: "parakeet320")?.source == .downloaded && store.location(for: "parakeet160")?.source == .downloaded, "Imported models are usable")
            check(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("vocab.json").path)
                  && FileManager.default.fileExists(atPath: legacy.appendingPathComponent("parakeet160/vocab.json").path), "Sources are copied, never moved")
            check(workspace.leftovers().isEmpty, "No staging remains")
            check((try? store.importModel("unknown", from: legacy)) == nil, "Unknown models are refused")
        }
        do { // Same-size wrong bytes and linked files are rejected; nothing is installed.
            let workspace = Workspace(base), store = workspace.store(catalog)
            let legacy = workspace.root.appendingPathComponent("Old/LocalSpeech", isDirectory: true)
            var damaged = Fixture.root
            damaged["vocab.json"] = Data(damaged["vocab.json"]!.reversed())
            Fixture.write(damaged, into: legacy)
            do { _ = try store.importModel("parakeet320", from: legacy); preconditionFailure("A damaged import was accepted") }
            catch { check(error as? SpeechModelStore.Failure == .checksumMismatch("vocab.json"), "Checksum mismatch: \(error)") }
            check(store.location(for: "parakeet320") == nil && workspace.leftovers().isEmpty, "Nothing installed")
            let linked = workspace.root.appendingPathComponent("Linked/LocalSpeech/parakeet160", isDirectory: true)
            Fixture.write(Fixture.fast, into: linked)
            let target = linked.appendingPathComponent("vocab.json")
            try! FileManager.default.removeItem(at: target)
            try! FileManager.default.createSymbolicLink(at: target, withDestinationURL: legacy.appendingPathComponent("vocab.json"))
            check(try! store.importModel("parakeet160", from: linked.deletingLastPathComponent()) == .notFound, "Symlinked sources are refused")
            check(try! store.importModel("parakeet160", from: workspace.root.appendingPathComponent("Nowhere")) == .notFound, "A missing source isn't an error")
        }
    }
}
