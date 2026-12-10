# Agent control

A paired Agent Bridge client can discover and operate H Chat on the destination Mac. The signed H Chat process runs native actions in its own desktop session and applies changes to the settings its windows already use. Codex chat management has its own Agent Bridge adapter and works independently of H Chat.

## Discovery

Read the installed bundle's integer `HChatAgentControlProtocol` before invoking its executable. Version 1 accepts the single flag `--agent-control-v1` and reads one UTF-8 JSON object from standard input. The caller supplies a UUID, a Unix expiry time within the next 120 seconds, an operation name, and an arguments object.

For example, this local command asks the running desktop for its current catalogue.

```sh
python3 -c 'import json,time,uuid; print(json.dumps(dict(version=1,id=str(uuid.uuid4()),expiresAt=time.time()+10,operation="capabilities",arguments={})))' |
  /Applications/HelloChat.app/Contents/MacOS/HelloChat --agent-control-v1
```

The result contains the installed app version and the argument schema, kind and current availability for every registered operation. Conditional operations include a reason and check native state again when they run. Operation names, fields, enums and ranges come from that destination. The executable returns one JSON receipt with the same request ID. The request limit is 64 KiB and the receipt limit is 512 KiB.

## Spoken command inventory

The read operation `commands.list` uses the running app’s loaded command owners. Use the same arguments through Agent Bridge or MCP `hchat_read`. It never runs a command, reloads a file or scans for apps or devices. The authenticated destination user has access to private configuration, including through a paired remote connection.

- Schema 1 defaults to `profile: "local-private"` and `view: "json"`. It returns ordered command rows, not another copy of the operation catalogue. `operationRefs` links related native operations. Read their own schemas and effects. For example, volume writes require absolute values and music uses a toggle. A microphone shortcut cannot stand in for a spoken directional command.
- Each built-in member keeps its slot ID and its Home `groupID`. Aliases belong to one row. Independent controls apply to the next eligible notification context, not the ambient listener. Legacy slots stay inactive. Device IDs refer to saved pairings only. App alias rows are positional. The list of resolvable apps is dynamic. Custom IDs contain the byte length and existing per-name control plus its zero-based occurrence among equal names. Renaming a custom command or reordering equal names can change its ID.
- `configuredEnabled` identifies the saved command choice. `recognition` and phrase issues describe compiled coverage in that scope. `actionAvailability` is conditional unless explicitly unavailable. The list cannot tell which app, call or device will be ready later. Configured and effective spellings are separate. Derived plurals are never saved rows. `grammar` describes the owning parser and `repeats` describes its count setting. An absent repeat descriptor means no spoken count.
- `view: "voice"` is private only. Each text line is one JSON record. Each group in `say` begins with a phrase and continues with effective spellings and plurals. Optional connectors and spoken destination names are factored separately. Read them as data. A match never establishes who spoke, a successful effect or permission to repeat an action.
- An End spelling listed in `conditionalSpellings` (Voice `conditional`) requires a complete final utterance, an identified eligible active call and no competing owner. It is separate from ordinary spellings. Notification rows describe the next announcement or reply attempt. An already open attempt keeps its own frozen forms.
- `profile: "shareable"` returns JSON with deterministic positional placeholders instead of personal names, phrases, target IDs and private revisions. Placeholders carry no identity guarantee after edits. Neither profile exposes executable fields, arguments, device UIDs or chat history. Human-edited command words themselves are private and may contain sensitive text.
- `observedAt` is Unix time. `running` identifies the responding version and build. `installed` is null if the same installation cannot be corroborated. `commandRevision` covers the full logical inventory for this profile before paging. Private JSON and Voice use the same revision. The separate private `settingsRevision` matches `settings.read`. The runtime-local `loadedGeneration` changes on changed custom definitions or load state, including changes to hidden action fields. A file edited without reload does not change the active registry. `diskSyncStatus` is unknown.
- `configComplete` concerns load coverage. A failed custom load clears the loaded scripts and leaves built-ins available with a safe error code. Page size is independent of load health. Follow `nextCursor` in `cursor` with the same profile and view until null. A changed inventory invalidates the cursor. An oversized single row is marked in `omittedFields` with its position and skipped, so later rows stay accessible. Check every page for omissions. `variantsExpanded` is false because the response does not enumerate every possible phrase and argument combination.

