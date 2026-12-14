import SwiftUI

// Extensions are another way into the actual command settings. A group remembers
// only which switches it turned off; enabled commands still have a single owner.
enum HomeIntegration: String, CaseIterable, Identifiable {
    case agentFlow, video, codex, modelBar, spotify, audio
    var id: String { rawValue }
    var title: String {
        switch self {
        case .agentFlow: "Agent Flow"
        case .video: "Agent Flow Bridge"
        case .codex: "Codex Voice"
        case .modelBar: "Codex Model Bar"
        case .spotify: "Spotify"
        case .audio: "Speaker destinations"
        }
    }
    var symbol: String {
        switch self {
        case .agentFlow: "waveform"
        case .video: "play.rectangle"
        case .codex: "phone"
        case .modelBar: "speedometer"
        case .spotify: "music.note"
        case .audio: "hifispeaker"
        }
    }
    var detail: String {
        switch self {
        case .agentFlow: "Start and stop dictation, or say “Send Agent Flow” to dictate to Codex."
        case .video: "Control browser video and set Chrome’s zoom. Zoom In and Out also work in other apps."
        case .codex: "Start, show and control Codex Voice calls."
        case .modelBar: "Change the current Voice chat’s speed."
        case .spotify: "Control Spotify’s volume. Play and Pause music use your Mac’s media key."
        case .audio: "Switch audio to a device or a configured relay."
        }
    }
    var commands: [HomeCommand] {
        let slots: [PhraseSlot]
        switch self {
        case .agentFlow: slots = [.agentFlowPhrase, .stopAgentFlowPhrase, .sendAgentFlowPhrase]
        case .video: slots = PhraseSlot.videoSlots + [.setZoomPhrase]
        case .codex: slots = PhraseSlot.homeVoiceSlots + [.showChatPhrase]
        case .modelBar: slots = [.setSpeedPhrase]
        case .spotify: slots = [.spotifyVolumePhrase]
        case .audio: return [.speakerOutput]
        }
        return HomeCommand.all.filter { !$0.slots.allSatisfy { !slots.contains($0) } }
    }
    var savedGroup: String { "extensions.restore." + rawValue }
}

struct HomeExtensions: View {
    let model: GateModel
    let settings: () -> Void
    @AppStorage("extensionsExpanded") private var expanded = false

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                if expanded {
                    MicLightRow(light: model.micLight, model: model)
                    MusicLightingRow(bridge: model.lumaBeat, light: model.micLight)
                    IntegrationRows(model: model)
                    ReplyExtensionRow(settings: model.notificationReplies.settings, open: settings)
                }
            } label: {
                HChatSectionTitle(title: "Extensions", symbol: "puzzlepiece.extension")
                    .help("Show commands and features that use other apps or devices.")
                    .accessibilityIdentifier("homeExtensions")
            }
        }
    }
}

private struct ExtensionLabel: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).frame(width: 20, height: 18).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct IntegrationRows: View {
    @ObservedObject var model: GateModel
    // Ethan: “keep the same scroll position”. Closing another panel above the
    // clicked gear moves it even with an unchanged scroll offset. — GPT-6.3 Astra
    @State private var details: Set<HomeIntegration> = []
    var body: some View {
        ForEach(HomeIntegration.allCases) { group in
            let commands = group.commands
            let count = commands.filter(model.commandAvailability.isEnabled).count
            let summary = count > 0 && count < commands.count ? "\(count) of \(commands.count) commands on. " : ""
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    ExtensionLabel(symbol: group.symbol, title: group.title, detail: summary + group.detail)
                    Toggle(group.title, isOn: Binding(get: { count > 0 }, set: { model.setIntegration(group, enabled: $0) }))
                        .labelsHidden().toggleStyle(.switch)
                        .help("Turn \(group.title) commands on or off.")
                        .accessibilityIdentifier("extension." + group.id)
                    CommandSettingsButton(title: group.title) {
                        if commands.count == 1, let command = commands.first {
                            model.openCommandSettings(command, from: .home)
                        } else if details.contains(group) {
                            details.remove(group)
                        } else {
                            details.insert(group)
                        }
                    }
                }
                if details.contains(group) {
                    if group == .agentFlow {
                        AgentFlowDependencyRow(stop: true, send: true)
                        Text("Add “new chat” to send your dictation to a new Codex chat. Otherwise it goes to the chat selected when recording starts.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if group == .video {
                        Link("Connect Agent Flow Bridge", destination: VideoBridge.installURL)
                            .help("Open the setup instructions for browser commands.")
                    }
                    ForEach(commands) { command in
                        HStack {
                            Toggle(command.title, isOn: Binding(get: { model.commandAvailability.isEnabled(command) },
                                      set: { model.setCommandEnabled($0, command: command) }))
                                .help("Turn \(command.title) on or off.")
                            Spacer()
                            CommandSettingsButton(title: command.title) { model.openCommandSettings(command, from: .home) }
                        }.padding(.leading, 18)
                    }
                }
            }.padding(.vertical, 5)
        }
    }
}

