#!/bin/zsh
# Run only the reviewed speaker-owner methods (seventeen after the first-write review, 8 December 2026) from one validated prebuilt
# bundle. test-command-regressions.sh calls this AFTER its unchanged four-method
# gate, sharing code only: this child gets a new private env-i/profile. Scenario
# names, selectors, exact counters and broken-payload checks live in the single
# scripts/speaker-owner-regressions.py contract. No build, app start, filter
# fallback, user-selected method, live capture or host action is allowed here.
# Native execution remains the owning installer/test actor's job. — GPT-6.1 Sol
set -euo pipefail
cd "${0:A:h:h}"
umask 077
[[ $# -eq 2 ]] || { echo "Usage: test-speaker-owner-regressions.sh <real prebuilt bin directory> <pre-build source pins>" >&2; exit 1; }
speaker_bin_path="$1"
speaker_source_pins="$2"
contract="$PWD/scripts/speaker-owner-regressions.py"
# The existing resolver accepts exactly one known arm64 test bundle, never an app.
bundle="$(python3 -I scripts/command-test-product.py "$speaker_bin_path")"
fixture=$(mktemp -d "$speaker_bin_path/speaker-owner-fixture.XXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
profile="${fixture:A}"
chmod 700 "$profile"
touch "$profile/control-fixture-owner"
mkdir -m 700 "$profile/.codex" "$profile/tmp"
binding="$profile/speaker-owner-prebuilt.json"
python3 -I "$contract" bind-prebuilt "$speaker_source_pins" "$speaker_bin_path" > "$binding"
[[ "$(python3 -I "$contract" verify-prebuilt "$binding")" == "$bundle" ]] \
  || { echo "Speaker owner regression gate: prebuilt product identity changed" >&2; exit 1; }
receipt="$(python3 -I "$contract" receipt-base "$profile")"
selected="$(python3 -I "$contract" selectors)"
xctest_tool="$(xcrun --find xctest)"
log="$(python3 -I "$contract" log-path "$profile")"
/usr/bin/env -i PATH=/usr/bin:/bin TMPDIR="$profile/tmp/" HOME="$profile" CFFIXED_USER_HOME="$profile" \
  CODEX_HOME="$profile/.codex" HCHAT_CONTROL_FIXTURE_HOME="$profile" HCHAT_COMMAND_REGRESSION_RECEIPT="$receipt" \
  "$xctest_tool" -XCTest "$selected" "$bundle" 2>&1 | tee "$log"
# No rebuild or alternative selection if a method/receipt fails. Validate the
# actual fresh payloads, then corrupt data copies through that SAME validator.
python3 -I "$contract" validate-run "$profile" "$log"
[[ "$(python3 -I "$contract" verify-prebuilt "$binding")" == "$bundle" ]] \
  || { echo "Speaker owner regression gate: source/product changed during execution" >&2; exit 1; }
echo "Speaker owner regression gate: all reviewed methods and fresh receipts passed; broken actual payloads were refused"
