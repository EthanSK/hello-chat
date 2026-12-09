# H Chat local replacement callbacks

Read the shared [temporary-staging policy](/Users/ethansarif-kattan/.codex/skills/development-workflow/references/macos-app-artifacts.md#temporary-staging-for-installed-apps) and [local-first installation](/Users/ethansarif-kattan/.codex/skills/development-workflow/references/local-installation.md). They own cross-app policy. This file owns only H Chat's integration points.

Import `scripts/install-staging.py` through Python's `importlib.util.spec_from_file_location`. Call `install_transaction` from the existing sole guarded installation owner, holding the current shared speech FIFO and legacy speaker lock through completion. It is a library with no standalone install command. Use the exact reviewed module hash in a prepared transaction.

The required callbacks are the existing installer operations:

- `copy_app(candidate, staged)` copies and verifies the exact artifact source/build, Developer ID identity/entitlements, resources and pinned bundled model before Quit. The incoming destination is supplied by the boundary; never override it with an Applications path.
- `prepare_replacement()` performs fresh own-operation/Reply/speech-check/current-catalogue, exact installed process/source, native window/input/foreground, saved microphone/route/preferences and parent FIFO checks. It sends normal appQuit once, verifies detach/flush exit, and repeats the final before-swap checks. An uncertain Quit is not replayed.
- `verify_installed(app)` uses the existing background launch and actual source/build/signature/settings/routes/window/native-control/recognizer-readiness verification. Finish that verification before returning. A successful copy or PID alone is insufficient.
- `stop_failed_candidate()` safely quiesces only the exact owned failed candidate through the same normal guards. If it cannot, raise and preserve the active recovery transaction.
- `resume_restored_app(app)` restores the original normal runtime disposition through the existing supported background path, preserving a deliberate closed state. It does not start or end Codex Voice.

Supply a task-private `transaction_record` outside Applications with a stable path for that transaction. Keep it for interrupted re-entry; do not erase it to force another attempt. Record source/build/artifact and live-state receipts beside it. The helper uses one locked journal inode and recorded filesystem identities. On interrupted re-entry it reconciles the recorded state and returns an explicit refusal, requiring the owner to inspect the changed baseline rather than automatically repeat Quit/install.

If the candidate is already running and the original verifier failed because of a corrected caller expectation, the sole owner may use `verify_running_transaction`. Supply a complete fresh verifier for that already-running candidate from the persisted original baseline and readiness cursor; it must not launch, Quit, or reset observations. The boundary locks the existing private journal, requires the exact placed incoming/original outgoing/staging identities and an empty staged slot before and after verification, then records success and removes only its recorded recovery copies. Failed verification preserves the journal. This is not automatic acceptance of an unverified candidate or permission to ignore a genuine changed setting.

For an explicitly prepared speech update, also supply `retire_preparation()`. It must cancel the exact recorded transaction through the surviving/restored signed app and return only after actual worker retirement. Raising preserves the journal and staging for recovery. The boundary calls it after normal restoration and before deleting staged source on failure or unverified interrupted re-entry; successful/verified installations retain their adopted worker. A cold install has no prepared worker and may omit this callback.

After a failed swap, the boundary reverses the incoming app's rename to its exact vacant staged slot before restoring the original. The prepared helper's file identity therefore remains available during restoration and retirement. A failed launch or unconfirmed retirement retains that staged app and the nonempty journal; cleanup follows confirmed retirement. The filesystem fixtures cover this ordering and refuse an occupied or symlinked staged slot.

Prepare the **verified staged app** inside `copy_app`, using `update.prepareLocal`; wait for its final readiness receipt before taking fresh live-state baselines in `prepare_replacement`. Reserve that exact transaction and include its UUID in the normal `app.quit`; the app owns the actual committed, quiet capture boundary within the original request expiry. Keep the same stage-to-install rename so the authenticated helper executable's inode survives. Follow [the app-owned control contract](../../../../docs/agent-control.md#local-development-updates), including claimed-intermediate receipts and advisory `canHandoff` semantics. Derive the actual current catalogue from capabilities instead of treating the historical 97-operation count as a fixed schema.

Self-improved — 2026-12-05: real preparation returned the CLI's documented intermediate receipt, and a later fresh capture snapshot refused before Quit. Keep completion lookup and capture ownership with their existing app authorities instead of inventing another preparation or timing retries. Verified mechanisms and boundaries are retained in [LEARNINGS.md](../../../../LEARNINGS.md#5-december-2026--explicit-warm-local-updates); this reference does not claim installed warm acceptance.

The maintained filesystem fixtures exercise the real mechanical boundary with disposable fake bundles, injected app callbacks and one actual Foundation directory request. They never call a production H Chat control, native Quit, build/sign/release or real app launch. Run:

```sh
python3 .agents/skills/hello-chat/scripts/test-install-staging.py -v
```

The Model Bar comparison was an implementation reference, not a runtime dependency. H Chat owns this module and its callback contract. Preserve its current source and all existing H Chat app safeguards when adapting a prepared installer.
