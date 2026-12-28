#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Offline test of install.sh [--dry-run] host with a custom Linux adb.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
if [ -e /proc/sys/fs/binfmt_misc/WSLInterop ] || grep -qi microsoft /proc/version 2>/dev/null; then
	echo 'skip: WSL uses adb.exe instead of the native Linux adb link'
	exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bin=$tmp/bin
work=$tmp/work
adb="$tmp/custom adb"
link=$work/bin/adb

# No system adb or package manager on PATH. Report arm64 to skip binfmt setup.
mkdir "$bin"
for name in awk bash df dirname grep id ln mkdir mv numfmt sed tail; do
	ln -s "$(command -v "$name")" "$bin/$name"
done
printf '%s\n' '#!/bin/sh' 'echo aarch64' > "$bin/uname"
printf '%s\n' '#!/bin/sh' 'echo "$*" >> "$HOME/calls"' > "$adb"
chmod +x "$bin/uname" "$adb"
host() {
	env -i PATH="$bin" HOME="$tmp" WORK="$work" ADB="$adb" NONINTERACTIVE=1 \
		bash "$here/install.sh" "$@" host > "$tmp/output" 2>&1
}
trap 'echo "FAIL: $BASH_COMMAND"; cat "$tmp/output"' ERR

host --dry-run
[ ! -e "$work" ]
grep -Fq "[dry-run] ln -sfT $adb $link" "$tmp/output"

# An older adb is both the existing link target and available on PATH.
mkdir -p "$work/bin"
printf '%s\n' '#!/bin/sh' 'echo old >> "$HOME/calls"' > "$bin/adb"
chmod +x "$bin/adb"
ln -s "$bin/adb" "$link"
host --dry-run
[ "$(readlink "$link")" = "$bin/adb" ]
[ ! -e "$work/state" ]
[ ! -e "$tmp/calls" ]

check_failure() {
	local status=0
	host || status=$?
	[ "$status" = 1 ]
	[ ! -e "$tmp/calls" ]
	[ ! -e "$work/state" ]
}
adb="$tmp/missing" check_failure
[ "$(readlink "$link")" = "$bin/adb" ]
touch "$tmp/not-executable"
adb="$tmp/not-executable" check_failure
[ "$(readlink "$link")" = "$bin/adb" ]

# A directory must not absorb the link and leave the old adb first on PATH.
rm "$link"
mkdir "$link"
check_failure
rmdir "$link"
ln -s "$bin/adb" "$link"

host
[ "$(readlink "$link")" = "$adb" ]
[ "$(cat "$tmp/calls")" = version ]
grep -qx done_host=1 "$work/state"

# Resolve a relative ADB from the caller's directory, not from WORK/bin.
: > "$tmp/calls"
(cd "$tmp" && adb='custom adb' host)
[ "$(cat "$tmp/calls")" = version ]
echo 'ok: host previews preserve files; host uses the custom adb or stops if setup fails'
