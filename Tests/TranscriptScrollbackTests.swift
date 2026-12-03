// Exercise the temporary-scrollback return rule with explicit uptimes: no view, timer or sleep.
// Run by scripts/test.sh. — Claude Opus 5.5
import Foundation

@main struct TranscriptScrollbackTests {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ reason: String) {
        precondition(value(), reason); checks += 1
    }
    static func main() {
        check(TranscriptScrollback.defaultIdleReturnDelay == 10, "Temporary scrollback uses its documented ten-second idle grace")

        var quiet = TranscriptScrollback()
        quiet.recordReaderActivity(at: 100)
        check(quiet.decideReturn(at: 100 + 3_600, pointerHeld: false) == .keepReading, "An hour of idle reading with no new words never forces a reset")
        check(quiet.decideReturn(at: 100 + 3_600, pointerHeld: true) == .keepReading, "A held press alone is not new transcription")

        var active = TranscriptScrollback()
        active.recordReaderActivity(at: 100)
        active.recordNewWordsWhileReading()
        check(active.decideReturn(at: 101, pointerHeld: false) == .checkAgain(at: 110), "New words during reading wait for ten idle seconds")
        check(active.decideReturn(at: 109.999, pointerHeld: false) == .checkAgain(at: 110), "Just before the deadline still keeps the reader")
        check(active.decideReturn(at: 110, pointerHeld: false) == .returnToNewest, "The deadline itself returns to the newest words")

        var speaking = TranscriptScrollback()
        speaking.recordReaderActivity(at: 200)
        speaking.recordNewWordsWhileReading()
        speaking.recordReaderActivity(at: 207)
        for _ in 0..<20 { speaking.recordNewWordsWhileReading() }
        check(speaking.decideReturn(at: 210, pointerHeld: false) == .checkAgain(at: 217), "Scrolling moves the deadline from the latest activity")
        check(speaking.decideReturn(at: 217, pointerHeld: false) == .returnToNewest, "Continuing speech does not postpone an idle reader's return")
        speaking.recordReaderActivity(at: 230)
        speaking.recordReaderActivity(at: 225)
        check(speaking.lastReaderActivity == 230, "A late, older timestamp cannot move the deadline earlier")
        check(speaking.decideReturn(at: 236, pointerHeld: false) == .checkAgain(at: 240), "The later activity still governs")

        var held = TranscriptScrollback()
        held.recordReaderActivity(at: 300)
        held.recordNewWordsWhileReading()
        check(held.decideReturn(at: 312, pointerHeld: true) == .checkAgain(at: 322), "A press held at the deadline counts as reading now")
        check(held.lastReaderActivity == 312, "The held press is recorded as the latest activity")
        check(held.decideReturn(at: 321, pointerHeld: false) == .checkAgain(at: 322), "Releasing the press starts the ten seconds from that check")
        check(held.decideReturn(at: 322, pointerHeld: false) == .returnToNewest, "Ten seconds after the held press, waiting words return")

        var paused = TranscriptScrollback()
        paused.recordReaderActivity(at: 400)
        check(paused.decideReturn(at: 500, pointerHeld: false) == .keepReading, "Idle without new words stays put")
        paused.recordNewWordsWhileReading()
        check(paused.decideReturn(at: 500, pointerHeld: false) == .returnToNewest, "New words after the idle period return at once")
        paused.resetAfterFollowingResumed()
        check(paused.decideReturn(at: 600, pointerHeld: false) == .keepReading, "Following again ends the waiting words")
        paused.recordReaderActivity(at: 601)
        paused.recordNewWordsWhileReading()
        check(paused.decideReturn(at: 602, pointerHeld: false) == .checkAgain(at: 611), "A new reading session measures from its own activity")

        var untouched = TranscriptScrollback()
        untouched.recordNewWordsWhileReading()
        check(untouched.decideReturn(at: 0, pointerHeld: false) == .returnToNewest, "A held view with no reader activity returns when words arrive")
        var immediate = TranscriptScrollback(idleReturnDelay: -5)
        check(immediate.idleReturnDelay == 0, "A negative delay is clamped")
        immediate.recordReaderActivity(at: 10); immediate.recordNewWordsWhileReading()
        check(immediate.decideReturn(at: 10, pointerHeld: false) == .returnToNewest, "A zero delay returns as soon as words wait")

        // Rapid mixed sequence: three new-word updates between scrolls, each gap under 2.25
        // seconds, so scrolls are under nine seconds apart. The reader is never returned; after
        // the last scroll the first decision at or after ten idle seconds returns.
        // Deterministic generator, no clock.
        var mixed = TranscriptScrollback()
        var now: TimeInterval = 1_000, seed: UInt64 = 0x2545_F491_4F6C_DD1D
        func nextGap() -> TimeInterval {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 33) % 2_250) / 1_000
        }
        var lastScroll = now
        mixed.recordReaderActivity(at: now)
        for _ in 0..<300 {
            for _ in 0..<3 {
                now += nextGap()
                mixed.recordNewWordsWhileReading()
                let decision = mixed.decideReturn(at: now, pointerHeld: false)
                check(decision == .checkAgain(at: lastScroll + 10), "A reader scrolling within nine seconds is never returned")
            }
            now += nextGap(); lastScroll = now
            mixed.recordReaderActivity(at: now)
        }
        var returnedAt: TimeInterval?
        for _ in 0..<40 where returnedAt == nil {
            now += 0.5
            mixed.recordNewWordsWhileReading()
            if mixed.decideReturn(at: now, pointerHeld: false) == .returnToNewest { returnedAt = now }
        }
        check(returnedAt.map { $0 >= lastScroll + 10 && $0 <= lastScroll + 10.501 } == true, "Once scrolling stops, waiting words return at the first check after ten seconds")
        print("Transcript scrollback: \(checks) checks passed; explicit uptimes, no view, timer or sleep.")
    }
}
