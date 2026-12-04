import SwiftUI

// Ethan, 4 December 2026: “where's the UI to configure what input each one corresponds to?”
// Switch input's gear now reads top to bottom as one sentence: its phrases (the rows above
// this view), then the microphone each spoken name selects, then what a phrase without a
// name does. Choosing a device here only saves it; it never selects the Mac microphone.
// Replaces InputSwitchSettingsView, which sat above the phrases and offered one destination.
// UX and fix by Claude Opus 5.5. — Claude Opus 5.5
struct SwitchInputSettingsView: View {
    @ObservedObject var model: GateModel
    @ObservedObject var inputs: MicrophoneInputs
    @ObservedObject var commandInputs: MicrophoneInputs
    @State private var editingPriority = false
    @FocusState private var focusedName: NameField?
    @State private var addedName: NameField?

    // Focus follows the row that was just added. — Claude Opus 5.5
    struct NameField: Hashable {
        let microphone: UUID
        let index: Int
    }

    private var microphones: [SwitchInputMicrophone] { model.switchInputNamedMicrophones.microphones }
    private var prefix: String {
        let phrase = model.switchInputPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return phrase.isEmpty ? PhraseSlot.switchInputPhrase.defaultText : phrase
    }
    private var exampleName: String { microphones.first { $0.isComplete }?.title ?? "Headset" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            namedMicrophones
            Divider()
            withoutName
        }
        .onAppear { inputs.refresh() }
        // Same pattern as CommandPhrasesView's added phrase row.
        .onChange(of: addedName) { _, field in
            if let field { focusedName = field; addedName = nil }
        }
        .sheet(isPresented: $editingPriority) { MicrophonePriorityEditor(inputs: inputs, title: "Mac input") }
    }

    // MARK: Named microphones

    private var namedMicrophones: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Microphones").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Say a phrase, then a name, such as “\(prefix) to \(exampleName)”. Each name switches to its own microphone. Choosing one here doesn’t switch to it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if microphones.isEmpty {
                Text("Add a microphone to switch to it by name.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("switchInputNoMicrophones")
            }
            ForEach(microphones) { entry in
                card(entry)
            }
            // A configuration error, not a command outcome, so it stays beside the list it describes.
            if let issue = model.switchInputNamedIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("switchInputMicrophoneIssue")
            } else if model.switchInputNamedMicrophones.hasIncomplete {
                Text("Choose a microphone and enter a name for each one. Until then, that name isn’t used.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("switchInputMicrophoneIncomplete")
            }
            Button("Add microphone") { addMicrophone() }
                .accessibilityIdentifier("switchInputAddMicrophone")
        }
    }

    private func card(_ entry: SwitchInputMicrophone) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Microphone", selection: deviceBinding(entry.id)) {
                    Text("Choose microphone…").tag(String?.none)
                    Text("Command microphone (\(commandInputs.selectedName))")
                        .tag(String?.some(SwitchInputMicrophone.commandMicrophone))
                    ForEach(inputs.devices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                    // A disconnected choice stays saved and named; it is never replaced.
                    if let uid = entry.uid, !uid.isEmpty, !inputs.devices.contains(where: { $0.uid == uid }) {
                        Text("\(entry.deviceName.isEmpty ? "Saved microphone" : entry.deviceName) (not connected)")
                            .tag(String?.some(uid))
                    }
                }
                .accessibilityIdentifier("switchInputMicrophoneDevice")
                Text("Names").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(entry.names.indices), id: \.self) { index in
                    HStack {
                        TextField(index == 0 ? "Name, such as Headset" : "Another name or spelling",
                                  text: nameBinding(entry.id, index))
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedName, equals: NameField(microphone: entry.id, index: index))
                            .accessibilityIdentifier("switchInputMicrophoneName")
                        Button { removeName(entry.id, at: index) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove name")
                            .accessibilityLabel("Remove name")
                            .disabled(entry.names.count == 1)
                    }
                }
                HStack {
                    Button("Add name") { addName(to: entry.id) }
                        .accessibilityIdentifier("switchInputAddMicrophoneName")
                    Spacer()
                    Button("Remove microphone", role: .destructive) { removeMicrophone(entry.id) }
                        .accessibilityIdentifier("switchInputRemoveMicrophone")
                }
            }
            .padding(4)
        } label: {
            Text(entry.title.isEmpty ? "New microphone" : entry.title)
        }
    }

    // MARK: Without a name

    // The 3 December destination, unchanged: command microphone by default, or its own
    // microphone/priority order. Kept below the named list because it is the fallback. — Claude Opus 5.5
    private var withoutName: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Without a name").font(.headline).accessibilityAddTraits(.isHeader)
            Toggle("Use command microphone", isOn: $model.switchInputUseCommandMicrophone)
                .accessibilityIdentifier("switchInputUseCommandMicrophone")
            Text("When on, “\(prefix)” on its own uses the microphone chosen on Home. Turn off to choose a different microphone or priority order.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.switchInputUseCommandMicrophone {
                Text(commandInputs.selectedName).foregroundStyle(.secondary)
                    .accessibilityIdentifier("switchInputResolvedCommandMicrophone")
            } else {
                MicrophoneSettings(inputs: inputs, title: "Mac input", showsInfo: false) { editingPriority = true }
                    .accessibilityIdentifier("switchInputMicrophoneSettings")
            }
        }
    }

    // MARK: Editing

    // Each change saves immediately, like phrase rows; GateModel debounces the recognizer
    // restart. Blank rows are kept while editing and ignored for matching. — Claude Opus 5.5
    private func update(_ id: UUID, _ change: (inout SwitchInputMicrophone) -> Void) {
        guard let index = model.switchInputNamedMicrophones.microphones.firstIndex(where: { $0.id == id }) else { return }
        var entry = model.switchInputNamedMicrophones.microphones[index]
        change(&entry)
        guard entry != model.switchInputNamedMicrophones.microphones[index] else { return }
        model.switchInputNamedMicrophones.microphones[index] = entry
    }
    private func deviceBinding(_ id: UUID) -> Binding<String?> {
        Binding(get: { microphones.first { $0.id == id }?.uid },
                set: { uid in
                    let name = uid.flatMap { uid in inputs.devices.first { $0.uid == uid }?.name }
                    update(id) { entry in
                        entry.uid = uid
                        if let name { entry.deviceName = name } else if uid?.isEmpty != false { entry.deviceName = "" }
                    }
                })
    }
    private func nameBinding(_ id: UUID, _ index: Int) -> Binding<String> {
        Binding(get: {
                    guard let names = microphones.first(where: { $0.id == id })?.names, names.indices.contains(index) else { return "" }
                    return names[index]
                },
                set: { text in update(id) { if $0.names.indices.contains(index) { $0.names[index] = text } } })
    }
    private func addMicrophone() {
        let entry = SwitchInputMicrophone()
        model.switchInputNamedMicrophones.microphones.append(entry)
        addedName = NameField(microphone: entry.id, index: 0)
    }
    private func addName(to id: UUID) {
        var added: Int?
        update(id) { $0.names.append(""); added = $0.names.count - 1 }
        if let added { addedName = NameField(microphone: id, index: added) }
    }
    private func removeName(_ id: UUID, at index: Int) {
        focusedName = nil
        update(id) { if $0.names.count > 1, $0.names.indices.contains(index) { $0.names.remove(at: index) } }
    }
    private func removeMicrophone(_ id: UUID) {
        focusedName = nil
        model.switchInputNamedMicrophones.microphones.removeAll { $0.id == id }
    }
}

// Home's Switch input row lists the names it can switch to, below its phrases. — Claude Opus 5.5
enum SwitchInputCaption {
    static func microphones(_ named: SwitchInputNamedMicrophones) -> String {
        let titles = named.microphones.compactMap { entry -> String? in
            guard !entry.title.isEmpty else { return nil }
            return entry.isComplete ? entry.title : entry.title + " (choose a microphone)"
        }
        return titles.isEmpty ? "No microphones added" : "Microphones: " + titles.joined(separator: " · ")
    }
}
