#!/usr/bin/env python3
"""Reproduce pinned model assets during packaging, never microphone capture.

Resources/SpeechModels.json is the single source for every model's repository,
revision, file hashes, optional measured sizes and which models the app bundles.
Only `bundled` models are packaged. The app downloads other models later, from
the same pins, into its private cache (SpeechModelDownloader.swift)."""
import argparse
import hashlib
import http.client
import json
import os
import pathlib
import re
import shutil
import ssl
import sys
import urllib.error
import urllib.request
import urllib.parse

MAX_DOWNLOAD_ATTEMPTS = 3
DOWNLOAD_CHUNK_BYTES = 64 * 1024 * 1024
MANIFEST_PATH = pathlib.Path(__file__).resolve().parents[1] / 'Resources/SpeechModels.json'
# The Swift catalog accepts exactly these keys. Keep both lists in step.
ENTRY_KEYS = {'repository', 'revision', 'subdirectory', 'files', 'sourcePaths', 'sizes'}
CATALOG_KEYS = {'id', 'bundled', 'variants'}
SAFE_PART = re.compile(r'[A-Za-z0-9._-]+')
REPOSITORY = re.compile(r'[A-Za-z0-9._-]+/[A-Za-z0-9._-]+')
REVISION = re.compile(r'[0-9a-f]{40}')
DIGEST = re.compile(r'[0-9a-f]{64}')


class ModelDownloadError(Exception):
    pass


class ModelIntegrityError(Exception):
    """A response that contradicts the pinned size. Retrying the same pin cannot fix it."""


def checksum(path):
    digest = hashlib.sha256()
    with path.open('rb') as source:
        while chunk := source.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def safe_relative(path):
    # Slash-separated, no empty/./.. parts, no backslashes or other unexpected characters.
    if not isinstance(path, str) or not path:
        return False
    return all(SAFE_PART.fullmatch(part) and part not in ('.', '..') for part in path.split('/'))


def entries(manifest):
    """Model ID -> pinned entry. The top-level object is the original parakeet320 entry,
    with the other models nested under `variants`."""
    root = {key: value for key, value in manifest.items() if key not in CATALOG_KEYS}
    models = {manifest.get('id'): root}
    for name, variant in manifest.get('variants', {}).items():
        if name in models:
            raise ValueError(f'Duplicate speech model ID {name}.')
        models[name] = variant
    return models


def validate(manifest):
    if not isinstance(manifest, dict) or not isinstance(manifest.get('id'), str):
        raise ValueError('SpeechModels.json must name its top-level model.')
    if not isinstance(manifest.get('variants', {}), dict):
        raise ValueError('Speech model variants must be an object.')
    models = entries(manifest)
    bundled = manifest.get('bundled')
    if (not isinstance(bundled, list) or not bundled or len(set(bundled)) != len(bundled)
            or not all(isinstance(name, str) for name in bundled) or set(bundled) - set(models)):
        raise ValueError('bundled must list each packaged model ID once.')
    for name, entry in models.items():
        if not isinstance(name, str) or not SAFE_PART.fullmatch(name) or name in ('.', '..'):
            raise ValueError('Invalid speech model ID.')
        if not isinstance(entry, dict) or set(entry) - ENTRY_KEYS:
            raise ValueError(f'Unknown key in speech model {name}.')
        if not isinstance(entry.get('repository'), str) or not REPOSITORY.fullmatch(entry['repository']):
            raise ValueError(f'Invalid repository for {name}.')
        if not isinstance(entry.get('revision'), str) or not REVISION.fullmatch(entry['revision']):
            raise ValueError(f'{name} must pin a full commit revision.')
        if not safe_relative(entry.get('subdirectory')):
            raise ValueError(f'Invalid subdirectory for {name}.')
        files = entry.get('files')
        if not isinstance(files, dict) or not files:
            raise ValueError(f'{name} must list its files.')
        for relative, digest in files.items():
            if not safe_relative(relative) or not isinstance(digest, str) or not DIGEST.fullmatch(digest):
                raise ValueError(f'Invalid pinned file in {name}.')
        sources = entry.get('sourcePaths', {})
        if not isinstance(sources, dict) or set(sources) - set(files) or not all(map(safe_relative, sources.values())):
            raise ValueError('Model source remap must name a pinned destination.')
        sizes = entry.get('sizes')
        if sizes is not None:
            if (not isinstance(sizes, dict) or set(sizes) != set(files)
                    or not all(type(size) is int and size > 0 for size in sizes.values())):
                raise ValueError(f'Sizes for {name} must give one positive byte count per pinned file.')
    return models


