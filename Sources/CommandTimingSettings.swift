// Ethan's 9 December sentence-timing policy: short gaps before and after commands outside
// actual video playback, with one override in each command's gear. This never restores the
// rejected sentence/opener classifier or extends a dispatch deadline. — GPT-6.1 Sol
import Foundation

struct CommandTimingSettings: Equatable {
    enum Mode: String, CaseIterable { case inherited, literal, timed }
    static let preferenceKey = "commandTimingModes"
    static let enabledPreferenceKey = "commandTimingEnabled"
    static let defaultEnabled = true
    private(set) var overrides: [String: String]
    let loadValid: Bool

    init(defaults: UserDefaults) {
        // Keep unrecognized saved entries verbatim when another command is edited.
        let raw = defaults.object(forKey: Self.preferenceKey)
        let decoded = raw as? [String: String]
        overrides = decoded ?? [:]
        loadValid = raw == nil || decoded != nil
    }
    init(overrides: [String: String] = [:]) { self.overrides = overrides; loadValid = true }
    func mode(for command: String) -> Mode {
        overrides[command].flatMap(Mode.init(rawValue:)) ?? .inherited
    }
    func usesTiming(_ command: String, enabled: Bool = Self.defaultEnabled, videoPlaying: Bool = false) -> Bool {
        guard !videoPlaying else { return false }
        let mode = mode(for: command)
        return mode == .inherited ? enabled : mode == .timed
    }
    @discardableResult mutating func set(_ mode: Mode, for command: String) -> Bool {
        guard loadValid, !command.isEmpty else { return false }
        if mode == .inherited { overrides[command] = nil }
        else { overrides[command] = mode.rawValue }
        return true
    }
    @discardableResult func save(to defaults: UserDefaults) -> Bool {
        guard loadValid else { return false }
        if overrides.isEmpty { defaults.removeObject(forKey: Self.preferenceKey) }
        else { defaults.set(overrides, forKey: Self.preferenceKey) }
        return true
    }
}
