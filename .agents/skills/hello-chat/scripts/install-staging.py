#!/usr/bin/env python3
"""H Chat's app-owned temporary swap boundary, imported by its guarded local installer.
Extraction/adaptation of Model Bar scripts/install-app.py at6564dda1207ac465c797e080009a353fefdc46c8.
Only allocation/ownership/mechanical rename is reused; caller-owned native Quit,
97-operation catalogue, FIFO, signatures, preferences and readiness remain mandatory.
This module has no CLI and cannot independently quit, launch or install H Chat. — GPT-6.1 Sol
"""
from __future__ import annotations

import errno
import fcntl
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
from collections.abc import Callable
from typing import TypedDict


class TransactionState(TypedDict):
    """Ownership needed to reconcile this install, not a retained release archive. — GPT-6.1 Sol"""
    version: int
    installed: str
    root: str
    root_identity: list[int] | None
    work_identity: list[int] | None
    before: list[int] | None
    incoming: list[int] | None
    verified: bool


def install_transaction(
    candidate: Path,
    installed: Path,
    copy_app: Callable[[Path, Path], None],
    prepare_replacement: Callable[[], None],
    verify_installed: Callable[[Path], None],
    stop_failed_candidate: Callable[[], None],
    resume_restored_app: Callable[[Path], None],
    *,
    transaction_record: Path,
    allocate_staging: Callable[[Path], Path] | None = None,
    applications_roots: tuple[Path, ...] | None = None,
    retire_preparation: Callable[[], None] | None = None,
) -> None:
    """Replace through owned native staging; reconcile interruptions before reuse. — GPT-6.1 Sol"""
    applications_roots = applications_roots or (Path("/Applications"), Path.home() / "Applications")
    transaction_record.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    record_parent = transaction_record.parent.lstat()
    if transaction_record.parent.is_symlink() or record_parent.st_uid != os.getuid() or record_parent.st_mode & 0o077:
        raise RuntimeError("Installer record parent must be private and owned")
    descriptor = os.open(transaction_record, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "r+") as journal:
        metadata = os.fstat(journal.fileno())
        if not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid() or metadata.st_mode & 0o077:
            raise RuntimeError("Installer record must be a private owned regular file")
        # Keep one inode locked even when empty; deleting a lock can admit a second installer.
        fcntl.flock(journal, fcntl.LOCK_EX | fcntl.LOCK_NB)

        def save(state: TransactionState | dict) -> None:
            journal.seek(0)
            json.dump(state, journal)
            journal.truncate()
            journal.flush()
            os.fsync(journal.fileno())

        previous = journal.read()
        if previous:
            state = json.loads(previous)
            if state:
                reconcile_transaction(state, installed, applications_roots, prepare_replacement,
                                      stop_failed_candidate, resume_restored_app, retire_preparation)
                save({})
                # Recovery changes the baseline captured by main. Validate it anew on the next run.
                raise RuntimeError("Interrupted installation reconciled; rerun with the restored baseline")

        root = (allocate_staging or create_staging_directory)(installed)
        validate_staging_directory(root, installed, applications_roots)
        work = root / "HChat.noindex"
        work.mkdir(mode=0o700)
        staged = work / installed.name
        outgoing = work / "outgoing.app"
        state: TransactionState = {"version": 1, "installed": str(installed.resolve()), "root": str(root),
                 "root_identity": directory_identity(root), "work_identity": directory_identity(work),
                 "before": directory_identity(installed), "incoming": None, "verified": False}
        save(state)
        prepared = False
        try:
            copy_app(candidate, staged)
            state["incoming"] = directory_identity(staged)
            save(state)
            prepare_replacement()
            prepared = True
            require_identity(root, state["root_identity"])
            require_identity(work, state["work_identity"])
            require_identity(installed, state["before"])
            require_identity(staged, state["incoming"])
            validate_staging_directory(root, installed, applications_roots)
            if installed.exists():
                installed.rename(outgoing)
            staged.rename(installed)
            verify_installed(installed)
            require_identity(installed, state["incoming"])
            state["verified"] = True
            save(state)
        except BaseException:
            # A synchronous copy failure still owns its partial app; a killed copy stays unknown.
            if state["incoming"] is None:
                state["incoming"] = directory_identity(staged)
                save(state)
            restore_transaction(state, installed, stop_failed_candidate, resume_restored_app,
                                resume_intact=prepared)
            # A prepared speech worker may still map the staged executable/model.
            # Restore the app normally, then require actual retirement before
            # deleting that worker's source. Unconfirmed cleanup keeps the journal.
            # Found and fixed during approved warm-update integration. — Codex
            if retire_preparation is not None:
                retire_preparation()
            clean_transaction(state, installed)
            save({})
            raise
        clean_transaction(state, installed)
        save({})


