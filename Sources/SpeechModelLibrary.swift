import Combine
import Foundation
import Speech

// The OS version alone cannot tell us whether the user has an English model.
// Use the same local-only check in the picker and when starting recognition.
// Found and fixed by GPT-6.3 Astra.
enum AppleSpeechAssets: Equatable {
    case ready(Locale)
    case missing(String)

    static func english(in locales: [Locale]) -> Self {
        let english = locales.filter { $0.language.languageCode?.identifier == "en" }
        guard let locale = english.first(where: { $0.region?.identifier == "GB" }) ?? english.first else {
            return .missing("Install English speech files in macOS to use Apple Speech.")
        }
        return .ready(locale)
    }

    @available(macOS 26.0, *)
    static func installed() async -> Self {
        guard SpeechTranscriber.isAvailable else { return .missing("Apple Speech is unavailable on this Mac.") }
        return english(in: await SpeechTranscriber.installedLocales)
    }
}

// Ethan, 28 Nov 2026: “ship with the default model” and let the others be downloaded,
// with a Settings page to download or uninstall them. Only the bundled default must
// work offline from first launch; every other neural model is an explicit download.
// — Claude Opus 5.5

// Three separate values, so a requested download never replaces working recognition:
// `saved` is the user's explicit choice (the "speechModel" preference), `pending` a
// choice still downloading, and `running` what recognition uses. A missing saved model
// keeps its preference; recognition uses the bundled default until it's ready.
struct SpeechModelSelection: Equatable {
    private(set) var saved: SpeechModel
    private(set) var pending: SpeechModel?
    private(set) var running: SpeechModel

    init(saved: SpeechModel, canRun: (SpeechModel) -> Bool) {
        self.saved = saved
        running = Self.runnable(saved, canRun)
    }
    static func runnable(_ saved: SpeechModel, _ canRun: (SpeechModel) -> Bool) -> SpeechModel {
        canRun(saved) ? saved : .defaultModel
    }
    var waitingForSaved: Bool { running != saved && pending == nil }

    enum Request: Equatable { case unchanged, committed, needsDownload }
    // A usable model commits at once, as before. Anything else waits for its
    // download; the saved choice stays as it is until then.
    mutating func request(_ model: SpeechModel, canRun: (SpeechModel) -> Bool) -> Request {
        guard canRun(model) else { return model == pending ? .unchanged : .needsDownload }
        let hadPending = pending != nil
        pending = nil
        guard model != saved else { return hadPending ? .committed : .unchanged }
        saved = model
        return .committed
    }
    // The user confirmed the download. Re-requesting the saved model needs no pending
    // value: it becomes the running model once ready.
    mutating func awaitDownload(_ model: SpeechModel) { pending = model == saved ? nil : model }
    mutating func cancelPending() { pending = nil }
    // A verified install commits only the still-current request. A superseded one
    // stays downloaded and is never selected behind the user's back.
    mutating func installed(_ model: SpeechModel) -> Bool {
        guard pending == model else { return false }
        pending = nil; saved = model
        return true
    }
    // Recognition adopts the runnable model only when the owner says it's safe to switch.
    mutating func resolveRunning(canRun: (SpeechModel) -> Bool) -> Bool {
        let next = Self.runnable(saved, canRun)
        defer { running = next }
        return next != running
    }
    func protects(_ model: SpeechModel) -> Bool { model == saved || model == pending || model == running }
}

@MainActor final class SpeechModelLibrary: ObservableObject {
    enum Availability: Equatable { case bundled, downloaded, notDownloaded, system, unsupported(String) }
    enum Transfer: Equatable {
        case idle
        case downloading(received: Int64, total: Int64?)
        case verifying(received: Int64, total: Int64?)
        case installing
        case failed(String)
        var active: Bool { if case .idle = self { return false }; if case .failed = self { return false }; return true }
    }
    struct Status: Equatable {
        var availability: Availability
        var transfer: Transfer = .idle
        var bytes: Int64? // Recorded total from SpeechModels.json, when measured.
        var usable: Bool { [.bundled, .downloaded, .system].contains(availability) }
        var unavailableReason: String? {
            if case .unsupported(let reason) = availability { return reason }
            return nil
        }
    }

