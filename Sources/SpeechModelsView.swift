import AppKit
import SwiftUI

// Ethan's model flow (28 Nov 2026): Home keeps the one speech model selector; its gear
// opens Settings → Speech Models, the page that downloads and removes models. Only the
// bundled default works offline from first launch. Picking a model that isn't
// downloaded asks first, shows real progress, and keeps the current model running
// until every file is checked. Views take value snapshots and closures, so the
// display-only preview needs no GateModel, store or network. — Claude Opus 5.5
enum SpeechModelText {
    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    static func menuTitle(_ model: SpeechModel, _ status: SpeechModelLibrary.Status) -> String {
        if status.transfer.active { return model.title + " (downloading)" }
        return status.availability == .notDownloaded ? model.title + " (not downloaded)" : model.title
    }

    static func fraction(_ transfer: SpeechModelLibrary.Transfer) -> Double? {
        switch transfer {
        case .downloading(let received, let total?), .verifying(let received, let total?):
            return total > 0 ? min(1, Double(received) / Double(total)) : nil
        default: return nil
        }
    }

    static func progress(_ transfer: SpeechModelLibrary.Transfer) -> String? {
        switch transfer {
        case .downloading(let received, let total):
            guard let total, total > 0 else { return "Downloading · \(size(received)) so far" }
            return "Downloading · \(Int((Double(received) / Double(total) * 100).rounded(.down)))% · \(size(received)) of \(size(total))"
        case .verifying: return "Checking downloaded files…"
        case .installing: return "Finishing…"
        default: return nil
        }
    }

    static func downloadMessage(_ model: SpeechModel, bytes: Int64?, running: SpeechModel) -> String {
        let amount = bytes.map { "about \(size($0))" } ?? "this model"
        return "Downloads \(amount) from Hugging Face, at the exact version this release of H Chat pins, and checks every file before using it. "
            + "Until it's ready, H Chat keeps using \(running.title). Speech is still recognized only on this Mac."
    }

    static func caption(_ model: SpeechModel, _ status: SpeechModelLibrary.Status, _ selection: SpeechModelSelection) -> String {
        var parts: [String] = []
        if let progress = progress(status.transfer) {
            parts.append(progress)
        } else if case .failed(let message) = status.transfer {
            return message
        } else {
            switch status.availability {
            case .bundled: parts.append("Included with H Chat · works offline")
            case .downloaded: parts.append("Downloaded")
            case .notDownloaded: parts.append("Not downloaded")
            case .system: parts.append("Provided by macOS, using its installed English speech assets")
            case .unsupported(let reason): return reason
            }
            if let bytes = status.bytes, status.availability != .system { parts.append(size(bytes)) }
        }
        if model == selection.running { parts.append("In use") }
        else if model == selection.pending { parts.append("Used once it's ready") }
        else if model == selection.saved { parts.append("Selected; \(selection.running.modelName) is used until it's downloaded") }
        return parts.joined(separator: " · ")
    }
}

// Home's row: title, info, the selector and a gear, like Command microphone. A
// status line appears only while a chosen model is downloading, failed or missing.
struct SpeechModelPicker: View {
    @ObservedObject var library: SpeechModelLibrary
    let selection: SpeechModelSelection
    let switchWaiting: Bool
    let disabled: Bool
    let request: (SpeechModel) -> Void
    let askToDownload: (SpeechModel) -> Void
    let retry: (SpeechModel) -> Void
    let cancel: (SpeechModel) -> Void
    let openLibrary: () -> Void

    private var target: SpeechModel? { selection.pending ?? (selection.running != selection.saved ? selection.saved : nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 6) {
                    Text("Speech model")
                    CommandInfoButton(title: "Speech model", detail: "Turns command microphone audio into text on this Mac. \(selection.running.detail) "
                        + "\(SpeechModel.defaultModel.modelName) is included. Other models download only when you choose them; the gear opens Speech Models in Settings. "
                        + "Models marked supports word hints use enabled commands' main phrases during recognition. Alternate phrases are checked after recognition.")
                }
                Spacer(minLength: 12)
                CommandSettingsButton(title: "Speech models", open: openLibrary)
                    .accessibilityIdentifier("speechModelSettings")
            }
            // The version, word-hint support and latency must remain readable;
            // the former title/picker/gear single line clipped the selected model. — GPT-6.1 Sol
            Picker(selection: Binding(get: { selection.pending ?? selection.saved }, set: request)) {
                ForEach(SpeechModel.allCases) { choice in
                    Text(SpeechModelText.menuTitle(choice, library.status(choice))).tag(choice)
                        .disabled(library.status(choice).unavailableReason != nil)
                }
            } label: { Text("Speech model") }
            .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
            .disabled(disabled).accessibilityIdentifier("speechModelPicker")
            if let target { notice(for: target) }
        }
    }

    @ViewBuilder private func notice(for model: SpeechModel) -> some View {
        let status = library.status(model)
        VStack(alignment: .leading, spacing: 4) {
            if let progress = SpeechModelText.progress(status.transfer) {
                if let fraction = SpeechModelText.fraction(status.transfer) { ProgressView(value: fraction).controlSize(.small) }
                else { ProgressView().progressViewStyle(.linear).controlSize(.small) }
                HStack(alignment: .firstTextBaseline) {
                    Text("\(model.title): \(progress.lowercasedFirst). Using \(selection.running.title) until it's ready.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Cancel") { cancel(model) }.controlSize(.small)
                        .accessibilityLabel("Cancel downloading \(model.title)").accessibilityIdentifier("speechModelCancel")
                }
            } else if case .failed(let message) = status.transfer {
                Label("Couldn't download \(model.title). \(message)", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Still using \(selection.running.title).").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Try Again") { retry(model) }.controlSize(.small).accessibilityIdentifier("speechModelRetry")
                    if model == selection.pending {
                        Button("Cancel") { cancel(model) }.controlSize(.small).accessibilityIdentifier("speechModelCancel")
                    }
                }
            } else if status.usable {
                Text(switchWaiting ? "\(model.title) is ready. H Chat switches to it when the current action finishes."
                                   : "Preparing \(model.title)…")
                    .font(.caption).foregroundStyle(.secondary)
            } else if case .unsupported(let reason) = status.availability {
                Text("\(model.title) can't be used here. \(reason) Using \(selection.running.title).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(model.title) isn't downloaded. Using \(selection.running.title) for now.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Download…") { askToDownload(model) }.controlSize(.small)
                        .accessibilityLabel("Download \(model.title)").accessibilityIdentifier("speechModelDownload")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speechModelStatus")
    }
}

