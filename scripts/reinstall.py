#!/usr/bin/env python3
"""Stop AMCP or install its release bundle without opening consent dialogs."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
IDENTIFIER = 'cz.schovi.amcp'
EXECUTABLES = {'amcp', 'amcpd', 'amcp-reader-helper', 'amcp-reminders-helper', 'amcp-calendar-helper', 'amcp-contacts-helper'}


def stop():
    configuration = Path.home() / 'Library/LaunchAgents/cz.schovi.amcp.plist'
    if configuration.exists():
        with configuration.open('rb') as source:
            if plistlib.load(source).get('Label') != IDENTIFIER:
                raise RuntimeError('Refusing to remove an unrelated LaunchAgent')
    job = f'gui/{os.getuid()}/{IDENTIFIER}'
    result = subprocess.run(['/bin/launchctl', 'print', job], capture_output=True, text=True)
    if result.returncode == 0:
        subprocess.run(['/bin/launchctl', 'bootout', job], check=True)
    elif 'Could not find service' not in result.stderr:
        raise RuntimeError(f'Cannot inspect AMCP agent: {result.stderr.strip()}')
    configuration.unlink(missing_ok=True)
    output = subprocess.check_output(['/bin/ps', '-U', str(os.getuid()), '-o', 'pid=,comm='], text=True)
    processes = []
    for line in output.splitlines():
        identifier, executable = line.strip().split(None, 1)
        # The stdio shims stay: they hold the clients' MCP sessions, read no Apple data and reconnect to the new service.
        if Path(executable).name in EXECUTABLES - {'amcp'}:
            processes.append(int(identifier))
    for identifier in processes:
        try:
            os.kill(identifier, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + 5
    while processes:
        remaining = []
        for identifier in processes:
            try:
                os.kill(identifier, 0)
                remaining.append(identifier)
            except ProcessLookupError:
                pass
        processes = remaining
        if processes and time.monotonic() >= deadline:
            raise RuntimeError(f'AMCP did not stop: PIDs {processes}. Close it before reinstalling.')
        if processes:
            time.sleep(0.05)
    print('AMCP stopped; policy and audit logs retained')


def find_identity(listing):
    """Pick a certificate from `security find-identity` output. Returns its hash, because two certificates can share a name."""
    for kind in ('Developer ID Application', 'Apple Development'):
        match = re.search(rf'^\s*\d+\) ([0-9A-F]{{40}}) "{kind}: .*"$', listing, re.MULTILINE)
        if match:
            return kind, match.group(1)
    return 'ad hoc', '-'


def signing_identity():
    kind, identity = find_identity(subprocess.check_output(['/usr/bin/security', 'find-identity', '-v', '-p', 'codesigning'], text=True))
    print(f'Signing: {kind}')
    if identity == '-':
        print('No signing certificate found. The app works, but macOS asks for every permission again after each reinstall. See docs/SIGNING.md.')
    return identity


def sign(bundle, identity):
    # Ad-hoc linker signatures leave Info.plist unbound, so TCC attributes amcpd by path and every build resets grants.
    for name in sorted(EXECUTABLES - {'amcpd'}):
        subprocess.run(['/usr/bin/codesign', '--force', '--timestamp=none', '--sign', identity, '--identifier', f'{IDENTIFIER}.{name}', str(bundle / 'Contents/MacOS' / name)], check=True)
    subprocess.run(['/usr/bin/codesign', '--force', '--timestamp=none', '--sign', identity, str(bundle)], check=True)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(bundle)], check=True)


def install(applications_directory, identity):
    destination = applications_directory / 'AMCP.app'
    if destination.is_symlink():
        raise RuntimeError('Refusing to replace a symlink at AMCP.app')
    if destination.exists():
        with (destination / 'Contents/Info.plist').open('rb') as source:
            if plistlib.load(source).get('CFBundleIdentifier') != IDENTIFIER:
                raise RuntimeError('Refusing to replace an unrelated application')
    if not (ROOT / '.build/release/amcp').exists():
        raise RuntimeError('No release build found. Run make build first.')
    with tempfile.TemporaryDirectory(prefix='amcp-install-') as directory:
        environment = os.environ | {'AMCP_DATA_DIR': directory}
        result = subprocess.check_output([str(ROOT / '.build/release/amcp'), 'setup', '--prepare'], env=environment, text=True)
        source = Path(result.strip())
        applications_directory.mkdir(parents=True, exist_ok=True)
        staging = applications_directory / f'.AMCP-install-{uuid.uuid4()}.app'
        backup = applications_directory / f'.AMCP-previous-{uuid.uuid4()}.app'
        try:
            subprocess.run(['/usr/bin/ditto', str(source), str(staging)], check=True)
            sign(staging, identity or signing_identity())
            # Only now: a failed copy or signature leaves the old app installed and running.
            stop()
            try:
                if destination.exists():
                    destination.rename(backup)
                staging.rename(destination)
            except OSError as error:
                if backup.exists() and not destination.exists():
                    backup.rename(destination)
                raise RuntimeError(f'{error}. The previous app is unchanged. Open it to start the service again.')
            # The new app is in place, so a leftover must not stop the caller from starting it.
            shutil.rmtree(backup, ignore_errors=True)
            if backup.exists():
                print(f'Could not remove the previous version: {backup}')
        finally:
            if staging.exists():
                shutil.rmtree(staging)
    print(f'Installed {destination}')
    print('make reinstall starts the service next. After make install, open the app to start it.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['stop', 'install'])
    parser.add_argument('--applications-dir', type=Path, default=Path('/Applications'))
    parser.add_argument('--signing-identity', default='', help='default: the best certificate in the keychain, else ad hoc')
    arguments = parser.parse_args()
    try:
        if arguments.action == 'stop':
            stop()
        else:
            install(arguments.applications_dir.expanduser().resolve(), arguments.signing_identity)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        raise SystemExit(f'AMCP: {error}')


if __name__ == '__main__':
    main()