private struct ReplyExtensionRow: View {
    @ObservedObject var settings: NotificationReplySettings
    let open: () -> Void
    var body: some View {
        HStack {
            ExtensionLabel(symbol: "bubble.left", title: "Notification replies", detail: "Reply to spoken Codex notifications.")
            Toggle("Notification replies", isOn: $settings.enabled).labelsHidden().toggleStyle(.switch)
                .help("Allow replies to spoken notifications.")
            CommandSettingsButton(title: "Notification replies", open: open)
        }.padding(.vertical, 5)
    }
}

struct MicLightRow: View {
    @ObservedObject var light: MicLight
    let model: GateModel
    @State var expanded = false
    @State private var address = ""
    @State private var showSetup = false
    @ObservedObject private var bridge: LumaBeatBridge
    private var loadingRoom: Bool { light.busy || (light.shared && (!bridge.canEnable || !bridge.pending.isEmpty || bridge.report?.updating == true)) }
    init(light: MicLight, model: GateModel, expanded: Bool = false, bridge: LumaBeatBridge? = nil) {
        self.light = light
        self.model = model
        self.bridge = bridge ?? model.lumaBeat
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                let loading = light.busy || (light.shared && bridge.loading("mic"))
                let detail = light.shared && (bridge.loading("mic") || bridge.errors["mic"] != nil)
                    ? bridge.explanation("mic") : light.status
                ExtensionLabel(symbol: "lightbulb", title: "Mic Light", detail: "Philips Hue · " + detail)
                if loading { ProgressView().controlSize(.small).accessibilityLabel("Updating Mic Light") }
                Toggle("Mic Light", isOn: Binding(get: {
                    light.shared ? (bridge.pending["mic"] ?? (bridge.report?.mic == true)) : light.enabled
                }, set: { on in
                    if light.shared { bridge.change("mic", to: on); return }
                    if on && (!light.installed || light.rooms.isEmpty) { expanded = true }
                    Task {
                        if on { await light.turnOn() } else { await light.apply(.off) }
                    }
                })).toggleStyle(.switch).labelsHidden()
                    .disabled(loading || (light.shared && !bridge.canEnable && bridge.report?.mic != true))
                    .accessibilityIdentifier("micLightEnabled")
                    .help("Use your mic level to change the brightness of Hue lights. Turn off to restore them.")
                CommandColourBadge(.micLight, title: "Mic Light")
                CommandSettingsButton(title: "Mic Light") {
                    expanded.toggle()
                    if expanded { Task { await light.refresh() } }
                }
            }
            if expanded {
                Text("One light in each selected room follows your mic level. Mic Light picks a contrasting colour and stays on after a call. Changing the lights yourself takes priority.")
                    .fixedSize(horizontal: false, vertical: true)
                Text(light.shared ? "Choose a room in either app. Mic Light controls the lamps for both speech and music." :
                     "Only the sound level goes to the local Hue controller. It gets no recordings or words.")
                    .font(.caption).foregroundStyle(.secondary)
                if !light.installed {
                    Text("Install Node.js 22 or later on this Mac, then refresh to connect your Hue Bridge.")
                        .fixedSize(horizontal: false, vertical: true)
                    Link("Get Node.js", destination: URL(string: "https://nodejs.org/en/download")!)
                        .help("Open the Node.js download page in your browser.")
                } else if !light.rooms.isEmpty {
                    Picker("Room", selection: Binding(get: { light.selected }, set: { value in Task { await light.choose(value) } })) {
                        Text("All eligible rooms").tag(MicLightAction.Target.all)
                        ForEach(light.rooms) { room in
                            Text(room.name + (room.protected ? " · protected" : room.available ? "" : " · unavailable"))
                                .tag(MicLightAction.Target.room(room.id)).disabled(!room.selectable)
                        }
                    }.disabled(loadingRoom).help("Choose a Hue room or use one light in each eligible room.")
                        .accessibilityIdentifier("micLightRoom")
                    if let example = light.rooms.first(where: { $0.selectable && .room($0.id) == light.selected })
                        ?? light.rooms.first(where: \.selectable) {
                        Text("While on, say “Set mic light \(example.name)”, “Set mic light all rooms” or “Stop mic light”.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if light.shared {
                    Text("Say “Mod Mic Spotify on” or “Mic Light speaker off”. Use Spotify or music, mic or microphone, Voice or speaker. Only the lights change.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                if light.shared || !light.rooms.isEmpty {
                    CommandTimingPicker(mode: Binding(get: { model.commandTiming.mode(for: MicLightAction.key) },
                                           set: { model.setCommandTimingMode($0, key: MicLightAction.key) }),
                                        appEnabled: model.commandTimingEnabled)
                }
                if light.canPair {
                    DisclosureGroup("Connect a Hue Bridge", isExpanded: Binding(
                        get: { showSetup || light.rooms.isEmpty }, set: { showSetup = $0 }
                    )) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Enter the bridge’s local address from the Hue app. Press the button on the bridge, then click Connect.")
                                .fixedSize(horizontal: false, vertical: true)
                            TextField("Bridge address", text: $address, prompt: Text("IP address or .local name"))
                            Button("Connect") { Task { await light.pair(address: address) } }
                                .help("Pair with this local bridge and save its key in Keychain.")
                                .disabled(address.isEmpty || light.busy)
                        }
                    }
                }
                HStack {
                    Button("Refresh rooms") { Task { await light.refresh() } }
                        .help("Check the local Hue controller and refresh the list of rooms.")
                        .disabled(light.busy)
                }
            }
        }.padding(.vertical, 6)
    }
}