// Settings → Speech Models: every model's real state, size when recorded, and the
// one Download / Cancel / Try Again / Remove control that applies.
struct SpeechModelLibrarySection: View {
    static let anchor = "speechModels"
    @ObservedObject var library: SpeechModelLibrary
    let selection: SpeechModelSelection
    let error: String?
    let download: (SpeechModel) -> Void
    let cancel: (SpeechModel) -> Void
    let remove: (SpeechModel) -> Void
    let chooseOnHome: () -> Void

    var body: some View {
        Section("Speech Models") {
            Text("\(SpeechModel.defaultModel.modelName) is included, so listening works offline from the start. Other models download from Hugging Face only when you ask, and recognition always runs on this Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .id(Self.anchor)
                .background(SpeechModelRevealAnchor(request: library.revealRequest) { request in
                    if library.revealRequest == request { library.revealRequest = nil }
                })
            ForEach(SpeechModel.allCases) { row($0) }
            if let used = library.downloadedBytes, used > 0 {
                Text("Downloaded models use \(SpeechModelText.size(used)) on this Mac.").foregroundStyle(.secondary)
                    .accessibilityIdentifier("speechModelStorage")
            }
            if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("speechModelRemovalError") }
            Button("Choose the speech model on Home", action: chooseOnHome).accessibilityIdentifier("speechModelChooseOnHome")
        }
    }

    private func row(_ model: SpeechModel) -> some View {
        let status = library.status(model)
        var failed = false
        if case .failed = status.transfer { failed = true }
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title)
                Text(SpeechModelText.caption(model, status, selection))
                    .font(.caption).foregroundStyle(failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let fraction = SpeechModelText.fraction(status.transfer) { ProgressView(value: fraction).controlSize(.small) }
                else if status.transfer.active { ProgressView().progressViewStyle(.linear).controlSize(.small) }
            }
            Spacer(minLength: 8)
            control(model, status)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speechModelRow-\(model.rawValue)")
    }

    @ViewBuilder private func control(_ model: SpeechModel, _ status: SpeechModelLibrary.Status) -> some View {
        if status.transfer.active {
            Button("Cancel") { cancel(model) }
                .accessibilityLabel("Cancel downloading \(model.title)").accessibilityIdentifier("speechModelCancel-\(model.rawValue)")
        } else if case .failed = status.transfer, status.availability == .notDownloaded {
            Button("Try Again") { download(model) }
                .accessibilityLabel("Try downloading \(model.title) again").accessibilityIdentifier("speechModelRetry-\(model.rawValue)")
        } else if status.availability == .notDownloaded {
            Button("Download") { download(model) }
                .accessibilityLabel("Download \(model.title)").accessibilityIdentifier("speechModelDownload-\(model.rawValue)")
        } else if status.availability == .downloaded {
            let protected = selection.protects(model)
            Button("Remove…") { remove(model) }
                .disabled(protected)
                .help(protected ? "Cannot remove model while selected or in use. Choose another speech model on Home first." : "Delete this model's downloaded files")
                .accessibilityLabel("Remove \(model.title)").accessibilityIdentifier("speechModelRemove-\(model.rawValue)")
        }
    }
}

