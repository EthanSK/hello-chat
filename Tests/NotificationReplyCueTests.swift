// Accepted notification-control identities only. Timed fixtures never capture, speak or send. — GPT-6.1 Sol
import Foundation

@main enum NotificationReplyCueTests {
    static var checks = 0, failures = 0
    static func check(_ value: @autoclosure () -> Bool, _ why: String) {
        checks += 1
        if !value() { failures += 1; print("FAIL: " + why) }
    }
    static func recognition(_ text: String, _ times: [Double], stable: Int? = nil,
                            batch: UUID = UUID()) -> NotificationReplyCore.Recognition {
        let words = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        precondition(words.count == times.count)
        return .init(batch: batch, text: text, words: zip(words, times).map {
            .init(text: $0.0, start: $0.1, end: $0.1 + 0.1)
        }, stableWords: stable ?? words.count)
    }
    static func waiting() -> NotificationReplyCore {
        var core = NotificationReplyCore(at: 0)
        core.audioStarted(); core.audioEnded(at: 10, completed: true, now: 10)
        return core
    }
    static func main() {
        var core = waiting()
        let batch = UUID()
        core.observe(recognition("Reply yes", [11, 11.2], stable: 0, batch: batch), now: 11.4)
        check(core.acceptedControls.isEmpty, "Partial Reply has no accepted cue")
        core.observe(recognition("Reply yes", [11, 11.2], batch: batch), now: 11.6)
        check(core.acceptedControls == [.reply], "Stable Reply owns its existing acceptance cue")
        core.tick(now: 12)
        check(core.acceptedControls == [.reply], "Ordinary pauses have no extra cue")
        core.observe(recognition("Reply yes. End reply", [11, 11.2, 12, 12.2], stable: 2, batch: batch), now: 12.4)
        check(core.acceptedControls == [.reply], "Partial End is silent")
        core.observe(recognition("Reply yes. End reply", [11, 11.2, 12, 12.2], batch: batch), now: 12.7)
        check(core.acceptedControls == [.reply, .end] && core.canDispatch, "Native-final End records one valid submission request")
        core.queued(); core.delivered()
        core.observe(recognition("End reply", [13, 13.2]), now: 13.5)
        check(core.acceptedControls == [.reply, .end], "Late callbacks cannot repeat a cue")

        core = waiting()
        core.observe(recognition("Reply yes. End reply", [11, 11.2, 12, 12.2]), now: 12.6)
        check(core.acceptedControls == [.reply, .end], "Both controls survive one final recognition batch")
        core = waiting()
        core.observe(recognition("Reply End reply", [11, 11.5, 11.7]), now: 12)
        check(core.acceptedControls == [.reply] && !core.canDispatch, "An empty body has no successful End cue")
        core = waiting()
        core.observe(recognition("Reply do not end reply", [11, 11.2, 11.4, 11.6, 11.8]), now: 12)
        check(core.acceptedControls == [.reply] && !core.canDispatch, "Mentioned/negated End remains body text")

        core = waiting()
        core.observe(recognition("Reply yes", [11, 11.2]), now: 11.5)
        core.observe(recognition("Cancel reply", [12, 12.2]), now: 12.5)
        check(core.acceptedControls == [.reply, .cancel] && core.phase == .cancelled, "Confirmed Cancel owns a cue without sending")
        core = waiting(); core.cancel("cancel-reply")
        check(core.acceptedControls.isEmpty, "A guard/API reason string cannot impersonate a spoken Cancel")
        core = waiting(); core.cancel("user-stop-speaking")
        check(core.acceptedControls.isEmpty, "A guard/API reason string cannot impersonate a spoken stop")

        core = NotificationReplyCore(at: 0, stopSpeaking: true)
        core.audioStarted(at: 10)
        let stopBatch = UUID()
        core.observe(recognition("Shut up", [11, 11.2], stable: 0, batch: stopBatch), now: 11.4)
        check(core.acceptedControls.isEmpty, "Partial stop is silent")
        core.observe(recognition("Shut up", [11, 11.2], batch: stopBatch), now: 11.7)
        check(core.acceptedControls == [.stop] && core.reason == "user-stop-speaking", "Only native-final negotiated stop is accepted")
        core.audioEnded(at: 12, completed: false, now: 12)
        check(core.acceptedControls == [.stop] && core.acceptedCount == 0, "Stopping never manufactures Reply acceptance")
        core = NotificationReplyCore(at: 0, stopSpeaking: true)
        core.audioStarted(at: 10)
        core.observe(recognition("do not shut up", [10.8, 11, 11.2, 11.4]), now: 11.7)
        check(core.acceptedControls == [.stop], "A complete literal stop owns exactly one accepted cue")
        core = waiting()
        core.observe(recognition("Shut up", [11, 11.2]), now: 11.5)
        check(core.acceptedControls == [.stop] && core.reason == "user-dismissed", "Post-audio dismissal owns its cue without claiming speech stopped")
        check(NotificationReplyControl.allCases.count == 4, "Cue ownership covers all four current controls")
        print("Notification control cue identities: \(checks) checks; failures=\(failures); no sound or dispatch")
        exit(failures == 0 ? 0 : 1)
    }
}