// Music and reply lighting remain settings of the separate LumaBeat app.
struct MusicLightingRow: View {
    @ObservedObject var bridge: LumaBeatBridge
    @ObservedObject var light: MicLight
    @State private var open = false
    private func setting(_ key: String, value: Bool) -> Binding<Bool> {
        Binding(get: { bridge.pending[key] ?? value }, set: { wanted in
            bridge.change(key, to: wanted)
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let summary = light.active != nil && bridge.instance != nil
                    ? "Turn off H Chat’s mic effect first. Then you can use both switches together."
                    : bridge.explanation("music")
                ExtensionLabel(symbol: "music.note.house", title: "Music lights", detail: "Mic Light app · " + summary)
                if bridge.loading("music") { ProgressView().controlSize(.small).accessibilityLabel("Updating music lights") }
                Toggle("Music lights", isOn: setting("music", value: bridge.report?.music == true))
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(light.active != nil || bridge.loading("music") || (!bridge.canEnable && bridge.report?.music != true))
                    .help("Follow music from the apps you select in Mic Light. H Chat doesn’t play or record the music.")
                    .accessibilityIdentifier("musicLights")
                CommandSettingsButton(title: "Music lights") {
                    open.toggle()
                    if open { Task { await bridge.send("status") } }
                }
            }
            if open {
                Text("Choose music apps in Mic Light. Turn on both switches to use separate lights for music and your mic.")
                Text("Say “Mod Mic Spotify on” or “Mod Mic Spotify off” to control music lights for the selected apps.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Use a different colour for Voice replies", isOn: setting("replies", value: bridge.report?.replies == true))
                    .disabled(light.active != nil || bridge.loading("replies") || (!bridge.canEnable && bridge.report?.replies != true))
                    .help("The Mic Light app checks for Codex audio during a confirmed Voice call.")
                if bridge.loading("replies") || bridge.errors["replies"] != nil || bridge.report?.interrupted("replies") == true {
                    Text(bridge.explanation("replies")).font(.caption)
                }
                if let report = bridge.report {
                    if report.musicActive, let name = report.musicAppName {
                        Text("Playing in \(name)").lineLimit(2)
                    }
                    if let music = report.musicLamps, let voice = report.voiceLamps {
                        Text("Lamps for music  \(music)    ·    Lamps for voice  \(voice)")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button("Check connection") { Task { await bridge.recheck() } }
                    .disabled(bridge.busy)
                    .help("Check whether the Mic Light app is open and ready to control the lights.")
            }
        }
        .padding(.vertical, 5)
        .task {
            guard Bundle.main.bundleIdentifier == "com.ethansk.HeyChat" else { return }
            while !Task.isCancelled {
                if NSApp.windows.contains(where: { $0.occlusionState.contains(.visible) && $0.title.hasPrefix("Hello Chat") }) {
                    await light.checkCompanion()
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }
}
