#!/bin/sh
# SPDX-License-Identifier: MIT
# av1-check.sh — on the tablet (root or video group): iris AV1 decode through the
# stateful V4L2 client v4l2dec.py, bit-exact against libdav1d via ffmpeg.
# Also runs VP9 as a control.
#   av1-check.sh [DIR]     # default /tmp/av1t; needs ffmpeg (libsvtav1,
#                          # libaom-av1, libdav1d, libvpx) and v4l2dec.py in DIR
# Per stream: frames decoded, MD5 of hw vs sw raw (NV12 8-bit / P010 10-bit,
# visible area), frames that differ, new iris session errors if dmesg is readable.
# Missing tools/codecs are SKIP. Exit 1 on any FAIL, 77 if all skipped, else 0.
# Each encode/decode has a 60 s timeout (rc 124).
for cmd in ffmpeg python3; do
	command -v "$cmd" >/dev/null || { echo "av1-check: SKIP (missing $cmd)"; exit 77; }
done
D=${1:-/tmp/av1t}
[ -r "$D/v4l2dec.py" ] || { echo "av1-check: SKIP (missing $D/v4l2dec.py)"; exit 77; }
cd "$D" || exit 1
d=$(mktemp -d ./av1-XXXXXX) || exit 1
trap 'rm -rf "$d"' EXIT
E="timeout 60 ffmpeg -hide_banner -loglevel error -y"
encoders=$($E -encoders) && decoders=$($E -decoders) || { echo "av1-check: FAIL (ffmpeg codec list)"; exit 1; }
status=77
result() {
	echo "$n: $1 ($2)"
	case $1 in FAIL) status=1 ;; PASS) [ "$status" = 1 ] || status=0 ;; esac
}

compare() { # Read a frame at a time: the 4K P010 pair is nearly 500 MB.
	python3 - "$@" <<'PY'
import hashlib, sys
fs, count = map(int, sys.argv[3:])
mh, ms = hashlib.md5(), hashlib.md5()
diff = 0
with open(sys.argv[1], 'rb') as hw, open(sys.argv[2], 'rb') as sw:
    while True:
        a, b = hw.read(fs), sw.read(fs)
        if not a and not b:
            break
        mh.update(a)
        ms.update(b)
        diff += a != b
    hn, sn = hw.tell(), sw.tell()
def frames(n):
    whole, extra = divmod(n, fs)
    return f'{whole}/{count} frames' + (f' + {extra} B' if extra else '')
print(f'hw {frames(hn)} md5 {mh.hexdigest()[:12]}, '
      f'sw {frames(sn)} md5 {ms.hexdigest()[:12]}, differing {diff}')
sys.exit(diff != 0 or hn != count * fs or sn != count * fs)
PY
}

check() { # name size frames pixfmt encoder args...
	n=$1 size=$2 count=$3 pix=$4 enc=$5; shift 5
	case $pix in yuv420p10le) cap=P010 pf=p010le bpp=2 ;; *) cap=NV12 pf=nv12 bpp=1 ;; esac
	case $n in vp9) dec=libvpx-vp9 ;; *) dec=libdav1d ;; esac
	echo "$decoders" | grep -q " $dec " || { result SKIP "missing decoder $dec"; return; }
	if [ ! -s "$n.ivf" ]; then
		echo "$encoders" | grep -q " $enc " || { result SKIP "missing encoder $enc"; return; }
		$E -f lavfi -i "testsrc2=size=$size:rate=30" -frames:v "$count" -pix_fmt "$pix" \
			-c:v "$enc" "$@" "$d/$n.ivf" 2>"$d/ffmpeg.log" || {
			result FAIL "reference encode rc $? $(tail -n 1 "$d/ffmpeg.log")"; return
		}
		[ -s "$d/$n.ivf" ] && mv "$d/$n.ivf" . || { result FAIL "no reference clip"; return; }
	fi
	hw=$d/$n.hw.yuv sw=$d/$n.sw.yuv
	start=$(date '+%F %T.%6N')
	timeout 60 python3 v4l2dec.py "$n.ivf" "$hw" --cap "$cap" > "$n.hw.log" 2>&1; rc=$?
	se=unavailable
	if log=$(dmesg --since "$start" 2>/dev/null); then
		se=$(printf '%s\n' "$log" | grep -ci 'iris.*session error')
	fi
	r=FAIL
	if [ "$rc" != 0 ]; then
		detail="hardware decode rc $rc, see $n.hw.log"
	elif [ ! -s "$hw" ]; then
		detail="hardware decode: empty output, see $n.hw.log"
	elif $E -c:v "$dec" -i "$n.ivf" -pix_fmt "$pf" -f rawvideo "$sw"; then
		fs=$(( ${size%x*} * ${size#*x} * 3 / 2 * bpp ))
		if detail=$(compare "$hw" "$sw" "$fs" "$count"); then
			case $se in 0|unavailable) r=PASS ;; esac
		fi
	else
		detail="software decode rc $?"
	fi
	capture=$(grep -m1 CAPTURE "$n.hw.log" | cut -d' ' -f2-3)
	result "$r" "$detail, session errors $se${capture:+, $capture}"
	rm -f "$hw" "$sw"
}
check vp9      1920x1080 30 yuv420p     libvpx-vp9 -deadline realtime -cpu-used 8
check svt8     1920x1080 30 yuv420p     libsvtav1 -preset 12
check aom8     1920x1080 30 yuv420p     libaom-av1 -cpu-used 8 -row-mt 1
check svt10    1920x1080 30 yuv420p10le libsvtav1 -preset 12
check svt8-4k  3840x2160 10 yuv420p     libsvtav1 -preset 12
check svt10-4k 3840x2160 10 yuv420p10le libsvtav1 -preset 12
exit "$status"
