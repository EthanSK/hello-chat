// Block the actual shared native writer and prove Quit drains it without allowing
// a queued second change. All hardware functions are injected. — GPT-6.1 Sol
import CoreAudio
import Foundation

@main enum SystemOutputVolumeDrainTests {
    @MainActor static func main() async throws {
        final class Hardware {
            let device = SystemOutputVolume.Device(id: 10, uid: "fixture", name: "Fixture")
            var level: Float = 0.7
            var writes: [Float] = []
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            func control() -> SystemOutputVolume {
                .init(hardware: .init(current: { self.device }, controls: { _ in
                    [.init(selector: kAudioDevicePropertyVolumeScalar, element: 0, value: self.level)]
                }, muted: { _ in false }, write: { _, _, value in
                    self.writes.append(value); self.entered.signal(); self.release.wait(); self.level = value
                }))
            }
        }
        func received(_ semaphore: DispatchSemaphore) async {
            await withCheckedContinuation { continuation in DispatchQueue.global().async { semaphore.wait(); continuation.resume() } }
        }
        let f = Hardware(), owner = SystemOutputVolumeCommands(control: f.control())
        let first = Task { try await owner.set(30, on: f.device) }
        await received(f.entered)
        let queued = Task { try await owner.set(70, on: f.device) }
        owner.stopAccepting()
        var finished = false
        let quittingStarted = DispatchSemaphore(value: 0)
        let quit = Task { quittingStarted.signal(); await owner.finish(); finished = true }
        await received(quittingStarted)
        precondition(!finished, "Quit must not finish while an owned write is blocked")
        f.release.signal()
        let actual = try await first.value
        await quit.value
        precondition(finished && actual.percent == 30 && f.writes.count == 1)
        do { _ = try await queued.value; preconditionFailure("Queued work must refuse on Quit") }
        catch let error as SystemOutputVolume.OperationFailure { precondition(error.beforeDispatch) }
        do { _ = try await owner.set(50, on: f.device); preconditionFailure("Closed writer must refuse") }
        catch let error as SystemOutputVolume.OperationFailure { precondition(error.beforeDispatch) }
        // Visible finding 6: the shared writer carries the spoken first-write claim into its
        // detached work. It runs off the main actor, after the main-actor beforeWrite, and a
        // refusal there writes nothing. — Claude Opus 5.5
        final class Claims: @unchecked Sendable {
            private let lock = NSLock(); private var values: [Bool] = []; var refuse = false
            func record() throws { lock.lock(); values.append(Thread.isMainThread); let refused = refuse; lock.unlock()
                if refused { throw CancellationError() } }
            var onMain: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let g = Hardware(), gated = SystemOutputVolumeCommands(control: g.control()), claims = Claims()
        var order: [String] = []
        g.release.signal()   // This writer's single write never blocks.
        let wrote = try await gated.set(30, on: g.device, beforeWrite: { order.append("beforeWrite") },
                                        beforeFirstWrite: { try claims.record() })
        precondition(wrote.wrote && order == ["beforeWrite"] && claims.onMain == [false] && g.writes == [0.3],
                      "The claim runs once, in the detached writer, before the real write")
        let same = try await gated.set(30, on: g.device, beforeFirstWrite: { try claims.record() })
        precondition(!same.wrote && claims.onMain.count == 1, "A readback-only set never claims")
        claims.refuse = true
        do { _ = try await gated.set(60, on: g.device, beforeFirstWrite: { try claims.record() }); preconditionFailure("Refused claim must not write") }
        catch let error as SystemOutputVolume.OperationFailure {
            precondition(error.beforeDispatch && g.writes == [0.3] && claims.onMain.count == 2, "A refused claim writes nothing")
        }
        print("Passed actual shared output writer drain/in-flight/queued-refusal checks; no hardware writes")
    }
}
