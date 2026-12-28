#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Exercise build.sh with a small installed tree, without a kernel build or squashfs-tools.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mods=$t/7.3.0-test
mkdir -p "$t/bin" "$t/out/usr" "$mods/kernel" "$mods/extra"
touch "$t/regulatory.db" "$t/regulatory.db.p7s"
# Keep the cpio file list as output; the compiler and compressor are stubs.
ln -s "$(command -v cat)" "$t/out/usr/gen_init_cpio"
cat > "$t/bin/mksquashfs" <<'EOF'
#!/bin/sh
touch "$2"
EOF
chmod +x "$t/bin/mksquashfs"
export PATH=$t/bin:$PATH
for m in qcom_pil_info qcom_common qcom_sysmon qcom_q6v5 qcom_q6v5_pas nt36536_ts; do
	touch "$t/out/$m.ko" "$mods/kernel/$m.ko"
	echo "kernel/$m.ko:" >> "$t/early"
done

build() {
	"$here/build.sh" -c true -b /dev/null -F /dev/null -r "$t" -k "$t/out" "$@" "$t/out.gz" > "$t/log" 2>&1
}
reject() {
	if build -m "$mods" || ! grep -Fq "$2" "$t/log"; then
		echo "FAIL: $1"; cat "$t/log"; exit 1
	fi
	echo "ok: $1"
}
shared() {
	build -m "$mods" || { cat "$t/log"; exit 1; }
	gzip -dc "$t/out.gz" | grep '^file /lib/modules/7\.3\.0-test\.sqfs ' >/dev/null
	grep -q ', 7 modules,' "$t/log" || { cat "$t/log"; exit 1; }
	echo "ok: $1"
}

amp=snd-soc-aw882xx.ko
reject 'no modules.dep' "no $mods/modules.dep"
cp "$t/early" "$mods/modules.dep"
reject 'early modules alone' "$amp is not in $mods/modules.dep"
touch "$mods/extra/$amp" "$mods/extra/other-$amp"
echo "extra/other-$amp: extra/$amp" >> "$mods/modules.dep"
reject 'not indexed as a module' "$amp is not in $mods/modules.dep"
rm "$mods/extra/other-$amp"
cp "$t/early" "$mods/modules.dep"
echo "extra/$amp: kernel/qcom_common.ko" >> "$mods/modules.dep"
shared 'indexed amplifier with dependencies'
mv "$mods/extra/$amp" "$mods/$amp"
reject 'stale index despite a copy elsewhere' "missing $mods/extra/$amp"
rm "$mods/$amp"
reject 'missing file' "missing $mods/extra/$amp"
rmdir "$mods/extra"
mkdir -p "$mods/updates/dkms"
touch "$mods/updates/dkms/snd_soc_aw882xx.ko.zst"
cat "$t/early" > "$mods/modules.dep"
echo 'updates/dkms/snd_soc_aw882xx.ko.zst:' >> "$mods/modules.dep"
shared 'compressed module outside extra/'
sed -i '/nt36536_ts/d' "$mods/modules.dep"
reject 'missing early module' 'nt36536_ts.ko is not in'

build || { cat "$t/log"; exit 1; }
gzip -dc "$t/out.gz" > "$t/list"
test "$(grep -c '^file /lib/modules/' "$t/list")" = 6
test "$(grep -c '^file /lib/modules/[^/]*\.ko ' "$t/list")" = 6
echo 'ok: without -m only the six early modules are copied'
