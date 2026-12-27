#!/usr/bin/env python3
"""Build bundled PyPy assets and render the PyPy manifest.

The compatibility shims under ``tools/pypy_compat`` are packed into
``assets/pypy/compat.zip``. If ``--wheelhouse-zip`` is supplied (built by the
CI wheelhouse job), its size/SHA-256 and contained wheel hashes are recorded
in ``assets/pypy/manifest.json`` for the matching Companion version.
"""

import argparse
import hashlib
import io
import json
import re
import sys
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
COMPAT_SOURCE = ROOT / 'tools' / 'pypy_compat'
COMPAT_OUTPUT = ROOT / 'assets' / 'pypy' / 'compat.zip'
TEMPLATE_PATH = ROOT / 'resource' / 'pypy' / 'manifest.template.json'
MANIFEST_OUTPUT = ROOT / 'assets' / 'pypy' / 'manifest.json'
PUBSPEC_PATH = ROOT / 'pubspec.yaml'
FIXED_ZIP_TIME = (2020, 1, 1, 0, 0, 0)
SUPPORTED_PLATFORMS = ('windows-x64', 'linux-x64')


def read_pubspec_version() -> str:
    text = PUBSPEC_PATH.read_text(encoding='utf-8')
    match = re.search(r'^version:\s*([^\s+#]+)', text, flags=re.MULTILINE)
    if not match:
        raise SystemExit('Unable to read version from pubspec.yaml')
    return match.group(1)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def collect_compat_files() -> dict[str, Path]:
    files = sorted(
        path
        for path in COMPAT_SOURCE.rglob('*')
        if path.is_file()
        and '__pycache__' not in path.parts
        and 'tests' not in path.parts
        and not path.name.endswith(('.pyc', '.pyo'))
    )
    if not files:
        raise SystemExit('No PyPy compatibility shim files found')
    return {
        path.relative_to(COMPAT_SOURCE).as_posix(): path
        for path in files
    }


def render_compat_zip(files: dict[str, Path]) -> bytes:
    # Keep the bundled archive byte-for-byte identical across platforms:
    # stored entries avoid zlib implementation differences, and fixed
    # ZipInfo metadata avoids platform-specific create_system/version fields.
    crlf = bytes((13, 10))
    lf = bytes((10,))
    buffer = io.BytesIO()
    with zipfile.ZipFile(
        buffer,
        'w',
        compression=zipfile.ZIP_STORED,
    ) as archive:
        for relative, path in files.items():
            info = zipfile.ZipInfo(relative, date_time=FIXED_ZIP_TIME)
            info.compress_type = zipfile.ZIP_STORED
            info.create_system = 3
            info.create_version = 20
            info.extract_version = 20
            info.external_attr = 0o644 << 16
            archive.writestr(
                info,
                path.read_bytes().replace(crlf, lf),
            )
    return buffer.getvalue()


def build_compat_zip(write: bool = True) -> tuple[Path, bytes]:
    data = render_compat_zip(collect_compat_files())
    if write:
        COMPAT_OUTPUT.parent.mkdir(parents=True, exist_ok=True)
        COMPAT_OUTPUT.write_bytes(data)
    return COMPAT_OUTPUT, data


def wheel_identity(filename: str) -> tuple[str, str]:
    if not filename.endswith('.whl'):
        raise SystemExit(f'Unexpected non-wheel file in wheelhouse: {filename}')
    parts = filename[:-4].split('-')
    if len(parts) < 5:
        raise SystemExit(f'Unexpected wheel filename: {filename}')
    return parts[0].replace('_', '-'), parts[1]


