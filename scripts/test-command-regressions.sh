#!/bin/zsh
# The command regression gate's GateModel owner, on a disposable H Chat profile and without
# starting the app. Every case in Tests/Fixtures/CommandRegressions.json must execute: the
# runner's receipt must report the inventory's exact case count, and a skip fails. The pure
# owner (Tests/CommandRegressionTests.swift) runs in scripts/test.sh. — Claude Opus 5.5
#
# R10 (Astra next-native-isolation and r10 reviews): the build keeps the caller's ordinary
# environment and compiler caches and finishes before the profile exists. Only the child test
# process gets the profile identities (HOME, CFFIXED_USER_HOME, CODEX_HOME, TMPDIR), through
# `env -i`, and it runs exactly three named methods from the already-built bundle: no filter
# fallback, no rebuild, no other product. The runner validates the profile itself before any
# preference or model access. A skip, an empty selection, a failure, any missing method receipt
# or any measured counter outside its expectation fails the gate. Each method writes its own
# receipt, so the Reply and Show Chat title methods cannot silently vanish. UNRUN; not cleared
# for execution. — Claude Opus 5.5
#
# R12 (Gemini 4 Neon G3 and G1, GPT-6.2 Astra r11 review): a restrictive umask is set by this
# script itself before the profile, marker, log or any receipt exists, so a permissive caller mask
# (for example 0002) cannot make the profile fail its own owner/mode validation or leave a
# group-writable entry; the private log stays inside the owned profile and is removed with it.
# Four exact methods run (the fourth proves a Voice audio task is never created without a
# transferable step). Every receipt key is read strictly (a missing key fails), and the totals are
# exact: teardown dismissals 2 x inventory rows (main), 2 (Show Chat title), 0 through GateModel's
# receiver plus 2 at the Reply method's own probe, and zero Voice audio task launches and zero
# shortcut-setup lookups everywhere. UNRUN; not cleared for execution. — Claude Opus 5.5
#
# OI194/OI199 (same four methods): the main receipt also proves one start per sink root, one fake
# bundled-cue play per start request and three refused owner-checker mutations; the broken-input
# loop adds a removed start, an extra cue and a missing mutation count. UNRUN. — Claude Opus 5.5
set -euo pipefail
cd "${0:A:h:h}"
build_dir="${HELLOCHAT_BUILD_DIR:-$PWD/.build.noindex}"
mkdir -p "$build_dir"
inventory="$PWD/Tests/Fixtures/CommandRegressions.json"
total=$(python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["cases"]))' "$inventory")
# Snapshot before the one shared build. The separate speaker-owner child refuses
# any source drift instead of rebuilding or broadening its selection. — GPT-6.1 Sol
speaker_owner_source_pins="$(python3 -I scripts/speaker-owner-regressions.py snapshot-sources)"
swift build --build-tests --scratch-path "$build_dir" --jobs 3
bin_path="$(swift build --show-bin-path --scratch-path "$build_dir")"
bin_path="${bin_path:A}"
# One known real Mach-O bundle, with builder-specific metadata checks. The native
# SwiftPM package bundle has no Info.plist; SwiftBuild's target bundle has one.
# Keep the original four methods and the resolved app cue check on this exact product. — GPT-6.2 Astra
bundle="$(python3 -I scripts/command-test-product.py "$bin_path")"
xctest_tool="$(xcrun --find xctest)"
umask 077   # R12 G3: before the profile, marker, log and receipts; inherited by the test process.
fixture=$(mktemp -d "$build_dir/regression-fixture.XXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
profile="${fixture:A}"
chmod 700 "$profile"
touch "$profile/control-fixture-owner"
mkdir -m 700 "$profile/.codex" "$profile/tmp"
receipt="$profile/command-regressions-receipt.json"
reply_receipt="$profile/command-regressions-receipt-reply.json"
title_receipt="$profile/command-regressions-receipt-show-chat-title.json"
batch_receipt="$profile/command-regressions-receipt-voice-audio-batch.json"
log="$profile/command-regressions.log"
class="AgentControlIntegrationTests.CommandRegressionIntegrationTests"
selected="$class/testEveryRegressionFixtureAtTheGateModelOwner,$class/testReplyBodyEchoAndTitleStayOwnedAtTheGateModelOwner,$class/testShowChatTitleArgumentStaysOwnedAtTheGateModelOwner,$class/testVoiceAudioBatchNeedsATransferableStepAtTheGateModelOwner,$class/testAppCueBelongsToAnAdmittedResolvedTarget,$class/testDirectCommandsDispatchWithoutAnExternalIntentVerdict,$class/testSendAgentFlowChoosesOneRecipientAtTheEndOfSpeech,$class/testAgentFlowRecordingUsesTheRealTypedOwnerAndPreservesOverlaps,$class/testAgentFlowRecordingDependencyAndFailedReceiptsCannotClaimSuccess"
/usr/bin/env -i PATH=/usr/bin:/bin TMPDIR="$profile/tmp/" HOME="$profile" CFFIXED_USER_HOME="$profile" \
  CODEX_HOME="$profile/.codex" HCHAT_CONTROL_FIXTURE_HOME="$profile" HCHAT_COMMAND_REGRESSION_RECEIPT="$receipt" \
  "$xctest_tool" -XCTest "$selected" "$bundle" 2>&1 | tee "$log"
if grep -Eq "Test Case .*CommandRegressionIntegrationTests.* skipped|tests? skipped" "$log"; then
  echo "Command regression gate: a GateModel runner method was skipped" >&2; exit 1
fi
grep -Eq "Executed 9 tests, with 0 failures" "$log" \
  || { echo "Command regression gate: the nine selected methods did not all run and pass" >&2; exit 1; }
for method in testEveryRegressionFixtureAtTheGateModelOwner testReplyBodyEchoAndTitleStayOwnedAtTheGateModelOwner \
              testShowChatTitleArgumentStaysOwnedAtTheGateModelOwner testVoiceAudioBatchNeedsATransferableStepAtTheGateModelOwner \
              testAppCueBelongsToAnAdmittedResolvedTarget testDirectCommandsDispatchWithoutAnExternalIntentVerdict \
              testSendAgentFlowChoosesOneRecipientAtTheEndOfSpeech testAgentFlowRecordingUsesTheRealTypedOwnerAndPreservesOverlaps testAgentFlowRecordingDependencyAndFailedReceiptsCannotClaimSuccess; do
  grep -Eq "Test Case .*$method.* passed" "$log" \
    || { echo "Command regression gate: $method did not pass" >&2; exit 1; }
done
for file in "$receipt" "$reply_receipt" "$title_receipt" "$batch_receipt"; do
  [[ -f "$file" ]] || { echo "Command regression gate: no receipt ${file:t}, so a GateModel method did not complete" >&2; exit 1; }
done
# Strict reads: a missing key raises, so an older or truncated receipt fails closed.
validator='import json, sys
main, reply, title, batch = (json.load(open(path)) for path in sys.argv[1:5]); n = int(sys.argv[5])
zero = ("listenerStarts", "unarmedEdges", "defaultDenials", "refusedEffects", "unexpectedReads",
        "unexpectedObservers", "rejectedFrames", "teardownResidue", "voiceAudioTaskLaunches", "refusedShortcutLookups")
def clean(receipt): return all(receipt[key] == 0 for key in zero)
ok = n > 0 and main["executed"] == main["total"] == main["armedAtConstruction"] == n \
    and clean(main) and main["refusedCaptureStarts"] >= 3 * n and main["teardownDismissals"] == 2 * n
# OI194/OI199: every sink root started once (and none without the sink), each bundled start cue
# reached exactly one fake player, and the owner checker refused all five broken roots.
ok = ok and main["startedRoots"] == main["sinkRoots"] > 0 \
    and main["staticCues"] == main["staticCueRequests"] > 0 \
    and main["syntheticCues"] == main["staticCues"] and main["lifecycleMutationsRefused"] == 5 \
    and main["continuedArguments"] == 9
ok = ok and reply["executed"] == reply["armedAtConstruction"] == 1 and clean(reply) \
    and reply["admitted"] == reply["relays"] == reply["opens"] == 0 \
    and reply["outputVolumeReads"] == reply["inputCounterReads"] == 0 \
    and reply["teardownDismissals"] == 0 and reply["probeDismissals"] == 2
ok = ok and title["executed"] == title["armedAtConstruction"] == 1 and clean(title) \
    and title["admitted"] == title["inputCounterReads"] == 1 and title["outputVolumeReads"] == 0 \
    and title["teardownDismissals"] == 2
ok = ok and batch["executed"] == batch["armedAtConstruction"] == 1 and clean(batch) \
    and batch["admitted"] == 4 and batch["teardownDismissals"] == 2 \
    and batch["outputVolumeReads"] == batch["inputCounterReads"] == 0
sys.exit(0 if ok else 1)'
python3 -I -c "$validator" "$receipt" "$reply_receipt" "$title_receipt" "$batch_receipt" "$total" \
  || { python3 -I -c 'import json,sys; print("Measured fixture counters:", json.dumps({p:json.load(open(p)) for p in sys.argv[1:]},sort_keys=True))' "$receipt" "$reply_receipt" "$title_receipt" "$batch_receipt" >&2; echo "Command regression gate: the receipts do not match the $total fixtures and the measured isolation counters" >&2; exit 1; }
# R12 broken-input proof: the same validator must refuse two deliberately broken copies of the real
# main receipt (one launched Voice audio task; one missing teardown-dismissal key). Inside the
# private profile only; a validator that accepts either one fails the gate. — Claude Opus 5.5
broken="$profile/broken-receipt.json"
for mutation in 'data["voiceAudioTaskLaunches"] = 1' 'del data["teardownDismissals"]' \
                'data["startedRoots"] = data["sinkRoots"] - 1' 'data["staticCues"] = data["staticCueRequests"] + 1' \
                'del data["lifecycleMutationsRefused"]' 'del data["continuedArguments"]' 'data["continuedArguments"] = 8'; do
  python3 -I -c 'import json, sys
data = json.load(open(sys.argv[1])); exec(sys.argv[3])
json.dump(data, open(sys.argv[2], "w"))' "$receipt" "$broken" "$mutation"
  if python3 -I -c "$validator" "$broken" "$reply_receipt" "$title_receipt" "$batch_receipt" "$total" 2>/dev/null; then
    echo "Command regression gate: the receipt check accepted a deliberately broken receipt ($mutation)" >&2; exit 1
  fi
done
rm -f -- "$broken"
echo "Command regression gate: all $total fixtures, the Reply, the Show Chat title, Voice audio batch and resolved app cue executed at the armed GateModel owner"
# Keep the maintained five-method gate above separate. Only its validated code
# product is reused; the speaker-owner runner creates its own fresh profile.
# Its receipt/selector oracle is scripts/speaker-owner-regressions.py. — GPT-6.1 Sol
speaker_owner_guard="$profile/speaker-owner-source-pins.json"
print -r -- "$speaker_owner_source_pins" > "$speaker_owner_guard"
zsh scripts/test-speaker-owner-regressions.sh "$bin_path" "$speaker_owner_guard"
# The combined Voice owner has separate fake ports and journal assertions. It uses the same
# pinned code product, with a new private profile and its own exact method list. — GPT-6.1 Sol
zsh scripts/test-chat-owner-regressions.sh "$bin_path" "$speaker_owner_guard"
