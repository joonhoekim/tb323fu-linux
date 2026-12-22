#!/bin/sh
# SPDX-License-Identifier: MIT
# Exercise the sleep hook without a system bus or a real suspend.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
# Stand in for the NixOS profile even on hosts that have one.
mkdir "$t/profile"
sed "s|/run/current-system/sw/bin|$t/profile|" "$here/systemd/system-sleep/tb323fu-sensors" > "$t/hook"
cat > "$t/systemctl" <<'MOCK'
#!/bin/sh
echo "$*" >> "$LOG"
exit "$STATUS"
MOCK
cat > "$t/profile/timeout" <<'MOCK'
#!/bin/sh
echo "timeout $1" >> "$LOG"
shift
exec "$@"
MOCK
chmod +x "$t/systemctl" "$t/profile/timeout"
check() {
	: > "$t/log"
	PATH=$t LOG=$t/log STATUS=$2 /bin/sh "$t/hook" "$1" suspend
	if [ "$(cat "$t/log")" != "$3" ]; then
		echo "unexpected commands for $1 (status $2)" >&2
		cat "$t/log" >&2
		exit 1
	fi
}
check pre 0 'stop iio-sensor-proxy.service'
check pre 1 'stop iio-sensor-proxy.service'
for status in 0 1 124; do
	check post "$status" 'timeout 3
start iio-sensor-proxy.service'
done
rm "$t/profile/timeout"
check post 0 'start --no-block iio-sensor-proxy.service'
echo 'sensor sleep hook: 6 checks passed'
