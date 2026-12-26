#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Exercise the download preview without a network client or credentials.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/work"
for name in bash cat dirname grep id rm; do
	ln -s "$(command -v "$name")" "$tmp/bin/$name"
done

echo 'keep me' > "$tmp/marker"
cp "$tmp/marker" "$tmp/work/.gh-auth"
env -i PATH="$tmp/bin" HOME="$tmp" WORK="$tmp/work" \
	bash "$here/install.sh" --dry-run download > "$tmp/output"
grep -Fq '[dry-run] download' "$tmp/output"
cmp "$tmp/marker" "$tmp/work/.gh-auth"
[ ! -e "$tmp/work/state" ]
echo 'ok: download preview preserves .gh-auth and writes no state'
