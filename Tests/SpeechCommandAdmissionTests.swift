// Exercise the production reservation clock with fresh model finals and stale
// captured frames. No microphone, navigation, device or app action. — GPT-6.1 Sol
import Foundation

@main enum SpeechCommandAdmissionTests {
    static func main() {
        var count = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); count += 1 }
        let horizon = SpeechFrameFreshness(liveSampleRate: 16000).maximumAge!
        let capturedAt = 100.0, now = capturedAt + 0.02
        let freshDeadline = capturedAt + horizon
        // Existing Nemotron finalization uses SpeechOnset.pauseSeconds. Its silence
        // is intentional model processing, not an old captured/queued audio frame.
        let modelPause = 2.0
        let ordinary = SpeechFrameFreshness.commandDeadline(frameDeadline: freshDeadline, modelAge: 2.6)
        check(ordinary! < now, "The unchanged immediate-command rule rejects old words")
        let final = SpeechFrameFreshness.commandDeadline(frameDeadline: freshDeadline, modelAge: 2.6, finalizationPause: modelPause)
        check(final! > now, "A fresh final for an argument-taking command survives the model's own finishing pause")
        check(final! <= freshDeadline, "The final never extends the captured frame's original dispatch horizon")
        check(SpeechFrameFreshness.commandDeadline(frameDeadline: freshDeadline, modelAge: 26, finalizationPause: modelPause)! < now,
              "A long-stalled old command stays expired even if a later final arrives")
        check(SpeechFrameFreshness.commandDeadline(frameDeadline: 99, modelAge: 2.6, finalizationPause: modelPause)! < now,
              "Finalization cannot revive a stale captured frame")
        check(SpeechFrameFreshness.commandDeadline(frameDeadline: freshDeadline, modelAge: 0, finalizationPause: modelPause) == freshDeadline,
              "A current final gains no additional queue time")
        check(SpeechFrameFreshness.commandDeadline(frameDeadline: nil, modelAge: 0) == nil,
              "Offline checks retain their existing absent live deadline")
        print("Passed \(count) production command-admission checks; no live action")
    }
}
