#!/usr/bin/env python3
"""Exercise real selector policy with inert bundle metadata; no product runs."""
import importlib.util
import os
from pathlib import Path
import plistlib
import struct
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('command_test_product', Path(__file__).with_name('command-test-product.py'))
selector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(selector)


class ProductTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()

    def product(self, name='AgentControlIntegrationTests', metadata=True):
        bundle = self.root / (name + '.xctest')
        executable = bundle / 'Contents/MacOS' / name
        executable.parent.mkdir(parents=True)
        executable.write_bytes(struct.pack('<IIII', 0xFEEDFACF, 0x0100000C, 0, 8))
        executable.chmod(0o700)
        if metadata:
            (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': name}))
        return bundle, executable

    def test_swiftbuild_target_metadata(self):
        bundle, _ = self.product()
        self.assertEqual(selector.resolve_product(self.root), bundle)

    def test_native_package_without_metadata(self):
        bundle, _ = self.product('HelloChatPackageTests', metadata=False)
        self.assertEqual(selector.resolve_product(self.root), bundle)

    def test_native_package_with_matching_metadata(self):
        bundle, _ = self.product('HelloChatPackageTests')
        self.assertEqual(selector.resolve_product(self.root), bundle)

    def test_missing_target_metadata_refused(self):
        self.product(metadata=False)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_wrong_metadata_not_treated_as_absent(self):
        bundle, _ = self.product('HelloChatPackageTests')
        (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': 'HelloChat'}))
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_malformed_metadata_refused(self):
        bundle, _ = self.product()
        (bundle / 'Contents/Info.plist').write_bytes(b'broken')
        with self.assertRaises(plistlib.InvalidFileException): selector.resolve_product(self.root)

    def test_two_known_products_refused(self):
        self.product(); self.product('HelloChatPackageTests', metadata=False)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_unknown_product_is_not_a_fallback(self):
        self.product('UnrelatedTests')
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_invalid_known_product_is_not_ignored(self):
        self.product('HelloChatPackageTests', metadata=False); self.product(metadata=False)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_symlink_product_refused(self):
        bundle, _ = self.product()
        renamed = bundle.with_name('elsewhere'); bundle.rename(renamed); bundle.symlink_to(renamed)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_symlink_executable_refused(self):
        _, executable = self.product()
        renamed = executable.with_name('elsewhere'); executable.rename(renamed); executable.symlink_to(renamed)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_symlink_metadata_refused(self):
        bundle, _ = self.product('HelloChatPackageTests')
        info = bundle / 'Contents/Info.plist'; renamed = info.with_name('elsewhere'); info.rename(renamed); info.symlink_to(renamed)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_symlink_parent_refused(self):
        bundle, _ = self.product()
        contents = bundle / 'Contents'; renamed = bundle / 'elsewhere'; contents.rename(renamed); contents.symlink_to(renamed)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_app_executable_refused(self):
        _, executable = self.product()
        executable.write_bytes(struct.pack('<IIII', 0xFEEDFACF, 0x0100000C, 0, 2))
        with self.assertRaises(ValueError): selector.resolve_product(self.root)

    def test_truncated_or_non_executable_refused(self):
        _, executable = self.product()
        executable.write_bytes(b'short')
        with self.assertRaises(ValueError): selector.resolve_product(self.root)
        executable.write_bytes(struct.pack('<IIII', 0xFEEDFACF, 0x0100000C, 0, 8)); executable.chmod(0o600)
        with self.assertRaises(ValueError): selector.resolve_product(self.root)


if __name__ == '__main__':
    unittest.main()
