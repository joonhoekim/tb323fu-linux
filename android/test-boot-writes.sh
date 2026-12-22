#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Offline tests for install.sh boot/wayback/write and the Android Action button.
# Usage: bash android/test-boot-writes.sh [Android shell with pipefail, e.g. mksh]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
installer=$here/../tools/install/install.sh
shell=$(command -v "${1:-bash}")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bin=$tmp/bin
mkdir "$bin"
# The scripts get only these commands and the stand-ins below, never a real adb,
# dd, sync, mount or reboot. All partition names refer to regular files in $tmp.
for name in bash awk cat cp cut dirname grep head id ls mkdir mv sed sha256sum sort stat tail tr uniq; do
	ln -s "$(command -v "$name")" "$bin/$name"
done
cat > "$bin/adb" <<'MOCK'
#!/usr/bin/env bash
set -eu
case $1 in
devices) printf 'List of devices attached\ntablet device\n'; exit ;;
reboot) exec reboot ;;
push) if [ "$2" != "$WORK/root.img.gz" ]; then cp "$2" linux.img; fi; exit ;;
shell) shift; if [ "$1" = -n ]; then shift; fi ;;
*) exit 99 ;;
esac
case $* in
'df -k /data') printf 'header\ndata 1 2 2000000\n'; exit ;;
'getprop ro.boot.slot_suffix') echo _a; exit ;;
"su -c '"*"'") cmd=${1:7:-1} ;;
*) exit 99 ;;
esac
case $cmd in
'mkdir -p /data/adb/tb323fu '*) exit 0 ;;
'ksud module list '*) echo tb323fu-switch-to-linux; exit ;;
'for d in modules_update '*) sha256sum "$ACTION"; exit ;;
esac
cmd=${cmd//\/dev\/block\/by-name\//}
cmd=${cmd//\/data\/adb\/tb323fu\//}
cmd=${cmd//\/data\/local\/tmp\/tb323fu-root.img.gz/root.img.gz}
case $cmd in
'sha256sum root.img.gz') sha256sum root.img.gz ;;
'rm -f root.img.gz') exit 0 ;;
*'zcat root.img.gz | dd of=root '*|*'head -c 7 root | sha256sum')
	"$ANDROID_SH" -c "$cmd"
	if [ "$fault" = root-adb ] && [[ $cmd == *sha256sum ]]; then exit 77; fi ;;
'sha256sum boot_b')
	sha256sum boot_b
	if [ "$fault" = preflight ] || { [ "$fault" = backup-read ] && [ -f writes ]; }; then exit 77; fi ;;
'sha256sum linux.img'|'sha256sum boot_a') sha256sum "${cmd#* }" ;;
'dd if='*)
	# Run the actual command chain so a trailing successful hash or sync
	# cannot hide the exit status of dd.
	"$ANDROID_SH" -c "$cmd"
	if [ "$fault" = "$(tail -1 writes)-adb" ]; then exit 77; fi ;;
*) echo "unexpected command: $cmd" >&2; exit 99 ;;
esac
MOCK
cat > "$bin/dd" <<'MOCK'
#!/usr/bin/env bash
set -eu
if [ "$1" = of=root ]; then
	echo root >> writes
	cat > root
	if [ "$fault" = root-dd ]; then exit 1; fi
	exit 0
fi
src=${1#if=}
dst=${2#of=}
case "$src:$dst" in
linux.img:boot_a|./linux.img:boot_a) op=linux ;;
boot_b:boot_a) op=restore ;;
boot_a:boot_b) op=backup ;;
*) exit 99 ;;
esac
echo "$op" >> writes
cp "$src" "$dst"
# Fail after the bytes are visible, as with a failed fsync.
if [ "$fault" = "$op-dd" ]; then exit 1; fi
if [ "$fault" = "$op-mismatch" ] || [[ $op == linux && $fault == restore-* ]]; then
	echo corrupt > "$dst"
fi
MOCK
cat > "$bin/sync" <<'MOCK'
#!/usr/bin/env bash
[ "$fault" != "$(tail -1 writes)-sync" ]
MOCK
cat > "$bin/stand-in" <<'MOCK'
#!/usr/bin/env bash
case ${0##*/} in
	reboot) echo reboot >> events ;;
	getprop) echo _a ;;
	blockdev) stat -c %s boot_a ;;
	zcat) cat "$1"; [ "$fault" != root-zcat ] ;;
esac
MOCK
chmod +x "$bin"/{adb,dd,sync,stand-in}
for name in reboot getprop blockdev sleep umount zcat; do
	ln -s stand-in "$bin/$name"
