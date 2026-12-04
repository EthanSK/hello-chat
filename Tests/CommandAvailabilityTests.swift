// Catalogue and persisted choices only; no microphone, app input or audio routes. — GPT-6.1 Sol
import Foundation

@main enum CommandAvailabilityTests {
    static func main() {
        let commands = HomeCommand.all
        precondition(commands.count == 28) // Personal window scripts have no built-in Home row.
        precondition(Set(commands.map(\.id)).count == commands.count)
        precondition(Set(commands.flatMap(\.slots)) == Set(PhraseSlot.allCases.filter { !$0.isRetiredWindowPreset }), "Every active phrase slot inherits a command switch")
        precondition(HomeCommand.containing(.codexWidthHalfPhrase) == nil && HomeCommand.containing(.codexWidePhrase) == nil)
        precondition(!CommandAvailability().isEnabled(.codexWidthHalfPhrase) && !CommandAvailability().isEnabled(.codexWidePhrase))
        // Ethan moved his frequently used audio/app commands first and Dot last.
        // The remaining commands retain their previous relative order.
        precondition(commands.prefix(3).map(\.id) == ["speakerOutput", PhraseSlot.switchInputPhrase.rawValue, PhraseSlot.switchAppPhrase.rawValue])
        precondition(commands.dropFirst(3).prefix(3).flatMap(\.slots) == [.wakePhrase, .sleepPhrase, .showVoicePhrase])
        precondition(commands.suffix(2).map(\.id) == [PhraseSlot.callDotPhrase.rawValue, PhraseSlot.hangUpDotPhrase.rawValue])
        precondition(HomeCommand.containing(.openAppPhrase) == HomeCommand.containing(.switchAppPhrase))
        precondition(HomeCommand.containing(.rewindFivePhrase) == HomeCommand.containing(.rewindVideoPhrase))
        precondition(HomeCommand.containing(.rewindTenPhrase) == HomeCommand.containing(.rewindVideoPhrase))
        precondition(HomeCommand.containing(.zoomInPhrase) != HomeCommand.containing(.zoomOutPhrase))
        precondition(HomeCommand.containing(.showChatPhrase) != HomeCommand.containing(.showVoicePhrase))
        precondition(HomeCommand.containing(.pauseMusicPhrase) != HomeCommand.containing(.playMusicPhrase))
        for slot in PhraseSlot.allCases { precondition(HomeCommand.forAction(slot.rawValue) == HomeCommand.containing(slot)) }
        for action in VoiceAudioAction.allCases { precondition(HomeCommand.forAction(action.rawValue) == HomeCommand.containing(action.slots[0])) }
        precondition(HomeCommand.forAction("app") == HomeCommand.containing(.openAppPhrase))
        precondition(HomeCommand.forAction("speakerOutput") == .speakerOutput)
        let suite = "HChatAvailabilityTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var saved = CommandAvailability.load(from: defaults)
        precondition(commands.allSatisfy(saved.isEnabled), "An existing or future command is on without a disabled identity")
        let future = HomeCommand(id: "futureCommand", slots: [])
        precondition(saved.isEnabled(future))
        for command in commands {
            saved.setEnabled(false, for: command); saved.save(to: defaults)
            precondition(!CommandAvailability.load(from: defaults).isEnabled(command))
            for slot in command.slots { precondition(!saved.isEnabled(slot)) }
        }
        precondition(saved.isEnabled(future))
        saved.setEnabled(false, for: future)
        saved.save(to: defaults)
        for command in commands { saved.setEnabled(true, for: command) }
        saved.save(to: defaults)
        precondition(CommandAvailability.load(from: defaults).disabledIDs == [future.id], "Keep unknown identities across app-version changes")
        saved.setEnabled(true, for: future); saved.save(to: defaults)
        precondition(defaults.object(forKey: CommandAvailability.preferenceKey) == nil)
        precondition(commands.allSatisfy(CommandAvailability.load(from: defaults).isEnabled))
        print("Command availability: \(commands.count) groups, all phrase slots, directional choices and persistence passed")
    }
}