## MCP server

The installed executable is also a local [Model Context Protocol](https://modelcontextprotocol.io) server. It speaks newline-delimited JSON-RPC on standard input and output when started with the single flag `--mcp`. Every tool call becomes one version 1 request in the same private mailbox, so H Chat applies the same catalogue, validation, expiry, settings revisions, one-action-at-a-time rule and receipts as above. The server keeps no H Chat state and never opens H Chat, a window, listening or a call. If H Chat isn't open, tools report `unavailable`.

### Setup

Add a local stdio server whose command is the app's executable and whose only argument is `--mcp`. With a normal installation:

```sh
claude mcp add hchat -- /Applications/HelloChat.app/Contents/MacOS/HelloChat --mcp
codex mcp add hchat -- /Applications/HelloChat.app/Contents/MacOS/HelloChat --mcp
```

For a client configured with JSON:

```json
{ "mcpServers": { "hchat": { "command": "/Applications/HelloChat.app/Contents/MacOS/HelloChat", "args": ["--mcp"] } } }
```

Use the path where H Chat is actually installed. The client must run as the same macOS user on the same Mac as the open H Chat app. The server needs no account, key or network access.

### Protocol versions

The server is dual-era. A client using MCP 2026-07-28 sends its version and capabilities in each request's `_meta` and may call `server/discover`. Unsupported versions receive error `-32022` with the supported list. A client using 2025-11-25, 2025-06-18 or 2025-03-26 opens with `initialize`; the server answers with the requested revision, or with 2025-11-25 for an unknown one. Both eras get the same tools, resource and instructions. 2025-03-26 clients receive text tool results only; later revisions also receive `structuredContent`. Batches, unsupported methods, malformed or oversized (over 256 KiB) messages and invalid IDs are JSON-RPC errors.

### Tools

| Tool | Effect |
| --- | --- |
| `hchat_capabilities` | Reads the live catalogue: each operation's kind, argument schema and availability. `notificationReply.*` relay operations and session operations are hidden. |
| `hchat_read` | Runs one `read` operation: `{"operation": "status", "arguments": {}}`. Refuses actions and settings. |
| `hchat_run` | Runs one `action` or `settings` operation in the same shape. Refuses reads and relay or session operations. |
| `hchat_result` | Looks up the receipt for an earlier `request.id`: `final`, `claimed`, `waiting`, `expired` or `missing`. It only reads the mailbox and never sends, repeats or retries a request. |
| `hchat_guide` | Returns the full agent guide. |

Each `hchat_read` and `hchat_run` call checks the operation's kind against the live catalogue, then sends one envelope with a fresh UUID. Reads expire 15 seconds after submission; actions and settings expire after 30 seconds. The result contains `request` (`id`, `operation`, `expiresAt`), H Chat's unchanged `receipt` and short `next` advice. A tool result is marked `isError` for `invalid`, `conflict`, `unavailable` and `unknown` receipts. Because the server never resubmits, an `accepted` or `unknown` result should be checked with `hchat_result` or a status read, not by calling the tool again. If a client cancels a call, the server withholds its reply; H Chat may already have claimed the request and keeps its own receipt.

### Startup guidance

[Resources/AgentGuide.md](../Resources/AgentGuide.md) is the one editable original. The build copies it unchanged into the app bundle. Its marked section is sent as `instructions` in the `initialize` result (legacy clients) and the `server/discover` result (2026-07-28 clients). The whole file is also published as the `hchat://guide/agents` resource (`text/markdown`, audience `assistant`) and returned by the `hchat_guide` tool. The build separately copies the public repository's canonical `AGENTS.md`, unchanged, to `ProjectAGENTS.md` in the bundle. Its full text is appended to startup/discovery instructions and exposed as `hchat://project/AGENTS.md`; relative references refer to the public source repository. Private global instructions, preference profiles and machine-local files are never read for either resource. If a bundled file is missing, its absence is explicit: the control guide has short fallback instructions, and the project resource is not advertised.

What a compliant client receives is fixed: the instructions string in the handshake or discovery result, the resource in `resources/list`, and the tool descriptions in `tools/list`. Whether the model actually reads them is up to the client. The MCP specification describes instructions as guidance a client may add to the model's context, and leaves resources to the host application to include or not. Many clients inject the instructions, but not all, and few load resources automatically. The tool descriptions therefore repeat the essentials: call `hchat_capabilities` first, and use `hchat_result` instead of retrying. The full guide is one tool call away for any model.

## Actions and settings

- `voice.identity` returns an exact call token when the active native call can be identified. The audio, End and current-call Ultrafast operations require that token. Explicit microphone and speaker actions send the configured shortcut once. Their receipts report submission, with audio state unverified.
- A client can withdraw its pending `shortcut.start` with `voice.cancelStart`. Give the cancellation its own request UUID and supply the original Start UUID in `arguments.startRequestId`. H Chat confirms withdrawal only while that opening is still preparing. Once native shortcut dispatch begins or H Chat finds an existing call, cancellation is unavailable. After Start finishes, read `voice.identity` to select a specific call for an explicit End.
- `settings.read` returns current settings and a revision. Include that revision with each settings edit. If the desktop or another client edits the settings first, read the new snapshot before making a new request.
- The former `settings.inputNoiseReductionEnabled` operation is unavailable while the feature flag is off. The retained Voice isolation implementation has no Home or Settings control and cannot be enabled through Agent Control until explicitly made available. Legacy saved values remain intact but are ignored. The existing read fields report the disabled state; microphone selection and the native macOS Mic Mode are unchanged.
- Its `microphonePriority` value reports the same enabled flag and ordered device list as the Command microphone editor, and participates in that revision. An explicit `settings.microphone` selection turns priority order off and selects the requested single input; the saved order is retained. Neither operation changes the Mac's system input or speakers.
- `input.selectConfigured` runs the same directional Mac-input selection as the spoken Switch input command. Its default destination follows the Command microphone. `settings.switchInputUseCommandMicrophone` and `settings.inputMicrophone` configure this independently; settings edits do not select a system device. The snapshot includes `switchInputMicrophone`, `switchInputPriority`, `switchInputNamedMicrophones` and `switchInputNamedIssue` in its revision. Without arguments, `input.selectConfigured` remains the phrase-alone destination. With `microphone` set to a named entry's `id`, it runs the same selection as “Switch input to <name>”. A disconnected explicit choice with no connected fallback refuses instead of guessing a headset. The action changes only the default input, never speaker output or a call-specific device override.
- Named microphones are Switch input's device phrase pairings. Each `switchInputNamedMicrophones` entry has `id`, `names`, `uid` (`""` follows the command microphone; absent means not chosen yet), `deviceName`, `fallbacks` (ordered `{uid, name}` rows) and `complete`. `settings.namedMicrophones` replaces the list with `microphones`. Each entry takes `names`, optional `id`, `uid` and `fallbacks`, the last as an ordered list of UIDs. A UID must be listed by `devices`, or already be saved for that entry, so a disconnected choice can be kept but not invented. Omitted `fallbacks` keep the entry's saved list; `[]` clears it. A fallback may not repeat the chosen microphone. Names that would make different destinations ambiguous are a `conflict` with the editor's message. Selection tries the chosen microphone, then each fallback in order, by exact UID. Editing never selects a device.
- `settings.commandTimingEnabled` edits Home’s default-on Sentence timing choice with `value` and the current `revision`. `settings.commandTiming` takes a known `command` ID and `mode` (`inherited`, `timed`, `literal`) with that revision. Use the private inventory row’s `sentenceTimingKey` to select its command; `settings.read` reports the same keys and saved modes. Shareable rows omit the key. Command inventory JSON and compact Voice text expose `sentenceTiming` and `sentenceTimingEnabled`; these describe configured behavior outside actual video playback, not a claim that a command ran.
- `video.playback` performs one bounded browser-video state read through the existing Bridge. A confirmed result carries a Boolean `playing`; an unknown result carries null. It never controls a player or uses Bridge connection health as playback evidence. Speech uses the same native read with its original candidate and deadline; a reply alone cannot dispatch a command.
- `settings.commandPlurals` changes a command's default-on Plurals choice with `command`, `enabled` and the current `revision`; the snapshot's `plurals` map reports it. Wake and End have no plural choice. Plurals are derived during recognition and are never written into phrase or spelling lists.
- Its `commands` map reports each Home command’s enabled state. `settings.commandEnabled` changes that same saved choice with `command`, `enabled` and the current `revision`. This controls H Chat’s phrase detection and Home list; explicit menu, button, Shortcuts and agent actions remain available.
- `settings.bringHomeForward` edits the same default-on Appearance toggle as the desktop. Its `value` is a Boolean; include the current settings revision. Spoken command detection raises Home without changing the foreground app. Manual control operations do not trigger that automatic raise.
- Phrase rows use `main`, `new`, or a row UUID returned by the snapshot. A spelling import takes the text of the list. The receiving Mac validates the entries through the same code as the app's editor. The catalogue's restore operations reinstate the stock main phrase, built-in app and phrase spellings, speaker prefixes, and each prefix's built-in spellings.
- `listening.set` changes local recognition. Turning it off preserves an existing Voice call. `music.toggle` sends the same play/pause media key for either spoken music direction. Use `devices` and `desktop.apps` to choose known inputs, outputs, displays or app bundle IDs.
- Transcript contents require an explicit read. Use `archive.days` with an empty initial `before` cursor, select a day with `archive.list` using an empty initial `after` cursor, then supply the day and document UUID to `archive.read`. Offsets and limits are byte counts. Decode the returned base64 chunks before interpreting the assembled UTF-8 JSON document. A current document can change as recognition proceeds.
- `diagnostics` includes passive `microphoneMeterTiming` summaries: the RMS callback window, reading-to-publication and native bar display-pass delays, separated for visible foreground/background bars. Initial, hidden and offscreen presentation does not count; late or newly revealed observations are separate. These are application callback/display-pass clocks, not physical microphone or screen latency. Empty summaries report null timings. Reading them adds no capture, timer, UI publication or log stream.
- Updater actions go through Sparkle. A restart request applies to an update that is already waiting to install. Normal Quit uses H Chat's usual call-preserving shutdown.
- The `paired.*` operations retain the separate paired Voice protocol and its existing arbitration checks. An explicit manual End uses the specific session selected by the caller.

## Local development updates

These operations are for an already-authorized, single-owner local installation. They do not replace the installer or Sparkle. Read the live catalogue for availability and schemas.

1. Copy and verify the signed candidate into the installer's same-volume temporary staging directory. Give `update.prepareLocal` its exact `stagedAppPath` and a stable transaction UUID. Prepare the staged app that will be **renamed** into place: copying another app after warming changes the worker's pinned file identity. The candidate must have a newer build, the same signing identity, the worker protocol and the currently selected neural model. Apple Speech is not warmed and its selection is never changed.
2. Preparation returns `accepted` while ordinary listening and commands continue. `update.localStatus` reports its phase, model, candidate version/build, transaction and whether the current command/capture boundary permits handoff. `update.waitLocal` awaits preparation without occupying the action lane; normal request expiry still applies. The CLI can return an intermediate claimed `accepted` with no result after three seconds. Retrieve the final receipt for that same request with the read-only MCP `hchat_result`; an event-driven client can observe mailbox changes until the original expiry. Never start another preparation merely to obtain a completion receipt. There is no idle app poll or automatic retry.
3. After readiness, take **fresh** settings, routes, input, foreground, window, FIFO and own-operation baselines. Call `update.armLocal` for that transaction. Arming reserves the verified worker; it does not stop capture or grant it frames. The returned `canHandoff` is a momentary advisory value, so a new input buffer may change it without invalidating an armed reservation.
4. Use the normal guarded `app.quit`, adding `localUpdateTransaction`. Until that original request expires, H Chat observes its existing fully committed-frame events and rechecks quiet speech, unfinished viable device phrases, capture backlog, Reply, startup capture and owned operations. It atomically stops capture only when the last fully handled frame is still the newest captured frame, and commits Quit in that same callback. A racing frame leaves the request waiting for another real commit; stop, cancellation, model/ownership changes or expiry refuse without capture cleanup. This is one request-scoped expiry bound, with no fixed settling wait, retry or idle observer. An external Voice call or recording is not itself a blocker. Verify actual process exit before the normal filesystem swap and relaunch. Ordinary Quit without the transaction cancels preparation; it does not request End in Codex.
5. The new GUI authenticates and adopts the prepared model, retaining the one normal microphone capture and all command/receipt handling. The worker has no microphone or Apple Events entitlements. A missing/expired/incompatible receipt falls back to the user's selected normal backend; foreign recovery files are preserved. Turning listening off, changing model, or restarting capture cancels an unfinished preparation. No permanently duplicated model or microphone is added.
6. On failure or rollback call `update.cancelLocal` with the exact transaction through the surviving/restored app, and require confirmed retirement before deleting its staged source. The maintained staging boundary's `retire_preparation` callback makes this ordering part of failure and interrupted-run cleanup. Never cancel an already adopted worker after a successful installation.

The warm lane removes model preparation from the stopped-listener interval; it does **not** promise zero interruption between old capture stopping and new capture starting. Measure that interval in the actual installed update. Sparkle keeps its standard mechanism because its public API does not supply the extracted candidate path used here.

Resource reporting includes an adopted worker in the existing visible-only CPU/memory sample. `diagnostics` retains GUI-only `processMB` and adds `speechWorkerPID`/`speechWorkerMB`; `neuralMB` includes both owners. Closing the resource view does not cancel the recognition connection. No hidden resource timer or second capture is added.

## Receipts

| State | Meaning |
| --- | --- |
| `confirmed` | H Chat read an authoritative value or the underlying handler confirmed the requested effect. |
| `sent` | The native action was submitted. |
| `accepted` | The receiver claimed a longer operation, or the native owner accepted asynchronous work. The receipt message or corresponding status operation identifies how to check progress. |
| `conflict` | The request ID, settings revision or call identity conflicts with the current state. |
| `invalid` | The request failed schema or time validation. |
| `unavailable` | The receiver or requested capability is unavailable on that Mac. |
| `unknown` | The final effect could not be established. |

Keep the original request, including its expiry, when checking a timeout or a claimed operation. An exact replay can recover the final receipt. Reusing its UUID with different arguments is a conflict. The receiver records its claim before performing an action. After a crash, an unresolved claim stays unknown. An automatic retry with a fresh ID could toggle an already-changed control a second time.

Requests and receipts use a private per-user mailbox separate from paired Voice. Mailbox cleanup removes records older than five minutes on subsequent mailbox activity. Local macOS permissions and the receiver's interactive desktop still govern native actions.

## Offline verification

Run `scripts/test.sh` for injected action, mailbox, archive and MCP tests. The MCP suite uses a fake transport, a temporary mailbox with a fixture handler, and its own stdio loop in a child process with a private home; it never reaches an installed or running H Chat. Run `scripts/test-control-integration.sh` to build and exercise the real operation catalogue and settings code in a disposable preferences home. Set `HELLOCHAT_BUILD_DIR` to a task-owned build directory for either script.


### Custom output actions

`settings.speakerDestinations` accepts an optional `command` on each saved destination. It contains an absolute `executable`, a literal `arguments` array, and optional absolute `workingDirectory`, `expectedState`, `thenSelectOutput`, `enabled`, and `provider`. Missing `command` keeps ordinary output switching. Settings edits never execute a command. Setting `enabled: false` retains the command details and uses ordinary output selection; omit it or set it true to enable the saved action.

The command replaces native default-output selection. H Chat launches the saved executable directly, without a shell or spoken arguments. A nonzero exit, missing executable, timeout, malformed required JSON, or wrong state never falls through to ordinary routing. With `expectedState`, success requires exit zero and JSON `{"ok":true,"state":"<exact saved state>"}`. Without it, a successful process exit is reported as sent; audio routing is not claimed as verified. A command is bounded to 30 seconds and 64 KiB of standard output.

On a nonzero exit, JSON with `ok: false` and a `message` can explain a permission refusal or another failure. H Chat shows at most 240 characters as plain text and keeps the outcome unconfirmed; it does not retry or select a device afterward.

Set `thenSelectOutput: true` only when the command is preparation or cleanup for a normal route selection. H Chat selects the saved output after a successful command; failure stops the sequence. Relay Start should leave this off when the relay deliberately keeps the system output unchanged.

`provider` explicitly binds a relay Start command to a known relay, currently only `scarlettRelayV1` (Scarlett to Headset Relay). H Chat never infers a provider from an executable name or arguments. A supplied `provider` must be that known string, even on a disabled command; an unknown value, `null` or another type is refused and the saved settings stay unchanged. While a provider is bound and enabled, switching to any other saved output first runs the same executable with the fixed argument `status`. If the relay is running and idle, H Chat runs `stop` once. It also runs that one `stop` when a failed start left the relay idle: `ok: true`, `state: "error"` or `"permission_required"`, and `running`, `busy` and `ownsMonitorMute` all `false`. It proceeds only after a complete stopped answer: exit zero with `ok: true`, `state: "stopped"`, `running: false`, `busy: false` and `ownsMonitorMute: false`. A busy, restoring, unknown, timed-out or incomplete answer, or an error that still owns the monitor mute, stops the switch without retrying or selecting a device. If an earlier relay was already stopped, the result still names it. The relay's reduced answer when its app isn't open has no `busy` or `ownsMonitorMute`, so it is refused rather than treated as stopped. This also covers switching to an output that is already the Mac's default. Selecting the bound destination again keeps its relay. A destination whose command is the same relay with exactly the fixed `stop` argument and the same `provider` is satisfied by that strict check, so H Chat never sends it a second Stop; an untyped Stop command still runs as saved. Destinations without a command and arbitrary commands without a provider are never probed. If a saved, enabled command names a provider this build doesn't support (for example one saved by a newer build), the list is kept and stays editable, but spoken speaker commands are off and `output.switch` refuses before any relay call or route until that row is corrected or turned off. The request must still be live immediately before each step (status, Stop, the destination's command and the output selection): End, stopping listening or turning the command off stops every later step. If that happens after a Stop, the result says the relay stopped and audio wasn't switched. Queued requests share a result only when their output, command and relay bindings, including working folder, all match.

Speech and `output.switch` use these same configured actions and exclude overlapping output transactions. Spoken destination names identify a saved output; they never form executable text. Queued speech retains the command definition from admission, and equivalent in-flight requests share one result. Saved aliases for one output must use the same action.
