// Home owns the verifier's toggle and secure key editor; Agent Control shares the same model. — GPT-6.1 Sol
import SwiftUI

struct CommandVerificationRow: View {
    @ObservedObject var verification: CommandVerification
    @State private var key = ""
    @State private var message = ""
    @State private var configuring = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Command verification (OpenAI Decisions)", isOn: $verification.enabled)
                .accessibilityIdentifier("commandVerificationToggle")
            Text("Sends a matched command and nearby transcript to OpenAI before running it. No silence wait; the request still takes time. Text cannot identify who spoke.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(verification.credentialUnavailable ? "API key unavailable. Commands are skipped while verification is on."
                    : verification.hasKey ? (verification.enabled ? "On · API key saved in Keychain" : "Off · API key saved in Keychain")
                    : "Not configured. Commands run without verification.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(configuring ? "Close" : "API key") { configuring.toggle(); key = ""; message = "" }
                    .accessibilityIdentifier("commandVerificationKeyButton")
            }
            if configuring {
                HStack {
                    SecureField("OpenAI API key", text: $key)
                        .accessibilityIdentifier("commandVerificationKeyField")
                    Button("Save key") {
                        do { try verification.saveKey(key); key = ""; message = "API key saved" }
                        catch { message = "Couldn’t save API key. Check the key and Keychain access." }
                    }.disabled(key.isEmpty).accessibilityIdentifier("commandVerificationSaveKey")
                    Button(verification.testing ? "Testing…" : "Test connection") {
                        Task {
                            do { _ = try await verification.testConnection(); message = "" }
                            catch { message = "Connection failed. Check the key, permissions and API balance." }
                        }
                    }.disabled(!verification.hasKey || verification.testing)
                        .accessibilityIdentifier("commandVerificationTest")
                }
                if !message.isEmpty { Text(message).font(.caption).accessibilityIdentifier("commandVerificationKeyMessage") }
                HStack {
                    Link("OpenAI API keys", destination: URL(string: "https://platform.openai.com/api-keys")!)
                    Text("gpt-6-luna · $0.10 per million input tokens · no output charge")
                        .foregroundStyle(.secondary)
                }.font(.caption)
            }
            if !verification.lastStatus.isEmpty {
                Text(verification.lastStatus).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("commandVerificationStatus")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("commandVerificationRow")
        .onDisappear { key = "" }
    }
}
