#!/bin/sh
# SPDX-License-Identifier: MIT
# codec-check.sh — on the tablet (root or user): iris hardware codecs via
# GStreamer V4L2 stateful elements, judged against software codecs, not by
# "the element exists" (hardware-status: probe != working).
#   decode: software-encode a reference clip (x264/x265/vp9enc), decode it with
#           the hardware decoder AND the software decoder, convert both to I420,
#           compare frame count and per-stream MD5 (decoders must be bit-exact).
#   encode: hardware-encode, then decode with the software decoder; frame count.
#   codec-check.sh [W H FRAMES]      # default 1920 1080 60
# Missing tools/elements are SKIP. Exit 1 on any FAIL, 77 if all skipped, else 0.
W=${1:-1920}; H=${2:-1080}; N=${3:-60}
for cmd in gst-launch-1.0 gst-inspect-1.0; do
	command -v "$cmd" >/dev/null || { echo "codec-check: SKIP (missing $cmd)"; exit 77; }
done
d=$(mktemp -d "${TMPDIR:-/tmp}/codec-XXXXXX") || exit 1
trap 'rm -rf "$d"' EXIT
status=77
frame=$((W * H * 3 / 2))
expected=$((frame * N))
# colorimetry=bt709: videotestsrc's default is not in the iris caps
# I420 for the software reference encoders (4:2:0 8-bit profiles), NV12 for the
# iris encoders (they refuse I420)
SRC="videotestsrc num-buffers=$N pattern=smpte ! video/x-raw,format=I420,width=$W,height=$H,framerate=30/1,colorimetry=bt709"
HWSRC=$(echo "$SRC" | sed s/I420/NV12/)
RAW="videoconvert ! video/x-raw,format=I420,width=$W,height=$H"
result() {
	echo "$label: $1 ($2)"
	case $1 in FAIL) status=1 ;; PASS) [ "$status" = 1 ] || status=0 ;; esac
}
needs() {
	for element do
		element=${element%% *}
		gst-inspect-1.0 --exists "$element" >/dev/null 2>&1 || {
			result SKIP "missing $element"
			return 1
		}
	done
}
g() { # stage output pipeline...
	stage=$1 file=$2; shift 2
	timeout 60 gst-launch-1.0 -q "$@" ! filesink "location=$file" >/dev/null 2>"$d/gst.log" || {
		rc=$? msg=$(head -n 1 "$d/gst.log")
		[ "$rc" != 124 ] || msg=timeout
		result FAIL "$stage rc $rc${msg:+: $msg}"; return 1
	}
	[ -s "$file" ] || { result FAIL "$stage: empty output"; return 1; }
	case $file in *.yuv)
		bytes=$(stat -c %s "$file")
		[ "$bytes" = "$expected" ] || {
			result FAIL "$stage: $((bytes / frame))/$N frames, $bytes/$expected bytes"; return 1
		} ;;
	esac
}

dec() { # name extension swenc parse swdec hwdec
	label="decode $1"; ref=$d/$1.$2 sw=$d/$1.sw.yuv hw=$d/$1.hw.yuv
	needs "$3" "$4" "$5" "$6" || return
	# A raw VP9 stream has no framing. Use WebM and parse after demux for iris.
	if [ "$1" = vp9 ]; then
		needs webmmux matroskademux || return
		mux=webmmux demux=matroskademux hwparse="matroskademux ! $4"
	else
		mux=$4 demux=$4 hwparse=$4
	fi
	g "reference encode" "$ref" $SRC ! $3 ! $mux || return
	g "software decode" "$sw" filesrc "location=$ref" ! $demux ! "$5" ! $RAW || return
	g "hardware decode" "$hw" filesrc "location=$ref" ! $hwparse ! "$6" ! $RAW || return
	ms=$(md5sum < "$sw") && mh=$(md5sum < "$hw") || { result FAIL "md5sum"; return; }
	if [ "$ms" = "$mh" ]; then r=PASS; else r=FAIL; fi
	result "$r" "$N frames, hw md5 $(printf %.12s "$mh"), sw md5 $(printf %.12s "$ms")"
	rm -f "$hw" "$sw"
}
enc() { # name hwenc parse swdec
	label="encode $1"; out=$d/$1.enc
	needs "$2" "$3" "$4" || return
	g "hardware encode" "$out" $HWSRC ! "$2" ! $3 || return
	g "software decode" "$out.yuv" filesrc "location=$out" ! "${3%% *}" ! "$4" ! $RAW || return
	result PASS "$(stat -c %s "$out") bytes, sw decode $N/$N frames"
	rm -f "$out.yuv"
}

echo "codec-check ${W}x$H, $N frames, $(uname -r | sed 's/.*+//') $(uname -v | cut -d' ' -f1)"
label=codec-check
needs videotestsrc videoconvert filesrc filesink || exit "$status"
# A raw file cannot carry AVC framing. Force byte-stream for both encoders.
h264="h264parse ! video/x-h264,stream-format=byte-stream"
dec h264 h264 "x264enc speed-preset=ultrafast" "$h264" avdec_h264 v4l2h264dec
dec hevc h265 "x265enc speed-preset=ultrafast" h265parse avdec_h265 v4l2h265dec
dec vp9 webm "vp9enc deadline=1 cpu-used=8" vp9parse vp9dec v4l2vp9dec
enc h264 v4l2h264enc "$h264" avdec_h264
enc hevc v4l2h265enc h265parse avdec_h265
gst-inspect-1.0 --exists v4l2av1dec >/dev/null 2>&1 && echo "av1: hw element present (not tested here)" || echo "av1: no hw element"
exit "$status"
