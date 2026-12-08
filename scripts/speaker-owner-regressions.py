#!/usr/bin/env python3
"""Own the seventeen-selector/twenty-seven-receipt speaker regression contract (six original methods, six relay-departure methods and five reviewed follow-up methods, 8 December 2026).

scripts/test-speaker-owner-regressions.sh uses this pure checker on a fresh
private XCTest profile and a source-bound prebuilt product. No app, test product,
audio, shell text from JSON or native port is executed by this module. The table
is the sole editable scenario/count/selector list. — GPT-6.1 Sol
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import sys
from typing import NamedTuple

sys.dont_write_bytecode = True


class Scenario(NamedTuple):
    identifier: str
    method: str
    selector_calls: int
    started_roots: int
    sink_roots: int
    # Injected relay status/Stop calls made by the real Headset departure inside the owner
    # (review r1/r2, 8 December 2026). Zero for scenarios with no bound relay. — Claude Opus 5.5
    relay_status: int = 0
    relay_stops: int = 0
    # Review r3 (F2): final edges finished by the REAL router on fake devices, and the writes it
    # made. A no-write "already uses" success must stay at zero writes. — Claude Opus 5.5
    native_routes: int = 0
    native_writes: int = 0


CLASS = 'AgentControlIntegrationTests.CommandRegressionIntegrationTests'
RECEIPT_PREFIX = 'command-regressions-receipt'
LOG_NAME = 'speaker-owner-regressions.log'
SCENARIOS = (
    Scenario('speaker-owner-before-selection', 'testSpeakerOwnerParticipantsStartAndSettleIndependently', 1, 2, 0),
    Scenario('speaker-owner-participants', 'testSpeakerOwnerParticipantsStartAndSettleIndependently', 1, 2, 0),
    Scenario('speaker-owner-queued-expired', 'testSpeakerOwnerQueuedExpiredParticipantNeverStarts', 1, 1, 0),
    Scenario('speaker-owner-stale-join', 'testSpeakerOwnerExpiredRequestPreservesOtherPendingDestination', 2, 3, 0),
    Scenario('speaker-owner-failure-before', 'testSpeakerOwnerFailureRemainsTruthfulForEveryParticipant', 1, 2, 0),
    Scenario('speaker-owner-failure-unknown', 'testSpeakerOwnerFailureRemainsTruthfulForEveryParticipant', 1, 2, 0),
    Scenario('speaker-owner-later-occurrence', 'testSpeakerOwnerLaterOccurrenceNeedsANewSelection', 2, 2, 0),
    Scenario('speaker-owner-construction-action', 'testSpeakerOwnerChangedActionRequiresValidatedExactCapability', 2, 3, 1),
    Scenario('speaker-owner-relay-departure', 'testSpeakerOwnerRelayStopsBeforeOneOrdinarySelection', 2, 2, 0, 1, 1),
    Scenario('speaker-owner-relay-cancel-running', 'testSpeakerOwnerRelayCancelledDuringStatusChangesNothing', 0, 1, 0, 1, 0),
    Scenario('speaker-owner-relay-cancel-stopped', 'testSpeakerOwnerRelayCancelledDuringStatusChangesNothing', 0, 1, 0, 1, 0),
    Scenario('speaker-owner-relay-cancel-after-stop', 'testSpeakerOwnerRelayCancelledAfterStopIsTruthful', 0, 1, 0, 1, 1),
    Scenario('speaker-owner-relay-join-expired', 'testSpeakerOwnerRelayJoinCarriesWhileExpiredContributorDoesNot', 1, 2, 0, 1, 1),
    Scenario('speaker-owner-relay-plan-change', 'testSpeakerOwnerRelayChangedPlanNeverJoins', 2, 2, 0, 1, 1),
    Scenario('speaker-owner-relay-control', 'testSpeakerOwnerRelayControlUsesTheSameDeparture', 1, 0, 0, 1, 1),
    # Review r3 (8 December 2026): F1 failed-Start recovery, F2 no-write ownership at the real
    # router and for a typed Stop row, F4 unresolved provider. — Claude Opus 5.5
    Scenario('speaker-owner-relay-error-recovers', 'testSpeakerOwnerRelayFailedStartRecoversOnce', 1, 1, 0, 1, 1),
    Scenario('speaker-owner-relay-error-owned-mute', 'testSpeakerOwnerRelayFailedStartRecoversOnce', 0, 1, 0, 1, 0),
    Scenario('speaker-owner-native-already-mixed', 'testSpeakerOwnerNativeNoWriteOwnsOnlyLiveParticipants', 0, 2, 0, 1, 0, 1, 0),
    Scenario('speaker-owner-native-already-expired', 'testSpeakerOwnerNativeNoWriteOwnsOnlyLiveParticipants', 0, 2, 0, 1, 0, 1, 0),
    Scenario('speaker-owner-native-already-cancelled', 'testSpeakerOwnerNativeNoWriteOwnsOnlyLiveParticipants', 0, 2, 0, 1, 0, 1, 0),
    Scenario('speaker-owner-native-already-counted', 'testSpeakerOwnerNativeNoWriteOwnsOnlyLiveParticipants', 0, 2, 0, 0, 0, 1, 0),
    # An observed-only success keeps its first-write deadline; a real write retires it for
    # an intentional count revision. Found by GPT-6.2 Astra. Fixed by GPT-6.1 Sol.
    Scenario('speaker-owner-expiry-observed', 'testSpeakerOwnerFirstWriteDeadlineAfterNoChange', 0, 1, 0, native_routes=1),
    Scenario('speaker-owner-expiry-launched', 'testSpeakerOwnerFirstWriteDeadlineAfterNoChange', 0, 1, 0, native_routes=2, native_writes=2),
    Scenario('speaker-owner-typed-stop-mixed', 'testSpeakerOwnerTypedStopCleanStatusOwnsOnlyLiveParticipants', 0, 2, 0, 1, 0),
    Scenario('speaker-owner-typed-stop-expired', 'testSpeakerOwnerTypedStopCleanStatusOwnsOnlyLiveParticipants', 0, 2, 0, 1, 0),
    Scenario('speaker-owner-typed-stop-cancelled', 'testSpeakerOwnerTypedStopCleanStatusOwnsOnlyLiveParticipants', 0, 2, 0, 1, 0),
    Scenario('speaker-owner-unresolved-provider', 'testSpeakerOwnerUnresolvedProviderRefusesSpeechAndControl', 2, 1, 0),
)
SELECTORS = tuple(dict.fromkeys(CLASS + '/' + row.method for row in SCENARIOS))
FORBIDDEN_COUNTERS = (
    'listenerStarts', 'unarmedEdges', 'defaultDenials', 'refusedEffects', 'unexpectedReads',
    'unexpectedObservers', 'rejectedFrames', 'teardownResidue', 'voiceAudioTaskLaunches', 'refusedShortcutLookups',
)
RECEIPT_FIELDS = frozenset((*FORBIDDEN_COUNTERS, 'outputVolumeReads', 'inputCounterReads', 'refusedCaptureStarts',
    'syntheticCues', 'teardownDismissals', 'startedRoots', 'sinkRoots', 'staticCueRequests', 'staticCues',
    'speakerOwnerInvocations', 'fakeSelectorCalls', 'pendingSelectorContinuations', 'startCueRequests',
    'playedFakeCues', 'executed', 'bodyThrew', 'relayStatusCalls', 'relayStopCalls', 'nativeRouteCalls', 'nativeOutputWrites'))
SOURCE_PATHS = (
    'Sources/GateModel.swift', 'Sources/CommandFixtureProfile.swift',
    'Tests/AgentControlIntegration/CommandRegressionIntegrationTests.swift',
    'Sources/SpeakerOutput.swift', 'Sources/NativeOutputRouting.swift', 'Sources/CommandRepetition.swift', 'Sources/SpokenCommandJournal.swift',
    'Sources/SpeechContinuity.swift', 'Sources/FeedbackSounds.swift',
    'scripts/command-test-product.py', 'scripts/speaker-owner-regressions.py',
    'scripts/test-speaker-owner-regressions.sh',
    'Sources/NativeVoice.swift', 'Sources/VoiceBridge.swift', 'Sources/GateCore.swift',
    'Sources/CommandRecognitionContext.swift', 'Sources/SpeechListener.swift',
    'scripts/test-chat-owner-regressions.sh',
)
HERE = Path(__file__).resolve().parent
ROOT = HERE.parent


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def validate_receipts(payloads: dict[str, object]) -> dict[str, object]:
    """Require actual owner calls, per-participant start/cue and complete isolation. — GPT-6.1 Sol"""
    require(type(payloads) is dict and set(payloads) == {row.identifier for row in SCENARIOS},
            'Exactly the declared scenario receipts are required')
    totals = dict(selectorCalls=0, startedRoots=0, startCueRequests=0, playedFakeCues=0, sinkRoots=0,
                  relayStatusCalls=0, relayStopCalls=0, nativeRouteCalls=0, nativeOutputWrites=0)
    rows: dict[str, dict[str, int]] = {}
    for scenario in SCENARIOS:
        raw = payloads[scenario.identifier]
        require(type(raw) is dict and set(raw) == RECEIPT_FIELDS, scenario.identifier + ': missing or unknown receipt field')
        require(all(type(value) is int and value >= 0 for value in raw.values()),
                scenario.identifier + ': every receipt field must be a nonnegative integer, never bool/float')
        require(all(raw[key] == 0 for key in FORBIDDEN_COUNTERS), scenario.identifier + ': forbidden host effect/isolation counter')
        require(raw['executed'] == 1 and raw['bodyThrew'] == 0 and raw['pendingSelectorContinuations'] == 0
                and raw['teardownDismissals'] == 2, scenario.identifier + ': incomplete body/continuation/teardown')
        require(raw['fakeSelectorCalls'] == raw['speakerOwnerInvocations'] == scenario.selector_calls,
                scenario.identifier + ': fake selector and actual owner invocation counts differ')
        require(raw['startedRoots'] == raw['startCueRequests'] == raw['playedFakeCues'] == scenario.started_roots,
                scenario.identifier + ': a participant start or start cue is missing/duplicated')
        require(raw['sinkRoots'] == scenario.sink_roots, scenario.identifier + ': unexpected sink ownership')
        require(raw['relayStatusCalls'] == scenario.relay_status and raw['relayStopCalls'] == scenario.relay_stops,
                scenario.identifier + ': the relay departure did not make exactly its declared status/Stop calls')
        require(raw['nativeRouteCalls'] == scenario.native_routes and raw['nativeOutputWrites'] == scenario.native_writes,
                scenario.identifier + ': the injected native router did not make exactly its declared calls/writes')
        # These methods do not drive the old four-method restart probes.
        # refusedCaptureStarts is visible/type-checked, with no invented >=3 rule.
        measured = dict(selectorCalls=raw['fakeSelectorCalls'], startedRoots=raw['startedRoots'],
                        startCueRequests=raw['startCueRequests'], playedFakeCues=raw['playedFakeCues'], sinkRoots=raw['sinkRoots'],
                        relayStatusCalls=raw['relayStatusCalls'], relayStopCalls=raw['relayStopCalls'],
                        nativeRouteCalls=raw['nativeRouteCalls'], nativeOutputWrites=raw['nativeOutputWrites'])
        rows[scenario.identifier] = measured
        for key in totals:
            totals[key] += measured[key]
    return dict(scenarios=len(SCENARIOS), methods=len(SELECTORS), totals=totals,
                scenarioCounts=rows, forbiddenCountersAllZero=True)


def mutation_proof(payloads: dict[str, object]) -> int:
    """The SAME validator must reject fixed corruptions of actual read receipts. — GPT-6.1 Sol"""
    validate_receipts(payloads)
    refused = 0
    for mutation in ('host-effect', 'missing-key', 'wrong-start', 'wrong-selector-count', 'extra-relay-stop', 'extra-native-write'):
        broken = copy.deepcopy(payloads)
        row = broken[SCENARIOS[0].identifier]
        if mutation == 'host-effect':
            row['voiceAudioTaskLaunches'] = 1
        elif mutation == 'missing-key':
            del row['teardownDismissals']
        elif mutation == 'wrong-start':
            row['startedRoots'] += 1
        elif mutation == 'wrong-selector-count':
            row['fakeSelectorCalls'] += 1
        elif mutation == 'extra-relay-stop':
            row['relayStopCalls'] += 1
        elif mutation == 'extra-native-write':
            row['nativeOutputWrites'] += 1
        else:
            raise AssertionError('Unowned mutation')
        try:
            validate_receipts(broken)
        except ValueError:
            refused += 1
        else:
            raise ValueError('The receipt validator accepted its deliberately broken actual payload: ' + mutation)
    return refused


def validate_log(log: str) -> None:
    require(not re.search(r'Test Case .*\bskipped\b|\btests? skipped\b', log, re.IGNORECASE), 'A selected method was skipped')
    require(re.search(r'\bExecuted ' + str(len(SELECTORS)) + r' tests, with 0 failures\b', log) is not None,
            'The exact selected passing-test count was not reported')
    expected = {row.method for row in SCENARIOS}
    started, passed = dict.fromkeys(expected, 0), dict.fromkeys(expected, 0)
    lines = re.findall(r'^Test Case .*$', log, re.MULTILINE)
    for line in lines:
        method = re.search(r'\b(test[A-Za-z0-9_]+)\b', line)
        require(method is not None and method.group(1) in expected, 'An unexpected XCTest method ran')
        name = method.group(1)
        require(re.search(r'(?<![A-Za-z0-9_.])' + re.escape(CLASS) + r'[ ./]' + re.escape(name)
                          + r'(?![A-Za-z0-9_])', line) is not None, 'An unexpected XCTest class/selector ran')
        if re.search(r'\bstarted\b', line):
            started[name] += 1
        elif re.search(r'\bpassed\b', line):
            passed[name] += 1
        else:
            raise ValueError('A selected XCTest method did not pass')
    require(all(started[name] == passed[name] == 1 for name in expected), 'Each exact declared method must start and pass once')


def real_owned(path: Path, *, directory: bool = False, private: bool = False) -> None:
    facts = path.lstat()
    require(path.is_absolute() and path.resolve(strict=True) == path and not path.is_symlink()
            and (stat.S_ISDIR(facts.st_mode) if directory else stat.S_ISREG(facts.st_mode))
            and facts.st_uid == os.getuid(), 'A real owned path is required: ' + str(path))
    if private:
        require(facts.st_mode & 0o077 == 0, 'A private path is required: ' + str(path))


def read_json(path: Path, *, private: bool = False) -> object:
    real_owned(path, private=private)
    require(path.stat().st_size <= 65536, 'Oversized receipt/binding: ' + str(path))
    return json.loads(path.read_bytes())


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def source_snapshot(root: Path = ROOT) -> dict[str, object]:
    sources = {}
    for name in SOURCE_PATHS:
        path = root / name
        real_owned(path)
        sources[name] = digest(path)
    return dict(version=1, sourceSHA256=sources)


def validate_sources(snapshot: object, root: Path = ROOT) -> None:
    require(type(snapshot) is dict and set(snapshot) == {'version', 'sourceSHA256'} and type(snapshot['version']) is int
            and snapshot['version'] == 1 and type(snapshot['sourceSHA256']) is dict, 'Invalid source-pin contract')
    require(snapshot == source_snapshot(root), 'Reviewed/compiled source pins changed; no stale-product or broadened-selector fallback')


def product_resolver():
    spec = importlib.util.spec_from_file_location('speaker_owner_product', HERE / 'command-test-product.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def bind_prebuilt(source_pins: object, bin_path: Path, root: Path = ROOT) -> dict[str, object]:
    """Bind only a known validated prebuilt bundle, never build/launch a product. — GPT-6.1 Sol"""
    validate_sources(source_pins, root)
    bundle = product_resolver().resolve_product(bin_path)
    executable = bundle / 'Contents/MacOS' / bundle.stem
    result = dict(version=1, sources=source_pins, binPath=str(bin_path), bundle=str(bundle), executableSHA256=digest(executable))
    validate_sources(source_pins, root)
    return result


def verify_prebuilt(binding: object, root: Path = ROOT) -> Path:
    require(type(binding) is dict and set(binding) == {'version', 'sources', 'binPath', 'bundle', 'executableSHA256'}
            and type(binding['version']) is int and binding['version'] == 1, 'Invalid prebuilt product binding')
    actual = bind_prebuilt(binding['sources'], Path(binding['binPath']), root)
    require(actual == binding, 'Prebuilt executable or source identity changed; no rebuild/fallback')
    return Path(binding['bundle'])


def receipt_path(profile: Path, scenario: Scenario) -> Path:
    return profile / (RECEIPT_PREFIX + '-' + scenario.identifier + '.json')


def read_receipts(profile: Path) -> dict[str, object]:
    real_owned(profile, directory=True, private=True)
    marker = profile / 'control-fixture-owner'
    real_owned(marker, private=True)
    expected = {receipt_path(profile, row) for row in SCENARIOS}
    actual = set(profile.glob(RECEIPT_PREFIX + '-speaker-owner-*.json'))
    require(actual == expected, 'All declared fresh scenario receipt files, and no extra scenario, are required')
    result = {}
    for row in SCENARIOS:
        file = receipt_path(profile, row)
        real_owned(file, private=True)
        require(file.stat().st_mtime_ns >= marker.stat().st_mtime_ns, 'A scenario receipt predates its fresh profile marker')
        result[row.identifier] = read_json(file, private=True)
    return result


def validate_run(profile: Path, log_path: Path) -> dict[str, object]:
    require(log_path == profile / LOG_NAME, 'The log must belong to this fresh profile')
    real_owned(log_path, private=True)
    validate_log(log_path.read_text())
    payloads = read_receipts(profile)
    result = validate_receipts(payloads)
    result['brokenActualPayloadsRefused'] = mutation_proof(payloads)
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='operation', required=True)
    sub.add_parser('selectors')
    sub.add_parser('snapshot-sources')
    base = sub.add_parser('receipt-base'); base.add_argument('profile', type=Path)
    log_path = sub.add_parser('log-path'); log_path.add_argument('profile', type=Path)
    bind = sub.add_parser('bind-prebuilt'); bind.add_argument('source_pins', type=Path); bind.add_argument('bin_path', type=Path)
    verify = sub.add_parser('verify-prebuilt'); verify.add_argument('binding', type=Path)
    run = sub.add_parser('validate-run'); run.add_argument('profile', type=Path); run.add_argument('log', type=Path)
    args = parser.parse_args(argv)
    try:
        if args.operation == 'selectors':
            print(','.join(SELECTORS)); return 0
        if args.operation == 'snapshot-sources':
            value = source_snapshot()
        elif args.operation in ('receipt-base', 'log-path'):
            real_owned(args.profile, directory=True, private=True)
            print(args.profile / (RECEIPT_PREFIX + '.json' if args.operation == 'receipt-base' else LOG_NAME)); return 0
        elif args.operation == 'bind-prebuilt':
            value = bind_prebuilt(read_json(args.source_pins), args.bin_path)
        elif args.operation == 'verify-prebuilt':
            print(verify_prebuilt(read_json(args.binding, private=True))); return 0
        elif args.operation == 'validate-run':
            value = validate_run(args.profile, args.log)
        else:
            raise ValueError('No arbitrary operation or XCTest selector is supported')
        print(json.dumps(value, sort_keys=True))
        return 0
    except (OSError, ValueError) as error:
        sys.exit('Speaker owner regression gate: ' + str(error))


if __name__ == '__main__':
    raise SystemExit(main())
