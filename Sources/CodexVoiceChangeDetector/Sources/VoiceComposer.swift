// Codex can show Steer while the in-call composer has a draft. Only inspect
// controls from one already scoped group, never the contents of its editor.
import Foundation

public enum VoiceComposer {
    public static func isLive(buttons: [String], hasEditor: Bool) -> Bool {
        guard hasEditor else { return false }
        var mic = 0, speakers = 0, files = false, steer = false
        for title in buttons {
            switch title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "mute microphone", "unmute microphone": mic += 1
            case "mute speakers", "unmute speakers": speakers += 1
            case "add files and more": files = true
            case "steer": steer = true
            case let name where name.contains("voice chat"): return false
            default: continue
            }
        }
        return mic == 1 && speakers == 1 && files && steer
    }
}
