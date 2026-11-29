// Compile the actual native adapters but inject every operation. No running app,
// keyboard, browser, speech, device or live database is accessed. — GPT-6.1 Sol
import Foundation

@main enum ShowChatCommandTests {
    @MainActor static func main() async {
        var checks = 0
        func check(_ v: Bool, _ message: String) { precondition(v, message); checks += 1 }
        let audio = UUID(), numeric = UUID()
        let names: Set<String> = ["Kitchen audio", "Model Bar"]
        check(CodexChatSpeed.pinnedTitle(labels: ["Kitchen audio", "Kitchen audio", "Unpin chat"], catalogueTitles: names) == "Kitchen audio", "Repeated accessibility labels stay one exact native row title")
        check(CodexChatSpeed.pinnedTitle(labels: ["Unknown chat", "Unpin chat"], catalogueTitles: names) == nil, "An unreadable or uncatalogued row cannot silently disappear from ranking")
        check(CodexChatSpeed.pinnedTitle(labels: ["Kitchen audio", "Model Bar"], catalogueTitles: names) == nil, "A row with conflicting known identities refuses")
        let snapshot = ShowChatCommand.Snapshot(entries: [
            .init(id: audio, title: "Kitchen audio", pin: .pinned),
            .init(id: numeric, title: "Kitchen audio three times", pin: .pinned)],
            pid: 123, launched: Date(timeIntervalSince1970: 123), input: [0,0,0,0])
        let request = ShowChatPhrase.Request(query: "kitchen audio three times", range: 0..<6, prefixEnd: 2)
        let exact = ShowChatCommand.prepare(request, pinnedOnly: true, snapshot: snapshot)
        check(exact.target?.id == numeric && exact.range == 0..<6, "Exact numeric title wins over a repeat")
        let shorter = ShowChatCommand.Snapshot(entries: Array(snapshot.entries.prefix(1)), pid: snapshot.pid, launched: snapshot.launched, input: snapshot.input)
        let repeated = ShowChatCommand.prepare(request, pinnedOnly: true, snapshot: shorter)
        check(repeated.target?.id == audio && repeated.range == 0..<4, "Explicit times uses the shared repeat suffix with an immutable target")
        check(ShowChatCommand.prepare(request, pinnedOnly: true, snapshot: nil, accessibilityTrusted: true).target == nil, "Missing inventory cannot navigate")
        let denied = ShowChatCommand.prepare(request, pinnedOnly: true, snapshot: nil, accessibilityTrusted: false)
        check(denied.target == nil && denied.message?.contains("Accessibility") == true, "Missing native permission explains the actual setup step without navigating")
        let missingPins = ShowChatCommand.prepare(request, pinnedOnly: true, snapshot: nil, accessibilityTrusted: true)
        check(missingPins.message?.contains("sidebar") == true && missingPins.message?.contains("Accessibility") == false, "Missing sidebar evidence stays distinct from denied permission")
        let target = ShowChatCommand.Target(id: audio, title: "Kitchen audio", pinnedOnly: true, pid: snapshot.pid, launched: snapshot.launched, input: snapshot.input)
        for validBefore in [false, true] {
            for opened in [false, true] {
                for shown in [false, true] {
                    var links: [URL] = [], confirms = 0
                    let result = await ShowChatCommand.perform(target, validate: { _ in validBefore },
                        open: { pid, url in check(pid == snapshot.pid, "Original process only"); links.append(url); return opened },
                        confirm: { _ in confirms += 1; return shown })
                    check(links.count == (validBefore ? 1 : 0), "One navigation, no retry or runner-up")
                    check(confirms == (validBefore && opened ? 1 : 0), "Readback follows accepted dispatch only")
                    check(result.confirmed == (validBefore && opened && shown), "Intent never counts as confirmed selection")
                    check(result.dispatched == validBefore, "An uncertain open is not safe to repeat")
                    if let url = links.first { check(url.absoluteString == "codex://threads/" + audio.uuidString.lowercased(), "Exact selected UUID, not fuzzy data in a URL") }
                }
            }
        }
        var validity = 0, opens = 0
        let cancelled = await ShowChatCommand.perform(target, validate: { _ in true }, open: { _,_ in opens += 1; return true },
            confirm: { _ in true }, valid: { validity += 1; return validity == 1 })
        check(!cancelled.dispatched && opens == 0, "Cancellation after preparation still prevents navigation")
        print("Passed \(checks) actual Show chat plan/navigation checks; all native ports inert")
    }
}
