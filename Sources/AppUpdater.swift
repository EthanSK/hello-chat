// Sparkle owns update discovery, signatures and installation. H Chat chooses
// when to restart and detaches without ending external calls. — GPT-6.3 Astra
import AppKit
import Combine
import Sparkle

@MainActor final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheck = false
    @Published private(set) var waitingToInstall = false
    @Published private(set) var configured = false
    // Ethan's “auto restart and update” is independent of downloading. Keep
    // the existing default until this Mac's user opts out. — GPT-6.3 Astra
    static let automaticRestartsKey = "automaticUpdateRestarts"
    private let defaults: UserDefaults
    @Published var automaticRestarts: Bool {
        didSet {
            defaults.set(automaticRestarts, forKey: Self.automaticRestartsKey)
            installation.requestCheck()
        }
    }
    private var automaticRelaunchBuild: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automaticRestarts = defaults.object(forKey: Self.automaticRestartsKey) as? Bool ?? true
        super.init()
    }

    private weak var model: GateModel?
    private var prepareToQuit: (() async -> Bool)?
    private var restoreAfterAbort: (() async -> Void)?
    // "Last updated": the build Sparkle has committed to installing, so the exit that
    // hands over to Sparkle can name it (review finding 3, GPT-6.2 Astra). Armed only by
    // Sparkle's own signals that an install is going ahead or set to install on quit.
    // Cleared when the user skips that build, dismisses it before it is installing, or
    // cancels authorization. Other aborts keep it, because Sparkle's automatic driver
    // aborts after arming an on-quit install that its installer still performs
    // (SPUAutomaticUpdateDriver 2.10.1, installerDidFinishPreparation). — Claude Opus 5.5
    private(set) var expectedInstallBuild: String?
    // An early Install choice can still be cancelled during download. Keep
    // it separate from any update already scheduled for Quit. — GPT-6.2 Astra
    private var selectedDownloadBuild: String?
    private func armInstallTarget(_ item: SUAppcastItem) {
        expectedInstallBuild = item.versionString
        if selectedDownloadBuild == item.versionString { selectedDownloadBuild = nil }
    }
    private func clearInstallTarget(_ item: SUAppcastItem?) {
        if item == nil || item?.versionString == selectedDownloadBuild { selectedDownloadBuild = nil }
        if item == nil || item?.versionString == expectedInstallBuild { expectedInstallBuild = nil }
    }
    private var observations = Set<AnyCancellable>()
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false,
        updaterDelegate: self, userDriverDelegate: nil)
    private lazy var installation = UpdateInstallation(mayInstall: { [weak self] in
        guard let model = self?.model else { return false }
        return UpdateSafety.canRelaunch(busy: model.busy || model.runningCustomScript || model.notificationReplies.hasOpenAttempt, checkingSpeech: model.checkingSpeech,
                                       capturingStartupSpeech: model.capturingStartupSpeech,
                                       switchingSpeakerOutput: model.switchingSpeakerOutput,
                                       transferringSpeechModel: model.speechModels.isTransferring)
    }, prepare: { [weak self] in
        guard let prepare = self?.prepareToQuit else { return false }
        return await prepare()
    }, restore: { [weak self] in await self?.restoreAfterAbort?() },
    waitingChanged: { [weak self] in self?.waitingToInstall = $0 })

    var automaticChecks: Bool {
        get { configured && controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue; objectWillChange.send() }
    }
    var automaticDownloads: Bool {
        get { configured && controller.updater.automaticallyDownloadsUpdates }
        set { controller.updater.automaticallyDownloadsUpdates = newValue; objectWillChange.send() }
    }

    func start(model: GateModel, prepareToQuit: @escaping () async -> Bool,
               restoreAfterAbort: @escaping () async -> Void) {
        guard self.model == nil else { return }
        self.model = model
        self.prepareToQuit = prepareToQuit
        self.restoreAfterAbort = restoreAfterAbort
        // Unconfigured development builds never pretend to offer a working
        // updater. Release packaging requires the real, matching public key.
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        configured = true
        controller.updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.canCheck = $0 }.store(in: &observations)
        model.$busy.combineLatest(model.$checkingSpeech, model.$switchingSpeakerOutput, model.$runningCustomScript)
            .sink { [weak self] _, _, _, _ in
                Task { @MainActor [weak self] in
                    // Published sends before its value changes; yield to read
                    // the resulting state, without adding a timed delay.
                    await Task.yield()
                    self?.resumeIfIdle()
                }
            }.store(in: &observations)
        model.speechModels.$statuses
            .sink { [weak self] _ in Task { @MainActor [weak self] in await Task.yield(); self?.resumeIfIdle() } }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.resumeIfIdle() }.store(in: &observations)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .sink { [weak self] _ in self?.resumeIfIdle() }.store(in: &observations)
        controller.startUpdater()
    }

    func checkForUpdates() { if canCheck { controller.checkForUpdates(nil) } }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        armInstallTarget(item)
        let automatic = automaticRelaunchBuild == item.versionString
        automaticRelaunchBuild = nil
        installation.offer(permitted: { [weak self] in
            !automatic || self?.automaticRestarts == true
        }) {
            Diagnostics.shared.record("update.relaunch.ready")
            installHandler()
        }
        return true
    }

    // With restart off, leave the download with Sparkle for normal Quit.
    // Otherwise ask for relaunch once. The delegate above still owns all
    // preparation, including a late opt-out while H Chat is busy. — GPT-6.3 Astra
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        armInstallTarget(item)
        guard automaticRestarts else {
            automaticRelaunchBuild = nil
            Diagnostics.shared.record("update.install.on_quit")
            return false
        }
        automaticRelaunchBuild = item.versionString
        immediateInstallHandler()
        return true
    }

    // Sparkle calls this immediately before it installs an update. — Claude Opus 5.5
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        armInstallTarget(item)
    }

    // Sparkle's documented meanings (SPUUpdaterDelegate.h, 2.10.1): Install goes ahead;
    // Dismiss while the stage is Installing still installs on termination; Dismiss
    // earlier keeps a download for a later reminder; Skip cancels the installer.
    // — Claude Opus 5.5
    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        automaticRelaunchBuild = nil
        switch choice {
        case .install where state.stage == .installing: armInstallTarget(updateItem)
        case .install: selectedDownloadBuild = updateItem.versionString
        case .dismiss where state.stage == .installing: armInstallTarget(updateItem)
        default: clearInstallTarget(updateItem)
        }
    }

    // Sparkle has handed this selected item to its installer. The new
    // installation must still prove its identity and minute. — GPT-6.2 Astra
    func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        if selectedDownloadBuild == item.versionString { armInstallTarget(item) }
    }
    func userDidCancelDownload(_ updater: SPUUpdater) { selectedDownloadBuild = nil }

    func resumeIfIdle() {
        installation.requestCheck()
    }

    func restartToUpdate() {
        installation.requestCheck(manual: true)
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        automaticRelaunchBuild = nil
        // The user declined the installer's authorization request: nothing installs.
        selectedDownloadBuild = nil
        let failure = error as NSError
        if failure.domain == SUSparkleErrorDomain, failure.code == Int(SUError.installationCanceledError.rawValue) {
            clearInstallTarget(nil)
        }
        Task { await installation.abort() }
        Diagnostics.shared.failure("update.aborted", error)
    }
}
