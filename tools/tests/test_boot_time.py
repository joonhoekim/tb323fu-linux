# SPDX-License-Identifier: MIT
"""Offline boot-time measurements with a simulated tablet and PC clock."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

BOOT_TIME = Path(__file__).resolve().parents[1] / 'boot-time.sh'


class BootTime(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

        def stub(name, body):
            path = self.tmp / name
            path.write_text('#!/bin/sh\nset -eu\nread -r now <clock\n' + body)
            path.chmod(0o755)

        # The old boot still answers at 2 s, the new one at 4 s. Startup
        # finishes at 8 s. Run the actual remote measurement under bash.
        stub('date', 'echo "$now"')
        stub('sleep', 'echo $((now + $1)) >clock')
        stub('ssh', '''
            while [ "$1" != root@fixture ]; do shift; done
            shift
            if [ "$*" = 'bash -s' ] && [ -e fail-measure ]; then exit 255; fi
            unset LC_ALL
            export LANG="$TABLET_LANG"
            exec sh -c "$*"
        ''')
        stub('systemctl', 'test "$1" = reboot; echo 2 >clock')
        stub('flash-boot.sh', '''
            echo "$1" >>flashes
            if [ "$1" = base.img ]; then touch restored; fi
            if [ "$1" = "${FAIL_FLASH-}" ]; then echo 'readback failed'; exit 1; fi
        ''')
        stub('cat', '''
            case $1 in
            /proc/sys/kernel/random/boot_id)
                [ -z "${BOOT_ID_MAX_NOW-}" ] || [ "$now" -lt "$BOOT_ID_MAX_NOW" ] || exit 1
                if [ -e restored ]; then echo 2; exit; fi
                echo $((now >= 4)) ;;
            /proc/cmdline) echo quiet ;;
            esac
        ''')
        stub('systemd-analyze', '''
            if [ "${1-}" = blame ]; then echo '100ms example.service'; exit; fi
            if [ "$now" -gt 0 ] && [ "$now" -lt 8 ]; then exit 1; fi
            if [ "${LC_ALL:-$LANG}" != C ]; then echo 'Start beendet in 3,250s (kernel)'; exit; fi
            if [ "$now" -gt 0 ]; then USER_TIME=4s; fi
            echo "Startup finished in 3.250s (kernel) + $USER_TIME (userspace)"
            if [ -e restored ]; then
                [ ! -e fail-restored-analyze ]
            else
                [ ! -e fail-analyze ]
            fi
        ''')
        stub('cut', 'echo 4')
        stub('dmesg', '''
            echo '[    1.250] Run /init as init process'
            echo '[    3.125] systemd[1]: starting'
            echo '<3>console message'
        ''')
        stub('journalctl', 'echo "[    5.250] gnome-shell: starting"')

    def measure(self, boots=1, user='8s', locale='C', restore=False, **extra_env):
        (self.tmp / 'clock').write_text('0\n')
        env = dict(os.environ, PATH=f'{self.tmp}:{os.environ["PATH"]}', LOGDIR=str(self.tmp),
                   TB323FU_HOST='fixture', TABLET_LANG=locale, USER_TIME=user, **extra_env)
        if restore:
            # The script finds flash-boot.sh next to itself; use the local stub.
            script = self.tmp / BOOT_TIME.name
            script.write_bytes(BOOT_TIME.read_bytes())
            cmd = ['bash', script, 'test.img', str(boots), '--restore', 'base.img']
        else:
            cmd = [BOOT_TIME, '--no-flash', '-', str(boots)]
        run = subprocess.run(cmd, cwd=self.tmp, env=env,
                             capture_output=True, text=True, check=True, timeout=10)
        return [line.split() for line in run.stdout.splitlines()]

    def test_ssh_precedes_systemd(self):
        rows = self.measure(boots=2)
        self.assertEqual(rows[1], ['boot', 'wall', 'kernel', 'user', 'init', 'sroot', 'gdm', 'con'])
        self.assertEqual(rows[3][1:4], ['4', '3.250', '4'])
        self.assertIn(['wall', '4.00', '4.00', '4.00'], rows)

    def test_missing_boot_id_stops_reboots_and_restores(self):
        # Boot 1 reaches now=8 after systemd finishes; boot_id then fails before boot 2.
        with self.assertRaises(subprocess.CalledProcessError) as failed:
            self.measure(boots=2, restore=True, BOOT_ID_MAX_NOW='8')
        self.assertIn('boot 2 not measured', failed.exception.stderr)
        self.assertEqual((self.tmp / 'clock').read_text(), '8\n')
        self.assertEqual((self.tmp / 'flashes').read_text().splitlines(), ['test.img', 'base.img'])

    def test_failed_measurements_keep_wall_and_columns(self):
        (self.tmp / 'fail-measure').touch()
        with self.assertRaises(subprocess.CalledProcessError) as failed:
            self.measure(boots=2)
        rows = [line.split() for line in failed.exception.stdout.splitlines()]
        self.assertEqual(rows[2:4], [['1', '-'] + ['-'] * 6, ['2', '4'] + ['-'] * 6])
        self.assertIn(['wall', '4.00', '4.00', '4.00'], rows)
        self.assertIn('boot 2: measurement failed', failed.exception.stderr)

    def test_systemd_timeout_stops_reboots_and_restores(self):
        (self.tmp / 'fail-analyze').touch()
        with self.assertRaises(subprocess.CalledProcessError) as failed:
            self.measure(boots=2, restore=True)
        self.assertIn('TIMEOUT waiting for systemd on boot 1', failed.exception.stderr)
        self.assertIn('1 4 - - - - - -', failed.exception.stdout.splitlines())
        self.assertEqual((self.tmp / 'clock').read_text(), '124\n')
        self.assertEqual((self.tmp / 'flashes').read_text().splitlines(), ['test.img', 'base.img'])

    def test_failed_systemd_output_is_not_a_measurement(self):
        (self.tmp / 'fail-analyze').touch()
        with self.assertRaises(subprocess.CalledProcessError) as failed:
            self.measure()
        self.assertIn('boot 1: measurement failed', failed.exception.stderr)
        self.assertIn('1 - - - - - - -', failed.exception.stdout.splitlines())

    def test_failed_flash_stops_before_waiting_or_rebooting(self):
        with self.assertRaises(subprocess.CalledProcessError) as failed:
            self.measure(boots=2, restore=True, FAIL_FLASH='test.img')
        self.assertIn('flash failed: test.img', failed.exception.stderr)
        self.assertEqual((self.tmp / 'clock').read_text(), '0\n')
        self.assertEqual((self.tmp / 'flashes').read_text().splitlines(), ['test.img'])

    def test_failed_restore_is_not_masked_by_new_boot_id(self):
        with self.assertRaises(subprocess.CalledProcessError) as failed:
            self.measure(restore=True, FAIL_FLASH='base.img')
        self.assertIn('restore failed: base.img', failed.exception.stderr)
        self.assertEqual((self.tmp / 'flashes').read_text().splitlines(), ['test.img', 'base.img'])

    def test_restored_boot_must_finish_startup(self):
        (self.tmp / 'fail-restored-analyze').touch()
        with self.assertRaises(subprocess.CalledProcessError) as failed:
            self.measure(restore=True)
        self.assertIn('TIMEOUT waiting for systemd on the restored boot', failed.exception.stderr)
        self.assertEqual((self.tmp / 'clock').read_text(), '128\n')

    def test_successful_flash_and_restore(self):
        rows = self.measure(restore=True)
        self.assertEqual(rows[2][1:4], ['4', '3.250', '4'])
        self.assertEqual((self.tmp / 'flashes').read_text().splitlines(), ['test.img', 'base.img'])

    def test_console_count_distinguishes_failure_from_zero(self):
        for command, count in [('exit 1', '-'), ('echo "<6>info"', '0')]:
            with self.subTest(command=command):
                (self.tmp / 'dmesg').write_text('#!/bin/sh\n' + command + '\n')
                rows = self.measure()
                self.assertEqual(rows[2][7], count)
                if count == '-':
                    self.assertNotIn('con', [row[0] for row in rows])
                else:
                    self.assertIn(['con', '0.00', '0.00', '0.00'], rows)

    def test_durations_and_locale(self):
        rows = self.measure(boots=2, user='1min 2.500s', locale='de_DE.UTF-8')
        self.assertEqual(rows[2], ['1', '-', '3.250', '62.5', '1.250', '3.125', '5.250', '1'])
        self.assertIn(['user', '33.25', '4.00', '62.50'], rows)
        for duration, seconds in [('1min', '60'), ('625ms', '0.625'), ('n/a', '-')]:
            with self.subTest(duration=duration):
                self.assertEqual(self.measure(user=duration)[2][3:5], [seconds, '1.250'])
