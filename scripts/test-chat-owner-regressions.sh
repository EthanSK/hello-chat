#!/bin/zsh
# Exercise the actual combined Voice owner on a separate private profile after the ordinary
# registry/speaker gates. Reuse their reviewed prebuilt-product/source binder; never build,
# launch an app, broaden a selection or fall back to host controls here. — GPT-6.1 Sol
set -euo pipefail
cd "${0:A:h:h}"
umask 077
[[ $# -eq 2 ]] || { echo "Usage: test-chat-owner-regressions.sh <prebuilt bin directory> <pre-build source pins>" >&2; exit 1; }
chat_bin_path="$1"
chat_source_pins="$2"
contract="$PWD/scripts/speaker-owner-regressions.py"
bundle="$(python3 -I scripts/command-test-product.py "$chat_bin_path")"
fixture=$(mktemp -d "$chat_bin_path/chat-owner-fixture.XXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
profile="${fixture:A}"
chmod 700 "$profile"
touch "$profile/control-fixture-owner"
mkdir -m 700 "$profile/.codex" "$profile/tmp"
binding="$profile/chat-owner-prebuilt.json"
python3 -I "$contract" bind-prebuilt "$chat_source_pins" "$chat_bin_path" > "$binding"
[[ "$(python3 -I "$contract" verify-prebuilt "$binding")" == "$bundle" ]] || exit 1
methods=(
  testChatOwnerDefaultsStaySunkAndRawChannelsCannotEscapeCapability
  testChatOwnerBothDirectionsReadBeforePostingAndFinishOnce
  testChatOwnerFreezesCallInputAndSpokenTimeBeforeAsyncWork
  testChatOwnerDurableUncertaintySurvivesReconstructionAndBlocksOpposite
  testChatOwnerPossiblePostWithMissingReceiptResolvesOnlyFromReadback
  testChatOwnerBusyExpiredDisabledAndWordTimingCannotStart
  testChatOwnerNativeSDKPointsAndNewerThanSpeechCall
  testChatOwnerRepeatUsesFrozenIntentAndOneStartEvenWhenSoundOff
  testChatOwnerTwoDistinctOccurrencesEachStartAndCue
  testChatOwnerFirstConstructionMigratesDefaultsAndPreservesOptOutOnReload
  testChatOwnerShowChatTitleAndReplyBodyKeepTheirData
  # Directional spoken mic (8 December 2026) uses this same reading owner. — Claude Opus 5.5
  testSpokenMicSetsOnlyTheMicrophoneForEveryConfiguredSpelling
  testSpokenMicRepeatsPairsAndTheSevenRequestIncident
  testSpokenMicAdmissionPrefixesAndOwnerBoundaries
  testLaterSpokenAudioJoinsTheRunningMicTaskInOrder
  testLaterSpokenAudioNeverPostsStaleOrIntoAnotherOwner
  # Review r3 (GPT-6.2 Astra findings F1-F3), same reading owner. — Claude Opus 5.5
  testSpokenAudioNoOpConfirmationKeepsTheFirstEffectDeadline
  testJoinedSpeakerKeyIsRevokedWhenItsOwnerChangesDuringPreparation
  testSpeakerPreparationFailureKeepsAnIndependentMicRequest
  # Visible findings 4-6 (GPT-6.2 Astra first-effect review): Set volume and Switch input owners on
  # fake devices, through the same private-profile binder. — Claude Opus 5.5
  testOutputVolumeFirstWriteKeepsTheSpokenDeadline
  testNamedInputReadbackKeepsTheSpokenDeadline
  # Remaining first-effect findings 7/8 (GPT-6.2 Astra): spoken End and Wake on fake calls, through
  # the same private-profile binder. — Claude Opus 5.5
  testSpokenEndBindsItsFirstCallAndOnlyARealEndRetiresTheDeadline
  testSpokenEndRechecksPermissionAtTheEndSend
  testSpokenEndRetryPressesOnlyTheOriginalCall
  testShowVoiceReportsOnlyWhatItVerified
  testSpokenWakeRepeatsActOnlyOnTheFirstCall
  testSpokenWakeRechecksPermissionAtTheUnmute
  testSpokenSpotifyVolumeKeepsItsDeadlineAndPlayerBetweenSteps
  testSpokenSpotifyVolumeClaimsAtThePlayerWrite
)
selectors=()
for method in "${methods[@]}"; do selectors+=("AgentControlIntegrationTests.CommandRegressionIntegrationTests/$method"); done
selected="${(j:,:)selectors}"
log="$profile/chat-owner-regressions.log"
xctest_tool="$(xcrun --find xctest)"
/usr/bin/env -i PATH=/usr/bin:/bin TMPDIR="$profile/tmp/" HOME="$profile" CFFIXED_USER_HOME="$profile" \
  CODEX_HOME="$profile/.codex" HCHAT_CONTROL_FIXTURE_HOME="$profile" \
  HCHAT_COMMAND_REGRESSION_RECEIPT="$profile/command-regressions-receipt.json" \
  "$xctest_tool" -XCTest "$selected" "$bundle" 2>&1 | tee "$log"
if grep -Eq 'Test Case .* skipped|tests? skipped' "$log"; then exit 1; fi
grep -Eq "Executed ${#methods} tests, with 0 failures" "$log" || exit 1
for method in "${methods[@]}"; do
  grep -Eq "Test Case .*$method.* passed" "$log" || { echo "Combined Voice owner method did not pass: $method" >&2; exit 1; }
done
[[ "$(python3 -I "$contract" verify-prebuilt "$binding")" == "$bundle" ]] || exit 1
echo "Combined Voice owner gate: all ${#methods} exact methods passed with fake ports and a private journal"
