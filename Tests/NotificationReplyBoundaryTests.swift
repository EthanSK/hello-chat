// Exercise every notification control through the actual resettable-clock adapter
// and reply owner. No capture, speaker, GUI, delivery or live app is used.
// Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
import Foundation

@main enum NotificationReplyBoundaryTests {
    static func main() {
        var checks = 0, failures: [String] = []
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures.append(name) } }
        let commands = NotificationReplyCore.Commands(replySpellings: ["Answer now"], endReplySpellings: ["Finish this reply"],
            cancelReplySpellings: ["Discard this reply"], stopSpeakingSpellings: ["Stop reading now"])
        let forms: [(NotificationReplyControl, [[String]])] = [(.reply, commands.replyForms), (.end, commands.endReplyForms),
            (.cancel, commands.cancelReplyForms), (.stop, commands.stopSpeakingForms)]

        func feed(_ text: String, at start: Double, adapter: inout NotificationReplySpeech,
                  core: inout NotificationReplyCore, stable: Bool = true, pauseAt: Int? = nil, gap: Double = 0.1) {
            let words = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            let spans = words.enumerated().map { index, word in
                let shift = pauseAt.map { index >= $0 ? gap - 0.1 : 0 } ?? 0
                return (word: word, start: 1 + Double(index) * 0.2 + shift, end: 1.1 + Double(index) * 0.2 + shift)
            }
            let duration = spans.last!.end - 1 + 0.1
            let result = adapter.observe(text: text, timings: spans, inputTime: 1 + duration, capturedAt: start + duration,
                finalWords: stable ? words.count : nil, ended: stable, revision: 1)
            if let result { core.observe(result, now: start + duration) }
        }
        func prepared(_ control: NotificationReplyControl) -> (NotificationReplyCore, NotificationReplySpeech) {
            var core = NotificationReplyCore(at: 0, commands: commands, manualFinish: true, stopSpeaking: true)
            var adapter = NotificationReplySpeech()
            core.audioStarted(at: 10)
            if control != .stop {
                core.audioEnded(at: 10.5, completed: true, now: 10.5)
                if control != .reply {
                    feed("Reply yes", at: 11, adapter: &adapter, core: &core)
                    adapter.boundary()
                }
            }
            return (core, adapter)
        }
        for (control, choices) in forms {
            for words in choices {
                for separator in [" ", "\n", "\r\n"] {
                    var (core, adapter) = prepared(control)
                    feed(words.joined(separator: separator), at: 12, adapter: &adapter, core: &core)
                    check(core.acceptedControls.contains(control), "\(control.rawValue): inline separator \(separator.debugDescription)")
                }
                for split in 1..<words.count {
                    var (core, adapter) = prepared(control)
                    feed(words[..<split].joined(separator: " "), at: 12, adapter: &adapter, core: &core)
                    check(!core.acceptedControls.contains(control), "\(control.rawValue): incomplete prefix")
                    adapter.boundary()
                    feed(words[split...].joined(separator: " "), at: 12 + Double(split) * 0.2, adapter: &adapter, core: &core)
                    check(core.acceptedControls.contains(control), "\(control.rawValue): reset split \(split)")
                    for gap in [1.0, 1.5, 2.0, 2.1] {
                        for resets in [false, true] {
                            var (paused, pausedAdapter) = prepared(control)
                            if resets {
                                feed(words[..<split].joined(separator: " "), at: 12, adapter: &pausedAdapter, core: &paused)
                                check(!paused.acceptedControls.contains(control), "A partial control never acts")
                                pausedAdapter.boundary()
                                feed(words[split...].joined(separator: " "), at: 12 + Double(split) * 0.2 - 0.1 + gap,
                                     adapter: &pausedAdapter, core: &paused)
                            } else {
                                feed(words.joined(separator: " "), at: 12, adapter: &pausedAdapter, core: &paused,
                                     pauseAt: split, gap: gap)
                            }
                            check(paused.acceptedControls.contains(control) == (gap <= 2),
                                  "\(control.rawValue): gap\(gap), reset\(resets), split\(split)")
                        }
                    }
                    for resets in [false, true] {
                        var (punctuated, punctuatedAdapter) = prepared(control)
                        if resets {
                            feed(words[..<split].joined(separator: " ") + ".", at: 12,
                                 adapter: &punctuatedAdapter, core: &punctuated)
                            punctuatedAdapter.boundary()
                            feed(words[split...].joined(separator: " "), at: 12 + Double(split) * 0.2 + 1.4,
                                 adapter: &punctuatedAdapter, core: &punctuated)
                        } else {
                            feed(words[..<split].joined(separator: " ") + ". " + words[split...].joined(separator: " "),
                                 at: 12, adapter: &punctuatedAdapter, core: &punctuated, pauseAt: split, gap: 1.5)
                        }
                        check(!punctuated.acceptedControls.contains(control), "Internal written stop remains separate: \(control), reset\(resets)")
                    }
                }
            }
        }
        for control in [NotificationReplyControl.end, .cancel] {
            let phrase = control == .end ? "End reply" : "Cancel reply"
            for separator in [" ", "\n", "\r\n"] {
                var (core, adapter) = prepared(control)
                feed("do not" + separator + phrase, at: 12, adapter: &adapter, core: &core)
                check(!core.acceptedControls.contains(control), "\(control.rawValue): newline does not erase negation")
            }
            var (core, adapter) = prepared(control)
            feed("do not", at: 12, adapter: &adapter, core: &core)
            adapter.boundary()
            feed(phrase, at: 12.4, adapter: &adapter, core: &core)
            check(!core.acceptedControls.contains(control), "\(control.rawValue): reset does not erase adjacent negation")
            var (separate, separateAdapter) = prepared(control)
            feed("do not", at: 12, adapter: &separateAdapter, core: &separate)
            separateAdapter.boundary()
            feed(phrase, at: 14, adapter: &separateAdapter, core: &separate)
            check(separate.acceptedControls.contains(control), "\(control.rawValue): genuine later utterance stays independent")
            var (punctuated, punctuationAdapter) = prepared(control)
            feed("do not. " + phrase, at: 12, adapter: &punctuationAdapter, core: &punctuated)
            check(punctuated.acceptedControls.contains(control), "\(control.rawValue): written full stop remains a sentence boundary")
            for mark in [".", "!", "?"] {
                var (ended, endedAdapter) = prepared(control)
                feed("do not" + mark, at: 12, adapter: &endedAdapter, core: &ended)
                endedAdapter.boundary()
                feed(phrase, at: 12.4, adapter: &endedAdapter, core: &ended)
                check(ended.acceptedControls.contains(control), "\(control.rawValue): trailing \(mark) survives a batch boundary")
                var (leading, leadingAdapter) = prepared(control)
                feed("do not", at: 12, adapter: &leadingAdapter, core: &leading)
                leadingAdapter.boundary()
                feed(mark + " " + phrase, at: 12.4, adapter: &leadingAdapter, core: &leading)
                check(leading.acceptedControls.contains(control), "\(control.rawValue): leading \(mark) starts a sentence across batches")
            }
        }
        print("Notification boundary checks: \(checks), failures: \(failures.count)")
        failures.forEach { print("FAIL: " + $0) }
        if !failures.isEmpty { exit(1) }
    }
}
