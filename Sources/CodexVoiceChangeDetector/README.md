# Codex Voice Change Detector

Read-only Swift library for macOS 15 or later. Build or run `swift test` in this directory.
The package has no external dependencies. The repository's [license](../../LICENSE) and
[licensing scope](../../LICENSING.md) apply. Keep both with a distributed package.

- Create one `VoiceChangeEvents` per client on the main actor. Supply a function that returns
  the launch date of the uniquely verified Codex process or nil. It runs off the main thread.
  Call `start()`, read the current controls, then await `bind` with the process ID and
  relevant Accessibility elements. Serialize reads and bindings. Call `stop()` when done.
- A notification requests a new read. It never authorizes audio, a shortcut or a command.
  Keep a bounded native fallback for missing notifications. Treat an incomplete read as unknown.
- Feed `VoiceCallTracker` one `VoiceCallRead` at a time. Publish observations in order and
  repeat a read immediately when requested. Only use `VoiceComposer.isLive` with enabled,
  visible buttons from the same verified composer as the editor. Pass `identityEligible: false`
  for presence-only evidence.
- Optional `VoiceTimeline` queries read local session boundaries since process launch.
  The private schema can change or disappear. A nil result differs from an empty set.
  Temporary calls need no saved row. A saved start alone never proves a live call.

The host owns process verification, control discovery, audio policy and all actions.
