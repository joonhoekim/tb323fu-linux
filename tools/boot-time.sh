#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# boot-time.sh -- PC: boot-time measurement of one boot image over N boots
#   TB323FU_HOST=192.168.7.2 tools/boot-time.sh IMG [N=3] --restore BASE.img
#   tools/boot-time.sh --no-flash - [N]      # measure the running kernel
# Logs go to $LOGDIR (default ./logs).
# Flashes IMG with flash-boot.sh (that reboot is boot 1), then reboots
# N-1 more times with `systemctl reboot` (not reflashing). Per boot:
#   wall     s from starting the reboot or flash to SSH reporting a new boot ID (PC clock)
#   kernel   systemd-analyze "kernel" -- includes our initramfs /init, since
#            systemd only starts after switch_root
#   user     systemd-analyze "userspace", in seconds
#   init     kernel timestamp of "Run /init as init process" (kernel-only part)
#   sroot    kernel timestamp of systemd's first line (initramfs /init done)
#   gdm      monotonic s of the first gnome-shell journal line (greeter up)
#   con      kernel log lines below the console loglevel (what the panel
#            printed; the init summary is KERN_ALERT, so counted as well)
# plus `systemd-analyze blame | head -5` once per boot into the log file.
# Missing values are "-". A failed measurement sets a nonzero exit status
# after --restore BASE.img (required when IMG is flashed).
# Wait up to 240 s for SSH and another 120 s for systemd. A timeout stops the run.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
H=${TB323FU_HOST:-192.168.7.2}
restore=
flash=1
args=()
while [ $# -gt 0 ]; do
	case "$1" in
	--restore) restore=$2; shift 2 ;;
	--no-flash) flash=0; shift ;;
	*) args+=("$1"); shift ;;
	esac
