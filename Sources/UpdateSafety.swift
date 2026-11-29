// Finish H Chat's own in-flight operations before updating. A Codex Voice call
// or Agent Flow recording belongs to that app, so neither blocks our restart.
// A user-requested speech-model transfer is H Chat's own: the update waits for it
// (it's bounded by request timeouts and retries) rather than discarding it. — Claude Opus 5.5
import Foundation

enum UpdateSafety {
    static func canRelaunch(busy: Bool, checkingSpeech: Bool, capturingStartupSpeech: Bool = false, switchingSpeakerOutput: Bool = false,
                            transferringSpeechModel: Bool = false) -> Bool {
        !busy && !checkingSpeech && !capturingStartupSpeech && !switchingSpeakerOutput && !transferringSpeechModel
    }
}
