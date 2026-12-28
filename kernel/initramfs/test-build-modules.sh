#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Exercise build.sh with a small installed tree, without a kernel build or squashfs-tools.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mods=$t/7.4.0-test
mkdir -p "$t/bin" "$t/out/scripts" "$t/out/usr" "$mods/kernel" "$mods/extra"
touch "$t/regulatory.db" "$t/regulatory.db.p7s"
# Keep the cpio list as output. Multicall binaries need to be invoked as cat.
cat > "$t/out/scripts/gen_init_cpio" <<'EOF'
#!/bin/sh
exec cat "$@"
EOF
chmod +x "$t/out/scripts/gen_init_cpio"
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
	gzip -dc "$t/out.gz" | grep -F "file /lib/modules/${mods##*/}.sqfs " >/dev/null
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

early_only() {
	build || { cat "$t/log"; exit 1; }
	gzip -dc "$t/out.gz" > "$t/list"
	test "$(grep -c '^file /lib/modules/' "$t/list")" = 6
	test "$(grep -c '^file /lib/modules/[^/]*\.ko ' "$t/list")" = 6
	echo "ok: $1"
}
early_only 'without -m only the six early modules are copied'

# A stale pre-7.4 tool can still be present in a reused build directory.
printf '#!/bin/sh\nexit 1\n' > "$t/out/usr/gen_init_cpio"
chmod +x "$t/out/usr/gen_init_cpio"
early_only 'prefer scripts/gen_init_cpio over usr/gen_init_cpio'
mv "$t/out/scripts/gen_init_cpio" "$t/out/usr/"
early_only 'fall back to usr/gen_init_cpio'

# Simulate compiling the tool by installing the shell stub from the source tree.
cat > "$t/bin/hostcc" <<'EOF'
#!/bin/sh
set -eu
while [ "$#" -gt 0 ]; do
	case "$1" in
		-o) shift; out=$1 ;;
		*.c) src=$1 ;;
	esac
	shift
done
install -m 755 "$src" "$out"
EOF
chmod +x "$t/bin/hostcc"
export HOSTCC="$t/bin/hostcc"
mkdir -p "$t/out/source/scripts" "$t/out/source/usr"
mv "$t/out/usr/gen_init_cpio" "$t/out/source/scripts/gen_init_cpio.c"
chmod -x "$t/out/source/scripts/gen_init_cpio.c"
early_only 'build from scripts/gen_init_cpio.c on 7.4'
mv "$t/out/source/scripts/gen_init_cpio.c" "$t/out/source/usr/"
early_only 'fall back to usr/gen_init_cpio.c'

# Exercise build-boot.sh -i without linking a kernel or repacking a real image.
cat > "$t/bin/make" <<'EOF'
#!/bin/sh
set -eu
for arg do
	case "$arg" in
		O=*) out=${arg#O=} ;;
		scripts_gen_init_cpio|usr_gen_init_cpio)
			dir=${arg%_gen_init_cpio}
			install -m 755 "$out/source/$dir/gen_init_cpio.c" "$out/$dir/gen_init_cpio" ;;
	esac
done
EOF
cat > "$t/bin/python3" <<'EOF'
#!/bin/sh
touch "$4"
EOF
chmod +x "$t/bin/make" "$t/bin/python3"
touch "$t/stock.img"
rebuild() {
	(cd "$t" && "$here/../../tools/build-boot.sh" -k out/source -o out -s stock.img -i list boot.img) > "$t/log" 2>&1
}
echo 'CONFIG_INITRAMFS_SOURCE="ramfs.gz"' > "$t/out/.config"
rebuild || { cat "$t/log"; exit 1; }
gzip -dc "$t/out/ramfs.gz" | cmp - "$t/list"
echo 'ok: rebuild a relative initramfs with usr_gen_init_cpio'
mv "$t/out/source/usr/gen_init_cpio.c" "$t/out/source/scripts/"
printf '#!/bin/sh\nexit 1\n' > "$t/out/usr/gen_init_cpio"
printf 'CONFIG_INITRAMFS_SOURCE="%s/absolute.gz"\n' "$t" > "$t/out/.config"
rebuild || { cat "$t/log"; exit 1; }
gzip -dc "$t/absolute.gz" | cmp - "$t/list"
echo 'ok: rebuild an absolute initramfs with scripts_gen_init_cpio'
printf '#!/bin/sh\nexit 1\n' > "$t/out/scripts/gen_init_cpio"
if rebuild; then echo 'FAIL: ignored cpio failure'; exit 1; fi
gzip -dc "$t/absolute.gz" | cmp - "$t/list"
echo 'ok: preserve the last initramfs on generator failure'