// Home's gear can open a new Settings scene before SwiftUI has laid out its Form.
// Keep the one pending request until this real destination is visible in its native
// scroll view; no timed retry, second window or model selection is needed.
// Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
struct SpeechModelRevealAnchor: NSViewRepresentable {
    let request: UUID?
    let revealed: (UUID) -> Void

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.request = request
        view.revealed = revealed
        view.needsLayout = true
    }

    final class Host: NSView {
        var request: UUID?
        var revealed: ((UUID) -> Void)?
        private var confirming: UUID?

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsLayout = true }
        override func layout() {
            super.layout()
            guard let request, confirming != request, window != nil,
                  bounds.width > 0, bounds.height > 0,
                  let scroll = enclosingScrollView, let document = scroll.documentView,
                  scroll.contentView.bounds.height > 0,
                  document.bounds.height > scroll.contentView.bounds.height else { return }
            let destination = convert(bounds, to: document)
            guard document.bounds.contains(destination) else { return }
            let clip = scroll.contentView
            let y = document.isFlipped ? destination.minY : destination.maxY - clip.bounds.height
            let target = clip.constrainBoundsRect(NSRect(x: clip.bounds.minX, y: y,
                                                        width: clip.bounds.width, height: clip.bounds.height))
            clip.scroll(to: target.origin)
            scroll.reflectScrolledClipView(clip)
            guard scroll.documentVisibleRect.contains(destination) else { return }
            confirming = request
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.confirming == request { self.confirming = nil }
                guard self.request == request, self.window != nil,
                      let currentScroll = self.enclosingScrollView,
                      let currentDocument = currentScroll.documentView,
                      currentScroll.documentVisibleRect.contains(self.convert(self.bounds, to: currentDocument)) else { return }
                self.revealed?(request)
            }
        }
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

// Display-only fixture for renders: representative download, failure, missing and
// installed states. No GateModel, store, network, capture or saved preferences. Its
// round sizes are layout placeholders, never measured model sizes.
struct SpeechModelsPreviewApp: App {
    private static let megabyte: Int64 = 1_000_000
    @StateObject private var downloading = SpeechModelLibrary(preview: Self.statuses(parakeet320: .init(availability: .notDownloaded,
        transfer: .downloading(received: 100 * megabyte, total: 300 * megabyte), bytes: 300 * megabyte)))
    @StateObject private var missing = SpeechModelLibrary(preview: Self.statuses(parakeet160: .init(availability: .notDownloaded, bytes: 300 * megabyte)))
    @StateObject private var failed = SpeechModelLibrary(preview: Self.statuses(parakeet320: .init(availability: .notDownloaded,
        transfer: .failed(SpeechModelDownloadError.offline.errorDescription ?? ""), bytes: 300 * megabyte)))
    @StateObject private var library = SpeechModelLibrary(preview: Self.statuses(
        parakeet320: .init(availability: .notDownloaded, transfer: .downloading(received: 100 * megabyte, total: 300 * megabyte), bytes: 300 * megabyte),
        parakeet160: .init(availability: .downloaded, bytes: 300 * megabyte)))

    private static func statuses(parakeet320: SpeechModelLibrary.Status = .init(availability: .notDownloaded, bytes: 300 * megabyte),
                                 parakeet160: SpeechModelLibrary.Status = .init(availability: .notDownloaded)) -> [SpeechModel: SpeechModelLibrary.Status] {
        [.nemotron560: .init(availability: .bundled, bytes: 600 * megabyte), .parakeet320: parakeet320, .parakeet160: parakeet160,
         .appleLocal: .init(availability: .system)]
    }
    private static func selection(saved: SpeechModel, pending: SpeechModel? = nil, usable: Set<SpeechModel>) -> SpeechModelSelection {
        var selection = SpeechModelSelection(saved: saved) { usable.contains($0) }
        if let pending { selection.awaitDownload(pending) }
        return selection
    }

    var body: some Scene {
        Window("Speech models preview", id: "speech-models-preview") {
            Form {
                Text("Fixture states for layout checks. Sizes are placeholders, not measured models.")
                    .font(.caption).foregroundStyle(.secondary)
                Section("Home · downloading a chosen model") {
                    picker(downloading, Self.selection(saved: .nemotron560, pending: .parakeet320, usable: [.nemotron560, .appleLocal]))
                }
                Section("Home · saved model missing after an update") {
                    picker(missing, Self.selection(saved: .parakeet160, usable: [.nemotron560, .appleLocal]))
                }
                Section("Home · download failed offline") {
                    picker(failed, Self.selection(saved: .nemotron560, pending: .parakeet320, usable: [.nemotron560, .appleLocal]))
                }
                SpeechModelLibrarySection(library: library,
                    selection: Self.selection(saved: .nemotron560, pending: .parakeet320, usable: [.nemotron560, .parakeet160, .appleLocal]),
                    error: nil, download: { _ in }, cancel: { _ in }, remove: { _ in }, chooseOnHome: {})
            }
            .formStyle(.grouped)
            .frame(minWidth: 480, idealWidth: 560, minHeight: 640)
            .background(InitialWindowPlacement())
        }
        .defaultSize(width: 560, height: 820)
    }

    private func picker(_ library: SpeechModelLibrary, _ selection: SpeechModelSelection) -> some View {
        SpeechModelPicker(library: library, selection: selection, switchWaiting: false, disabled: false,
                          request: { _ in }, askToDownload: { _ in }, retry: { _ in }, cancel: { _ in }, openLibrary: {})
    }
}
