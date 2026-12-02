#!/usr/bin/env python3
"""The Maprisma Mail AppImage: dist/Maprisma-Mail-<version>-x86_64.AppImage and its SHA-256.

Builds the Flutter Linux release bundle and omamail backend, then packs them with pinned
appimagetool and runtime (no download while building):

    packaging/build-appimage.py [--no-build] [--tool <appimagetool>] [--runtime <runtime-x86_64>]
"""
import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_ID = 'com.maprisma.Mail'
BINARY = 'maprisma-mail'
TOOL = Path.home() / 'Applications/appimagetool-1.9.1-x86_64.AppImage'
TOOL_SHA = 'ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0'
RUNTIME = Path.home() / 'Applications/appimage-runtime-20251108-x86_64'
RUNTIME_SHA = '2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d'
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


def checked(path: Path, sha: str) -> Path:
    if not path.is_file():
        sys.exit(f'{path} is missing')
    if hashlib.sha256(path.read_bytes()).hexdigest() != sha:
        sys.exit(f'{path} is not the pinned file (SHA-256 differs)')
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--tool', type=Path, default=TOOL)
    parser.add_argument('--runtime', type=Path, default=RUNTIME)
    args = parser.parse_args()

    ver = version()
    tool = checked(args.tool, TOOL_SHA) if args.tool == TOOL else args.tool
    runtime = checked(args.runtime, RUNTIME_SHA) if args.runtime == RUNTIME else args.runtime

    flutter_bin = os.environ.get('FLUTTER', '/mnt/Data/flutter/bin')
    build_env = {**os.environ, 'PATH': f'{flutter_bin}:{os.environ.get("PATH", "")}'}
    bundle = ROOT / 'flutter_app/build/linux/x64/release/bundle'

    if not args.no_build:
        subprocess.run([str(ROOT / 'tools/gen-translations')], cwd=ROOT, env=build_env, check=True)
        shutil.rmtree(ROOT / 'flutter_app/build/flutter_assets', ignore_errors=True)
        subprocess.run(['flutter', 'build', 'linux', '--release'], cwd=ROOT / 'flutter_app', env=build_env, check=True)
        subprocess.run([str(ROOT / 'tools/build-backend'), str(bundle)], cwd=ROOT, env=build_env, check=True)

    for need in (BINARY, 'lib/libapp.so', 'data/flutter_assets/version.json', 'bin/omamail'):
        if not (bundle / need).exists():
            sys.exit(f'missing in bundle: {bundle / need}')

    dist = ROOT / 'dist'
    dist.mkdir(exist_ok=True)
    out = dist / f'Maprisma-Mail-{ver}-x86_64.AppImage'

    with tempfile.TemporaryDirectory(prefix='appimage-', dir=dist) as temp:
        appdir = Path(temp) / 'MaprismaMail.AppDir'
        shutil.copytree(bundle, appdir / f'usr/lib/{BINARY}', symlinks=True)
        share = appdir / 'usr/share'
        (share / 'applications').mkdir(parents=True, exist_ok=True)
        (share / 'icons/hicolor/scalable/apps').mkdir(parents=True, exist_ok=True)
        (share / BINARY).mkdir(parents=True, exist_ok=True)

        for fname in ('LICENSE', 'THIRD_PARTY_NOTICES.md'):
            src = ROOT / fname
            if src.is_file():
                shutil.copy2(src, share / BINARY / fname)
        if (ROOT / 'LICENSE').is_file():
            shutil.copy2(ROOT / 'LICENSE', share / 'LICENSE')

        desktop_text = (ROOT / f'packaging/{APP_ID}.desktop').read_text()
        lines = [l for l in desktop_text.splitlines() if not l.startswith('Exec=') and not l.startswith('NoDisplay=')]
        lines.append(f'Exec={BINARY}')
        if not any(l.startswith('Categories=') for l in lines):
            lines.append('Categories=Network;Email;')
        clean_desktop = '\n'.join(lines) + '\n'
        (share / f'applications/{APP_ID}.desktop').write_text(clean_desktop)
        (appdir / f'{APP_ID}.desktop').write_text(clean_desktop)

        icon = ROOT / f'packaging/{APP_ID}.svg'
        shutil.copy2(icon, share / f'icons/hicolor/scalable/apps/{APP_ID}.svg')
        shutil.copy2(icon, appdir / f'{APP_ID}.svg')
        (appdir / '.DirIcon').symlink_to(f'{APP_ID}.svg')

        apprun = appdir / 'AppRun'
        apprun.write_text(APPRUN)
        apprun.chmod(0o755)

        out.unlink(missing_ok=True)
        env = {**os.environ, 'ARCH': 'x86_64', 'APPIMAGE_EXTRACT_AND_RUN': '1'}
        subprocess.run([str(tool), '--runtime-file', str(runtime), str(appdir), str(out)],
                       env=env, check=True)

    digest = hashlib.sha256(out.read_bytes()).hexdigest()
    (dist / f'{out.name}.sha256').write_text(f'{digest}  {out.name}\n')
    print(f'\n{out}\nsha256 {digest}')


if __name__ == '__main__':
    main()
