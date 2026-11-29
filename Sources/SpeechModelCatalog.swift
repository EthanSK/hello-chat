import Foundation

// The app's runtime view of Resources/SpeechModels.json. That file stays the single
// source for each model's repository, revision, file hashes, optional measured sizes
// and which models the bundle includes; build.sh installs an exact copy beside the
// models. Validation matches scripts/fetch-speech-models.py, so a catalog the build
// rejects can't drive a runtime download either. — Claude Opus 5.5
struct SpeechModelAsset: Equatable, Sendable {
    let id: String
    let repository: String
    let revision: String
    let subdirectory: String
    let files: [String: String] // Relative destination path → pinned SHA-256.
    let sourcePaths: [String: String] // Destination → repository path, for remapped graphs.
    let sizes: [String: Int64]? // Measured from hash-verified files; absent until recorded.

    var paths: [String] { files.keys.sorted() }
    var totalBytes: Int64? { sizes.map { $0.values.reduce(0, +) } }
    func sourcePath(for relative: String) -> String { sourcePaths[relative] ?? subdirectory + "/" + relative }
    // Pinned public file at an immutable commit; never a branch or account-specific URL.
    func remoteURL(for relative: String) -> URL? {
        guard files[relative] != nil else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "huggingface.co"
        components.path = "/\(repository)/resolve/\(revision)/\(sourcePath(for: relative))"
        return components.url
    }
}

enum SpeechModelPath {
    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    // Slash-separated parts without empty, "." or ".." components or unexpected characters.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }
}

struct SpeechModelCatalog: Equatable, Sendable {
    struct Invalid: Error, LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { "Speech model catalog is invalid: \(reason)" }
    }
    static let fileName = "SpeechModels.json"
    let rootID: String // The top-level entry; older bundles kept its files at LocalSpeech itself.
    let bundled: [String]
    let assets: [String: SpeechModelAsset]

    static func bundled(in bundle: Bundle = .main) -> SpeechModelCatalog? {
        guard let url = bundle.url(forResource: "SpeechModels", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? SpeechModelCatalog(data: data)
    }

    init(data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Invalid(reason: "not an object") }
        guard let rootID = object["id"] as? String else { throw Invalid(reason: "the top-level model needs an id") }
        var entries: [(String, [String: Any])] = [(rootID, object.filter { !["id", "bundled", "variants"].contains($0.key) })]
        if let variants = object["variants"] {
            guard let variants = variants as? [String: Any] else { throw Invalid(reason: "variants must be an object") }
            for (name, value) in variants.sorted(by: { $0.key < $1.key }) {
                guard let entry = value as? [String: Any] else { throw Invalid(reason: "\(name) must be an object") }
                entries.append((name, entry))
            }
        }
        var assets: [String: SpeechModelAsset] = [:]
        for (name, entry) in entries {
            guard assets[name] == nil else { throw Invalid(reason: "duplicate model \(name)") }
            assets[name] = try Self.asset(name, entry)
        }
        guard let bundled = object["bundled"] as? [String], !bundled.isEmpty, Set(bundled).count == bundled.count,
              bundled.allSatisfy({ assets[$0] != nil }) else { throw Invalid(reason: "bundled must list each packaged model once") }
        self.rootID = rootID
        self.bundled = bundled
        self.assets = assets
    }

    private static func asset(_ id: String, _ entry: [String: Any]) throws -> SpeechModelAsset {
        func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: "^" + pattern + "$", options: .regularExpression) != nil }
        guard SpeechModelPath.isSafe(id), !id.contains("/") else { throw Invalid(reason: "invalid model id") }
        let known: Set<String> = ["repository", "revision", "subdirectory", "files", "sourcePaths", "sizes"]
        guard Set(entry.keys).isSubset(of: known) else { throw Invalid(reason: "unknown key in \(id)") }
        guard let repository = entry["repository"] as? String, matches(repository, "[A-Za-z0-9._-]+/[A-Za-z0-9._-]+"),
              !repository.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw Invalid(reason: "invalid repository for \(id)") }
        guard let revision = entry["revision"] as? String, matches(revision, "[0-9a-f]{40}") else { throw Invalid(reason: "\(id) must pin a full commit") }
        guard let subdirectory = entry["subdirectory"] as? String, SpeechModelPath.isSafe(subdirectory) else { throw Invalid(reason: "invalid subdirectory for \(id)") }
        guard let files = entry["files"] as? [String: String], !files.isEmpty,
              files.allSatisfy({ SpeechModelPath.isSafe($0.key) && matches($0.value, "[0-9a-f]{64}") }) else { throw Invalid(reason: "invalid pinned files for \(id)") }
        let sourcePaths: [String: String]
        if let value = entry["sourcePaths"] {
            guard let remap = value as? [String: String], Set(remap.keys).isSubset(of: Set(files.keys)),
                  remap.values.allSatisfy(SpeechModelPath.isSafe) else { throw Invalid(reason: "invalid source remap for \(id)") }
            sourcePaths = remap
        } else { sourcePaths = [:] }
        var sizes: [String: Int64]?
        if let value = entry["sizes"] {
            guard let numbers = value as? [String: NSNumber], Set(numbers.keys) == Set(files.keys) else { throw Invalid(reason: "sizes must cover every file in \(id)") }
            var measured: [String: Int64] = [:]
            for (path, number) in numbers {
                // JSON booleans and fractions are not byte counts.
                guard CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number as CFNumber), number.int64Value > 0 else {
                    throw Invalid(reason: "sizes must be positive whole byte counts in \(id)")
                }
                measured[path] = number.int64Value
            }
            sizes = measured
        }
        return SpeechModelAsset(id: id, repository: repository, revision: revision, subdirectory: subdirectory,
                                files: files, sourcePaths: sourcePaths, sizes: sizes)
    }
}
