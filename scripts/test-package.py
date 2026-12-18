#!/usr/bin/env python3
"""Public archive tests use synthetic files, never a signing key."""
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest
import zipfile

import package


class PublicArchiveTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / 'Capture.app'
        for entry in package.APP_FILES:
            dest = self.app / entry
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(b'test')
        self.info = self.app / 'Contents/Info.plist'
        self.info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier='local.capture.app',
                                                CFBundleShortVersionString='1.0.0')))

    def test_only_nine_files_and_one_executable_no_machine_fields(self):
        name, sources = package.inventory(self.app)
        archive = self.root / 'preview.zip'
        package.write_archive(archive, name, sources)
        with zipfile.ZipFile(archive) as z:
            self.assertEqual(len(z.namelist()), 9)
            self.assertEqual(z.comment, b'')
            self.assertEqual(z.read(name + '/INSTALL.md'), (package.ROOT / 'docs/distribution.md').read_bytes())
            for member in z.infolist():
                self.assertEqual((member.extra, member.comment), (b'', b''))
                self.assertEqual(member.date_time, (1980, 1, 1, 0, 0, 0))
                executable = member.filename.endswith('/Contents/MacOS/Capture')
                mode = member.external_attr >> 16
                self.assertTrue(stat.S_ISREG(mode))
                self.assertEqual(stat.S_IMODE(mode), 0o755 if executable else 0o644)
        with self.assertRaises(FileExistsError):
            package.write_archive(archive, name, sources)

    def test_hidden_files_rejected(self):
        (self.app / 'Contents/.DS_Store').write_bytes(b'fixture')
        with self.assertRaises(ValueError):
            package.inventory(self.app)

    def test_symlink_in_expected_slot_rejected(self):
        outside = self.root / 'other'
        self.info.rename(outside)
        self.info.symlink_to(outside)
        with self.assertRaises(ValueError):
            package.inventory(self.app)

    def test_unexpected_identity_and_unsafe_version_rejected(self):
        for identifier, version in [('example.invalid.app', '1.0.0'), ('local.capture.app', '../../other')]:
            self.info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier, CFBundleShortVersionString=version)))
            with self.assertRaises(ValueError):
                package.inventory(self.app)


if __name__ == '__main__':
    unittest.main()
