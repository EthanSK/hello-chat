// Compose the saved speaker-provider owner with the shared native volume reader/writer.
// Speech and Agent Control must resolve the same active playback destination. — GPT-6.1 Sol
import Foundation

enum CurrentOutputVolume {
    static func control() -> SystemOutputVolume {
        .init(hardware: PlaybackOutputVolume.hardware(providers: {
            Set(SpeakerOutputSettings.load().modeEndpoints.map { $0.provider.bundleID })
        }))
    }
}
