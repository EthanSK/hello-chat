// Exercise Decisions payloads, typed replies and secure settings with inert credentials/HTTP.
// No account, API request, microphone, app window or native command is used. — GPT-6.1 Sol
import Foundation

@main struct CommandVerificationTests {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ note: String) {
            checks += 1
            guard value() else { fatalError(note) }
        }
        check(CommandVerificationClient.Failure.http(401).diagnosticCode == "http_401", "HTTP diagnosis retains a fixed status without a body")
        check(CommandVerificationClient.Failure.http(-1).diagnosticCode == "http_unknown", "Unexpected status stays bounded")
        check(CommandVerificationClient.Failure.timeout.diagnosticCode == "timeout", "A timeout is distinguishable from API refusal")
        check(CommandVerificationClient.Failure.invalidResponse.diagnosticCode == "invalid_response", "Malformed response is distinguishable")
        check(CommandVerificationClient.Failure.unavailable.diagnosticCode == "unavailable", "Transport availability stays a fixed class")
        let context = UUID()
        let text = "The film is playing. Pause video. I need a minute."
        let tokens = ["the", "film", "is", "playing", "pause", "video", "i", "need", "a", "minute"]
        let words = tokens.enumerated().map { CommandVerificationInput.Word(text: $0.element,
            start: Double($0.offset) * 0.3, end: Double($0.offset) * 0.3 + 0.2, clock: "injected-native-clock") }
        let input = CommandVerificationInput.make(command: "pauseVideoPhrase", text: text, range: 4..<6, native: words, context: context,
            meaning: "Pause the browser video")!
        check(input.candidate == "Pause video", "Candidate keeps exact recognized text")
        check(input.transcript == text, "Available surrounding sentences stay intact")
        check(input.words == words, "Real supplied fractional timestamps stay byte-value exact")
        check(input.candidateWordStart == 4 && input.candidateWordEnd == 6, "Candidate indices refer to the supplied context")
        check(CommandVerificationInput.make(command: "pause", text: text, range: 4..<6, native: nil, context: context) == nil, "No arrival-time substitution")
        var missing = words
        missing[4] = .init(text: "pause", start: nil, end: nil)
        check(CommandVerificationInput.make(command: "pause", text: text, range: 4..<6, native: missing, context: context) == nil, "Missing candidate time refuses verification")
        missing = words; missing[0] = .init(text: "the", start: nil, end: nil)
        check(CommandVerificationInput.make(command: "pause", text: text, range: 4..<6, native: missing, context: context)?.words[0].start == nil, "Unavailable context times remain explicitly absent")
        missing = words; missing[4] = .init(text: "pause", start: .infinity, end: .infinity)
        check(CommandVerificationInput.make(command: "pause", text: text, range: 4..<6, native: missing, context: context) == nil, "Non-finite candidate time is refused")
        let point = [CommandVerificationInput.Word(text: "pause", start: 1, end: 1, clock: "first"),
                     CommandVerificationInput.Word(text: "video", start: 0, end: 0, clock: "next")]
        check(CommandVerificationInput.make(command: "pause", text: "Pause video", range: 0..<2, native: point, context: context)?.words == point,
              "Native point times and separate reset clocks are preserved without invented offsets")
        let reversed = [CommandVerificationInput.Word(text: "pause", start: 1, end: 1, clock: "same"),
                        CommandVerificationInput.Word(text: "video", start: 0, end: 0, clock: "same")]
        check(CommandVerificationInput.make(command: "pause", text: "Pause video", range: 0..<2, native: reversed, context: context) == nil,
              "Reversed times in one provider clock cannot authorize a command")
        let suite = "CommandVerificationTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var stored: String?
        let credentials = CommandVerification.Credentials(read: { stored }, save: { stored = $0 })
        let response = Data(#"{"answers":[{"name":"intended_command","type":"predicate","probability":0.95}],"usage":{"input_tokens":420,"input_tokens_details":{"cached_tokens":20,"cache_write_tokens":0}}}"#.utf8)
        var requests: [URLRequest] = []
        let transport = CommandVerificationClient(send: { request in
            requests.append(request)
            return (response, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let verifier = CommandVerification(preferences: preferences, credentials: credentials, client: transport)
        check(verifier.enabled && !verifier.requiresVerification, "Fresh setup is ready to turn on once configured, with no key request")
        try verifier.saveKey("sk-inert-fixture-value-never-networked")
        check(stored != nil && verifier.hasKey && verifier.requiresVerification, "Secure-save owner activates default-on verification")
        let revision = verifier.revision
        let result = try await verifier.verify(input, timeout: 0.75)
        check(result.intended && result.inputTokens == 420 && result.cachedTokens == 20, "Typed Boolean and measured usage are decoded")
        check(abs(result.maximumInputCostUSD - 0.000042) < 1e-12, "Uncached upper cost uses measured input tokens")
        check(verifier.checks == 1 && verifier.inputTokens == 420, "Usage records successful provider responses")
        let request = requests[0]
        check(request.url?.absoluteString == "https://api.openai.com/v1/decisions" && request.httpMethod == "POST", "Only the official Decisions endpoint receives requests")
        check(request.timeoutInterval == 0.75, "Original caller allowance is retained")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        check(body["model"] as? String == "gpt-6-luna", "Current supported Decisions model")
        let questions = body["questions"] as! [[String: Any]]
        check(questions.count == 1 && questions[0]["type"] as? String == "predicate", "One intended-command decision, no action selection")
        let messages = body["input"] as! [[String: Any]]
        let parts = messages[0]["content"] as! [[String: Any]]
        check(parts[0]["type"] as? String == "input_json", "Candidate/context/timestamps are sent as JSON")
        let evidence = parts[0]["data"] as! [String: Any]
        check(evidence["candidate"] as? String == "Pause video" && evidence["transcript"] as? String == text, "HTTP path carries the real candidate and context")
        check(evidence["commandMeaning"] as? String == "Pause the browser video", "Verifier receives the registered action's meaning alongside its opaque identifier")
        check(!String(describing: verifier.snapshot).contains("sk-inert"), "MCP status never exports credentials")
        verifier.enabled = false
        check(!verifier.requiresVerification && verifier.revision != revision, "Off is explicit and invalidates old authorization")
        let restored = CommandVerification(preferences: preferences, credentials: credentials, client: transport)
        check(!restored.enabled && restored.hasKey, "Explicit off survives reload without losing the key")
        for data in [#"{"answers":[],"usage":{"input_tokens":1}}"#,
                     #"{"answers":[{"type":"refusal","name":"intended_command"}],"usage":{"input_tokens":1}}"#,
                     #"{"answers":[{"type":"predicate","name":"wrong","probability":1}],"usage":{"input_tokens":1}}"#,
                     #"{"answers":[{"type":"predicate","name":"intended_command","probability":1.1}],"usage":{"input_tokens":1}}"#] {
            do { _ = try CommandVerificationClient.decode(Data(data.utf8)); check(false, "Malformed/refused answer must not authorize a command") }
            catch { check(true, "Malformed/refused answer refused") }
        }
        let denied = Data(#"{"answers":[{"type":"predicate","name":"intended_command","probability":0.02}],"usage":{"input_tokens":77}}"#.utf8)
        let negative = try CommandVerificationClient.decode(denied)
        check(!negative.intended, "Negative answer is Boolean false")
        print("Command verification: \(checks) checks passed; inert HTTP and credentials only.")
    }
}
