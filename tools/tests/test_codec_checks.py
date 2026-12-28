# SPDX-License-Identifier: MIT
"""Offline tests for tools/codec-check.sh and tools/av1-check.sh."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]


class CodecChecks(unittest.TestCase):
    def stub(self, name, body):
        path = self.tmp / name
        path.write_text('#!/bin/sh\nset -eu\n' + body)
        path.chmod(0o755)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.stub('dmesg', '''
            echo "$*" >> dmesg.args
            [ "$1" = --since ] && [ -n "$2" ] || exit 1
            echo 'unrelated: session error'
            case $LOG in denied) exit 1 ;; error) echo 'qcom-iris: session error' ;; esac
        ''')
        self.stub('gst-inspect-1.0', '''
            case "$2:$MISSING" in v4l2*:all) exit 1 ;; esac
            [ "$2" != "$MISSING" ]
        ''')
        self.stub('gst-launch-1.0', '''
            for arg do :; done
            case $arg in *h264.enc) case $* in *stream-format=byte-stream*) ;; *) exit 1 ;; esac ;; esac
            exec write-output "${arg#location=}" 768 384
        ''')
        self.stub('ffmpeg', '''
            for arg do :; done
            case $arg in
                -encoders) echo ' V..... libvpx-vp9 VP9' ;;
                -decoders) [ "$MISSING" = libvpx-vp9 ] || echo ' V..... libvpx-vp9 VP9'
                           echo ' V..... libdav1d AV1' ;;
                *) exec write-output "$arg" 93312000 3110400 ;;
            esac
        ''')
        (self.tmp / 'v4l2dec.py').write_text(
            "import os, sys\nos.execlp('write-output', 'write-output', sys.argv[2], '93312000', '3110400')\n"
        )
        self.stub('write-output', '''
            file=$1 size=$2
            case $file in *.yuv) ;; *) size=8 ;; esac
            if [ "${file##*/}" = "$TARGET" ]; then
                case $FAULT in
                    empty) : > "$file"; exit 0 ;;
                    short) size=$((size - $3)) ;;
                    fail) truncate -s "$size" "$file"; exit 7 ;;
                esac
            fi
            truncate -s "$size" "$file"
        ''')

    def run_check(self, script, expected_rc, target='', fault='', missing='', log=''):
        env = dict(PATH=f'{self.tmp}:{os.environ["PATH"]}', TMPDIR=str(self.tmp),
                   TARGET=target, FAULT=fault, MISSING=missing, LOG=log)
        args = [self.tmp] if script == 'av1' else ['16', '16', '2']
        proc = subprocess.run([TOOLS / f'{script}-check.sh', *args], text=True,
                              capture_output=True, cwd=self.tmp, env=env, timeout=15)
        self.assertEqual(proc.returncode, expected_rc, proc.stdout + proc.stderr)
        self.assertFalse(list(self.tmp.rglob('*.yuv')))
        return proc.stdout

    def test_av1_uses_dmesg_since_not_clear(self):
        out = self.run_check('av1', 0)
        self.assertIn('vp9: PASS', out)
        self.assertIn('session errors 0', out)
        dmesg_args = (self.tmp / 'dmesg.args').read_text()
        self.assertRegex(dmesg_args, r'^--since .+\n$')
        self.assertNotIn('-C', dmesg_args)
        self.assertIn('session errors unavailable', self.run_check('av1', 0, log='denied'))
        self.assertIn('session errors 1', self.run_check('av1', 1, log='error'))

    def test_failure_propagates_exit_status(self):
        self.assertEqual(self.run_check('codec', 0).count(': PASS'), 5)
        out = self.run_check('codec', 1, 'hevc.hw.yuv', 'fail')
        self.assertIn('decode hevc: FAIL', out)
        self.assertEqual(out.count(': PASS'), 4)
        self.assertIn('vp9: FAIL', self.run_check('av1', 1, 'vp9.hw.yuv', 'fail'))

    def test_empty_and_truncated_outputs_fail(self):
        self.assertIn('encode h264: FAIL', self.run_check('codec', 1, 'h264.enc', 'empty'))
        self.assertIn('decode vp9: FAIL', self.run_check('codec', 1, 'vp9.sw.yuv', 'short'))
        self.assertIn('vp9: FAIL', self.run_check('av1', 1, 'vp9.sw.yuv', 'empty'))
        self.assertIn('vp9: FAIL', self.run_check('av1', 1, 'vp9.hw.yuv', 'short'))

    def test_missing_plugins_skip(self):
        out = self.run_check('codec', 0, missing='x264enc')
        self.assertIn('decode h264: SKIP', out)
        self.assertEqual(out.count(': PASS'), 4)
        self.assertEqual(self.run_check('codec', 77, missing='all').count(': SKIP'), 5)
        self.assertEqual(self.run_check('av1', 77, missing='libvpx-vp9').count(': SKIP'), 6)
