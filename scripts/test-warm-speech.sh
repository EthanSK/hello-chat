#!/bin/zsh
# Finite native warm-update fixtures: disposable processes, no neural model,
# microphone, GUI or installed app.
set -euo pipefail
cd "${0:A:h:h}"
build_dir="${HELLOCHAT_BUILD_DIR:-$PWD/.build.noindex}"
mkdir -p "$build_dir"
native_sources=(Sources/WarmSpeechLease.swift Sources/WarmSpeechChannel.swift Sources/WarmSpeechPeer.swift Sources/WarmSpeechAdoption.swift)
swiftc -swift-version 5 -parse-as-library -warnings-as-errors $native_sources Tests/WarmSpeechConnectionTests.swift -o "$build_dir/WarmSpeechConnectionTests" -framework Security -lbsm
"$build_dir/WarmSpeechConnectionTests"
for suite in Core Adoption Service; do
    suite_sources=($native_sources)
    if [[ "$suite" == Service ]]; then suite_sources+=(Sources/WarmSpeechService.swift); fi
    target="$build_dir/WarmSpeech${suite}Tests"
    swiftc -swift-version 5 -parse-as-library -warnings-as-errors $suite_sources "Tests/WarmSpeech${suite}Tests.swift" -o "$target" -framework Security -lbsm
    codesign --force --sign - "$target"
    "$target"
done
client_sources=($native_sources Sources/WarmSpeechService.swift Sources/WarmSpeechTicket.swift Sources/WarmSpeechBundle.swift Sources/WarmSpeechClient.swift Sources/WarmSpeechAttachment.swift Sources/WarmSpeechUpdate.swift Sources/SpeechModelCatalog.swift)
swiftc -swift-version 5 -parse-as-library -warnings-as-errors $client_sources Tests/WarmSpeechClientTests.swift -o "$build_dir/WarmSpeechClientTests" -framework Security -lbsm
codesign --force --sign - --identifier com.ethansk.HeyChat --requirements '=designated => identifier "com.ethansk.HeyChat"' "$build_dir/WarmSpeechClientTests"
"$build_dir/WarmSpeechClientTests"
for suite in Ticket Bundle; do
    target="$build_dir/WarmSpeech${suite}Tests"
    swiftc -swift-version 5 -parse-as-library -warnings-as-errors Sources/WarmSpeechLease.swift Sources/WarmSpeechChannel.swift Sources/SpeechModelCatalog.swift "Sources/WarmSpeech${suite}.swift" "Tests/WarmSpeech${suite}Tests.swift" -o "$target" -framework Security
    codesign --force --sign - "$target"
    "$target"
done