def transfer(url, temporary, label, progress, expected_size=None):
    # Long model responses were truncated with a correct prefix. HTTP ranges
    # bound each real transfer; matching offsets/lengths and the final file hash
    # remain mandatory. Never append a server's ignored or out-of-order range.
    offset, total = progress['offset'], progress['total']
    with temporary.open('r+b' if temporary.exists() else 'wb') as output:
        # Keep only complete ranges checked during this invocation. A failed
        # later range must not throw away hundreds of MB already received.
        output.seek(offset)
        output.truncate()
        while True:
            requested_end = offset + DOWNLOAD_CHUNK_BYTES - 1
            request = urllib.request.Request(url, headers={'Range': f'bytes={offset}-{requested_end}'})
            with urllib.request.urlopen(request, timeout=120) as response:
                length = response.headers.get('Content-Length')
                if length is not None and not length.isdecimal():
                    raise ModelDownloadError('invalid response length')
                declared = int(length) if length is not None else None
                if response.status == 206:
                    value = re.fullmatch(r'bytes (\d+)-(\d+)/(\d+)', response.headers.get('Content-Range', ''))
                    if not value:
                        raise ModelDownloadError('missing or invalid Content-Range')
                    start, end, size = map(int, value.groups())
                    if expected_size is not None and size != expected_size:
                        raise ModelIntegrityError(f'size differs from the pin (server {size}, pinned {expected_size})')
                    if start != offset or size <= offset or end != min(requested_end, size - 1) or (total is not None and size != total):
                        raise ModelDownloadError('range offset or total mismatch')
                    total, expected = size, end - start + 1
                    if declared is not None and declared != expected:
                        raise ModelDownloadError('range length mismatch')
                elif response.status == 200 and offset == 0:
                    # Small files may ignore Range. Large files must honor it.
                    if declared is not None and declared > DOWNLOAD_CHUNK_BYTES:
                        raise ModelDownloadError('server ignored a required range')
                    if expected_size is not None and declared is not None and declared != expected_size:
                        raise ModelIntegrityError(f'size differs from the pin (server {declared}, pinned {expected_size})')
                    expected = declared if declared is not None else expected_size
                else:
                    raise ModelDownloadError('server ignored or rejected a continuation range')
                received = 0
                while chunk := response.read(1024 * 1024):
                    received += len(chunk)
                    if received > DOWNLOAD_CHUNK_BYTES or (expected is not None and received > expected):
                        raise ModelDownloadError('response exceeded the requested range')
                    output.write(chunk)
                if expected is not None and received != expected:
                    raise ModelDownloadError(f'response length mismatch (received {received}, expected {expected})')
                offset += received
                progress.update(offset=offset, total=total)
                if total is not None and total > DOWNLOAD_CHUNK_BYTES:
                    print(f'Model download {label}: {offset}/{total} bytes.', flush=True)
                if response.status == 200 or offset == total:
                    return


def download(url, target, digest, label, size=None):
    temporary = target.with_suffix(target.suffix + '.download')
    progress = {'offset': 0, 'total': None}
    # A release download may end early without read(size) raising. Retry only
    # failed transfers/validation, retaining the exact pin and atomic publish.
    # No extra settling delay, authentication retry or model/runtime change.
    try:
        for attempt in range(1, MAX_DOWNLOAD_ATTEMPTS + 1):
            try:
                transfer(url, temporary, label, progress, size)
                if checksum(temporary) != digest:
                    progress = {'offset': 0, 'total': None}
                    raise ModelDownloadError('checksum mismatch')
                temporary.replace(target)
                return
            except urllib.error.HTTPError as error:
                error.close()
                if error.code not in {408, 500, 502, 503, 504} or (error.headers or {}).get('Retry-After'):
                    raise
                failure = error
            except ModelIntegrityError as error:
                raise SystemExit(f'Model download rejected: {label} ({error})') from error
            except (urllib.error.URLError, TimeoutError, ConnectionError,
                    http.client.IncompleteRead, ssl.SSLError, ModelDownloadError) as error:
                failure = error
            reason = str(failure) if isinstance(failure, ModelDownloadError) else type(failure).__name__
            if attempt == MAX_DOWNLOAD_ATTEMPTS:
                raise SystemExit(f'Model download failed after {attempt} attempts: {label} ({reason})') from failure
            print(f'Model download failed ({reason}); retrying {label} ({attempt}/{MAX_DOWNLOAD_ATTEMPTS}).', file=sys.stderr)
    finally:
        temporary.unlink(missing_ok=True)


def fetch(manifest, destination, download_missing=True):
    """Verify (and, unless told otherwise, download) one pinned entry into destination."""
    base = f"https://huggingface.co/{manifest['repository']}/resolve/{manifest['revision']}/"
    sources = manifest.get('sourcePaths', {})
    if set(sources) - set(manifest['files']):
        raise ValueError('Model source remap must name a pinned destination.')
    sizes = manifest.get('sizes', {})
    for relative, digest in manifest['files'].items():
        source = sources.get(relative, manifest['subdirectory'] + '/' + relative)
        path = pathlib.PurePosixPath(source)
        if path.is_absolute() or '..' in path.parts or not safe_relative(relative):
            raise ValueError('Model source must stay inside the pinned repository.')
        target = destination / relative
        if target.is_file() and not target.is_symlink() and checksum(target) == digest:
            if relative in sizes and target.stat().st_size != sizes[relative]:
                raise SystemExit(f'Pinned size mismatch for verified {relative}; fix SpeechModels.json sizes.')
            continue
        if not download_missing:
            raise SystemExit(f'Missing or mismatched pinned model file: {destination / relative}')
        target.parent.mkdir(parents=True, exist_ok=True)
        download(base + urllib.parse.quote(source, safe='/'), target, digest, f"{manifest['repository']}/{source}", sizes.get(relative))


