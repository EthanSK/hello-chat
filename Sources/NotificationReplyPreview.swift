// Display-only fixture for the shared Settings/HUD. No GateModel, recognizer, microphone, cue, media or delivery. — GPT-6.1 Sol
import AppKit
import SwiftUI

@MainActor enum NotificationReplyPreview {
    static func run() {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == "Built-in Retina Display" }) else { return }
        let name = "HelloChat.NotificationReplyPreview." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: name) else { return }
        let settings = NotificationReplySettings(defaults: defaults); settings.enabled = true
        let hud = NotificationReplyHUD(isPreview: true, defaults: defaults)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // A bounded one-display pointer check cannot leave a full Settings window or all-display fixture behind. — GPT-6.1 Sol
        if Bundle.main.object(forInfoDictionaryKey: "HChatNotificationReplySmoke") as? Bool == true {
            UserDefaults.standard.removeObject(forKey: "HChatSmokeHeaderReceivedMouseDown")
            let began = ProcessInfo.processInfo.systemUptime, front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            var initial = [Double]()
            func record(_ reason: String) {
                UserDefaults.standard.set(["reason": reason, "elapsed": ProcessInfo.processInfo.systemUptime - began,
                    "initialTopLeft": initial, "positions": defaults.dictionary(forKey: "notificationReplyHUDPositions") ?? [:],
                    "frontBefore": front, "frontAfter": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0,
                    "headerReceivedMouseDown": UserDefaults.standard.bool(forKey: "HChatSmokeHeaderReceivedMouseDown"),
                    "appActive": app.isActive], forKey: "HChatNotificationReplySmokeResult")
                UserDefaults.standard.synchronize()
            }
            hud.onDismiss = { _ in record("dismissed"); defaults.removePersistentDomain(forName: name); app.terminate(nil) }
            let expiry = Timer(timeInterval: 30, repeats: false) { _ in
                Task { @MainActor in record("expired"); hud.clear(); defaults.removePersistentDomain(forName: name); app.terminate(nil) }
            }
            RunLoop.main.add(expiry, forMode: .common)
            let text = Bundle.main.object(forInfoDictionaryKey: "HChatNotificationReplySmokeText") as? String
                ?? "Display-only pointer check. No microphone, sound or message is running. Drag the header or close this panel."
            hud.show(.init(event: UUID(), phase: .composing, reason: "", spokenText: String(text.prefix(2048))))
            if let frame = hud.panels.values.first?.frame { initial = [frame.minX, frame.maxY] }
            withExtendedLifetime((hud, settings, expiry)) { app.run() }
            hud.clear(); defaults.removePersistentDomain(forName: name)
            return
        }
        let area = screen.visibleFrame
        let width = min(480, area.width * 2 / 3), height = min(400, area.height * 2 / 3)
        let window = NSWindow(contentRect: NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false, screen: screen)
        let closeHandler = CloseHandler(hud: hud)
        window.delegate = closeHandler
        window.title = "Notification Reply Preview — Display Only"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Controls(settings: settings, hud: hud))
        window.setFrame(NSRect(x: area.midX - width / 2, y: area.midY - (height + 28) / 2, width: width, height: height + 28), display: false)
        window.orderFront(nil)
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: app, queue: .main) { _ in
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        // A finite preview cannot become another background session. — GPT-6.1 Sol
        let expiry = Timer(timeInterval: 120, repeats: false) { _ in
            Task { @MainActor in hud.clear(); UserDefaults(suiteName: name)?.removePersistentDomain(forName: name); window.close(); app.terminate(nil) }
        }
        RunLoop.main.add(expiry, forMode: .common)
        withExtendedLifetime((window, hud, settings, expiry, closeHandler)) { app.run() }
        hud.clear(); defaults.removePersistentDomain(forName: name)
    }
    private final class CloseHandler: NSObject, NSWindowDelegate {
        let hud: NotificationReplyHUD
        init(hud: NotificationReplyHUD) { self.hud = hud }
        func windowWillClose(_ notification: Notification) {
            hud.clear(); NSApplication.shared.terminate(nil)
        }
    }
    private struct Controls: View {
        @ObservedObject var settings: NotificationReplySettings
        let hud: NotificationReplyHUD
        private let text = "This is a preview notification. No microphone, sound or message is running in this preview."
        private let words = "Yes, ship the fix after the tests pass"
        // Each button is its own fixture event: the panel keeps an event's first outcome, and an
        // expired one can't reopen. Hide and Close clear at once. Display only. — Claude Opus 5.5
        @MainActor private func preview(_ phase: NotificationReplyCore.Phase, reason: String = "", replyText: String = "",
                             configure: (inout NotificationReplyCoordinator.Presentation) -> Void = { _ in }) {
            var value = NotificationReplyCoordinator.Presentation(event: UUID(), phase: phase, reason: reason, spokenText: text, replyText: replyText)
            configure(&value); hud.show(value)
        }
        var body: some View {
            Form {
                NotificationReplySettingsSection(settings: settings, replySpellings: .constant(nil), endReplySpellings: .constant(nil), cancelReplySpellings: .constant(nil), stopSpeakingSpellings: .constant(nil),
                    similar: true, readiness: { settings.enabled ? .ready : .disabled }, preview: nil)
                Section("Display Preview") {
                    Text("Display only. No microphone, sound or message.").foregroundStyle(.secondary)
                    ForEach([NotificationReplyCore.Phase.preparing, .announcing, .waiting, .composing, .unavailable], id: \.rawValue) { phase in
                        Button(phase.rawValue.capitalized, systemImage: "bell") { preview(phase, reason: phase == .unavailable ? "voiceActive" : "") }
                            .help("Show this stage of a reply without listening or sending anything.")
                    }
                    Button("Long notification", systemImage: "text.alignleft") {
                        hud.show(.init(event: UUID(), phase: .composing, reason: "", spokenText: String(repeating: "The original notification stays visible while you speak. ", count: 36)))
                    }.help("Show a long notification to test scrolling.")
                    // Later states, display only. The video line is the wording a confirmed pause owner would use. — Claude Opus 5.5
                    Button("Reply with words", systemImage: "arrowshape.turn.up.left") {
                        preview(.composing, replyText: words) { $0.replyAccepted = true; $0.manualFinish = true; $0.media = .paused }
                    }.help("Show sample words and a paused video indicator.")
                    Button("Confirming End reply", systemImage: "checkmark.circle") {
                        preview(.composing, replyText: words) { $0.replyAccepted = true; $0.manualFinish = true; $0.confirmingFinish = .end }
                    }.help("Show the check before finishing a spoken reply.")
                    Button("Sending", systemImage: "paperplane") {
                        preview(.releasing, reason: "end-reply", replyText: words) { $0.replyAccepted = true; $0.deliveryPending = true }
                    }.help("Preview a reply waiting for delivery.")
                    Button("Interrupted", systemImage: "pause.circle") {
                        preview(.cancelled, reason: "recognition-audio-gap", replyText: words) { $0.replyAccepted = true }
                    }.help("Show what happens if speech recognition cuts out.")
                    Button("Sent", systemImage: "checkmark") { preview(.delivered, reason: "delivered", replyText: words) { $0.replyAccepted = true } }
                        .help("Preview a successful reply without sending a message.")
                    Button("Delivery unconfirmed", systemImage: "questionmark.circle") {
                        preview(.unavailable, reason: "relay-send-unconfirmed", replyText: words) { $0.replyAccepted = true; $0.deliveryCommitted = true }
                    }.help("Show a reply with no delivery confirmation.")
                    Button("Hide", systemImage: "eye.slash") { hud.clear() }
                        .help("Hide the reply panel and keep these preview controls open.")
                    Button("Close preview", systemImage: "xmark") { hud.clear(); NSApplication.shared.terminate(nil) }
                        .help("Close the reply panel and quit the preview.")
                }
            }.formStyle(.grouped)
        }
    }
}
