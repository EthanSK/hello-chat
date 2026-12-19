#!/bin/zsh
# Exercise the actual Agent Bridge catalogue and settings on a disposable H Chat profile, without starting the desktop app.
set -euo pipefail
cd "${0:A:h:h}"
build_dir="${HELLOCHAT_BUILD_DIR:-$PWD/.build.noindex}"
mkdir -p "$build_dir"
umask 077
# General admission fixtures have the same real frame deadlines as raw Voice below.
# Keep their tiny preferences/profile with the checkout too; large builds and renders
# stay in the caller's scratch. The SD-backed generic profile exposed a fresh-catalog
# deadline refusal on M4; preserve every assertion and qualify this placement. — GPT-6.1 Sol
mkdir -p "$PWD/work/control-integration.noindex"
fixture=$(mktemp -d "${PWD:A}/work/control-integration.noindex/terminal-XXXXXX")
renders=$(mktemp -d "$build_dir/control-renders.XXXXXX")
trap 'rm -rf -- "$fixture" "$renders"' EXIT
touch "$fixture/control-fixture-owner"
swift build --build-tests --scratch-path "$build_dir" --jobs 3
# The exhaustive shortcut fixture must run under the strict constructor, in its
# own internal-disk profile. Slow external scratch can consume the real frame
# deadline. The normal product and all build outputs remain in build_dir.
# Found by GPT-6.1 Sol. Fixed by GPT-6.2 Astra. — GPT-6.2 Astra
(
  umask 077
  # Foundation standardizes /private/tmp to /tmp, so that alias failed the strict
  # lexical confinement check. Keep this tiny, deleted fixture under its real project.
  # Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
  # BSD mktemp only replaces trailing Xs: the old "control-raw-voice.XXXXXX.noindex"
  # template produced that literal name, so a leftover from an interrupted run failed
  # the next run with "File exists". Keep the Xs terminal and put the .noindex on the
  # parent; confinement under work/ and the EXIT cleanup are unchanged. — Claude Opus 5.5
  mkdir -p "$PWD/work/control-raw-voice.noindex"  # Absent from a fresh source checkout.
  raw=$(mktemp -d "${PWD:A}/work/control-raw-voice.noindex/terminal-XXXXXX")
  trap 'rm -rf -- "$raw"' EXIT
  touch "$raw/control-fixture-owner"
  mkdir -m 700 "$raw/.codex" "$raw/tmp"
  bin_path="$(swift build --show-bin-path --scratch-path "$build_dir")"
  bundle="$(python3 -I scripts/command-test-product.py "${bin_path:A}")"
  class="AgentControlIntegrationTests.VoiceAudioPhraseIntegrationTests"
  selected="$class/testSyntheticRestartsStayInsideTheArmedSingleChannelBoundary,$class/testTimedUnmuteMultiCommandLiteralAndStaleStatus,$class/testEveryConfiguredVoiceAudioPhraseAndSpellingHasOneRealHandlerAndStatus,$class/testManualMicShortcutsStayOneRawToggle"
  /usr/bin/env -i PATH=/usr/bin:/bin TMPDIR="$raw/tmp/" HOME="$raw" CFFIXED_USER_HOME="$raw" \
    CODEX_HOME="$raw/.codex" HCHAT_CONTROL_FIXTURE_HOME="$raw" HCHAT_COMMAND_REGRESSION_RECEIPT="$raw/receipt.json" \
    "$(xcrun --find xctest)" -XCTest "$selected" "$bundle" 2>&1 | tee "$raw/test.log"
  grep -Eq 'Executed 4 tests, with 0 failures' "$raw/test.log"
  for method in ${(s:,:)selected}; do
    grep -Eq "Test Case .*VoiceAudioPhraseIntegrationTests.*${method##*/}.* passed" "$raw/test.log"
  done
)
# Offscreen device-editor checks need destinations even when a caller does not retain
# screenshots. Keep caller-owned output paths; otherwise clean these with the fixture.
# Found and fixed by GPT-6.1 Sol.
# SwiftPM buffered many minutes of XCTest output on the hosted runner.
# Keep its actual discovery list, but run the same bundle directly so we get
# case-by-case progress. Only the four raw Voice cases above run separately.
bin_path="$(swift build --show-bin-path --scratch-path "$build_dir")"
bundle="$(python3 -I scripts/command-test-product.py "${bin_path:A}")"
export HCHAT_CONTROL_FIXTURE_HOME="${fixture:A}" CFFIXED_USER_HOME="${fixture:A}"
export HCHAT_COMMAND_SETTINGS_CAPTURE_DIR="${HCHAT_COMMAND_SETTINGS_CAPTURE_DIR:-${renders:A}}"
export HCHAT_MICROPHONE_RENDER_DIR="${HCHAT_MICROPHONE_RENDER_DIR:-${renders:A}}"
swift test --scratch-path "$build_dir" list --skip-build > "$fixture/discovered.txt"
grep '^AgentControlIntegrationTests\.' "$fixture/discovered.txt" | grep -v '^AgentControlIntegrationTests\.VoiceAudioPhraseIntegrationTests/' > "$fixture/selected.txt"
# The synthetic mouse-down tests run an AppKit event-tracking loop. Keep their
# windows and queued events in a separate process, including from the next
# asynchronous lighting case. Check the partition against SwiftPM discovery.
prefix=AgentControlIntegrationTests.ExtensionsIntegrationTests
clicks=(
  "$prefix/testEveryHeadingAddsToItselfWithoutChangingItsSwitch"
  "$prefix/testKeepPlaceWhenOpeningAnotherExtension"
  "$prefix/testTrackingControlReceivesReleaseInsideMouseDown"
)
printf '%s\n' "$clicks[@]" > "$fixture/clicks.txt"
grep -Fvx -f "$fixture/clicks.txt" "$fixture/selected.txt" > "$fixture/remaining.txt"
LC_ALL=C sort "$fixture/selected.txt" > "$fixture/expected.txt"
LC_ALL=C sort "$fixture/clicks.txt" "$fixture/remaining.txt" | cmp - "$fixture/expected.txt"
(
  profile="$fixture/clicks"
  mkdir -m 700 "$profile"
  touch "$profile/control-fixture-owner"
  export HCHAT_CONTROL_FIXTURE_HOME="$profile" CFFIXED_USER_HOME="$profile"
  echo "Running $#clicks offscreen control tests"
  "$(xcrun --find xctest)" -XCTest "$(paste -sd, "$fixture/clicks.txt")" "$bundle" 2>&1 | tee "$fixture/clicks.log"
  grep -Fq "Executed $#clicks tests, with 0 failures" "$fixture/clicks.log"
  for test_name in "$clicks[@]"; do
    grep -Fq "ExtensionsIntegrationTests ${test_name##*/}]' passed" "$fixture/clicks.log"
  done
)
count="$(awk 'END{print NR}' "$fixture/remaining.txt")"
[[ "$count" -gt 0 ]]
selected="$(paste -sd, "$fixture/remaining.txt")"
echo "Running $count control tests"
"$(xcrun --find xctest)" -XCTest "$selected" "$bundle" 2>&1 | tee "$fixture/control.log"
grep -Eq "Executed $count tests, (with [0-9]+ tests? skipped and |with )0 failures" "$fixture/control.log"
