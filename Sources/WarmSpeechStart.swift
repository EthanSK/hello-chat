// The next normal listening start can consume exactly one verified update
// receipt. Missing receipt is the ordinary fast path: no helper, signing walk,
// model duplication or new microphone. Recorded checks never call this path.
// — Codex
import Foundation

enum WarmSpeechStart {
    struct Adopted {
        let backend: WarmSpeechBackend
        let channel: WarmSpeechRPC
    }
    static let store = WarmSpeechTicketStore(directory: AppPaths.support.appendingPathComponent("SpeechUpdate.noindex", isDirectory: true))

    static func take(model: SpeechModel, directory: URL?, diagnostics: Diagnostics?) async throws -> Adopted? {
        guard store.hasTicket else { return nil }
        let stored: WarmSpeechTicketStore.Stored
        do { stored = try store.read() }
        catch {
            // Preserve malformed/foreign recovery state. It must not prevent
            // the user's selected normal backend from starting cold.
            diagnostics?.failure("speech.update.ticket_refused", error)
            return nil
        }
        let ticket = stored.ticket
        var attachment: WarmSpeechAttachment?
        do {
            try Task.checkCancellation()
            guard model != .appleLocal, let directory, let catalog = SpeechModelStore.live?.catalog,
                  let resources = Bundle.main.resourceURL else { throw WarmSpeechService.Failure.invalidRequest }
            let selection = try WarmSpeechBundle.selection(model: model.rawValue, catalog: catalog)
            let helper = resources.deletingLastPathComponent().appendingPathComponent("Helpers/" + WarmSpeechProtocol.executableName)
            let adopted = try await WarmSpeechAttachment.attach(ticket: ticket, selection: selection,
                applicationCodeHash: WarmSpeechPeer.ownCodeHash(), workerExecutable: helper)
            attachment = adopted
            try Task.checkCancellation()
            // A later microphone restart must not repeat the expensive compute
            // placement inspection just because its model was warmed elsewhere.
            // Reuse only the authenticated same-code/model/policy worker's real
            // placement scalar; this retains no second neural model. — Codex
            try await NeuralSpeech.rememberQualifiedPlan(directory: directory, model: model, share: adopted.share)
            try store.remove(stored)
            let channel = WarmSpeechRPC(attachment: adopted)
            diagnostics?.record("speech.update.adopted", numbers: ["worker_pid": Double(adopted.worker.pid)],
                info: ["model": model.rawValue, "transaction": ticket.transaction.uuidString])
            return Adopted(backend: WarmSpeechBackend(channel: channel, share: adopted.share), channel: channel)
        } catch {
            diagnostics?.failure("speech.update.attach_failed", error)
            attachment?.disconnect()
            let retirement = await WarmSpeechAttachment.retire(ticket: ticket)
            if [.exited, .previousBoot, .missing].contains(retirement) {
                do { try store.remove(stored) }
                catch { diagnostics?.failure("speech.update.ticket_cleanup_refused", error) }
            }
            diagnostics?.record("speech.update.fallback", info: ["retirement": retirement.rawValue])
            if Task.isCancelled { throw CancellationError() }
            return nil
        }
    }
}