    @Published private(set) var statuses: [SpeechModel: Status] = [:]
    // Home's gear asks Settings to show its Speech Models section.
    @Published var revealRequest: UUID?
    var onAvailabilityChanged: ((SpeechModel) -> Void)?
    var onInstalled: ((SpeechModel) -> Void)?
    var onEvent: ((String, [String: Double], [String: String]) -> Void)?
    let store: SpeechModelStore?
    private let downloader: SpeechModelDownloader
    private let appleSpeechSupported: Bool
    private var checkingAppleSpeech = false
    private var appleAvailability: Availability = .unsupported("Checking for English speech files…")
    private var tasks: [SpeechModel: Task<Void, Never>] = [:]
    private var tokens: [SpeechModel: UUID] = [:]
    private var startupCleanup: Task<Void, Never>?

    init(store: SpeechModelStore? = .live,
         downloader: SpeechModelDownloader = SpeechModelDownloader(transport: URLSessionSpeechModelTransport.shared),
         appleSpeechSupported: Bool = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)),
         cleanUp: Bool = true,
         cleanup: @escaping @Sendable (SpeechModelStore) async -> Void = { $0.removeAbandonedItems() }) {
        self.store = store; self.downloader = downloader; self.appleSpeechSupported = appleSpeechSupported
        refresh()
        // Complete the startup sweep before any new staging writer starts, so
        // its active folder cannot be mistaken for an abandoned download.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        if cleanUp, let store { startupCleanup = Task.detached(priority: .utility) { await cleanup(store) } }
    }

    // Display-only fixtures: no store, downloader, network or file access.
    init(preview: [SpeechModel: Status]) {
        store = nil; appleSpeechSupported = false
        downloader = SpeechModelDownloader(transport: UnavailableTransport())
        statuses = preview
    }

    func status(_ model: SpeechModel) -> Status { statuses[model] ?? Status(availability: .unsupported("Unknown model.")) }
    // Recheck when returning from System Settings. Never request an asset download.
    func checkAppleSpeech(using probe: () async -> AppleSpeechAssets) async {
        guard appleSpeechSupported, !checkingAppleSpeech else { return }
        checkingAppleSpeech = true
        defer { checkingAppleSpeech = false }
        let result = await probe()
        guard !Task.isCancelled else { return }
        let wasReady = canRun(.appleLocal)
        switch result {
        case .ready: appleAvailability = .system
        case .missing(let reason): appleAvailability = .unsupported(reason)
        }
        guard status(.appleLocal).availability != appleAvailability else { return }
        statuses[.appleLocal] = Status(availability: appleAvailability)
        if wasReady != canRun(.appleLocal) { onAvailabilityChanged?(.appleLocal) }
    }

    func checkInstalledAppleSpeech() async {
        if #available(macOS 26.0, *) { await checkAppleSpeech { await AppleSpeechAssets.installed() } }
    }

    func canRun(_ model: SpeechModel) -> Bool { status(model).usable }
    var isTransferring: Bool { statuses.values.contains { $0.transfer.active } }
    var downloadedBytes: Int64? {
        let downloaded = statuses.values.filter { $0.availability == .downloaded }
        guard !downloaded.isEmpty else { return 0 }
        return downloaded.allSatisfy { $0.bytes != nil } ? downloaded.compactMap(\.bytes).reduce(0, +) : nil
    }

    // Cheap: file types and sizes only. Safe on the main thread.
    func refresh() {
        var next: [SpeechModel: Status] = [:]
        for model in SpeechModel.allCases {
            var status = statuses[model] ?? Status(availability: .notDownloaded)
            status.bytes = store?.catalog.assets[model.rawValue]?.totalBytes
            if model == .appleLocal {
                status.availability = appleSpeechSupported ? appleAvailability : .unsupported("Needs macOS 26 or later.")
            } else if let store, store.catalog.assets[model.rawValue] != nil {
                switch store.location(for: model.rawValue)?.source {
                case .bundled: status.availability = .bundled
                case .downloaded: status.availability = .downloaded
                case nil: status.availability = .notDownloaded
                }
            } else {
                status.availability = .unsupported("This build doesn't include download details for it.")
            }
            next[model] = status
        }
        if next != statuses { statuses = next }
    }

    func needsDownload(_ model: SpeechModel) -> Bool {
        model != .appleLocal && status(model).availability == .notDownloaded
    }

    // Starts only on an explicit request. A second request while one runs is ignored.
    func download(_ model: SpeechModel) {
        guard needsDownload(model), !status(model).transfer.active,
              let store, let asset = store.catalog.assets[model.rawValue] else { return }
        let token = UUID()
        tokens[model] = token
        statuses[model]?.transfer = .downloading(received: 0, total: asset.totalBytes)
        onEvent?("speech.model.download.started", ["bytes": Double(asset.totalBytes ?? -1)], ["model": model.rawValue])
        let downloader = self.downloader
        let startupCleanup = self.startupCleanup
        let report: @Sendable (SpeechModelProgress) -> Void = { [weak self] progress in
            guard let self else { return }
            Task { @MainActor in self.progressed(model, token: token, progress) }
        }
        tasks[model] = Task { [weak self] in
            do {
                await startupCleanup?.value
                try Task.checkCancellation()
                _ = try await downloader.install(asset, store: store, progress: report)
                self?.finished(model, token: token, failure: nil)
            } catch is CancellationError {
                self?.finished(model, token: token, failure: CancellationError())
            } catch {
                self?.finished(model, token: token, failure: error)
            }
        }
    }

    // Stops the transfer at once; staging is removed by the downloader. A model that
    // already finished installing stays installed, and a superseded request isn't revived.
    func cancel(_ model: SpeechModel) {
        guard tokens[model] != nil else { return }
        tokens[model] = nil
        tasks[model]?.cancel(); tasks[model] = nil
        statuses[model]?.transfer = .idle
        onEvent?("speech.model.download.cancelled", [:], ["model": model.rawValue])
        refresh()
    }
    func dismissFailure(_ model: SpeechModel) {
        if case .failed = status(model).transfer { statuses[model]?.transfer = .idle }
    }

    // Normal Quit: stop transfers and let each one remove its staging folder.
    func cancelAll() async {
        let running = Array(tasks.values)
        for model in Array(tokens.keys) { cancel(model) }
        for task in running { await task.value }
        await startupCleanup?.value
    }

    enum RemovalError: Error, LocalizedError, Equatable {
        case notRemovable, inUse
        var errorDescription: String? {
            switch self {
            case .notRemovable: return "Only downloaded models can be removed."
            case .inUse: return "This model is selected or in use. Choose another speech model on Home first."
            }
        }
    }
    // The caller passes its selection so a saved, pending or running model is never removed.
    func remove(_ model: SpeechModel, protected: Bool) throws {
        guard status(model).availability == .downloaded, !status(model).transfer.active, let store else { throw RemovalError.notRemovable }
        guard !protected else { throw RemovalError.inUse }
        let retired = try store.retireDownloaded(model.rawValue)
        statuses[model]?.transfer = .idle
        refresh()
        onEvent?("speech.model.removed", ["bytes": Double(status(model).bytes ?? -1)], ["model": model.rawValue])
        if let retired { Task.detached(priority: .utility) { store.purge(retired) } }
    }

    private func progressed(_ model: SpeechModel, token: UUID, _ progress: SpeechModelProgress) {
        guard tokens[model] == token, statuses[model]?.transfer.active == true else { return }
        switch progress.phase {
        case .downloading: statuses[model]?.transfer = .downloading(received: progress.received, total: progress.total)
        case .verifying: statuses[model]?.transfer = .verifying(received: progress.received, total: progress.total)
        case .installing: statuses[model]?.transfer = .installing
        }
    }

    private func finished(_ model: SpeechModel, token: UUID, failure: Error?) {
        let current = tokens[model] == token
        if current { tokens[model] = nil; tasks[model] = nil }
        refresh()
        guard current else { return }
        if let failure {
            if failure is CancellationError { statuses[model]?.transfer = .idle; return }
            let message = (failure as? LocalizedError)?.errorDescription ?? failure.localizedDescription
            statuses[model]?.transfer = .failed(message)
            // Short reason codes only; storage details can name local paths.
            var reason = (failure as? SpeechModelDownloadError).map { String(describing: $0) } ?? "error"
            if case .storage? = failure as? SpeechModelDownloadError { reason = "storage" }
            onEvent?("speech.model.download.failed", [:], ["model": model.rawValue, "reason": reason])
            return
        }
        statuses[model]?.transfer = .idle
        onEvent?("speech.model.download.finished", ["bytes": Double(status(model).bytes ?? -1)], ["model": model.rawValue])
        if status(model).usable { onInstalled?(model) }
    }
}

private struct UnavailableTransport: SpeechModelTransport {
    func send(_ request: URLRequest) async throws -> SpeechModelHTTPResponse { throw URLError(.notConnectedToInternet) }
}
