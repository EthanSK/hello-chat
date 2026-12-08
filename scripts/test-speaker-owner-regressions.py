#!/usr/bin/env python3
"""Pure broken-input tests for speaker-owner-regressions.py, run by test.sh.

Only JSON, text logs and inert Mach-O metadata are made in a private temporary
directory. No XCTest/app/native product, UI, recording or host effect runs.
The native speaker-owner method gate remains root-owned and separately qualified.
— GPT-6.1 Sol
"""
from __future__ import annotations
import copy
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True

spec = importlib.util.spec_from_file_location('speaker_owner_contract', Path(__file__).with_name('speaker-owner-regressions.py'))
contract = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = contract
spec.loader.exec_module(contract)


def valid_payloads() -> dict[str, object]:
    rows = {}
    for scenario in contract.SCENARIOS:
        values = dict.fromkeys(contract.RECEIPT_FIELDS, 0)
        values.update(executed=1, teardownDismissals=2, fakeSelectorCalls=scenario.selector_calls,
                      speakerOwnerInvocations=scenario.selector_calls, startedRoots=scenario.started_roots,
                      startCueRequests=scenario.started_roots, playedFakeCues=scenario.started_roots, sinkRoots=scenario.sink_roots,
                      relayStatusCalls=scenario.relay_status, relayStopCalls=scenario.relay_stops,
                      nativeRouteCalls=scenario.native_routes, nativeOutputWrites=scenario.native_writes)
        rows[scenario.identifier] = values
    return rows


def passing_log() -> str:
    lines = []
    for selector in contract.SELECTORS:
        _, method = selector.split('/')
        lines += [f"Test Case '-[{contract.CLASS} {method}]' started.",
                  f"Test Case '-[{contract.CLASS} {method}]' passed (0.001 seconds)."]
    return '\n'.join(lines) + f'\nExecuted {len(contract.SELECTORS)} tests, with 0 failures (0 unexpected) in 0.006 seconds\n'