def verify_running_transaction(
    installed: Path, verify_running: Callable[[Path], None], *, transaction_record: Path,
    applications_roots: tuple[Path, ...] | None = None,
) -> None:
    """Finish a placed candidate after a caller verification error, without another app action."""
    roots = applications_roots or (Path("/Applications"), Path.home() / "Applications")
    parent = transaction_record.parent.lstat()
    if transaction_record.parent.is_symlink() or parent.st_uid != os.getuid() or parent.st_mode & 0o077:
        raise RuntimeError("Installer record parent must be private and owned")
    # Open only the existing journal. Never invent an adoption record or unlock by replacing it.
    descriptor = os.open(transaction_record, os.O_RDWR | os.O_NOFOLLOW)
    with os.fdopen(descriptor, "r+") as journal:
        metadata = os.fstat(journal.fileno())
        if not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid() or metadata.st_mode & 0o077:
            raise RuntimeError("Installer record must be a private owned regular file")
        fcntl.flock(journal, fcntl.LOCK_EX | fcntl.LOCK_NB)
        state = json.load(journal)
        if (state.get("version") != 1 or state.get("installed") != str(installed.resolve())
                or state.get("verified") is not False or state.get("incoming") is None
                or state["incoming"] == state.get("before")):
            raise RuntimeError("No placed unverified candidate owned by this transaction")

        def require_placed() -> None:
            current = transaction_record.lstat()
            if (current.st_dev, current.st_ino) != (metadata.st_dev, metadata.st_ino):
                raise RuntimeError("Installer journal changed externally")
            root = Path(state["root"])
            validate_staging_directory(root, installed, roots)
            require_identity(root, state["root_identity"])
            work = root / "HChat.noindex"
            require_identity(work, state["work_identity"])
            require_identity(installed, state["incoming"])
            require_identity(work / installed.name, None)
            require_identity(work / "outgoing.app", state["before"])

        require_placed()
        # The sole installer must rerun its complete already-running runtime/signature/settings/
        # call/readiness verifier from the original baseline. A receipt or PID alone is not enough.
        verify_running(installed)
        require_placed()
        state["verified"] = True
        journal.seek(0)
        json.dump(state, journal)
        journal.truncate()
        journal.flush()
        os.fsync(journal.fileno())
        clean_transaction(state, installed)
        journal.seek(0)
        json.dump({}, journal)
        journal.truncate()
        journal.flush()
        os.fsync(journal.fileno())


def reconcile_transaction(
    state: TransactionState, installed: Path, applications_roots: tuple[Path, ...],
    prepare_replacement: Callable[[], None], stop_failed_candidate: Callable[[], None],
    resume_restored_app: Callable[[Path], None],
    retire_preparation: Callable[[], None] | None = None,
) -> None:
    """Use recorded directory identities, never guessed paths, on interrupted re-entry. — GPT-6.1 Sol"""
    if state.get("version") != 1 or state.get("installed") != str(installed.resolve()):
        raise RuntimeError("Unrecognized installer ownership record; preserve it for recovery")
    root = Path(state["root"])
    if not root.exists():
        expected = state["incoming"] if state["verified"] else state["before"]
        require_identity(installed, expected)
        if not state["verified"] and retire_preparation is not None:
            retire_preparation()
        return  # No remaining staging, and the recorded installed state is intact.
    validate_staging_directory(root, installed, applications_roots)
    require_identity(root, state["root_identity"])
    work = root / "HChat.noindex"
    if not work.exists():
        expected = state["incoming"] if state["verified"] else state["before"]
        require_identity(installed, expected)
        if not state["verified"] and retire_preparation is not None:
            retire_preparation()
        remove_empty_staging_directory(root)
        return
    require_identity(work, state["work_identity"])
    outgoing = work / "outgoing.app"
    if state["verified"]:
        require_identity(installed, state["incoming"])
    elif outgoing.exists() or directory_identity(installed) != state["before"]:
        # Establish ownership before the busy/process callback can stop any current app.
        if state["before"] is not None:
            require_identity(outgoing, state["before"])
        current = directory_identity(installed)
        if current is not None:
            if state["incoming"] is None:
                raise RuntimeError("Unrecorded current app; preserve interrupted recovery")
            require_identity(installed, state["incoming"])
        prepare_replacement()  # Normal busy/process checks still apply to interrupted recovery.
        restore_transaction(state, installed, stop_failed_candidate, resume_restored_app)
    if not state["verified"] and retire_preparation is not None:
        retire_preparation()
    clean_transaction(state, installed)


def restore_transaction(
    state: TransactionState, installed: Path, stop_failed_candidate: Callable[[], None],
    resume_restored_app: Callable[[Path], None], *, resume_intact: bool = True,
) -> None:
    """Restore only the recorded original; leave changed or live copies untouched. — GPT-6.1 Sol"""
    work = Path(state["root"]) / "HChat.noindex"
    outgoing = work / "outgoing.app"
    if outgoing.exists():
        require_identity(outgoing, state["before"])
    current = directory_identity(installed)
    if current != state["before"]:
        if state["before"] is not None:
            require_identity(outgoing, state["before"])  # Never remove the only remaining app.
        if current is not None:
            if state["incoming"] is None:
                raise RuntimeError("Unrecorded installed app; preserve active recovery")
            require_identity(installed, state["incoming"])
            stop_failed_candidate()
            require_identity(installed, state["incoming"])
            # Keep the prepared speech helper's inode available until the
            # restored app authenticates retirement. Cleanup below owns deletion.
            # R3's real post-swap refusal exposed this ordering invariant. — Codex
            staged = work / installed.name
            require_identity(Path(state["root"]), state["root_identity"])
            require_identity(work, state["work_identity"])
            require_identity(staged, None)
            require_identity(installed, state["incoming"])
            installed.rename(staged)
            require_identity(staged, state["incoming"])
            require_identity(installed, None)
        if state["before"] is not None:
            require_identity(installed, None)
            require_identity(outgoing, state["before"])
            outgoing.rename(installed)
            require_identity(installed, state["before"])
    if installed.exists():
        require_identity(installed, state["before"])
        if resume_intact:
            resume_restored_app(installed)


