# SPDX-License-Identifier: MIT
"""Offline tests for guided downloads and both DEBS_FROM entry points."""
import hashlib
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
INSTALL = ROOT / 'tools/install/install.sh'
# GitHub asset names use a dot where dpkg-buildpackage writes a tilde.
CAMERA = ['tb323fu-libcamera_0.8.0+tb323fu.0.4.12-1.' + suffix + '_arm64.deb'
          for suffix in ('deb13', 'ubuntu26.04')]


def packages(version):
    return [f'tb323fu-platform_{version}_arm64.deb', f'tb323fu-helper_{version}_arm64.deb',
            f'tb323fu-helper-gnome_{version}_all.deb', f'tb323fu-settings_{version}_arm64.deb']


class InstallDebs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.work = self.tmp / 'work'
        self.work.mkdir()
        self.dl = self.tmp / 'Downloads'
        self.dl.mkdir()
        self.env = {'HOME': str(self.tmp), 'WORK': str(self.work), 'PATH': f'{self.tmp}:{os.environ["PATH"]}'}

    def release(self, version):
        releases = []
        for tag, names, sums in [
            ('kernel-t71', ['Image-tb323fu-t71'], 'SHA256SUMS'),
            ('helper-v' + version, packages(version) + ([] if version == '0.4.11' else CAMERA),
             'SHA256SUMS (1)'),
        ]:
            assets = []
            with (self.dl / sums).open('w') as manifest:
                for name in names:
                    data = name.encode()
                    (self.dl / name).write_bytes(data)
                    marker = '*' if version == '0.4.11' else ' '
                    manifest.write(f'{hashlib.sha256(data).hexdigest()} {marker}{name}\n')
                    assets.append({'name': name, 'url': name})
            assets.append({'name': 'SHA256SUMS', 'url': sums})
            releases.append({'tag_name': tag, 'created_at': '2026-12-16', 'assets': assets})
        (self.dl / 'releases.json').write_text(json.dumps(releases))

    def download(self, distro, method='api', success=True):
        # Load the real installer with only a dry download, then mock its I/O.
        script = r'''
            export PATH="$TEST_PATH"
            source "$0" --dry-run download || exit 1
            DRY=0
            is_wsl() { return 1; }
            pause() { [[ $METHOD == browser && -z ${paused:-} ]] && paused=1; }
            gh_api() {
                [[ $METHOD == api ]] || return 1
                local name=${!#}
                [[ $name != https:* ]] || name=releases.json
                while [[ $1 != -o ]]; do shift; done
                cp "$HOME/Downloads/$name" "$2"
            }
            step_download
        '''
        result = subprocess.run(['bash', '-c', script, INSTALL], cwd=self.tmp,
                                env=dict(self.env, DISTRO=distro, METHOD=method, TEST_PATH=self.env["PATH"]),
                                capture_output=True, text=True, check=False, timeout=15)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        if not success:
            self.assertIn('downloads do not check out', result.stderr)
            return None
        self.assertEqual((self.work / 'debs/SHA256SUMS').read_bytes(),
                         (self.dl / 'SHA256SUMS (1)').read_bytes())
        return sorted(p.name for p in (self.work / 'debs').glob('*.deb'))

    def test_api(self):
        self.release('0.4.12')
        for distro in ('ubuntu', 'debian'):
            self.assertEqual(self.download(distro), sorted(packages('0.4.12')))

    def test_browser_without_optional_files(self):
        self.release('0.4.12')
        for name in CAMERA:
            (self.dl / name).unlink()
        self.assertEqual(self.download('debian', 'browser'), sorted(packages('0.4.12')))

    def test_older_release(self):
        self.release('0.4.11')
        self.assertEqual(self.download('ubuntu'), sorted(packages('0.4.11')))

    def test_bad_checksum(self):
        self.release('0.4.12')
        (self.dl / packages('0.4.12')[0]).write_bytes(b'corrupt')
        self.download('debian', success=False)

    def stub(self, name, body):
        path = self.tmp / name
        path.write_text('#!/bin/sh\nset -eu\n' + body)
        path.chmod(0o755)

    def test_manual_builders(self):
        # A pre-existing base skips debootstrap. No mount, chroot or apt runs.
        self.stub('uname', 'echo aarch64')
        for name in ('mountpoint', 'mount', 'umount', 'chown'):
            self.stub(name, 'exit 0')
        self.stub('chroot', r'''
            # Record both explicit apt arguments and the old chroot shell glob.
            for arg do
                case $arg in
                /tmp/*.deb) test -f "$1$arg"; echo "${arg##*/}" >> "$HOME/installed" ;;
                *'install /tmp/tb323fu-debs/*.deb')
                    for f in "$1"/tmp/tb323fu-debs/*.deb; do
                        echo "${f##*/}" >> "$HOME/installed"
                    done ;;
                esac
            done
            test "$arg" != install
        ''')
        target = self.tmp / 'target'
        for directory in ('etc/apt/sources.list.d', 'etc/apt/preferences.d', 'usr/lib/firmware',
                          'tmp/tb323fu-debs', 'usr/local/libexec'):
            (target / directory).mkdir(parents=True, exist_ok=True)
        (target / 'etc/os-release').touch()
        (target / 'usr/local/libexec/iio-sensor-proxy').touch(mode=0o755)
        (target / 'tmp/tb323fu-debs' / CAMERA[0]).touch()
        for name in CAMERA:
            (self.dl / name.replace('-1.', '-1~')).touch()
        installed = self.tmp / 'installed'
        for distro in ('ubuntu', 'debian'):
            self.release('0.4.12')
            for desktop, expected in [('gnome', packages('0.4.12')), ('none', packages('0.4.12')[:2]),
                                      ('gnome', [])]:
                with self.subTest(distro=distro, desktop=desktop, expected=expected):
                    installed.write_text('')
                    if not expected:
                        for name in packages('0.4.12'):
                            (self.dl / name).unlink()
                    subprocess.run(['sh', ROOT / 'rootfs' / distro / 'build-rootfs.sh', target],
                                   env=dict(self.env, DESKTOP=desktop, DEBS_FROM=str(self.dl),
                                            CONFIG_FROM=str(self.tmp), FIRMWARE_FROM=str(self.tmp)),
                                   cwd=self.tmp, check=True, stdout=subprocess.DEVNULL)
                    self.assertCountEqual(installed.read_text().splitlines(), expected)
                    self.assertFalse(list((target / 'tmp').glob('tb323fu-debs.*')))