done
action=$here/switch-to-linux/action.sh
sed -e 's#/dev/block/by-name/##g' -e 's#/sys/class/block#./sys#g' \
	-e 's#/data/adb/tb323fu#.#g' -e 's#/proc/sys/vm/drop_caches#drop_caches#g' \
	-e 's/\[ -b /[ -f /g' "$action" > "$tmp/action.sh"

check() (
	mode=$1 fault=$2
	mkdir "$tmp/$mode-$fault"
	cd "$tmp/$mode-$fault"
	printf 'android' > stock-boot.img
	printf 'linux!!' > linux-boot.img
	cp stock-boot.img boot_a
	cp stock-boot.img boot_b
	cp linux-boot.img linux.img
	stock=$(sha256sum boot_b | cut -c1-64)
	want=$(sha256sum linux.img | cut -c1-64)
	echo "$stock" > android.sha256
	echo "$want" > linux.img.sha256
	case $mode in
	write)
		cp linux.img root.img.gz
		printf 'part_dev=root\npart_bytes=7\nroot_img_bytes=7\ndone_write=1\n' > state
		printf 'root_img_sha=%s\nroot_gz_sha=%s\nwritten_sha=%s\n' "$want" "$want" "$want" >> state
		set -- bash "$installer" write ;;
	boot)
		printf 'android_sha=%s\nlinux_boot_sha=%s\n' "$stock" "$want" > state
		printf 'done_boot=1\nboot_written=%s\n' "$want" >> state
		if [ "$fault" = pending ]; then echo boot_b_pending=1 >> state; fi
		set -- bash "$installer" boot ;;
	wayback)
		echo old > boot_b
		echo done_wayback=1 > state
		if [ "$fault" = config ]; then mkdir -p config/android-boot.sha256; fi
		set -- bash "$installer" wayback ;;
	action)
		cp ../action.sh .
		if [ "$fault" = restore-cache ]; then mkdir drop_caches; fi
		set -- "$shell" ./action.sh ;;
	esac
	run_test() {
		env -i PATH="$bin" HOME="$PWD" WORK="$PWD" ACTION="$action" ANDROID_SH="$shell" fault="$fault" \
			NONINTERACTIVE=1 CONFIRM='FLASH BOOT_A,WRITE BOOT_B,WRITE' "$@" > output 2>&1
	}
	status=0
	run_test "$@" || status=$?
	trap 'echo "FAIL $mode $fault ($status)"; cat output' ERR
	! grep -q 'command not found' output || false
	if [ "$fault" = ok ]; then
		[ "$status" = 0 ]
		if [ "$mode" = write ]; then
			cmp root linux.img
			grep -qx "written_sha=$want" state
			[ ! -f events ]
		elif [ "$mode" = wayback ]; then
			cmp boot_a boot_b
			grep -qx "android_sha=$stock" state
			[ ! -f events ]
		else
			cmp boot_a linux.img
			grep -qx reboot events
			if [ "$mode" = boot ]; then grep -qx "boot_written=$want" state; grep -qx done_boot=1 state; fi
		fi
	else
		[ "$status" != 0 ]
		[ ! -f events ]
		if [ "$fault" = preflight ] || [ "$fault" = pending ]; then
			[ ! -f writes ]
		elif [ "$mode" = write ]; then
			grep -qx root writes
			! grep -Eq '^(done_write=1|written_sha=.)' state || false
		elif [ "$mode" = wayback ]; then
			grep -qx backup writes
			! grep -Eq '^(done_wayback=1|android_sha=)' state || false
			if [ "$fault" = backup-dd ]; then
				cmp boot_a boot_b
				grep -qx boot_b_pending=1 state
				fault=ok run_test "$@"
				[ "$(cat writes)" = $'backup\nbackup' ]
				grep -qx boot_b_pending=0 state
				grep -qx done_wayback=1 state
			fi
		else
			[ "$(cat writes)" = $'linux\nrestore' ]
			if [ "$mode" = boot ]; then
				! grep -Eq '^(done_boot=1|boot_written=.)' state || false
			fi
			if [[ $fault == restore-* ]]; then
				grep -qi 'do not reboot' output
				! grep -q 'Android again' output || false
			else
				cmp boot_a boot_b
				grep -q 'Android again' output
			fi
		fi
	fi
	echo "ok $mode $fault"
)
for mode in boot action; do
	for fault in ok linux-dd linux-sync linux-mismatch restore-dd restore-sync restore-mismatch; do
		check "$mode" "$fault"
	done
done
check action restore-cache
for fault in preflight pending linux-adb restore-adb; do check boot "$fault"; done
for fault in ok preflight backup-dd backup-sync backup-mismatch backup-adb backup-read config; do check wayback "$fault"; done
for fault in ok root-dd root-zcat root-adb; do check write "$fault"; done