def clean_transaction(state: TransactionState, installed: Path) -> None:
    """Remove only recorded app copies, retaining foreign files in either directory. — GPT-6.1 Sol"""
    root = Path(state["root"])
    require_identity(root, state["root_identity"])
    work = root / "HChat.noindex"
    require_identity(work, state["work_identity"])
    for path, identity in [(work / installed.name, state["incoming"]),
                           (work / "outgoing.app", state["before"])]:
        if path.exists() or path.is_symlink():
            if identity is None:
                raise RuntimeError(f"Unrecorded copy preserved for recovery: {path}")
            require_identity(path, identity)
            shutil.rmtree(path)
    for directory in (work, root):
        remove_empty_staging_directory(directory)


def remove_empty_staging_directory(directory: Path) -> None:
    """An unrecognized file is another owner's data, never installation rubbish. — GPT-6.1 Sol"""
    try:
        directory.rmdir()
    except OSError as error:
        if error.errno != errno.ENOTEMPTY:
            raise
        print(f"Preserved files from another owner in {directory}", file=sys.stderr)


def create_staging_directory(
    installed: Path, *, native_allocator: Callable[[Path], Path] | None = None,
    fallback_parents: tuple[Path, ...] | None = None,
    applications_roots: tuple[Path, ...] | None = None,
) -> Path:
    """Ask Foundation for this volume first; use a validated unique fallback only on failure. — GPT-6.1 Sol"""
    roots = applications_roots or (Path("/Applications"), Path.home() / "Applications")
    try:
        root = (native_allocator or native_replacement_directory)(installed)
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        print(f"Native replacement directory unavailable: {type(error).__name__}", file=sys.stderr)
        for parent in fallback_parents if fallback_parents is not None else (
            Path(tempfile.gettempdir()), Path.home() / "Library/Caches"
        ):
            try:
                validate_staging_directory(parent, installed, roots)
            except (OSError, RuntimeError):
                continue
            try:
                root = Path(tempfile.mkdtemp(prefix="HChat-", dir=parent))
            except OSError:
                continue
            validate_staging_directory(root, installed, roots)
            return root
        raise RuntimeError("No safe temporary directory on the destination filesystem") from error
    validate_staging_directory(root, installed, roots)
    return root


def native_replacement_directory(installed: Path) -> Path:
    """Use the system Foundation bridge without building or launching an app. — GPT-6.1 Sol"""
    script = '''ObjC.import("Foundation");
function run(args) {
    const error = Ref();
    const url = $.NSFileManager.defaultManager.URLForDirectoryInDomainAppropriateForURLCreateError(
        $.NSItemReplacementDirectory, $.NSUserDomainMask, $.NSURL.fileURLWithPath(args[0]), true, error);
    if (!url) throw Error("Foundation could not create a replacement directory");
    return ObjC.unwrap(url.path);
}'''
    appropriate = installed if installed.exists() else installed.parent
    result = subprocess.check_output(["/usr/bin/osascript", "-l", "JavaScript", "-e", script,
                                      str(appropriate.resolve())], text=True).strip()
    if not result:
        raise RuntimeError("Foundation returned no directory")
    return Path(result)


def validate_staging_directory(root: Path, installed: Path, applications_roots: tuple[Path, ...]) -> None:
    """Check the actual filesystem and resolved Applications boundaries before any swap. — GPT-6.1 Sol"""
    if root.is_symlink() or not root.is_dir():
        raise RuntimeError("Staging must be a real directory")
    resolved = root.resolve()
    if any(resolved.is_relative_to(path.resolve()) for path in applications_roots):
        raise RuntimeError("Staging is inside Applications")
    if root.stat().st_dev != installed.parent.stat().st_dev:
        raise RuntimeError("Staging is on a different filesystem")


def directory_identity(path: Path) -> list[int] | None:
    """Directory identity survives rename and detects replaced paths without following links. — GPT-6.1 Sol"""
    try:
        status = path.lstat()
    except FileNotFoundError:
        return None
    if path.is_symlink() or not path.is_dir():
        raise RuntimeError(f"Not an owned app directory: {path}")
    return [status.st_dev, status.st_ino]


def require_identity(path: Path, expected: list[int] | None) -> None:
    """Refuse external changes before deleting or moving an owned directory. — GPT-6.1 Sol"""
    if directory_identity(path) != expected:
        raise RuntimeError(f"Directory changed externally; preserve recovery at {path}")

