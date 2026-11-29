import CryptoKit
import Foundation

// Where each pinned speech model's files are and whether recognition may use them.
// The app bundle carries only SpeechModels.json's bundled model(s), at
// LocalSpeech/<id>. Other models live in the app's own cache, one folder per pinned
// revision: Application Support/HelloChat/SpeechModels/<id>/<revision>. A folder is
// usable only through the receipt written after every file's SHA-256 passed, and only
// while that receipt matches the current pin, so a changed pin makes it stale rather
// than loadable. Installs, imports and removals rename whole folders on one volume.
// Nothing here reads outside the bundle, this cache, or a folder an installer names.
// — Claude Opus 5.5
struct SpeechModelStore: Sendable {
    enum Source: Equatable, Sendable { case bundled, downloaded }
    struct Location: Equatable, Sendable { let directory: URL; let source: Source }
    enum Failure: Error, Equatable, LocalizedError {
        case missing(String), sizeMismatch(String), checksumMismatch(String), notRegularFile(String), unknownModel(String)
        var errorDescription: String? {
            switch self {
            case .missing(let path): return "A model file is missing: \(path)."
            case .sizeMismatch(let path): return "A model file has the wrong size: \(path)."
            case .checksumMismatch(let path): return "A model file doesn't match its pinned checksum: \(path)."
            case .notRegularFile(let path): return "A model path isn't a regular file or folder: \(path)."
            case .unknownModel(let id): return "This build has no download details for \(id)."
            }
        }
    }
    static let receiptName = ".hchat-model-receipt.json"
    static let stagingPrefix = ".staging-", retiredPrefix = ".removing-"

    let catalog: SpeechModelCatalog
    let bundleRoot: URL? // <App>/Contents/Resources/LocalSpeech
    let cacheRoot: URL
    var availableCapacity: @Sendable (URL) -> Int64? = { SpeechModelStore.volumeCapacity($0) }

    // Normal app/CLI lookups. Tests and fixtures construct their own roots.
    static let live: SpeechModelStore? = SpeechModelCatalog.bundled().map {
        SpeechModelStore(catalog: $0, bundleRoot: Bundle.main.resourceURL?.appendingPathComponent("LocalSpeech", isDirectory: true),
                         cacheRoot: AppPaths.support.appendingPathComponent("SpeechModels", isDirectory: true))
    }

    func cacheDirectory(for asset: SpeechModelAsset) -> URL {
        cacheRoot.appendingPathComponent(asset.id, isDirectory: true).appendingPathComponent(asset.revision, isDirectory: true)
    }

    // Cheap check for listening: file types and sizes, plus the cache receipt. The
    // full hash runs when files are installed; the bundle is sealed by its signature.
    func location(for id: String) -> Location? {
        guard let asset = catalog.assets[id] else { return nil }
        if let bundled = bundleRoot?.appendingPathComponent(id, isDirectory: true),
           (try? Self.sizesOnDisk(asset, in: bundled)) != nil {
            return Location(directory: bundled, source: .bundled)
        }
        let cached = cacheDirectory(for: asset)
        guard let receipt = Self.receipt(in: cached), receipt.matches(asset),
              let measured = try? Self.sizesOnDisk(asset, in: cached), measured == receipt.sizes else { return nil }
        return Location(directory: cached, source: .downloaded)
    }

    // Exact sizes of every pinned file, refusing symlinks and anything not a regular file or folder.
    static func sizesOnDisk(_ asset: SpeechModelAsset, in directory: URL) throws -> [String: Int64] {
        guard isRealDirectory(directory) else { throw Failure.missing(".") }
        var sizes: [String: Int64] = [:]
        for path in asset.paths {
            let size = try regularFileSize(path, under: directory)
            if let expected = asset.sizes?[path], expected != size { throw Failure.sizeMismatch(path) }
            sizes[path] = size
        }
        return sizes
    }

