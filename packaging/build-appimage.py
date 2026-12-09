#!/usr/bin/env python3
"""The Maprisma Mail AppImage: dist/Maprisma-Mail-<version>-x86_64.AppImage and its SHA-256.

Builds the Flutter Linux release bundle and omamail backend, then packs them with pinned
appimagetool and runtime (no download while building):

    packaging/build-appimage.py [--no-build] [--tool <appimagetool>] [--runtime <runtime-x86_64>]

The AppDir top (desktop entry, icon, .DirIcon, AppRun), appimagetool and the checksum are done by
packaging/appimage.py, a byte-identical copy of maprisma-kit-rs tools/appimage.py (never edit it here:
the kit's tools/check-appimage.py compares the copies, `--write` refreshes them); this script builds
the bundle and lays out usr/. The AppRun text stays here: it puts usr/lib/<app>/bin on PATH, which
the shared apprun() does not write.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.dont_write_bytecode = True  # no packaging/__pycache__ from the import below
import appimage  # noqa: E402  (packaging/appimage.py)

APP_ID = 'com.maprisma.Mail'
BINARY = 'maprisma-mail'
APPRUN = '''#!/bin/sh
here="$(dirname "$(readlink -f "$0")")"
export PATH="$here/usr/lib/maprisma-mail/bin:$PATH"
export XDG_DATA_DIRS="$here/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
exec "$here/usr/lib/maprisma-mail/maprisma-mail" "$@"
'''


def version() -> str:
    found = re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', (ROOT / 'flutter_app/pubspec.yaml').read_text(), re.M)
    if not found:
        sys.exit('no version in flutter_app/pubspec.yaml')
    return found.group(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--tool', type=Path, help='appimagetool (default: the pinned, checked one)')
    parser.add_argument('--runtime', type=Path, help='type2 runtime (default: the pinned, checked one)')
    args = parser.parse_args()

    ver = version()
    try:
        tool, runtime = appimage.tools(args.tool, args.runtime)
    except appimage.AppImageError as error:
        sys.exit(f'Error: {error}')

    flutter_bin = os.environ.get('FLUTTER', '/mnt/Data/flutter/bin')
    build_env = {**os.environ, 'PATH': f'{flutter_bin}:{os.environ.get("PATH", "")}'}
    bundle = ROOT / 'flutter_app/build/linux/x64/release/bundle'

    if not args.no_build:
        subprocess.run([str(ROOT / 'tools/gen-translations')], cwd=ROOT, env=build_env, check=True)
        shutil.rmtree(ROOT / 'flutter_app/build/flutter_assets', ignore_errors=True)
        subprocess.run(['flutter', 'build', 'linux', '--release'], cwd=ROOT / 'flutter_app', env=build_env, check=True)
        subprocess.run([str(ROOT / 'tools/build-backend'), str(bundle)], cwd=ROOT, env=build_env, check=True)
        (bundle / 'bin').mkdir(exist_ok=True)
        mcp_bin = bundle / 'bin/maprisma-mail-mcp'
        subprocess.run(
            ['dart', 'compile', 'exe', 'bin/maprisma_mail_mcp.dart', '-o', str(mcp_bin)],
            cwd=ROOT / 'packages/maprisma_mail_core',
            env=build_env,
            check=True,
        )
        mcp_bin.chmod(0o755)

    for need in (BINARY, 'lib/libapp.so', 'data/flutter_assets/version.json', 'bin/omamail', 'bin/maprisma-mail-mcp'):
        if not (bundle / need).exists():
            sys.exit(f'missing in bundle: {bundle / need}')

    dist = ROOT / 'dist'
    dist.mkdir(exist_ok=True)
    out = dist / f'Maprisma-Mail-{ver}-x86_64.AppImage'

    with tempfile.TemporaryDirectory(prefix='appimage-usr-', dir=dist) as temp:
        usr = Path(temp) / 'usr'
        shutil.copytree(bundle, usr / f'lib/{BINARY}', symlinks=True)
        share = usr / 'share'
        (share / 'applications').mkdir(parents=True, exist_ok=True)
        (share / 'icons/hicolor/scalable/apps').mkdir(parents=True, exist_ok=True)
        (share / BINARY).mkdir(parents=True, exist_ok=True)

        for fname in ('LICENSE', 'THIRD_PARTY_NOTICES.md'):
            src = ROOT / fname
            if src.is_file():
                shutil.copy2(src, share / BINARY / fname)
        license_file = ROOT / 'LICENSE' if (ROOT / 'LICENSE').is_file() else None

        desktop_text = (ROOT / f'packaging/{APP_ID}.desktop').read_text()
        lines = [l for l in desktop_text.splitlines() if not l.startswith('Exec=') and not l.startswith('NoDisplay=')]
        lines.append(f'Exec={BINARY}')
        if not any(l.startswith('Categories=') for l in lines):
            lines.append('Categories=Network;Email;')
        clean_desktop = '\n'.join(lines) + '\n'
        (share / f'applications/{APP_ID}.desktop').write_text(clean_desktop)

        icon = ROOT / f'packaging/{APP_ID}.svg'
        shutil.copy2(icon, share / f'icons/hicolor/scalable/apps/{APP_ID}.svg')

        try:
            digest = appimage.build(out=out, desktop=share / f'applications/{APP_ID}.desktop',
                                    icon=share / f'icons/hicolor/scalable/apps/{APP_ID}.svg', apprun=APPRUN,
                                    usr=usr, license_file=license_file, tool=tool, runtime=runtime)
        except appimage.AppImageError as error:
            sys.exit(f'Error: {error}')

    print(f'\n{out}\nsha256 {digest}')


if __name__ == '__main__':
    main()
