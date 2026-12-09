#!/usr/bin/env python3
"""H Chat filesystem fixtures adapted from Model Bar Tests/install_app_test.py at6564dda.
Run python3 .agents/skills/hello-chat/scripts/test-install-staging.py; no real app,
Quit, signing, release, audio or UI action is generated. — GPT-6.1 Sol
"""
import importlib.util
import contextlib
import io
import json
import os
import sys
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("install_app", Path(__file__).with_name("install-staging.py"))
assert spec is not None and spec.loader is not None
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class InstallTransactionTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory(suffix=".noindex")
        self.root = Path(self.scratch.name)
        self.candidate = self.root / "candidate.app"
        self.installed = self.root / "Applications/HelloChat.app"
        self.staging = self.root / "replacement"
        self.work = self.staging / "HChat.noindex"
        self.record = self.root / "state/transaction.json"
        for app, value in [(self.candidate, "new"), (self.installed, "old")]:
            app.mkdir(parents=True)
            (app / "version").write_text(value)
        self.events = []

    def tearDown(self):
        self.scratch.cleanup()

    def install(self, verify=lambda app: None, copy=shutil.copytree, prepare=lambda: None, stop=lambda: None, retire=None, resume=None):
        for path in [self.candidate, self.installed, self.staging]:
            self.assertTrue(path.is_relative_to(self.root))
        installer.install_transaction(self.candidate, self.installed, copy, prepare, verify, stop,
                                      resume or (lambda app: self.events.append((app / "version").read_text())),
                                      transaction_record=self.record, allocate_staging=self.allocate_staging,
                                      applications_roots=(self.root / "Applications",), retire_preparation=retire)

    def test_success_does_not_retire_adopted_model(self):
        self.install(retire=lambda: self.fail("successful installed worker belongs to the new app"))

    def test_preparation_failure_retires_before_removing_staged_source(self):
        def refuse():
            raise RuntimeError("busy")
        def retire():
            self.assertEqual((self.work / self.installed.name / "version").read_text(), "new")
            self.assertEqual((self.installed / "version").read_text(), "old")
            self.events.append("retired")
        with self.assertRaisesRegex(RuntimeError, "busy"):
            self.install(prepare=refuse, retire=retire)
        self.assertEqual(self.events, ["retired"])
        self.assertFalse(self.staging.exists())

    def test_failed_candidate_restores_before_retiring_preparation(self):
        helper_identity = None
        def file_identity(path):
            facts = path.lstat()
            return facts.st_dev, facts.st_ino
        def failed(app):
            nonlocal helper_identity
            helper_identity = file_identity(app / "version")
            raise RuntimeError("not ready")
        def resume(app):
            self.assertEqual((app / "version").read_text(), "old")
            self.assertEqual(file_identity(self.work / self.installed.name / "version"), helper_identity)
            self.events.append("old")
        def retire():
            self.assertEqual(self.events, ["old"])
            self.assertEqual((self.installed / "version").read_text(), "old")
            self.assertEqual(file_identity(self.work / self.installed.name / "version"), helper_identity)
            self.events.append("retired")
        with self.assertRaisesRegex(RuntimeError, "not ready"):
            self.install(verify=failed, retire=retire, resume=resume)
        self.assertEqual(self.events, ["old", "retired"])

    def test_postswap_retirement_refusal_keeps_exact_staged_helper(self):
        def failed(app):
            raise RuntimeError("not ready")
        def unconfirmed():
            raise RuntimeError("worker exit unconfirmed")
        with self.assertRaisesRegex(RuntimeError, "worker exit unconfirmed"):
            self.install(verify=failed, retire=unconfirmed)
        state = json.loads(self.record.read_text())
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertEqual(installer.directory_identity(self.work / self.installed.name), state["incoming"])
        self.assertEqual((self.work / self.installed.name / "version").read_text(), "new")
        self.assertEqual(self.events, ["old"])
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install(retire=lambda: self.events.append("retired"))
        self.assertEqual(self.events, ["old", "retired"])
        self.assertEqual(json.loads(self.record.read_text()), {})
        self.assertFalse(self.staging.exists())

    def test_postswap_restore_refuses_occupied_staged_slot(self):
        self.interrupt("placed")
        staged = self.work / self.installed.name
        staged.mkdir()
        (staged / "foreign").write_text("keep")
        raw = self.record.read_bytes()
        with self.assertRaises(RuntimeError):
            self.install()
        self.assertEqual(self.record.read_bytes(), raw)
        self.assertEqual((self.installed / "version").read_text(), "new")
        self.assertEqual((self.work / "outgoing.app/version").read_text(), "old")
        self.assertEqual((staged / "foreign").read_text(), "keep")

    def test_postswap_restore_refuses_symlink_staged_slot(self):
        self.interrupt("placed")
        foreign = self.root / "foreign"
        foreign.mkdir()
        staged = self.work / self.installed.name
        staged.symlink_to(foreign, target_is_directory=True)
        raw = self.record.read_bytes()
        with self.assertRaises(RuntimeError):
            self.install()
        self.assertEqual(self.record.read_bytes(), raw)
        self.assertTrue(staged.is_symlink())
        self.assertEqual((self.installed / "version").read_text(), "new")

    def test_reentry_after_inverse_rename_restores_before_retiring(self):
        self.interrupt("placed")
        state = json.loads(self.record.read_text())
        staged = self.work / self.installed.name
        self.installed.rename(staged)
        def retire():
            self.assertEqual((self.installed / "version").read_text(), "old")
            self.assertEqual(installer.directory_identity(staged), state["incoming"])
            self.events.append("retired")
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install(retire=retire)
        self.assertEqual(self.events, ["old", "retired"])
        self.assertEqual(json.loads(self.record.read_text()), {})
        self.assertFalse(self.staging.exists())

    def test_unconfirmed_retirement_preserves_staging_and_reconciles_on_reentry(self):
        def refuse():
            raise RuntimeError("busy")
        def unconfirmed():
            raise RuntimeError("worker exit unconfirmed")
        with self.assertRaisesRegex(RuntimeError, "worker exit unconfirmed"):
            self.install(prepare=refuse, retire=unconfirmed)
        self.assertTrue(self.work.exists())
        self.assertTrue(json.loads(self.record.read_text()))
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install(retire=lambda: self.events.append("retired"))
        self.assertEqual(self.events, ["retired"])
        self.assertFalse(self.staging.exists())

    def test_interrupted_preparation_retires_before_cleanup(self):
        self.interrupt("staged")
        def retire():
            self.assertTrue(self.work.exists())
            self.events.append("retired")
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install(retire=retire)
        self.assertEqual(self.events, ["retired"])

    def test_interrupted_verified_install_keeps_adopted_worker(self):
        self.interrupt("verified")
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install(retire=lambda: self.fail("never cancel the successfully adopted worker"))

    def allocate_staging(self, installed):
        self.staging.mkdir()
        return self.staging

    def verify_running(self, verify=lambda app: None):
        installer.verify_running_transaction(self.installed, verify, transaction_record=self.record,
                                             applications_roots=(self.root / "Applications",))

    def test_late_verification_keeps_placed_candidate_and_journal_inode(self):
        self.interrupt("placed")
        identity = self.record.stat().st_ino
        def verify(app):
            self.assertEqual((app / "version").read_text(), "new")
            self.assertTrue((self.work / "outgoing.app").is_dir())
            self.events.append("verified")
        self.verify_running(verify)
        self.assertEqual(self.events, ["verified"])
        self.assertEqual(self.record.stat().st_ino, identity)
        self.assertEqual(json.loads(self.record.read_text()), {})
        self.assertFalse(self.staging.exists())
        self.assertEqual((self.installed / "version").read_text(), "new")

    def test_late_verification_failure_preserves_recovery(self):
        self.interrupt("placed")
        raw = self.record.read_bytes()
        def refuse(app):
            raise RuntimeError("settings changed")
        with self.assertRaisesRegex(RuntimeError, "settings changed"):
            self.verify_running(refuse)
        self.assertEqual(self.record.read_bytes(), raw)
        self.assertEqual((self.work / "outgoing.app/version").read_text(), "old")

    def test_late_verification_refuses_unplaced_or_verified_record(self):
        for phase in ("staged", "verified"):
            with self.subTest(phase=phase):
                self.interrupt(phase)
                raw = self.record.read_bytes()
                with self.assertRaises(RuntimeError):
                    self.verify_running(lambda app: self.fail("must refuse before callback"))
                self.assertEqual(self.record.read_bytes(), raw)
                shutil.rmtree(self.staging)
                self.record.unlink()
                if phase == "staged":
                    shutil.rmtree(self.installed)
                    self.installed.mkdir()
                    (self.installed / "version").write_text("old")

    def test_late_verification_rechecks_identity_after_callback(self):
        self.interrupt("placed")
        raw = self.record.read_bytes()
        def change(app):
            app.rename(self.root / "moved.app")
            app.mkdir()
        with self.assertRaisesRegex(RuntimeError, "changed externally"):
            self.verify_running(change)
        self.assertEqual(self.record.read_bytes(), raw)
        self.assertTrue((self.work / "outgoing.app").is_dir())

    def test_late_verification_refuses_foreign_staged_copy(self):
        self.interrupt("placed")
        (self.work / self.installed.name).mkdir()
        with self.assertRaises(RuntimeError):
            self.verify_running(lambda app: self.fail("must refuse before callback"))

    def test_late_verification_retains_exclusive_journal_lock(self):
        self.interrupt("placed")
        with self.record.open() as journal:
            installer.fcntl.flock(journal, installer.fcntl.LOCK_EX | installer.fcntl.LOCK_NB)
            with self.assertRaises(BlockingIOError):
                self.verify_running(lambda app: self.fail("must not verify concurrently"))

    def test_success_discards_outgoing_bundle_and_entire_staging_root(self):
        def verify(app):
            self.assertEqual((app / "version").read_text(), "new")
            self.assertEqual((self.work / "outgoing.app/version").read_text(), "old")
        self.install(verify)
        self.assertFalse(self.staging.exists())
        self.assertEqual(list(self.installed.parent.iterdir()), [self.installed])
        self.assertEqual((self.installed / "version").read_text(), "new")

    def test_failed_verification_restores_old_app_and_discards_staging(self):
        def verify(app):
            raise RuntimeError("launch not confirmed")
        with self.assertRaisesRegex(RuntimeError, "launch not confirmed"):
            self.install(verify)
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertEqual(self.events, ["old"])
        self.assertFalse(self.staging.exists())

    def test_copy_failure_keeps_current_app_and_cleans_partial_candidate(self):
        def copy(source, target):
            target.mkdir()
            raise OSError("copy failed")
        with self.assertRaisesRegex(OSError, "copy failed"):
            self.install(copy=copy)
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertFalse(self.staging.exists())

    def test_preparation_refusal_keeps_current_app(self):
        def prepare():
            raise RuntimeError("busy")
        with self.assertRaisesRegex(RuntimeError, "busy"):
            self.install(prepare=prepare)
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertFalse(self.staging.exists())
        self.assertEqual(self.events, [])

    def test_existing_staging_owner_is_preserved(self):
        self.staging.mkdir()
        owned = self.staging / "another-owner.txt"
        owned.write_text("keep")
        with self.assertRaises(FileExistsError):
            self.install()
        self.assertEqual(owned.read_text(), "keep")
        self.assertEqual((self.installed / "version").read_text(), "old")

    def test_foreign_file_arriving_during_install_is_preserved(self):
        def verify(app):
            (self.staging / "user-notes.txt").write_text("keep")
        with contextlib.redirect_stderr(io.StringIO()):
            self.install(verify)
        self.assertEqual((self.staging / "user-notes.txt").read_text(), "keep")
        self.assertFalse((self.work / "outgoing.app").exists())
        self.assertEqual((self.installed / "version").read_text(), "new")

    def test_failed_outgoing_rename_resumes_existing_app(self):
        original_rename = Path.rename
        def rename(path, target):
            if path == self.installed:
                raise PermissionError("cannot replace")
            return original_rename(path, target)
        with patch.object(Path, "rename", rename):
            with self.assertRaisesRegex(PermissionError, "cannot replace"):
                self.install()
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertEqual(self.events, ["old"])
        self.assertFalse(self.staging.exists())

    def test_first_install_failure_does_not_leave_failed_candidate(self):
        shutil.rmtree(self.installed)
        def verify(app):
            raise RuntimeError("failed first launch")
        with self.assertRaisesRegex(RuntimeError, "failed first launch"):
            self.install(verify)
        self.assertFalse(self.installed.exists())
        self.assertFalse(self.staging.exists())

    def test_unresolved_stop_preserves_only_active_recovery_transaction(self):
        def verify(app):
            raise RuntimeError("failed launch")
        def stop():
            raise RuntimeError("still running")
        with self.assertRaisesRegex(RuntimeError, "still running"):
            self.install(verify, stop=stop)
        self.assertEqual((self.work / "outgoing.app/version").read_text(), "old")
        self.assertEqual((self.installed / "version").read_text(), "new")

    def test_staging_inside_applications_refuses_before_preparation(self):
        unsafe = self.installed.parent / "unsafe.noindex"
        unsafe.mkdir()
        with patch.object(self, "allocate_staging", return_value=unsafe):
            with self.assertRaisesRegex(RuntimeError, "inside Applications"):
                self.install(prepare=lambda: self.fail("must not prepare"))
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertEqual(list(unsafe.iterdir()), [])

    def test_cross_volume_staging_refuses_before_preparation(self):
        original_stat = Path.stat
        def stat(path, *args, **kwargs):
            result = original_stat(path, *args, **kwargs)
            if path == self.staging:
                fields = list(result)
                fields[2] += 1
                return os.stat_result(fields)
            return result
        with patch.object(Path, "stat", stat):
            with self.assertRaisesRegex(RuntimeError, "different filesystem"):
                self.install(prepare=lambda: self.fail("must not prepare"))
        self.assertEqual((self.installed / "version").read_text(), "old")

    def test_native_failure_uses_unique_verified_fallback(self):
        def unavailable(installed):
            raise RuntimeError("native failed")
        with contextlib.redirect_stderr(io.StringIO()):
            first = installer.create_staging_directory(self.installed, native_allocator=unavailable,
                fallback_parents=(self.root,), applications_roots=(self.root / "Applications",))
            second = installer.create_staging_directory(self.installed, native_allocator=unavailable,
                fallback_parents=(self.root,), applications_roots=(self.root / "Applications",))
        self.assertNotEqual(first, second)
        for path in (first, second):
            self.assertTrue(path.is_relative_to(self.root))
            self.assertFalse(path.is_relative_to(self.installed.parent))
            self.assertEqual(path.stat().st_dev, self.installed.parent.stat().st_dev)
            path.rmdir()

    def test_no_safe_fallback_refuses(self):
        def unavailable(installed):
            raise RuntimeError("native failed")
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaisesRegex(RuntimeError, "No safe temporary directory"):
                installer.create_staging_directory(self.installed, native_allocator=unavailable,
                    fallback_parents=(self.installed.parent,),
                    applications_roots=(self.root / "Applications",))
        self.assertEqual((self.installed / "version").read_text(), "old")

    def test_external_installed_replacement_is_preserved(self):
        foreign = self.root / "foreign.app"
        foreign.mkdir()
        (foreign / "version").write_text("foreign")
        def verify(app):
            app.rename(self.root / "displaced-candidate.app")
            foreign.rename(app)
            raise RuntimeError("external change")
        with self.assertRaisesRegex(RuntimeError, "changed externally"):
            self.install(verify)
        self.assertEqual((self.installed / "version").read_text(), "foreign")
        self.assertEqual((self.work / "outgoing.app/version").read_text(), "old")

    def interrupt(self, phase):
        # A real process exit releases the flock while preserving the transaction's actual files.
        pid = os.fork()
        if pid == 0:
            try:
                if phase == "verified":
                    installer.clean_transaction = lambda *args: os._exit(73)
                self.install(verify=lambda app: os._exit(73) if phase == "placed" else None,
                             prepare=lambda: os._exit(73) if phase == "staged" else None)
            except BaseException:
                os._exit(74)
            os._exit(75)
        _, status = os.waitpid(pid, 0)
        self.assertEqual(os.waitstatus_to_exitcode(status), 73)

    def test_interrupted_before_swap_cleans_recorded_staging_on_next_run(self):
        self.interrupt("staged")
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install()
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertFalse(self.staging.exists())
        self.assertEqual(json.loads(self.record.read_text()), {})
        self.install()
        self.assertEqual((self.installed / "version").read_text(), "new")

    def test_interrupted_unverified_swap_restores_original_on_next_run(self):
        self.interrupt("placed")
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install()
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertEqual(self.events, ["old"])
        self.assertFalse(self.staging.exists())

    def test_interrupted_verified_install_only_cleans_outgoing_copy(self):
        self.interrupt("verified")
        with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
            self.install()
        self.assertEqual((self.installed / "version").read_text(), "new")
        self.assertFalse(self.staging.exists())

    def test_reentry_refuses_when_original_or_installed_identity_changed(self):
        self.interrupt("placed")
        outgoing = self.work / "outgoing.app"
        outgoing.rename(self.root / "original-moved.app")
        shutil.copytree(self.root / "original-moved.app", outgoing)
        with self.assertRaisesRegex(RuntimeError, "changed externally"):
            self.install()
        self.assertEqual((self.installed / "version").read_text(), "new")
        self.assertTrue(self.record.read_text())

    def test_missing_original_never_deletes_last_remaining_installed_app(self):
        self.interrupt("placed")
        (self.work / "outgoing.app").rename(self.root / "original-moved.app")
        with self.assertRaisesRegex(RuntimeError, "changed externally"):
            self.install()
        self.assertEqual((self.installed / "version").read_text(), "new")
        self.assertTrue(self.record.read_text())

    def test_interruption_after_owned_work_removed_keeps_foreign_root_files(self):
        self.interrupt("verified")
        state = json.loads(self.record.read_text())
        shutil.rmtree(self.work)
        foreign = self.staging / "foreign.txt"
        foreign.write_text("keep")
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaisesRegex(RuntimeError, "Interrupted installation reconciled"):
                self.install()
        self.assertEqual(foreign.read_text(), "keep")
        self.assertEqual((self.installed / "version").read_text(), "new")
        self.assertEqual(json.loads(self.record.read_text()), {})

    def test_interrupted_foreign_current_app_is_not_stopped(self):
        self.interrupt("placed")
        self.installed.rename(self.root / "displaced-incoming.app")
        foreign = self.root / "external.app"
        foreign.mkdir()
        (foreign / "version").write_text("foreign")
        foreign.rename(self.installed)
        with self.assertRaisesRegex(RuntimeError, "changed externally"):
            self.install(prepare=lambda: self.fail("must not stop a foreign app"))
        self.assertEqual((self.installed / "version").read_text(), "foreign")
        self.assertEqual((self.work / "outgoing.app/version").read_text(), "old")

    def test_interrupted_partial_copy_is_preserved_as_unknown(self):
        pid = os.fork()
        if pid == 0:
            def partial_copy(source, target):
                target.mkdir()
                (target / "partial").write_text("incomplete")
                os._exit(73)
            self.install(copy=partial_copy)
            os._exit(74)
        _, status = os.waitpid(pid, 0)
        self.assertEqual(os.waitstatus_to_exitcode(status), 73)
        with self.assertRaisesRegex(RuntimeError, "Unrecorded copy preserved"):
            self.install(prepare=lambda: self.fail("must not prepare"))
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertEqual((self.work / self.installed.name / "partial").read_text(), "incomplete")

    def test_live_transaction_lock_refuses_another_installer(self):
        def verify(app):
            with self.assertRaises(BlockingIOError):
                self.install()
        self.install(verify)
        self.assertEqual((self.installed / "version").read_text(), "new")

    def test_public_record_parent_refuses_before_allocating(self):
        self.record.parent.mkdir(mode=0o755)
        # Make the fixture public even under a private worker umask. — GPT-6.1 Sol
        self.record.parent.chmod(0o755)
        with self.assertRaisesRegex(RuntimeError, "private and owned"):
            self.install(prepare=lambda: self.fail("must not quit"))
        self.assertFalse(self.staging.exists())

    def test_symlink_record_refuses_without_touching_target(self):
        self.record.parent.mkdir(mode=0o700)
        target = self.root / "foreign-record"
        target.write_text("keep")
        self.record.symlink_to(target)
        with self.assertRaises(OSError):
            self.install()
        self.assertEqual(target.read_text(), "keep")
        self.assertFalse(self.staging.exists())

    @unittest.skipUnless(sys.platform == "darwin", "Foundation is macOS-only")
    def test_actual_native_allocator_uses_destination_volume_outside_applications(self):
        roots = (Path("/Applications"), Path.home() / "Applications", self.installed.parent)
        allocated = installer.create_staging_directory(self.installed, fallback_parents=(),
                                                       applications_roots=roots)
        try:
            self.assertTrue(allocated.is_absolute())
            self.assertTrue(allocated.is_dir())
            self.assertEqual(allocated.stat().st_dev, self.installed.parent.stat().st_dev)
            self.assertFalse(any(allocated.resolve().is_relative_to(root.resolve()) for root in roots))
            controlled = allocated / "fixture.noindex"
            controlled.mkdir()
            controlled.rmdir()
        finally:
            allocated.rmdir()


if __name__ == "__main__":
    unittest.main()