    // Full verification of an installed or staged copy. Cancellable between reads.
    static func verify(_ asset: SpeechModelAsset, in directory: URL) throws -> [String: Int64] {
        let sizes = try sizesOnDisk(asset, in: directory)
        for path in asset.paths {
            try Task.checkCancellation()
            guard try sha256(of: directory.appendingPathComponent(path)) == asset.files[path] else { throw Failure.checksumMismatch(path) }
        }
        return sizes
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // A fresh, owned temporary folder on the cache's volume, so install is a rename.
    func makeStaging() throws -> URL {
        try Self.ensureDirectory(cacheRoot)
        let staging = cacheRoot.appendingPathComponent(Self.stagingPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return staging
    }

    // Publish a fully verified staging folder. An existing valid install wins and the
    // duplicate is discarded; an invalid leftover is retired first. Other revisions of
    // the same model can't run with this catalog, so they are retired afterwards.
    @discardableResult
    func install(_ asset: SpeechModelAsset, from staging: URL, sizes: [String: Int64]) throws -> URL {
        let files = FileManager.default
        let destination = cacheDirectory(for: asset)
        if location(for: asset.id)?.directory == destination {
            try? files.removeItem(at: staging)
            return destination
        }
        let receipt = SpeechModelReceipt(asset: asset, sizes: sizes)
        try JSONEncoder().encode(receipt).write(to: staging.appendingPathComponent(Self.receiptName), options: .atomic)
        let modelRoot = destination.deletingLastPathComponent()
        try Self.ensureDirectory(modelRoot)
        if files.fileExists(atPath: destination.path) || Self.isSymlink(destination) { purge(try retire(destination)) }
        try files.moveItem(at: staging, to: destination)
        for item in (try? files.contentsOfDirectory(at: modelRoot, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent != asset.revision {
            if let retired = try? retire(item) { purge(retired) }
        }
        return destination
    }

    // Removal is two steps: an instant rename that makes the model unavailable, then
    // deletion, which callers run off the main thread.
    func retireDownloaded(_ id: String) throws -> URL? {
        let folder = cacheRoot.appendingPathComponent(id, isDirectory: true)
        guard catalog.assets[id] != nil, FileManager.default.fileExists(atPath: folder.path) || Self.isSymlink(folder) else { return nil }
        return try retire(folder)
    }
    func retire(_ item: URL) throws -> URL {
        let retired = cacheRoot.appendingPathComponent(Self.retiredPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.moveItem(at: item, to: retired)
        return retired
    }
    func purge(_ retired: URL) { try? FileManager.default.removeItem(at: retired) } // Removes a symlink itself, never its target.

    // Interrupted downloads, imports and removals leave only these owned names behind.
    func removeAbandonedItems() {
        for item in (try? FileManager.default.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent.hasPrefix(Self.stagingPrefix) || item.lastPathComponent.hasPrefix(Self.retiredPrefix) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // Copy verified files from an explicit source, such as an older H Chat's
    // Contents/Resources/LocalSpeech before an installer replaces it, or a transitional
    // bundle. Copies (never moves) only pinned paths, hashes the copy, then installs it.
    enum ImportOutcome: String, Codable, Sendable { case imported, alreadyAvailable, notFound }
    func importModel(_ id: String, from source: URL) throws -> ImportOutcome {
        guard let asset = catalog.assets[id] else { throw Failure.unknownModel(id) }
        if location(for: id) != nil { return .alreadyAvailable }
        let candidates = [source.appendingPathComponent(id, isDirectory: true)] + (id == catalog.rootID ? [source] : [])
        guard let folder = candidates.first(where: { (try? Self.sizesOnDisk(asset, in: $0)) != nil }) else { return .notFound }
        let staging = try makeStaging()
        do {
            for path in asset.paths {
                let target = staging.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: folder.appendingPathComponent(path), to: target)
            }
            try install(asset, from: staging, sizes: try Self.verify(asset, in: staging))
            return .imported
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    static func volumeCapacity(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: File checks without following links.
    private static func type(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }
    static func isSymlink(_ url: URL) -> Bool { type(url) == .typeSymbolicLink }
    static func isRealDirectory(_ url: URL) -> Bool { type(url) == .typeDirectory }
    private static func regularFileSize(_ path: String, under root: URL) throws -> Int64 {
        guard SpeechModelPath.isSafe(path) else { throw Failure.notRegularFile(path) }
        var current = root
        let parts = path.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            current.appendPathComponent(part)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: current.path) else { throw Failure.missing(path) }
            let kind = attributes[.type] as? FileAttributeType
            if index < parts.count - 1 {
                guard kind == .typeDirectory else { throw Failure.notRegularFile(path) }
            } else {
                guard kind == .typeRegular, let size = (attributes[.size] as? NSNumber)?.int64Value else { throw Failure.notRegularFile(path) }
                return size
            }
        }
        throw Failure.missing(path)
    }
    private static func ensureDirectory(_ url: URL) throws {
        if isRealDirectory(url) { return }
        if isSymlink(url) { throw Failure.notRegularFile(url.lastPathComponent) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    static func receipt(in directory: URL) -> SpeechModelReceipt? {
        let url = directory.appendingPathComponent(receiptName)
        guard type(url) == .typeRegular, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SpeechModelReceipt.self, from: data)
    }
}

// Written only after every file's hash passed. Binds the folder to the exact pin;
// sizes are the measured bytes the quick launch check compares.
struct SpeechModelReceipt: Codable, Equatable, Sendable {
    var format = 1
    let model: String
    let repository: String
    let revision: String
    let subdirectory: String
    let sourcePaths: [String: String]
    let files: [String: String]
    let sizes: [String: Int64]
    init(asset: SpeechModelAsset, sizes: [String: Int64]) {
        model = asset.id; repository = asset.repository; revision = asset.revision
        subdirectory = asset.subdirectory; sourcePaths = asset.sourcePaths; files = asset.files; self.sizes = sizes
    }
    func matches(_ asset: SpeechModelAsset) -> Bool {
        format == 1 && model == asset.id && repository == asset.repository && revision == asset.revision
            && subdirectory == asset.subdirectory && sourcePaths == asset.sourcePaths && files == asset.files
            && Set(sizes.keys) == Set(files.keys) && (asset.sizes == nil || asset.sizes == sizes)
    }
}