def select(manifest, requested):
    models = validate(manifest)
    if requested == 'bundled':
        return manifest['bundled']
    if requested == 'all':
        return list(models)
    names = [name for name in requested.split(',') if name]
    if not names or set(names) - set(models):
        raise SystemExit('Unknown speech model ID.')
    return names


def model_directory(output, manifest, name, legacy_layout=False):
    # Legacy H Chat bundles kept the top-level model at LocalSpeech itself.
    return output if legacy_layout and name == manifest['id'] else output / name


def require_default_bundle(manifest, names):
    if len(names) != 1 or names != manifest['bundled']:
        raise SystemExit('App bundles must contain only the default speech model.')


def check_bundle(manifest, root):
    """Reject stray models, including empty directories left from earlier builds."""
    names = select(manifest, 'bundled')
    require_default_bundle(manifest, names)
    root = pathlib.Path(root)
    pinned = {pathlib.Path(name) / path for name in names for path in entries(manifest)[name]['files']}
    expected = pinned | {parent for path in pinned for parent in path.parents if parent != pathlib.Path('.')}
    actual = {path.relative_to(root) for path in root.rglob('*')}
    if root.is_symlink() or actual != expected or any((root / path).is_symlink() for path in actual):
        raise SystemExit('LocalSpeech must match the default model file list exactly.')


def bundle(manifest, names, cache, destination):
    """Replace the app's LocalSpeech folder with exactly the selected pinned files."""
    require_default_bundle(manifest, names)
    destination = pathlib.Path(destination)
    if destination.name != 'LocalSpeech' or destination.parent.name != 'Resources':
        raise SystemExit('Refusing to replace a folder other than an app bundle Resources/LocalSpeech.')
    models = entries(manifest)
    if destination.is_symlink():
        destination.unlink()
    elif destination.exists():
        shutil.rmtree(destination)
    for name in names:
        for relative in models[name]['files']:
            source, target = cache / name / relative, destination / name / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
            os.chmod(target, 0o644)
    check_bundle(manifest, destination)


def with_sizes(manifest, measured):
    """Return the manifest with measured sizes placed right after each measured entry's files.
    Entries that were not measured keep any sizes they already had."""
    def sized(entry, sizes):
        result = {}
        for key, value in entry.items():
            if key == 'sizes' and sizes is not None:
                continue
            result[key] = value
            if key == 'files' and sizes is not None:
                result['sizes'] = {relative: sizes[relative] for relative in value}
        return result
    updated = sized(manifest, measured.get(manifest['id']))
    if 'variants' in updated:
        updated['variants'] = {name: sized(entry, measured.get(name)) for name, entry in updated['variants'].items()}
    validate(updated)
    return updated


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', required=True, type=pathlib.Path, help='Verified model cache, one folder per model ID')
    parser.add_argument('--models', default='bundled', help="'bundled' (default), 'all' or comma-separated model IDs")
    parser.add_argument('--check-bundle', action='store_true', help='Check the packaged model file list without downloading')
    parser.add_argument('--bundle', type=pathlib.Path, help="Replace this app's Resources/LocalSpeech with exactly the selected files")
    parser.add_argument('--verify-only', action='store_true', help='Never download; fail unless every selected file already matches its pin')
    parser.add_argument('--legacy-layout', action='store_true', help="Read an older app's LocalSpeech layout (requires --verify-only)")
    parser.add_argument('--record-sizes', action='store_true', help='Write the verified files\' sizes into Resources/SpeechModels.json')
    args = parser.parse_args(argv)
    if args.legacy_layout and (not args.verify_only or args.bundle):
        raise SystemExit('--legacy-layout only reads an existing folder; use it with --verify-only.')
    manifest = json.loads(MANIFEST_PATH.read_text())
    names = select(manifest, args.models)
    models = entries(manifest)
    if args.bundle or args.check_bundle:
        require_default_bundle(manifest, names)
    if args.check_bundle:
        if args.bundle or args.record_sizes or args.legacy_layout:
            raise SystemExit('Check a finished app bundle separately.')
        check_bundle(manifest, args.output)
        args.verify_only = True
    for name in names:
        fetch(models[name], model_directory(args.output, manifest, name, args.legacy_layout), download_missing=not args.verify_only)
    if args.bundle:
        bundle(manifest, names, args.output, args.bundle)
    if args.record_sizes:
        measured = {name: {relative: (model_directory(args.output, manifest, name, args.legacy_layout) / relative).stat().st_size
                           for relative in models[name]['files']} for name in names}
        MANIFEST_PATH.write_text(json.dumps(with_sizes(manifest, measured), indent=2) + '\n')
        print('Recorded verified sizes for: ' + ', '.join(names))
    print('Verified pinned local speech model files: ' + ', '.join(names))


if __name__ == '__main__':
    main()
