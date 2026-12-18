/*
 ============================================================================
 **MOVED FROM — MOVE HISTORY**
 2026-12-04: HelloChatApp.swift, MicrophonePriorityEditor.priorityRow, addRow
 and activeLabel. Extraction of existing ordered-microphone rows and their
 active indicator, shared with SwitchInputFallbackEditor. New callback inputs
 and identifier prefix let each pairing edit its own list; the Command
 microphone editor keeps its controls and system-default row.
 Origin: H Chat continuation 01a1f046-3f24-76c2-833d-80f22ec44dab.
 Extraction: Claude Opus 5.5; provenance comment: GPT-6.1 Sol.
 ============================================================================
 */
import SwiftUI

// The ordered-microphone rows of the Command microphone's priority editor, extracted unchanged so
// each Switch input device phrase pairing's fallbacks use the same list, controls, accessibility
// names and MicrophonePriority rules instead of a second priority editor. The caller supplies the
// rows, what is connected, which row is active, the edits and its own last row. — Claude Opus 5.5
struct MicrophonePriorityList<LastRow: View>: View {
    let entries: [MicrophonePriority.Entry]
    let devices: [MicrophoneInput]
    let addable: [MicrophoneInput]
    let activeUID: String?
    let emptyText: String
    var identifier = "microphonePriority"
    let move: (String, Int) -> Void
    let remove: (String) -> Void
    let add: (MicrophoneInput) -> Void
    @ViewBuilder let lastRow: () -> LastRow

    var body: some View {
        Form {
            Section {
                if entries.isEmpty {
                    Text(emptyText).foregroundStyle(.secondary)
                }
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    priorityRow(entry, index: index, count: entries.count)
                }
                lastRow()
            }
            if !addable.isEmpty {
                Section {
                    ForEach(Array(addable.enumerated()), id: \.element.id) { index, input in
                        addRow(input, index: index)
                    }
                }
            }
        }
        .hchatForm()
    }
    private func priorityRow(_ entry: MicrophonePriority.Entry, index: Int, count: Int) -> some View {
        let connected = devices.first { $0.uid == entry.uid }
        let name = connected?.name ?? (entry.name.isEmpty ? entry.uid : entry.name)
        return HStack(spacing: 8) {
            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 22, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(connected == nil ? .secondary : .primary).lineLimit(1)
                if connected == nil {
                    Text("Not connected").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if activeUID == entry.uid { MicrophonePriorityActiveLabel() }
            HStack(spacing: 4) {
                Button { move(entry.uid, -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0)
                    .help(index == 0 ? "Already first in the list." : "Try \(name) before the microphone above it.").accessibilityLabel("Move \(name) up")
                    .accessibilityIdentifier("\(identifier)MoveUp\(index + 1)")
                Button { move(entry.uid, 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == count - 1)
                    .help(index == count - 1 ? "Already last in the list." : "Try \(name) after the microphone below it.").accessibilityLabel("Move \(name) down")
                    .accessibilityIdentifier("\(identifier)MoveDown\(index + 1)")
                Button { remove(entry.uid) } label: { Image(systemName: "minus.circle") }
                    .help("Remove \(name) from this list.").accessibilityLabel("Remove \(name)")
                    .accessibilityIdentifier("\(identifier)Remove\(index + 1)")
            }
            .buttonStyle(.borderless).controlSize(.small)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(identifier)Row\(index + 1)")
    }
    private func addRow(_ input: MicrophoneInput, index: Int) -> some View {
        Button { add(input) } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle").frame(width: 22, alignment: .leading)
                Text(input.name).lineLimit(1)
                Spacer()
                Text("Add").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(input.name)")
        .accessibilityIdentifier("\(identifier)Add\(index + 1)")
        .help("Add \(input.name) to the end of the list.")
    }
}

struct MicrophonePriorityActiveLabel: View {
    var body: some View {
        Label("Active", systemImage: "checkmark.circle.fill")
            .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
    }
}