done
img=${args[0]:--}
n=${args[1]:-3}
log="${LOGDIR:-./logs}/$(date +%Y-%m-%d)-boot-time-$(basename "${img%.img}").txt"
mkdir -p "$(dirname "$log")"
status=0
fail() { echo "$*" | tee -a "$log" >&2; status=1; }
s() { ssh -o ConnectTimeout=3 -o BatchMode=yes root@$H "$@"; }
bootid() {
	local id
	id=$(s 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null) && [ -n "$id" ] && echo "$id"
}
wait_up() { # old boot id -> seconds until ssh answers with a new boot id
	local t0=$1 old=$2 id i
	for ((i = 0; i < 120; i++)); do
		if id=$(bootid) && [ "$id" != "$old" ]; then
			echo "$(( $(date +%s) - t0 ))"; return 0
		fi
		sleep 2
	done
	return 1
}
wait_systemd() {
	local i
	for ((i = 0; i < 60; i++)); do
		s 'systemd-analyze >/dev/null 2>&1' && return 0
		sleep 2
	done
	return 1
}
measure() { # boot# wall
	local r
	r=$(s bash -s 2>>"$log" <<-'EOF'
		export LC_ALL=C
		# A duration such as "1min 2.500s" must occupy one column.
		times=$(set -o pipefail; systemd-analyze 2>/dev/null | awk '
			function seconds(value, prev) {
				if (value ~ /^[0-9]+min$/) return value * 60
				if (value ~ /^[0-9]+ms$/) value /= 1000
				else if (value ~ /^[0-9.]+s$/) sub(/s$/, "", value)
				else return "-"
				return prev ~ /^[0-9]+min$/ ? prev * 60 + value : value
			}
			BEGIN { k = u = "-" }
			NR == 1 {
				for (i = 3; i <= NF; i++) {
					if ($i == "(kernel)") k = seconds($(i-1), $(i-2))
					if ($i == "(userspace)") u = seconds($(i-1), $(i-2))
				}
			}
			END { print k, u }') || exit 1
		i=$(dmesg 2>/dev/null | sed -n 's/^\[ *\([0-9.]*\)\] Run \/init as init process.*/\1/p' | head -1)
		r=$(dmesg 2>/dev/null | sed -n 's/^\[ *\([0-9.]*\)\] systemd\[1\]: .*/\1/p' | head -1)
		g=$(journalctl -b -o short-monotonic _COMM=gnome-shell --no-pager 2>/dev/null | sed -n 's/^\[ *\([0-9.]*\)\].*/\1/p' | head -1)
		c=
		if cl=$(cut -f1 /proc/sys/kernel/printk 2>/dev/null) && [ -n "$cl" ]; then
			c=$(set -o pipefail; dmesg -r 2>/dev/null | awk -F '[<>]' -v L="$cl" '
				/^<[0-9]+>/ { seen = 1; if ($2 % 8 < L) n++ }
				END { if (seen) print n + 0 }') || c=
		fi
		# "-" for a missing value so the columns never shift (e.g. a cleared dmesg)
		echo "$times ${i:--} ${r:--} ${g:--} ${c:--}"
		echo "cmdline: $(cat /proc/cmdline)" >&2
		systemd-analyze blame 2>/dev/null | head -5 >&2
	EOF
	) || r=
	if [ -z "$r" ]; then
		fail "boot $1: measurement failed"
		r="- - - - - -"
	fi
	echo "$1 $2 $r" | tee -a "$log"
}
echo "boot-time $img N=$n host $H $(date)" | tee "$log"
echo "boot wall kernel user init sroot gdm con" | tee -a "$log"
[ $flash = 0 ] || [ -n "$restore" ] || { echo "--restore BASE.img is required when flashing"; exit 2; }
old=$(bootid) || { fail "tablet not reachable at $H"; exit 1; }
if [ $flash = 1 ]; then
	t0=$(date +%s)
	TB323FU_HOST=$H "$here/flash-boot.sh" "$img" 2>&1 | tail -2 | tee -a "$log" ||
		{ fail "flash failed: $img"; exit 1; }
	w=$(wait_up "$t0" "$old") || { fail "TIMEOUT waiting for boot 1"; exit 1; }
else
	w=-
fi
for b in 1 $(seq 2 "$n"); do
	if [ "$b" -gt 1 ]; then
		old=$(bootid) || { fail "boot $b not measured: missing boot ID before reboot"; break; }
		t0=$(date +%s)
		s 'systemctl reboot' 2>/dev/null
		w=$(wait_up "$t0" "$old") || { fail "TIMEOUT waiting for boot $b"; break; }
	fi
	if [ "$w" != - ] && ! wait_systemd; then
		fail "TIMEOUT waiting for systemd on boot $b"
		echo "$b $w - - - - - -" | tee -a "$log"
		break
	fi
	measure "$b" "$w"
done
echo "== mean/min/max" | tee -a "$log"
LC_ALL=C awk '$1 ~ /^[0-9]+$/ { for (c = 2; c <= 8; c++) if ($c ~ /^[0-9.]+$/) { v[c] += $c; k[c]++; if (!(c in mn) || $c < mn[c]) mn[c] = $c; if ($c > mx[c]) mx[c] = $c } }
	END { split("boot wall kernel user init sroot gdm con", h, " "); for (c = 2; c <= 8; c++) if (k[c]) printf "%-7s %8.2f %8.2f %8.2f\n", h[c], v[c]/k[c], mn[c], mx[c] }' "$log" | tee -a "$log"
if [ $flash = 1 ] && [ -n "$restore" ]; then
	echo "restoring $restore" | tee -a "$log"
	old=$(bootid) || fail "cannot verify restored boot: missing boot ID before restore"
	t0=$(date +%s)
	if ! TB323FU_HOST=$H "$here/flash-boot.sh" "$restore" 2>&1 | tail -1 | tee -a "$log"; then
		fail "restore failed: $restore"
	elif [ -n "$old" ]; then
		if ! wait_up "$t0" "$old" > /dev/null; then
			fail "TIMEOUT waiting for the restored boot"
		elif ! wait_systemd; then
			fail "TIMEOUT waiting for systemd on the restored boot"
		fi
	fi
fi
echo "log: $log"
exit "$status"
