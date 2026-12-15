// A transient observation for one music command. Never persist track identifiers.
import Foundation

struct MusicPlayback: Sendable {
    let pid: Int32
    let launch: UInt64
    let playing: Bool
    let track: String?
}

extension MusicPlayback {
    enum Next: String {
        case advanced, paused, unchanged, unverified
        var detail: String {
            switch self {
            case .advanced: return "Spotify is playing a different track."
            case .paused: return "Spotify changed tracks and is paused."
            case .unchanged: return "Sent Next Track. Spotify still shows the same track."
            case .unverified: return "Sent Next Track. Couldn’t check the new track."
            }
        }
    }

    // Loading the next track can briefly report a pause. Read back only. Never
    // skip twice or restart a song the user may just have paused. — GPT-6.3 Astra
    @MainActor func verifyNext(read: @MainActor (Bool) async -> MusicPlayback?,
                               delays: [Int] = [120, 280, 500, 750, 850]) async -> Next {
        var result = Next.unverified
        let deadline = ContinuousClock.now + .seconds(3)
        for delay in delays {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return .unverified }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            guard let after = await read(true) else { result = .unverified; continue }
            guard !Task.isCancelled, pid == after.pid, launch == after.launch,
                  let prior = track, let current = after.track else { return .unverified }
            if current == prior { result = .unchanged; continue }
            if after.playing { return .advanced }
            result = .paused
        }
        return result
    }
}
