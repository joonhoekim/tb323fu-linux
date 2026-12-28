#!/bin/sh
# SPDX-License-Identifier: MIT
# Exercise the whole command with a fake tablet. Usage: test-check.sh [SHELL]
set -eu
shell=${1:-sh}
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
cd "$t"
cat > check <<'EOF'
systemctl() {
	[ "$1" = --failed ] || return 1
	if [ -e bus-down ]; then echo private-error >&2; return 1; fi
	cat units
}
uname() { echo "${RELEASE:-7.3.0-tb323fu-t72}"; }
df() {
	[ -e df-down ] && return 1
	echo header
	echo disk 0 0 "${FREE:-4194304}"
	[ ! -e df-late-error ]
}
EOF
printf '%s\n' '#!/bin/sh' 'exit 1' > tb323fu-ctl
chmod +x tb323fu-ctl
export PATH="$t:$PATH"
sed -E 's#/(proc|sys|dev|etc|usr|run)/#./\1/#g; s#\./dev/null#/dev/null#g' \
	"$here/bin/tb323fu-check" >> check
mkdir -p proc/device-tree/gpio-keys/switch-lid proc/bus/input proc/asound dev/dri \
	etc usr/share/tb323fu sys/class/net/wlan0/wireless sys/class/bluetooth/hci0 \
	sys/class/power_supply/bat sys/bus/i2c/drivers/aw882xx_smartpa
printf 'lenovo,baldur\0qcom,kaanapali\0' > proc/device-tree/compatible
echo 'PRETTY_NAME=Test' > etc/os-release
echo 0.4.5 > usr/share/tb323fu/platform-version
touch units etc/NIXOS dev/dri/renderD128 dev/fastrpc-adsp-secure dev/media0
for name in adsp cdsp; do
	d=sys/class/remoteproc/remoteproc-$name
	mkdir -p "$d"
	echo "$name" > "$d/name"
	echo running > "$d/state"
done
echo TB323FU > proc/asound/cards
echo 120 > proc/uptime
touch sys/bus/i2c/drivers/aw882xx_smartpa/1-0034 sys/bus/i2c/drivers/aw882xx_smartpa/1-0035
echo Battery > sys/class/power_supply/bat/type
echo 50 > sys/class/power_supply/bat/capacity
echo Discharging > sys/class/power_supply/bat/status
inputs=proc/bus/input/devices
tablet() {
	cat > "$inputs" <<'EOF'
N: Name="NVTCapacitiveTouchScreen"

N: Name="NVTCapacitivePen"

N: Name="gpio-keys"
B: SW=3

N: Name="private-name-aw86927-haptics"
U: Uniq=private-serial
S: Sysfs=/devices/private-path
B: SW=1
EOF
	for name do printf '\nN: Name="%s"\n' "$name" >> "$inputs"; done
}
run() {
	want=$1; shift
	rc=0
	"$shell" ./check "$@" > out 2>&1 || rc=$?
	if [ "$rc" != "$want" ] || grep -q 'private-' out; then
		echo "unexpected output or exit status ($rc, expected $want)" >&2
		cat out >&2; exit 1
	fi
}
expect() {
	grep -Eq "$1" out || { echo "missing: $1" >&2; cat out >&2; exit 1; }
	echo "ok: $1"
}
motor=aw86927-haptics
tablet "$motor" "$motor"
run 0
expect '^INFO haptics +2 of 2 motor inputs \(vibration not tested\)'
expect '^INFO lid +.*SW_LID'
expect '^== 0 failed, 0 warnings,'
tablet "$motor"
run 0 --markdown
expect '^WARN haptics +1 of 2 motor inputs'
expect '^\*\*tb323fu-check\*\*: 0 failed, 1 warnings,'
tablet
sed -i 's/SW=3/SW=2/' "$inputs"
run 0
expect '^WARN haptics +0 of 2 motor inputs'
expect '^WARN lid '
expect '^== 0 failed, 2 warnings,'
rmdir proc/device-tree/gpio-keys/switch-lid
tablet "$motor" "$motor"
RELEASE=7.3.0-tb323fu-t63 run 0
expect '^SKIP lid '
expect '^== 0 failed, 0 warnings,'
sed -i 's/NVTCapacitive/privately-named-NVTCapacitive/' "$inputs"
run 1
expect '^FAIL touch '
expect '^WARN pen '
expect '^== 1 failed, 1 warnings,'
rm "$inputs"
run 0 --markdown
expect '^SKIP inputs '
expect '^\*\*tb323fu-check\*\*: 0 failed, 0 warnings,'
tablet "$motor" "$motor"
touch bus-down df-down
run 0
expect '^SKIP units '
expect '^SKIP disk '
rm bus-down df-down
touch df-late-error
run 0
expect '^SKIP disk '
rm df-late-error
printf '%s\n' 'foo.service failed' 'bar@private-instance.service failed' 'private-name.mount failed' > units
run 0 --markdown
expect '^WARN units +failed: foo.service bar@\*\.service \(1 other\)$'
expect '^PASS disk +root: 4 GB free'
: > units
FREE=524288 run 0
expect '^WARN disk +root: 0 GB free'
echo other > proc/device-tree/compatible
run 2
expect 'nothing to check'
