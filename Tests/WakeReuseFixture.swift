// Adapter for WakeReuseDispatchTests: passes the coordinator's own opening through the
// production prepareReuse signature, and checks it is the same context the test armed.
// (The private red run swaps this file for a base-signature shim.) — Claude Opus 5.5
import Foundation

@MainActor enum WakeReuseFixture {
    static func transportPrepare(_ context: VoiceStartContext,
                                 _ body: @escaping (Int32, VoiceStartContext) async throws -> VoiceChatReuseTarget?)
        -> ((Int32, VoiceStartContext) async throws -> VoiceChatReuseTarget?) {
        { pid, opening in
            precondition(opening === context, "NativeVoice must pass the same opening it is starting")
            return try await body(pid, opening)
        }
    }
}
