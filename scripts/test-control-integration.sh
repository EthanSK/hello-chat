#!/bin/zsh
# Exercise the actual Agent Bridge catalogue and settings on a disposable H Chat profile, without starting the desktop app.
set -euo pipefail
cd "${0:A:h:h}"
build_dir="${HELLOCHAT_BUILD_DIR:-$PWD/.build.noindex}"
mkdir -p "$build_dir"
fixture=$(mktemp -d "$build_dir/control-fixture.XXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
touch "$fixture/control-fixture-owner"
mkdir -p "$fixture/renders"
swift build --build-tests --scratch-path "$build_dir" --jobs 3
# Offscreen device-editor checks need destinations even when a caller does not retain
# screenshots. Keep caller-owned output paths; otherwise clean these with the fixture.
# Found and fixed by GPT-6.1 Sol.
HCHAT_CONTROL_FIXTURE_HOME="${fixture:A}" CFFIXED_USER_HOME="${fixture:A}" \
HCHAT_COMMAND_SETTINGS_CAPTURE_DIR="${HCHAT_COMMAND_SETTINGS_CAPTURE_DIR:-${fixture:A}/renders}" \
HCHAT_MICROPHONE_RENDER_DIR="${HCHAT_MICROPHONE_RENDER_DIR:-${fixture:A}/renders}" \
swift test --skip-build --scratch-path "$build_dir" --filter AgentControlIntegrationTests