def inspect_wheelhouse(zip_path: Path, manifest: dict) -> None:
    data = zip_path.read_bytes()
    manifest['wheelhouse']['size'] = len(data)
    manifest['wheelhouse']['sha256'] = sha256_bytes(data)
    platforms = {
        key: {'dir': key, 'files': []}
        for key in SUPPORTED_PLATFORMS
    }
    with zipfile.ZipFile(zip_path, 'r') as archive:
        for info in sorted(archive.infolist(), key=lambda item: item.filename):
            if info.is_dir():
                continue
            name = info.filename.replace('\\', '/')
            parts = [part for part in name.split('/') if part]
            if len(parts) != 2 or parts[0] not in platforms:
                raise SystemExit(
                    f'Unexpected wheelhouse entry (expected <platform>/<wheel>): {name}'
                )
            platform, filename = parts
            data = archive.read(info)
            package, version = wheel_identity(filename)
            platforms[platform]['files'].append({
                'package': package,
                'version': version,
                'file': filename,
                'sha256': sha256_bytes(data),
            })
    for key, platform in platforms.items():
        if not platform['files']:
            raise SystemExit(f'Wheelhouse archive is missing platform files for {key}')
    manifest['wheelhouse']['platforms'] = platforms


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', default=None, help='Companion version without +build')
    parser.add_argument('--wheelhouse-zip', default=None, help='Path to pypy-wheelhouse-<version>.zip')
    parser.add_argument('--check-only', action='store_true', help='Check generated files are up to date')
    args = parser.parse_args()

    version = args.version or read_pubspec_version()
    manifest = json.loads(TEMPLATE_PATH.read_text(encoding='utf-8'))
    manifest['wheelhouse']['archive'] = manifest['wheelhouse']['archive'].replace('{version}', version)
    manifest['wheelhouse']['url'] = manifest['wheelhouse']['url'].replace('{version}', version)
    if args.wheelhouse_zip:
        inspect_wheelhouse(Path(args.wheelhouse_zip), manifest)
    else:
        # Development default until the release CI injects the real archive.
        manifest['wheelhouse']['sha256'] = '0' * 64
        manifest['wheelhouse']['size'] = 0

    compat_path, compat_bytes = build_compat_zip(write=not args.check_only)
    compat_sha = sha256_bytes(compat_bytes)
    manifest['compat']['sha256'] = compat_sha

    MANIFEST_OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    rendered = json.dumps(manifest, ensure_ascii=False, indent=2) + '\n'
    if args.check_only:
        up_to_date = True
        if not compat_path.exists() or compat_path.read_bytes() != compat_bytes:
            print(
                f'{compat_path} is out of date; run tools/pypy/build_pypy_assets.py',
                file=sys.stderr,
            )
            up_to_date = False
        if MANIFEST_OUTPUT.exists():
            try:
                existing = json.loads(MANIFEST_OUTPUT.read_text(encoding='utf-8'))
                existing_archive = existing.get('wheelhouse', {}).get('archive', '')
                match = re.search(r'pypy-wheelhouse-(.+)\.zip$', existing_archive)
                check_version = match.group(1) if match else version
                check_manifest = json.loads(json.dumps(manifest))
                check_manifest['wheelhouse']['archive'] = (
                    check_manifest['wheelhouse']['archive'].replace(version, check_version)
                )
                check_manifest['wheelhouse']['url'] = (
                    check_manifest['wheelhouse']['url'].replace(version, check_version)
                )
                check_rendered = json.dumps(check_manifest, ensure_ascii=False, indent=2) + '\n'
                manifest_matches = MANIFEST_OUTPUT.read_text(encoding='utf-8') == check_rendered
            except (ValueError, KeyError, TypeError):
                manifest_matches = False
        else:
            manifest_matches = False
        if not manifest_matches:
            print(
                f'{MANIFEST_OUTPUT} is out of date; run tools/pypy/build_pypy_assets.py',
                file=sys.stderr,
            )
            up_to_date = False
        return 0 if up_to_date else 1
    MANIFEST_OUTPUT.write_text(rendered, encoding='utf-8')
    print(f'compat.zip sha256: {compat_sha}')
    print(f'manifest: {MANIFEST_OUTPUT}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
