import SwiftUI

// Home and the group switch share the same list of commands. A group remembers
// only which switches it turned off; enabled commands still have a single owner.
enum HomeIntegration: String, CaseIterable, Identifiable {
    case codex, modelBar, video, agentFlow, spotify, audio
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
        case .agentFlow: "Dictate to an app or send a message to Codex."
        case .video: "Browser video and Chrome zoom. Zoom in and Zoom out work across apps under Mac commands."
        case .codex: "Start, show and control Codex Voice calls."
        case .modelBar: "Change the current Voice chat’s speed."
        case .spotify: "Spotify volume. For playback, see Music under Mac commands."
        case .audio: "Switch audio to a device or a configured relay."
        }
    }
    private static let catalogue = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.members) })
    var commands: [HomeCommand] { Self.catalogue[self] ?? [] }
    private var members: [HomeCommand] {
        let slots: [PhraseSlot]
        switch self {
        case .agentFlow: slots = [.agentFlowPhrase, .stopAgentFlowPhrase, .sendAgentFlowPhrase]
        case .video: slots = PhraseSlot.videoSlots + [.setZoomPhrase]
        case .codex: slots = PhraseSlot.homeVoiceSlots + [.showChatPhrase]
        case .modelBar: slots = [.setSpeedPhrase]
        case .spotify: slots = [.spotifyVolumePhrase]
        case .audio: return [.speakerOutput]
        }
        return HomeCommand.all.filter { $0.slots.contains(where: slots.contains) }
    }
    var savedGroup: String { "extensions.restore." + rawValue }
}

// Shared commands belong to the Mac even when the current player is Spotify
// or the frontmost app is Chrome. Partition the existing catalogue once. — GPT-6.3 Astra
enum MacCommandGroup: String, CaseIterable, Identifiable {
    case music, sound, desktop
    var id: String { rawValue }
    var title: String {
        switch self {
        case .music: "Music"
        case .sound: "Sound and input"
        case .desktop: "Apps and navigation"
        }
    }
    var symbol: String {
        switch self {
        case .music: "playpause"
        case .sound: "speaker.wave.2"
        case .desktop: "macwindow"
        }
    }
    private static let groups: [Self: [HomeCommand]] = {
        let owned = Set(HomeIntegration.allCases.flatMap { $0.commands.map(\.id) })
        return Dictionary(grouping: HomeCommand.all.filter { !owned.contains($0.id) }) { command in
            switch command.slots.first {
            case .switchInputPhrase, .outputVolumePhrase: return Self.sound
            case let slot? where slot.controlsMusic: return Self.music
            default: return Self.desktop
            }
        }
    }()
    var commands: [HomeCommand] { Self.groups[self] ?? [] }
}

struct HomeExtensions: View {
    @ObservedObject var model: GateModel
    @AppStorage("extensionsExpanded") private var expanded = true

    var body: some View {
        Section {
            if expanded {
                ForEach(HomeIntegration.allCases) { group in
                    IntegrationRow(model: model, group: group, availability: model.commandAvailability,
                                   conflict: group == .audio ? model.speakerOutputConflict : nil,
                                   fields: PhraseFields(model: model, configuration: model.phraseConfiguration,
                                       slots: group.commands.flatMap(\.slots), rewindSeconds: model.rewindVideoSeconds,
                                       integration: group)).equatable()
                }
                LightingCommands(model: model, actions: model.lightActions)
                NotificationReplySettingsSection.live(model: model, onHome: true)
            }
        } header: {
            Button { expanded.toggle() } label: {
                HStack {
                    HChatSectionTitle(title: "Extensions", symbol: "puzzlepiece.extension")
                    DisclosureArrow(expanded: expanded)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("homeExtensions")
            .help("Show commands and features that use other apps or devices.")
        }
    }
}

private struct DisclosureArrow: View {
    let expanded: Bool
    var body: some View {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.secondary).frame(width: 14, height: 20)
            .accessibilityHidden(true)
    }
}

struct ExtensionLabel: View {
    let symbol: String
    let title: String
    var detail = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            // Wide symbols such as play.rectangle previously overflowed their
            // 20pt frame at large interface zoom and lost the left edge. — GPT-6.3 Astra
            Image(systemName: symbol).resizable().scaledToFit()
                .frame(width: 19, height: 18)
                .foregroundStyle(.tint)
                .frame(width: 32, height: 32)
                .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.bold).foregroundStyle(HChatInk.accent(scheme, contrast))
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// Ethan wants each extension open by default. Keep disclosure independent
// of enablement and never collapse a sibling above the clicked header. — GPT-6.3 Astra
struct ExtensionGroup<Label: View, Controls: View, Content: View>: View {
    let id: String
    @ViewBuilder let label: () -> Label
    @ViewBuilder let controls: () -> Controls
    @ViewBuilder let content: () -> Content
    @State private var expanded = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        DisclosureArrow(expanded: expanded)
                        label()
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("disclosure." + id)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                controls()
            }
            if expanded {
                VStack(alignment: .leading, spacing: 12, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 20)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.tint.opacity(0.18)).frame(width: 2).padding(.leading, 6)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
            }
        }.padding(.vertical, 3)
    }
}

private struct VideoSpeechSetting: View {
    @ObservedObject var model: GateModel
    let disabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Pause video during voice", isOn: $model.pauseVideoDuringVoice)
                .toggleStyle(.checkbox)
                .disabled(disabled)
                .accessibilityIdentifier("pauseVideoDuringVoice")
            Text("During a Codex Voice call, pause the video when you speak and resume when you stop. Hey Computer compares the command microphone with Mac audio locally. Other nearby voices can also trigger it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.nearbyVoiceDetected {
                Label("Voice detected", systemImage: "waveform").font(.caption)
            }
        }
    }
}

