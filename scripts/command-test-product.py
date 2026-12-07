#!/usr/bin/env python3
"""Resolve one known built XCTest bundle without executing it. — GPT-6.1 Sol"""
from __future__ import annotations

import os
from pathlib import Path
import plistlib
import stat
import struct
import sys


def real_owned(path: Path, directory: bool = False) -> None:
    facts = path.lstat()
    kind = stat.S_ISDIR if directory else stat.S_ISREG
    if path.is_symlink() or path.resolve(strict=True) != path or not kind(facts.st_mode) or facts.st_uid != os.getuid():
        raise ValueError('Expected a real owned ' + ('directory: ' if directory else 'file: ') + str(path))


def resolve_product(bin_path: Path) -> Path:
    real_owned(bin_path, directory=True)
    products = []
    for name in ('AgentControlIntegrationTests', 'HelloChatPackageTests'):
        bundle = bin_path / (name + '.xctest')
        if not bundle.exists() and not bundle.is_symlink():
            continue
        real_owned(bundle, directory=True)
        executable = bundle / 'Contents/MacOS' / name
        real_owned(executable)
        if not os.access(executable, os.X_OK):
            raise ValueError('Test executable is not executable: ' + str(executable))
        with executable.open('rb') as stream:
            header = stream.read(16)
        # Both supported builders produce an arm64 MH_BUNDLE, never an app executable.
        if len(header) != 16 or struct.unpack('<IIII', header) != (0xFEEDFACF, 0x0100000C, 0, 8):
            raise ValueError('Expected an arm64 Mach-O test bundle: ' + str(executable))
        info = bundle / 'Contents/Info.plist'
        if info.exists() or info.is_symlink():
            real_owned(info)
            if info.stat().st_size > 65536:
                raise ValueError('Test product metadata is too large: ' + str(info))
            values = plistlib.loads(info.read_bytes())
            if not isinstance(values, dict) or values.get('CFBundleExecutable') != name:
                raise ValueError('Mismatched test executable in ' + str(info))
        elif name != 'HelloChatPackageTests':
            raise ValueError('SwiftBuild test product has no Info.plist: ' + str(bundle))
        # REGRESSION CI-1244: SwiftPM's native engine emits this exact package-named
        # bundle without Info.plist. SwiftBuild emits target-named metadata. Accept
        # both actual layouts, retaining one closed product and the same four-method
        # isolated runner. scripts/test-command-test-product.py owns the shape checks.
        products.append(bundle)
    if len(products) != 1:
        raise ValueError('Expected exactly one known built test product in ' + str(bin_path))
    return products[0]


if __name__ == '__main__':
    try:
        if len(sys.argv) != 2:
            raise ValueError('Usage: command-test-product.py <real bin directory>')
        print(resolve_product(Path(sys.argv[1])))
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        sys.exit('Command regression gate: ' + str(error))