class ReceiptTests(unittest.TestCase):
    def setUp(self):
        self.payloads = valid_payloads()
        self.first = self.payloads[contract.SCENARIOS[0].identifier]

    # Twenty-seven scenarios / seventeen methods after the first-write review (8 December 2026): the original
    # eight/six, seven relay scenarios in six methods, and ten review-r3 scenarios in four methods
    # (F1 two, F2 native four, F2 typed Stop three, F4 one), plus the observed/real-write pair. — Claude Opus 5.5; GPT-6.1 Sol
    def test_exact_scenarios_methods_and_independent_review_totals(self):
        result = contract.validate_receipts(self.payloads)
        self.assertEqual((result['scenarios'], result['methods']), (27, 17))
        self.assertEqual(result['totals'], dict(selectorCalls=20, startedRoots=45, startCueRequests=45, playedFakeCues=45, sinkRoots=1,
                                                relayStatusCalls=15, relayStopCalls=6, nativeRouteCalls=7, nativeOutputWrites=2))
        self.assertEqual(len(set(contract.SELECTORS)), 17)

    def test_native_route_and_write_counts_must_match_row(self):
        native = next(row for row in contract.SCENARIOS if row.native_routes)
        for field in ('nativeRouteCalls', 'nativeOutputWrites'):
            for change in ((-1, 1) if field == 'nativeRouteCalls' else (1,)):
                with self.subTest(field=field, change=change):
                    data = copy.deepcopy(self.payloads)
                    data[native.identifier][field] += change
                    with self.assertRaisesRegex(ValueError, 'native router'): contract.validate_receipts(data)

    def test_relay_status_and_stop_counts_must_match_row(self):
        relay = next(row for row in contract.SCENARIOS if row.relay_stops)
        for field in ('relayStatusCalls', 'relayStopCalls'):
            for change in (-1, 1):
                with self.subTest(field=field, change=change):
                    data = copy.deepcopy(self.payloads)
                    data[relay.identifier][field] += change
                    with self.assertRaisesRegex(ValueError, 'status/Stop'): contract.validate_receipts(data)

    def test_zero_capture_refusals_is_valid_without_restart_probes(self):
        self.assertTrue(all(row['refusedCaptureStarts'] == 0 for row in self.payloads.values()))
        contract.validate_receipts(self.payloads)

    def test_missing_or_extra_scenario_is_refused(self):
        for extra in (False, True):
            with self.subTest(extra=extra):
                data = copy.deepcopy(self.payloads)
                if extra: data['speaker-owner-unreviewed'] = copy.deepcopy(self.first)
                else: del data[contract.SCENARIOS[-1].identifier]
                with self.assertRaisesRegex(ValueError, 'declared'): contract.validate_receipts(data)

    def test_missing_or_unknown_receipt_key_is_refused(self):
        for extra in (False, True):
            with self.subTest(extra=extra):
                data = copy.deepcopy(self.payloads)
                row = data[contract.SCENARIOS[0].identifier]
                if extra: row['unreviewedCounter'] = 0
                else: del row['bodyThrew']
                with self.assertRaisesRegex(ValueError, 'field'): contract.validate_receipts(data)

    def test_every_field_is_integer_not_bool_float_string_or_negative(self):
        for field in contract.RECEIPT_FIELDS:
            for value in (False, 0.0, '0', -1):
                with self.subTest(field=field, value=value):
                    data = copy.deepcopy(self.payloads)
                    data[contract.SCENARIOS[0].identifier][field] = value
                    with self.assertRaisesRegex(ValueError, 'integer'): contract.validate_receipts(data)

    def test_all_ten_forbidden_counters_are_zero(self):
        self.assertEqual(len(contract.FORBIDDEN_COUNTERS), 10)
        for field in contract.FORBIDDEN_COUNTERS:
            with self.subTest(field=field):
                data = copy.deepcopy(self.payloads)
                data[contract.SCENARIOS[0].identifier][field] = 1
                with self.assertRaisesRegex(ValueError, 'forbidden'): contract.validate_receipts(data)

    def test_fake_calls_and_actual_owner_calls_each_must_match_row(self):
        for field in ('fakeSelectorCalls', 'speakerOwnerInvocations'):
            data = copy.deepcopy(self.payloads)
            data[contract.SCENARIOS[0].identifier][field] += 1
            with self.assertRaisesRegex(ValueError, 'invocation'): contract.validate_receipts(data)

    def test_start_request_and_played_cue_each_must_match_row(self):
        for field in ('startedRoots', 'startCueRequests', 'playedFakeCues'):
            for change in (-1, 1):
                with self.subTest(field=field, change=change):
                    data = copy.deepcopy(self.payloads)
                    data[contract.SCENARIOS[0].identifier][field] += change
                    with self.assertRaisesRegex(ValueError, 'start cue'): contract.validate_receipts(data)

    def test_sink_count_is_per_scenario_not_only_total(self):
        data = copy.deepcopy(self.payloads)
        data[contract.SCENARIOS[0].identifier]['sinkRoots'] = 1
        data[contract.SCENARIOS[-1].identifier]['sinkRoots'] = 0
        with self.assertRaisesRegex(ValueError, 'sink'): contract.validate_receipts(data)

    def test_executed_body_continuations_and_two_dismissals_are_required(self):
        for field, value in [('executed', 0), ('bodyThrew', 1), ('pendingSelectorContinuations', 1), ('teardownDismissals', 1)]:
            data = copy.deepcopy(self.payloads)
            data[contract.SCENARIOS[0].identifier][field] = value
            with self.assertRaisesRegex(ValueError, 'incomplete'): contract.validate_receipts(data)

    def test_six_fixed_mutations_use_same_validator_and_preserve_input(self):
        before = copy.deepcopy(self.payloads)
        self.assertEqual(contract.mutation_proof(self.payloads), 6)
        self.assertEqual(self.payloads, before)
        with patch.object(contract, 'validate_receipts', return_value={}):
            with self.assertRaisesRegex(ValueError, 'deliberately broken actual payload'): contract.mutation_proof(self.payloads)


class LogTests(unittest.TestCase):
    def test_exact_objc_methods_pass(self):
        contract.validate_log(passing_log())

    def test_swift_style_names_pass_same_closed_selection(self):
        text = passing_log()
        for selector in contract.SELECTORS:
            _, method = selector.split('/')
            text = text.replace('-[' + contract.CLASS + ' ' + method + ']', contract.CLASS + '.' + method)
        contract.validate_log(text)

    def test_skip_failed_method_missing_method_or_wrong_total_fail(self):
        wrong_total = passing_log().replace(f'Executed {len(contract.SELECTORS)} tests', f'Executed {len(contract.SELECTORS) - 1} tests')
        self.assertNotEqual(wrong_total, passing_log(), 'The wrong-total witness must really change the log')
        variants = [passing_log().replace('passed', 'skipped', 1), passing_log().replace('passed', 'failed', 1),
                    '\n'.join(passing_log().splitlines()[2:]), wrong_total]
        for text in variants:
            with self.assertRaises(ValueError): contract.validate_log(text)

    def test_duplicate_or_extra_test_case_fails_even_with_good_summary(self):
        extra = f"Test Case '-[{contract.CLASS} testUnreviewed]' passed (0.1 seconds).\n"
        for text in (passing_log() + passing_log(), passing_log() + extra):
            with self.assertRaises(ValueError): contract.validate_log(text)

    def test_foreign_class_containing_expected_name_is_not_a_match(self):
        with self.assertRaisesRegex(ValueError, 'class/selector'):
            contract.validate_log(passing_log().replace(contract.CLASS, 'Other' + contract.CLASS))


class FileAndSourceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='speaker-owner-pure-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.root.chmod(0o700)

    def profile(self) -> Path:
        profile = self.root / 'fresh-profile'
        profile.mkdir(mode=0o700)
        marker = profile / 'control-fixture-owner'
        marker.touch(mode=0o600)
        for scenario in contract.SCENARIOS:
            path = contract.receipt_path(profile, scenario)
            path.write_text(json.dumps(valid_payloads()[scenario.identifier]))
            path.chmod(0o600)
        (profile / contract.LOG_NAME).write_text(passing_log())
        (profile / contract.LOG_NAME).chmod(0o600)
        return profile

    def sources(self) -> dict[str, object]:
        for name in contract.SOURCE_PATHS:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('inert reviewed source: ' + name)
        return contract.source_snapshot(self.root)

    def product(self) -> Path:
        bin_path = self.root / 'bin'
        executable = bin_path / 'AgentControlIntegrationTests.xctest/Contents/MacOS/AgentControlIntegrationTests'
        executable.parent.mkdir(parents=True)
        executable.write_bytes(struct.pack('<IIII', 0xFEEDFACF, 0x0100000C, 0, 8))
        executable.chmod(0o700)
        (executable.parent.parent / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': 'AgentControlIntegrationTests'}))
        return bin_path

    def test_actual_directory_payloads_pass_and_mutations_are_refused(self):
        profile = self.profile()
        result = contract.validate_run(profile, profile / contract.LOG_NAME)
        self.assertEqual(result['brokenActualPayloadsRefused'], 6)

    def test_missing_extra_stale_or_symlink_receipts_fail(self):
        profile = self.profile()
        path = contract.receipt_path(profile, contract.SCENARIOS[0])
        original = path.read_bytes()
        path.unlink()
        with self.assertRaisesRegex(ValueError, 'declared fresh'): contract.read_receipts(profile)
        path.write_bytes(original); path.chmod(0o600)
        os.utime(path, (1, 1))
        with self.assertRaisesRegex(ValueError, 'predates'): contract.read_receipts(profile)
        path.unlink()
        original_path = self.root / 'elsewhere.json'; original_path.write_bytes(original)
        path.symlink_to(original_path)
        with self.assertRaisesRegex(ValueError, 'real owned'): contract.read_receipts(profile)

    def test_public_or_other_profile_log_refused(self):
        profile = self.profile()
        (profile / contract.LOG_NAME).chmod(0o644)
        with self.assertRaisesRegex(ValueError, 'private'): contract.validate_run(profile, profile / contract.LOG_NAME)
        with self.assertRaisesRegex(ValueError, 'fresh profile'): contract.validate_run(profile, self.root / 'other.log')

    def test_extra_scenario_receipt_file_is_refused(self):
        profile = self.profile()
        extra = profile / (contract.RECEIPT_PREFIX + '-speaker-owner-unreviewed.json')
        extra.write_text('{}'); extra.chmod(0o600)
        with self.assertRaisesRegex(ValueError, 'declared fresh'): contract.read_receipts(profile)

    def test_source_changes_unknown_pins_and_boolean_version_refused(self):
        pins = self.sources()
        contract.validate_sources(pins, self.root)
        for value in (dict(pins, version=True), dict(pins, unreviewed=True)):
            with self.assertRaises(ValueError): contract.validate_sources(value, self.root)
        (self.root / contract.SOURCE_PATHS[0]).write_text('changed source')
        with self.assertRaisesRegex(ValueError, 'source pins changed'): contract.validate_sources(pins, self.root)

    def test_validated_prebuilt_product_and_hash_drift(self):
        pins = self.sources()
        bin_path = self.product()
        binding = contract.bind_prebuilt(pins, bin_path, self.root)
        self.assertEqual(contract.verify_prebuilt(binding, self.root), bin_path / 'AgentControlIntegrationTests.xctest')
        executable = Path(binding['bundle']) / 'Contents/MacOS/AgentControlIntegrationTests'
        executable.write_bytes(executable.read_bytes() + b'changed')
        with self.assertRaisesRegex(ValueError, 'identity changed'): contract.verify_prebuilt(binding, self.root)

    def test_no_subprocess_or_native_execution_in_contract(self):
        import subprocess
        with patch.object(subprocess, 'Popen', side_effect=AssertionError('No native process')):
            contract.validate_receipts(valid_payloads())
            contract.validate_log(passing_log())
            contract.mutation_proof(valid_payloads())
            pins = self.sources()
            binding = contract.bind_prebuilt(pins, self.product(), self.root)
            contract.verify_prebuilt(binding, self.root)


if __name__ == '__main__':
    unittest.main()
