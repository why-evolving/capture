#!/usr/bin/env python3
"""Build a metadata-free public ZIP; verify every restored byte and the signature."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
EXECUTABLE = 'Contents/MacOS/Capture'
APP_FILES = {EXECUTABLE, 'Contents/Info.plist', 'Contents/Resources/Capture.icns',
             'Contents/_CodeSignature/CodeResources'}
DOCUMENTS = {'LICENSE': 'LICENSE', 'NOTICE': 'NOTICE', 'LICENSE.zh-CN.md': 'LICENSE.zh-CN.md',
             'THIRD_PARTY_NOTICES.md': 'THIRD_PARTY_NOTICES.md', 'INSTALL.md': 'docs/distribution.md'}


def run(*args):
    subprocess.run(args, check=True)


def inventory(app):
    if app.name != 'Capture.app' or app.is_symlink() or not app.is_dir():
        raise ValueError('Expected a real Capture.app directory.')
    files = set()
    for path in app.rglob('*'):
        if path.is_symlink() or not (path.is_dir() or path.is_file()):
            raise ValueError('Links and special files are not distributable.')
        if path.is_file():
            files.add(str(path.relative_to(app)))
    if files != APP_FILES:
        raise ValueError('Unexpected application contents; review the public allowlist.')
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    version = info['CFBundleShortVersionString']
    if info['CFBundleIdentifier'] != 'local.capture.app' or not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
        raise ValueError('Expected the generic public ID and a numeric release version.')
    sources = {'Capture.app/' + name: app / name for name in APP_FILES}
    for target, source in DOCUMENTS.items():
        path = ROOT / source
        if not path.is_file() or path.is_symlink() or path.resolve() != path:
            raise ValueError('Unexpected document path: ' + source)
        sources[target] = path
    return 'Capture-' + version + '-mac-arm64', sources


def write_archive(archive, name, sources):
    with zipfile.ZipFile(archive, 'x') as output:
        for entry, path in sorted(sources.items()):
            # Use the ZIP epoch and explicit modes. Never copy owner, local times or xattrs.
            member = zipfile.ZipInfo(name + '/' + entry)
            member.create_system = 3
            mode = 0o755 if entry == 'Capture.app/' + EXECUTABLE else 0o644
            member.external_attr = (stat.S_IFREG | mode) << 16
            output.writestr(member, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)


def verify_archive(archive, name, sources, destination):
    with zipfile.ZipFile(archive) as zipped:
        if zipped.comment or sorted(zipped.namelist()) != sorted(name + '/' + entry for entry in sources):
            raise ValueError('Unexpected ZIP inventory or comment.')
        if any(item.extra or item.comment for item in zipped.infolist()):
            raise ValueError('Unexpected optional ZIP metadata.')
    run('/usr/bin/ditto', '-x', '-k', str(archive), str(destination))
    restored = destination / name
    for entry, path in sources.items():
        if (restored / entry).read_bytes() != path.read_bytes():
            raise ValueError('Changed during ZIP round trip: ' + entry)
    if not os.access(restored / 'Capture.app' / EXECUTABLE, os.X_OK):
        raise ValueError('ZIP lost executable permissions.')
    run('/usr/bin/codesign', '--verify', '--deep', '--strict', str(restored / 'Capture.app'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--output', type=Path, default=ROOT / 'dist')
    args = parser.parse_args()
    app = args.app.absolute()
    name, sources = inventory(app)
    run('python3', str(ROOT / 'scripts/check-publication.py'), '--binary', str(app / EXECUTABLE))
    run('/usr/bin/codesign', '--verify', '--deep', '--strict', str(app))
    if subprocess.check_output(['/usr/bin/lipo', '-archs', str(app / EXECUTABLE)]).strip() != b'arm64':
        parser.error('Expected an arm64 build.')
    args.output.mkdir(parents=True, exist_ok=True)
    archive = args.output.resolve() / (name + '.zip')
    checksum = archive.with_suffix('.zip.sha256')
    if os.path.lexists(archive) or os.path.lexists(checksum):
        parser.error('Refusing to overwrite an existing archive or checksum.')
    with tempfile.TemporaryDirectory(dir=archive.parent) as temporary:
        candidate = Path(temporary) / archive.name
        write_archive(candidate, name, sources)
        verify_archive(candidate, name, sources, Path(temporary) / 'verified')
        digest = hashlib.sha256(candidate.read_bytes()).hexdigest()
        receipt = Path(temporary) / checksum.name
        receipt.write_text(digest + '  ' + archive.name + '\n')
        os.link(candidate, archive)
        try:
            os.link(receipt, checksum)
        except OSError:
            archive.unlink()
            raise
    print('Verified public archive: ' + str(archive))
    print('SHA256: ' + digest)


if __name__ == '__main__':
    main()
