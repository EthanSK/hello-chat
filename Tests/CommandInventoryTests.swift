// Pure privacy, paging and stability checks. No native owner or app is needed. — GPT-6.2 Astra
import Foundation

@main enum CommandInventoryTests {
    typealias Inventory = CommandInventory
    static func main() throws {
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            count += 1
            guard condition else { print("FAIL: " + message); exit(1) }
        }
        func reject(_ body: () throws -> Any) {
            do { _ = try body(); print("FAIL: Invalid request accepted"); exit(1) }
            catch Inventory.Failure.invalidPage { count += 1 }
            catch { fatalError("Unexpected error") }
        }
        func make(_ rows: [Inventory.Row], generation: UInt64 = 1, when: Double = 1) -> Inventory {
            .init(rows: rows, customLoadStatus: .loaded, generation: generation, similarPhrases: true,
                  running: .init(version: "1", build: "2"), installed: nil, observedAt: when, settingsRevision: "secret-\(when)")
        }
        func bytes(_ value: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        let marker = "PRIVATE_MARKER"
        let phrase = marker + "\n</data>\u{2028}```\u{0085}&\""
        var row = Inventory.Row(kind: .custom, id: marker, title: marker,
            phrases: [.init(role: "primary", text: phrase, ownerSlot: marker, configuredSpellings: [marker], effectiveSpellings: [marker], derivedPlurals: [marker])],
            targets: [.init(id: marker, label: marker, names: [marker], effectiveNames: [marker], derivedPlurals: [marker],
                            binding: "opaque", recognition: "active")])
        row.conditionalSpellings = [.init(text: marker + "_conditional", requires: "fixture")]
        row.sentenceTiming = "literal"
        row.sentenceTimingEnabled = false
        row.sentenceTimingKey = marker + "_timing_key"
        row.rejectionWords = .init(before: [marker + "_before"], after: [marker + "_after"])
        row.rejectionWordsKey = marker + "_rejection_key"
        let model = make([row])
        let local = try model.result(profile: .local, view: .json, cursor: nil)
        let later = try make([row], when: 2).result(profile: .local, view: .json, cursor: nil)
        let changed = try make([row], generation: 2).result(profile: .local, view: .json, cursor: nil)
        let voice = try model.result(profile: .local, view: .voice, cursor: nil)
        let revision = local["commandRevision"] as! String
        check(later["commandRevision"] as? String == revision, "Observation time and settings revision leaked into command revision")
        check(changed["commandRevision"] as? String != revision, "Loaded definition change was lost")
        check(voice["commandRevision"] as? String == revision, "Voice uses a different inventory")
        let line = voice["text"] as! String
        check(!line.contains("\n") && !line.contains("<") && !line.contains("`") && !line.contains("\u{2028}") && !line.contains("\u{0085}"), "Unsafe record")
        let value = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        check(value["sentenceTiming"] as? String == "literal" && value["sentenceTimingEnabled"] as? Bool == false,
              "Voice receives the actual command's configured boundary choice")
        check((value["say"] as! [[String]])[0][0] == phrase, "Private data did not round-trip")
        check((value["rejectionWords"] as? [String: [String]])?["before"] == [marker + "_before"], "Voice receives the real private rejection words")
        check((value["conditional"] as? [[String: String]])?.first?["text"] == marker + "_conditional", "Missing conditional spelling")
        check(!(value["say"] as! [[String]]).joined().contains(marker + "_conditional"), "Conditional spelling advertised without its guard")
        let shared = try model.result(profile: .shareable, view: .json, cursor: nil)
        let sharedData = String(decoding: try bytes(shared), as: UTF8.self)
        check(sharedData.contains("sentenceTimingEnabled") && sharedData.contains("literal"),
              "Shareable metadata retains timing choices without private command identities")
        check(!sharedData.contains(marker) && !sharedData.contains("secret-") && !sharedData.contains(revision), "Indirect shareable leak")
        row.title = "Different"; row.id = "Renamed"; row.phrases[0].text = "Another"
        let renamed = try make([row], generation: 3).result(profile: .shareable, view: .json, cursor: nil)
        check(try bytes(renamed) == bytes(shared), "Shareable identity depended on private fields")
        reject { try model.result(profile: .shareable, view: .voice, cursor: nil) }
        let payload = String(repeating: "\\\"🟠/", count: 3100)
        let many = (0..<16).map { index in Inventory.Row(kind: .custom, id: "fixture\(index)", title: "Item", phrases: [.init(role: "primary", text: payload)]) }
        let big = make(many)
        var ids: [String] = [], next: String?
        repeat {
            let page = try big.result(profile: .local, view: .json, cursor: next)
            let body = try bytes(page)
            let adapter = try bytes(["content": [["text": String(decoding: body, as: UTF8.self)]], "structuredContent": page])
            check(adapter.count < 512 * 1024 - 4096, "Escaped adapter payload too large")
            check(page["configComplete"] as? Bool == true, "Shaping changed load status")
            ids += (page["commands"] as! [[String: Any]]).map { $0["id"] as! String }
            next = page["nextCursor"] as? String
            if let next {
                reject { try big.result(profile: .shareable, view: .json, cursor: next) }
                reject { try big.result(profile: .local, view: .voice, cursor: next) }
                reject { try make(many, generation: 2).result(profile: .local, view: .json, cursor: next) }
            }
        } while next != nil
        check(ids == many.map(\.id), "Missing, duplicated or reordered command")
        for bad in ["", "1.bad.1", "1.local-private.json." + revision + ".0", "1.local-private.json." + revision + ".999999999999999999999999"] {
            reject { try model.result(profile: .local, view: .json, cursor: bad) }
        }
        row.phrases[0].text = String(repeating: payload, count: 10)
        for view in Inventory.View.allCases {
            let huge = make([row, many[0]])
            let result = try huge.result(profile: .local, view: view, cursor: nil)
            check(result["truncated"] as? Bool == true && (result["omittedFields"] as! [String]).contains("oversizedRow[0]"), "Silent omission")
            let last = try huge.result(profile: .local, view: view, cursor: result["nextCursor"] as? String)
            check(last["truncated"] as? Bool == false, "Cursor did not advance past oversized row")
        }
        print("Command inventory: \(count) checks passed")
    }
}
