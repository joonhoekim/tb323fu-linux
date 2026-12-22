#!/system/bin/sh
# SPDX-License-Identifier: MIT
# Switch to Linux: the KernelSU "Action" button. Writes the Linux boot image
# to boot_a and reboots into it -- what tools/cycle.sh does from a PC, done on
# the tablet.
#
# Which image:
#   1. the Linux that was running last: back-to-android saves boot_a to
#      /var/lib/tb323fu/linux-current.img (+ .sha256) on the Linux state
#      root (below; baldur-root when there is one), mounted here read-only
#      (ro,noload -- no journal replay, nothing written) -- or, when that
#      image is a kernel still on trial or one that failed its trial
#      (kernel-state there, docs/helper.md "Kernel updates"), the last
#      confirmed one, linux-good.img;
#   2. otherwise the staged fallback (android/install-module.sh stage IMG):
#      /data/adb/tb323fu/linux.img (+ .sha256).
# The way back is back-to-android in Linux (volume up+down held 10 s, or the
# "Android" quick-settings tile), which copies boot_b into boot_a -- so this
# refuses to write unless boot_b holds the known Android image
# (android.sha256 in this module, written by install-module.sh from boot_b).
# Every step is checked; on any doubt it stops without rebooting.
MOD=${0%/*}
D=/data/adb/tb323fu
img=$D/linux.img
a=/dev/block/by-name/boot_a
b=/dev/block/by-name/boot_b
fail() { echo "! $*"; echo "! stopped, still in Android"; exit 1; }
h() { sum=$(sha256sum "$1") || return 1; echo "${sum%% *}"; }

android=$(cut -c1-64 "$MOD/android.sha256" 2>/dev/null)
[ ${#android} -eq 64 ] || fail "module has no android.sha256"
M=$D/root
cleanup() { umount "$M" 2>/dev/null; }
trap cleanup EXIT
img= want= src=
# >>> state root (android/test-state-root.sh runs this part offline)
# The Linux state root, as the initramfs picks it: the first present of
# baldur-root, baldur-root-sd, then the tb323fu-* partitions in sorted order
# (byte order is that order). Names from by-name (the UFS partitions) and from
# sysfs (also the microSD card's, which by-name does not list).
roots() { { ls /dev/block/by-name/ 2>/dev/null
	for u in /sys/class/block/*/uevent; do sed -n 's/^PARTNAME=//p' "$u" 2>/dev/null; done
	} | grep -E '^(baldur-root|baldur-root-sd|tb323fu-.+)$' | LC_ALL=C sort -u; }
partdev() { [ -b "/dev/block/by-name/$1" ] && { echo "/dev/block/by-name/$1"; return 0; }
	for u in /sys/class/block/*/uevent; do
		grep -qx "PARTNAME=$1" "$u" 2>/dev/null || continue
		d=/dev/block/$(sed -n 's/^DEVNAME=//p' "$u")
		[ -b "$d" ] && { echo "$d"; return 0; }
	done; return 1; }
state=$(roots | head -n1)
# <<< state root
if [ -n "$state" ] && root=$(partdev "$state"); then
	mkdir -p "$M"
	if ! e=$(mount -t ext4 -o ro,noload "$root" "$M" 2>&1); then
		echo "- the root partition $state does not mount read-only (${e:-no reason given})"
	elif [ -f "$M/var/lib/tb323fu/linux-current.img" ]; then
		img=$M/var/lib/tb323fu/linux-current.img
		want=$(cut -c1-64 "$img.sha256" 2>/dev/null)
		src="last running Linux (root partition $state)"
	else
		echo "- no Linux image saved on $state"
	fi
fi
# >>> kernel trial (android/test-state-root.sh runs this part offline)
# Kernel updates (docs/helper.md): a kernel the helper installed is on trial
# until a Linux system confirms it, and one that did not start is recorded as
# failed (kernel-state on the state root). When the saved image is such a
# kernel, write the last confirmed one (linux-good.img) instead.
ks=$M/var/lib/tb323fu/kernel-state
kget() { sed -n "s/^$1=//p" "$ks" 2>/dev/null | tail -n1; }
if [ ${#want} -eq 64 ] && [ -f "$ks" ]; then
	why=
	[ "$want" = "$(kget trial_sha256)" ] && why="kernel $(kget trial) is on trial (not confirmed yet)"
	[ "$want" = "$(kget failed_sha256)" ] && why="kernel $(kget failed) did not start"
	if [ -n "$why" ]; then
		gw=$(kget good_sha256)
		if [ ${#gw} -eq 64 ] && [ -f "$M/var/lib/tb323fu/linux-good.img" ]; then
			echo "- the saved image: $why; using the last good one ($(kget good)) instead"
			img=$M/var/lib/tb323fu/linux-good.img; want=$gw
			src="last good Linux (linux-good.img, root partition $state)"
		else
			echo "- note: the saved image: $why, and there is no linux-good.img; using it anyway"
		fi
	fi
fi
# <<< kernel trial
if [ ${#want} -ne 64 ]; then
	cleanup
	img=$D/linux.img
	want=$(cut -c1-64 "$img.sha256" 2>/dev/null)
	src="staged $img"
fi
[ ${#want} -eq 64 ] && [ -f "$img" ] || fail "no Linux image (none saved by back-to-android, none staged)"
echo "- image: $src"
[ "$(getprop ro.boot.slot_suffix)" = _a ] || fail "running slot is not _a"
[ -b "$a" ] && [ -b "$b" ] || fail "no boot_a/boot_b"
size=$(blockdev --getsize64 "$a")
[ "$(stat -c %s "$img")" = "$size" ] || fail "image is not $size bytes (boot_a size)"

echo "- checking the image"
if [ "$(h "$img")" != "$want" ]; then
	# a half-written save on the state root: fall back to the staged one
	[ "$img" = "$D/linux.img" ] && fail "image hash mismatch"
	echo "- $src does not match its hash; using the staged image"
	cleanup; img=$D/linux.img; want=$(cut -c1-64 "$img.sha256" 2>/dev/null)
	[ ${#want} -eq 64 ] && [ -f "$img" ] || fail "no staged image either"
	[ "$(stat -c %s "$img")" = "$size" ] || fail "staged image is not $size bytes"
	[ "$(h "$img")" = "$want" ] || fail "staged image hash mismatch"
fi
echo "- checking boot_b (the way back)"
[ "$(h "$b")" = "$android" ] || fail "boot_b is not the Android image -- there would be no way back"
[ "$(h "$a")" = "$android" ] || echo "- note: boot_a was not the stock Android image"

write_boot_a() {
	dd if="$1" of="$a" bs=1M conv=fsync 2>/dev/null && sync || return 1
	cleanup
	echo 3 > /proc/sys/vm/drop_caches || return 1
	[ "$(h "$a")" = "$2" ]
}

echo "- writing boot_a"
if ! write_boot_a "$img" "$want"; then
	echo "! boot_a write or verification failed, restoring Android from boot_b"
	if write_boot_a "$b" "$android"; then
		fail "boot_a is Android again"
	fi
	fail "could not verify the Android restore to boot_a -- do not reboot; rerun or use EDL"
fi
echo "- boot_a = Linux $(echo "$want" | cut -c1-16)"
echo "- rebooting into Linux in 3 s (back: volume up+down held 10 s)"
sleep 3
reboot
