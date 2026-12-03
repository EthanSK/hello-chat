// Scrolling back through Live transcription is a temporary reading view. This file decides
// when that view returns to the newest words and supplies the one timer that checks it;
// TranscriptPane owns the native scroller, pages and highlighting. — Claude Opus 5.5
import AppKit

/// Ethan, 3 December 2026: "scrolling back is just a temp thing ... then after a while of not
/// scrolling and new transcription it should clear and go back". Both must be true before the
/// pane returns: the reader has stopped scrolling or selecting for `idleReturnDelay`, and new
/// words arrived while they were reading. Idle reading with no new words keeps its place, and
/// new words alone never move an active reader. This supersedes the 2 December hold that kept
/// a scrolled-back reader in place indefinitely.
///
/// Times are monotonic uptime from the caller, so tests drive the rule without sleeping. — Claude Opus 5.5
struct TranscriptScrollback: Equatable {
    enum Decision: Equatable {
        /// No new words arrived while reading, so nothing moves and no check is needed. — Claude Opus 5.5
        case keepReading
        /// The reader has been idle long enough and new words are waiting. — Claude Opus 5.5
        case returnToNewest
        /// The reader was active recently; decide again at this uptime. — Claude Opus 5.5
        case checkAgain(at: TimeInterval)
    }

    let idleReturnDelay: TimeInterval
    private(set) var lastReaderActivity: TimeInterval?
    private(set) var newWordsWhileReading = false

    init(idleReturnDelay: TimeInterval = TranscriptScrollback.defaultIdleReturnDelay) { self.idleReturnDelay = max(0, idleReturnDelay) }

    /// A mouse press can outlast the delay without any event, for example a drag-selection or
    /// scroller knob held still. Treat a held press as activity now rather than snapping back
    /// underneath it. — Claude Opus 5.5
    mutating func decideReturn(at now: TimeInterval, pointerHeld: Bool) -> Decision {
        guard newWordsWhileReading else { return .keepReading }
        if pointerHeld { recordReaderActivity(at: now) }
        guard let lastReaderActivity else { return .returnToNewest }
        let due = lastReaderActivity + idleReturnDelay
        return now >= due ? .returnToNewest : .checkAgain(at: due)
    }

    /// The reader's own scroll, selection or caret change. Never record new words, page loads or
    /// layout here: those would keep pushing the deadline back while speech continues. — Claude Opus 5.5
    mutating func recordReaderActivity(at time: TimeInterval) {
        lastReaderActivity = max(lastReaderActivity ?? time, time)
    }

    mutating func recordNewWordsWhileReading() { newWordsWhileReading = true }

    /// Following the newest words again, by reaching the bottom, an idle return or Refresh. — Claude Opus 5.5
    mutating func resetAfterFollowingResumed() { newWordsWhileReading = false }

    /// Ten seconds, a conventional short inactivity grace: long enough to read a few lines
    /// between scroll gestures, short enough that a forgotten scroll position doesn't hide new
    /// speech for long. Ethan asked for "a while of not scrolling"; tune this one value if that
    /// proves too quick or slow. — Claude Opus 5.5
    static let defaultIdleReturnDelay: TimeInterval = 10
}

extension TranscriptScrollback {
    /// The clock and the single pending idle check used by the native pane. The pane keeps at
    /// most one check; it is not a poller and only re-arms when the reader acted since it was
    /// scheduled. The native fixture supplies a manual clock so it never waits ten real seconds. — Claude Opus 5.5
    struct Scheduler {
        var now: () -> TimeInterval
        /// True while any mouse button is down. — Claude Opus 5.5
        var pointerHeld: () -> Bool
        /// Runs `fire` once on the main thread at the uptime `deadline`; the returned closure cancels it. — Claude Opus 5.5
        var schedule: (_ deadline: TimeInterval, _ fire: @escaping () -> Void) -> () -> Void

        /// Uptime matches DispatchTime, which also pauses while the Mac sleeps. The main queue
        /// still runs during AppKit's mouse-tracking loops, so a held drag is checked, not skipped. — Claude Opus 5.5
        static var system: Scheduler {
            Scheduler(now: { ProcessInfo.processInfo.systemUptime },
                      pointerHeld: { NSEvent.pressedMouseButtons != 0 },
                      schedule: { deadline, fire in
                          let work = DispatchWorkItem(block: fire)
                          let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
                          DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                          return { work.cancel() }
                      })
        }
    }
}