private struct IntegrationRow: View, Equatable {
    let model: GateModel
    let group: HomeIntegration
    let availability: CommandAvailability
    let conflict: String?
    let fields: PhraseFields

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.group == rhs.group && lhs.availability == rhs.availability
            && lhs.conflict == rhs.conflict && lhs.fields == rhs.fields
    }
    var body: some View {
        let commands = group.commands
        let count = commands.filter(availability.isEnabled).count
        let summary = count > 0 && count < commands.count ? "\(count) of \(commands.count) commands on. " : ""
        ExtensionGroup(id: group.id) {
            ExtensionLabel(symbol: group.symbol, title: group.title, detail: summary + group.detail)
        } controls: {
            Toggle(group.title, isOn: Binding(get: { count > 0 }, set: { model.setIntegration(group, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch)
                .help("Turn \(group.title) commands on or off.")
                .accessibilityIdentifier("extension." + group.id)
        } content: {
            if group == .audio {
                SpeakerOutputCommandRow(model: model, origin: .home)
                if count > 0, let phrase = conflict {
                    Label("\(HomeCommand.speakerOutput.title) is off because another command already uses “\(phrase)”.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).accessibilityIdentifier("speakerOutputConflict")
                }
            } else {
                fields.equatable()
                if group == .agentFlow {
                    Text("Add “new chat” to send your dictation to a new Codex chat. Otherwise it goes to the chat selected when recording starts.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if group == .video {
                    VideoSpeechSetting(model: model, disabled: count == 0)
                    BridgeConnection(model: model, availability: availability, bridge: model.videoBridge)
                }
            }
        }
    }
}

struct MacCommands: View {
    @ObservedObject var model: GateModel
    var body: some View {
        Section("Mac commands", symbol: "desktopcomputer") {
            ForEach(MacCommandGroup.allCases) { group in
                let slots = group.commands.filter { model.isCommandListed($0, on: .home) }.flatMap(\.slots)
                if !slots.isEmpty || (group == .desktop && model.transcriptionPhraseConflict) {
                    ExtensionGroup(id: group.id) {
                        ExtensionLabel(symbol: group.symbol, title: group.title)
                    } controls: {
                        EmptyView()
                    } content: {
                        PhraseFields(model: model, configuration: model.phraseConfiguration, slots: slots).equatable()
                        if group == .desktop && model.transcriptionPhraseConflict {
                            Text("A custom command already uses a Show live transcription phrase. Change that phrase in its gear to use both commands.")
                                .foregroundStyle(.orange).accessibilityIdentifier("transcriptionPhraseConflict")
                        }
                    }
                }
            }
        }
    }
}

private struct LightingCommands: View {
    let model: GateModel
    let actions: [MicLightAction]
    var body: some View {
        ExtensionGroup(id: "lighting") {
            ExtensionLabel(symbol: "lightbulb.2", title: "Lighting")
        } controls: {
            EmptyView()
        } content: {
            CommandLightRow(model: model, bridge: model.lumaBeat)
            MicLightRow(light: model.micLight, model: model)
            MusicLightingRow(bridge: model.lumaBeat, light: model.micLight)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Light commands").fontWeight(.semibold)
                    Spacer()
                    CommandColourBadge(.micLight, title: "Light commands")
                }
                if !actions.isEmpty {
                    Text(examples).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("lightCommandPhrases")
                }
                Text("Light commands share this flash colour. Choose the colour for any other command beside its name.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var examples: String {
        var seen = Set<MicLightAction.Target>()
        return actions.filter { seen.insert($0.target).inserted || MicLightAction.codexAliases.contains($0) }.map(\.words).joined(separator: " · ")
    }
}

private struct CommandLightRow: View {
    @ObservedObject var model: GateModel
    @ObservedObject var bridge: LumaBeatBridge

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                ExtensionLabel(symbol: "lightbulb.max", title: "Command flash")
                Toggle("Command flash", isOn: $model.commandLightPulse)
                    .toggleStyle(.switch).labelsHidden()
                    .accessibilityIdentifier("commandLightPulse")
                    .help("Flash the command’s colour on your lights when H Chat starts the command.")
            }
            Text("When H Chat starts a command, Mic Light briefly shows its colour on available lights that are on. Check Last command for the result.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.commandLightPulse, let detail = bridge.commandFlashDetail {
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("commandLightPulseStatus")
            }
        }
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
                ExtensionLabel(symbol: "lightbulb", title: "Mic Light",
                               detail: (light.shared ? "Microphone · " : "Philips Hue · ") + detail)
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
                    Text("“Stop Mic Light” pauses all lighting. “Start Mic Light” resumes the same sources. Add microphone, music or Codex to change just one. You can also say “Mute Mic Light music” or “Stop Codex light”.")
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
            // Reply lighting follows Codex Voice independently of music.
            if light.shared {
                HStack {
                    ExtensionLabel(symbol: "bubble.left", title: "Codex lights",
                                   detail: "Spoken replies · " + bridge.explanation("replies"))
                    if bridge.loading("replies") {
                        ProgressView().controlSize(.small).accessibilityLabel("Updating Codex lights")
                    }
                    Toggle("Codex lights", isOn: setting("replies", value: bridge.report?.replies == true))
                        .toggleStyle(.switch).labelsHidden()
                        .disabled(bridge.loading("replies") || (!bridge.canEnable && bridge.report?.replies != true))
                        .accessibilityIdentifier("codexLights")
                        .help("Use a different colour when Codex speaks during a Voice call.")
                }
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
