#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# install.sh -- guided install of Linux on the microSD card of a rooted TB323FU
# (or, TARGET=ufs, into a partition you made on the internal storage).
#
#   tools/install/install.sh [--dry-run] [STEP ...]
#
# Start: rooting done (docs/rooting.md steps 1-3: your own EDL dump kept off the PC,
# KernelSU with Shell allowed, OTA apps off) and the tablet in Android on USB.
# End: Linux in boot_a, a distribution (default Ubuntu with GNOME) on the microSD card, Android kept as the
# way back. On Windows run it in a WSL2 Ubuntu terminal (docs/install-windows.md);
# it uses the Windows adb.exe for USB. A native Linux PC works the same way.
#
# Steps, in this order (all by default; each explains itself and asks first):
#   host       packages (apt), arm64 programs through qemu, disk space, adb      1-10 min
#   tablet     the tablet in rooted Android: model, slot _a, root, microSD card  1 min
#   firmware   copy the firmware from Android's /vendor (firmware/)              1 min
#   wayback    Android's boot image in boot_b, Switch to Linux module, hash      1 min
#   download   newest kernel and helper-v releases, checked against SHA256SUMS   1-3 min
#   bootimg    the release kernel packed into YOUR stock boot image              seconds
#   sdcard     GPT on the microSD card, written from Android -- WIPES THE CARD   1 min
#              (TARGET=ufs: finds the ROOT_PARTLABEL partition, writes nothing)
#   rootfs     build the distribution into an image file here (qemu on x86-64)    20-60 min
#   write      push the image and write it into the card's partition             3-10 min
#   boot       write the Linux boot image to boot_a, reboot into Linux           1 min
#   firstboot  what a good first boot looks like, the way back                   -
# Finished steps are remembered in $WORK/state and skipped on the next run, so
# after any failure just run it again. Naming steps runs exactly those, again.
# --dry-run prints every command and runs none (it needs no tablet).
# --answers FILE answers the questions from FILE (KEY=VALUE lines, the names below;
# the environment wins over the file) and asks nothing: tools/install/answers.example.
#
# Environment (all optional):
#   WORK=~/tb323fu-install     everything goes here; must be on a Linux file system
#                              (in WSL: not under /mnt/c). Needs ~30 GB free
#   ROOT_PARTLABEL=baldur-root-sd   GPT name of the root partition on the card
#   ROOT_SIZE=                 its size (e.g. 64G; 0 = the rest of the card). Asked if unset
#   TARGET=sd                  sd, or ufs: write into an existing partition on the internal
#                              storage instead of partitioning the card. Make the partition first
#                              (docs/install-manual.md, 8) and name it in ROOT_PARTLABEL
#                              (baldur-root or tb323fu-*)
#   DEV_USER=                  your user on the tablet (asked; default: your user here)
#   DESKTOP=gnome              gnome or none (none: console only, much faster build)
#   DISTRO=ubuntu              the distribution module: ubuntu, debian, arch, fedora, nixos, postmarketos (verified),
#                              or the path of your own module file (tools/install/distros/README.md);
#                              --distros lists them
#   DEV_ACCESS=0               1: developer access in the root (USB network, root shell
#                              on the USB serial port) -- for debugging only
#   STOCK_BOOT=                your stock boot image (e.g. boot_a.img of your EDL dump);
#                              default: read from boot_b. Must match boot_b's hash
#   KERNEL_TAG= HELPER_TAG=    pin releases (default: the newest stable kernel-t* / helper-v*)
#   GITHUB_TOKEN=              optional: GitHub API requests with your token (higher rate limit)
#                              without it the public API, else downloads from the browser
#   ADB=                       adb (Linux) or the Windows adb.exe (WSL) to use
#   ANDROID_SERIAL=            pick one device when several are connected
#
# Without questions (NONINTERACTIVE=1, set by --answers): every yes/no question is
# answered yes and every other one with its default, except these, which must be given:
#   HAVE_EDL_DUMP=yes          you have your own EDL dump (docs/rooting.md, step 1)
#   CONFIRM=                   the words that the writing steps ask you to type, comma-separated:
#                              "WRITE BOOT_B,ERASE,WRITE,FLASH BOOT_A" (a step whose word is
#                              missing stops before it writes)
#   ERASE_CARD=DEV:SECTORS     the card that may be erased, as the tablet step prints it
#                              (e.g. mmcblk1:1001390080); ERASE alone is not enough
#   USER_PASSWORD=             the password of your user on the tablet, or
#   USER_PASSWORD_FILE=        a file whose first line is that password (also used with questions)
#   ALLOW_UNTESTED_FIRMWARE=yes  go on although Android is not ZUI 18.0.12.104 or 18.0.12.187
#   REPARTITION_CARD=yes       sdcard step named explicitly: partition a card that already has one
# A plain password in the environment can end up in your shell history; the file avoids that.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
DRY=0
steps=()
answers=
all_steps=(host tablet firmware wayback download bootimg sdcard rootfs write boot firstboot)
while [ $# -gt 0 ]; do
	a=$1; shift
	case $a in
	--dry-run|-n) DRY=1 ;;
	-h|--help) sed -n '3,/^[^#]/{/^#/p}' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	--distros) list_distros=1 ;;
	--answers) [ $# -gt 0 ] || { echo "--answers needs a file" >&2; exit 2; }; answers=$1; shift ;;
	--answers=*) answers=${a#--answers=} ;;
	*) case " ${all_steps[*]} " in *" $a "*) steps+=("$a") ;; *) echo "unknown argument: $a (see --help)" >&2; exit 2 ;; esac ;;
	esac
done
explicit=0
if [ ${#steps[@]} -gt 0 ]; then explicit=1; else steps=("${all_steps[@]}"); fi

# KEY=VALUE lines; a key already in the environment keeps its value. Not sourced: nothing in it runs.
if [ -n "$answers" ]; then
	[ -r "$answers" ] || { echo "cannot read $answers" >&2; exit 2; }
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		case $line in ''|'#'*) continue ;; esac
		[[ $line =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$ ]] || { echo "$answers: not KEY=VALUE: $line" >&2; exit 2; }
		k=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
		case $v in \"*\") v=${v:1:${#v}-2} ;; \'*\') v=${v:1:${#v}-2} ;; esac
		[ -n "${!k+x}" ] || export "$k=$v"
	done < "$answers"
	NONINTERACTIVE=${NONINTERACTIVE:-1}
fi
NONINTERACTIVE=${NONINTERACTIVE:-0}
if [ -n "${USER_PASSWORD_FILE:-}" ] && [ -z "${USER_PASSWORD:-}" ]; then
	[ -r "$USER_PASSWORD_FILE" ] || { echo "cannot read USER_PASSWORD_FILE $USER_PASSWORD_FILE" >&2; exit 2; }
	IFS= read -r USER_PASSWORD < "$USER_PASSWORD_FILE" || true
	USER_PASSWORD=${USER_PASSWORD%$'\r'}
fi
if [ "$NONINTERACTIVE" = 1 ] && [ $DRY = 0 ] && [ -z "${USER_PASSWORD:-}" ] && [[ " ${steps[*]} " == *" rootfs "* ]]; then
	echo "without questions the rootfs step needs USER_PASSWORD or USER_PASSWORD_FILE" >&2; exit 2
fi

WORK=${WORK:-$HOME/tb323fu-install}
STATE=$WORK/state
REPO_SLUG=${REPO_SLUG:-joonhoekim/tb323fu-linux}
ROOT_PARTLABEL=${ROOT_PARTLABEL:-baldur-root-sd}
DESKTOP=${DESKTOP:-gnome}
DEV_ACCESS=${DEV_ACCESS:-0}
TARGET=${TARGET:-sd}
case $TARGET in
sd) WHERE="the microSD card" ;;
ufs) WHERE="the internal storage" ;;
*) echo "TARGET=$TARGET: sd or ufs" >&2; exit 2 ;;
esac
IMG_SIZE=${IMG_SIZE:-24G}
FW=$WORK/fw/tb323fu-firmware/lib/firmware
LINUX_BOOT_IMG=$WORK/linux-boot.img
WSL_TEMP_DISTRO=tb323fu
T=/data/local/tmp

# ---- the distribution module (tools/install/distros/README.md) --------------
if [ "${list_distros:-0}" = 1 ]; then
	for m in "$here"/distros/*.sh; do
		( . "$m"; printf '  %-8s %-24s %s\n' "$(basename "$m" .sh)" "$DISTRO_TITLE" "$DISTRO_STATUS" )
	done
	exit 0
fi
DISTRO=${DISTRO:-ubuntu}
case $DISTRO in */*|*.sh) DISTRO_FILE=$(cd "$(dirname "$DISTRO")" 2>/dev/null && pwd)/$(basename "$DISTRO") ;; *) DISTRO_FILE=$here/distros/$DISTRO.sh ;; esac
[ -f "$DISTRO_FILE" ] || { echo "no distribution module '$DISTRO' (install.sh --distros lists the built-in ones)" >&2; exit 2; }
DISTRO_TITLE=$DISTRO DISTRO_STATUS=custom DISTRO_MINUTES="?" DISTRO_KERNEL_ASSETS= DISTRO_USER=
distro_host_packages() { :; }
distro_set_password() { $SUDO chroot "$1" passwd "$2" </dev/tty; }
distro_chpasswd() { $SUDO chroot "$1" chpasswd; }
distro_growroot() { growroot_into "$1"; }
# shellcheck source=/dev/null
. "$DISTRO_FILE"
declare -F distro_build >/dev/null || { echo "$DISTRO_FILE defines no distro_build" >&2; exit 2; }
declare -F distro_about >/dev/null || distro_about() { say "$DISTRO_FILE builds the root."; }

# ---- output and questions ---------------------------------------------------
b='' r=''
[ -t 1 ] && { b=$(tput bold 2>/dev/null || true); r=$(tput sgr0 2>/dev/null || true); }
say()   { printf '%s\n' "$*"; }
head_() { printf '\n%s== %s ==%s\n' "$b" "$*" "$r"; }
warn()  { printf '%s!! %s%s\n' "$b" "$*" "$r" >&2; }
undo()  { printf '  %sUndo:%s %s\n' "$b" "$r" "$*"; }
have()  { command -v "$1" >/dev/null 2>&1; }
is_number() { case $1 in ''|*[!0-9]*) return 1 ;; esac; }
run() {
	if [ $DRY = 1 ]; then printf '  [dry-run] %s\n' "$*"; return 0; fi
	printf '  + %s\n' "$*"; "$@"
}
ask() {
	local a
	if [ $DRY = 1 ]; then printf '%s\n' "$2"; return; fi
	if [ "$NONINTERACTIVE" = 1 ]; then printf '%s [%s] (answers: default)\n' "$1" "$2" >&2; printf '%s\n' "$2"; return; fi
	read -r -p "$1 [$2] " a </dev/tty || a=
	printf '%s\n' "${a:-$2}"
}
# yesno QUESTION [KEY]: without questions the answer is yes, or KEY=yes when a KEY is named
yesno() {
	local a
	[ $DRY = 1 ] && { say "  [dry-run] $1 -> yes"; return 0; }
	if [ "$NONINTERACTIVE" = 1 ]; then
		if [ -z "${2:-}" ]; then say "$1 -> yes (answers)"; return 0; fi
		[ "${!2:-}" = yes ] && { say "$1 -> yes ($2)"; return 0; }
		say "$1 -> no (set $2=yes to answer yes)"; return 1
	fi
	read -r -p "$1 [y/N] " a </dev/tty || a=
	case $a in y|Y|yes) return 0 ;; *) return 1 ;; esac
}
confirm() {
	local a
	if [ $DRY = 1 ]; then say "  [dry-run] would ask you to type: $1"; return 0; fi
	if [ "$NONINTERACTIVE" = 1 ]; then
		case ",${CONFIRM:-}," in *",$1,"*) say "Type $1 to go on -> $1 (CONFIRM)"; return 0 ;; esac
		say "  stopped, nothing written: CONFIRM does not have \"$1\""; return 1
	fi
	read -r -p "Type ${b}$1${r} to go on (anything else stops): " a </dev/tty || a=
	[ "$a" = "$1" ] || { say "  stopped, nothing written"; return 1; }
}
pause() {
	[ $DRY = 1 ] && return 0
	[ "$NONINTERACTIVE" = 1 ] && { warn "this needs you (see above); without questions the script stops here"; return 1; }
	read -r -p "${1:-Press Enter to check again, Ctrl-C to quit} " _ </dev/tty
}
sha() { sha256sum "$1" | cut -c1-64; }
bytes() { numfmt --to=iec-i --suffix=B "$1" 2>/dev/null || echo "$1 bytes"; }

st_get() { [ -f "$STATE" ] && sed -n "s/^$1=//p" "$STATE" | tail -1; }
st_set() {
	[ $DRY = 1 ] && return 0
	mkdir -p "$WORK"
	{ grep -v "^$1=" "$STATE" 2>/dev/null; printf '%s=%s\n' "$1" "$2"; } > "$STATE.new" && mv "$STATE.new" "$STATE"
}

is_wsl() { [ -e /proc/sys/fs/binfmt_misc/WSLInterop ] || grep -qi microsoft /proc/version 2>/dev/null; }
SUDO=sudo; [ "$(id -u)" = 0 ] && SUDO=

# ---- adb ----------------------------------------------------------------------
# su_ 'cmd': run cmd as root on the tablet (KernelSU must allow Shell). The command
# must not contain single quotes.
su_() {
	if [ $DRY = 1 ]; then printf '  [dry-run] adb shell su -c %q\n' "$1" >&2; return 0; fi
	adb shell "su -c '$1'" </dev/null | tr -d '\r'
}
adb_() {
	if [ $DRY = 1 ]; then printf '  [dry-run] adb %s\n' "$*" >&2; return 0; fi
	adb "$@" </dev/null | tr -d '\r'
}
winenv() { (cd /mnt/c 2>/dev/null && cmd.exe /c "echo %$1%" 2>/dev/null | tr -d '\r'); }
win2wsl() { case $1 in [A-Za-z]:\\*|[A-Za-z]:/*) wslpath -u "$1" 2>/dev/null ;; *) printf '%s\n' "$1" ;; esac; }

find_adb_exe() {
	local c u l
	for c in "${ADB:-}" "$(st_get adb_exe)" "$(command -v adb.exe 2>/dev/null)"; do
		[ -n "$c" ] && [ -x "$(win2wsl "$c")" ] && { win2wsl "$c"; return 0; }
	done
	u=$(win2wsl "$(winenv USERPROFILE)"); l=$(win2wsl "$(winenv LOCALAPPDATA)")
	for c in "$l"/Microsoft/WinGet/Links/adb.exe "$l"/Microsoft/WinGet/Packages/Google.PlatformTools*/platform-tools/adb.exe \
		"$l"/Android/Sdk/platform-tools/adb.exe "$u"/platform-tools/adb.exe "$u"/Downloads/platform-tools/adb.exe \
		"$u"/Desktop/platform-tools/adb.exe /mnt/c/platform-tools/adb.exe /mnt/c/adb/adb.exe /mnt/c/adb/platform-tools/adb.exe; do
		[ -n "$u" ] && [ -f "$c" ] && { printf '%s\n' "$c"; return 0; }
	done
	return 1
}

# A small adb in $WORK/bin that runs the Windows adb.exe: WSL itself sees no USB
# devices, Windows does. Local file names (push/pull/install) are turned into
# Windows paths; if adb.exe cannot read a path inside WSL, the file goes through
# a folder in the Windows temp directory instead.
write_adb_wrapper() {
	local exe=$1 stage
	stage=$(win2wsl "$(winenv TEMP)")/tb323fu-adb
	mkdir -p "$WORK/bin"
	cat > "$WORK/bin/adb" <<EOF
#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# adb for WSL (written by tools/install/install.sh): runs the Windows adb.exe.
ADB_EXE='$exe'
STAGE='$stage'
EOF
	cat >> "$WORK/bin/adb" <<'EOF'
set -o pipefail
# adb.exe starts in the current directory, which Windows must be able to open
# (it cannot open e.g. /root): remember it for relative names, then leave it
ORIG=$PWD
cd /mnt/c 2>/dev/null || cd "$STAGE" 2>/dev/null || true
abs() { case $1 in /*) printf '%s' "$1" ;; *) printf '%s' "$ORIG/$1" ;; esac; }
winpath() {
	local p=$1 w
	case $p in /*) ;; *) p=$ORIG/$p ;; esac
	w=$(wslpath -w "$p" 2>/dev/null)
	if [ -z "$w" ]; then
		case $p in /mnt/[a-z]/*) w="${p:5:1}:${p:6}" ;; *) w="//wsl.localhost/$WSL_DISTRO_NAME$p" ;; esac
		w=${w//\//\\}
	fi
	printf '%s' "$w"
}
pre=()
[ -n "${ANDROID_SERIAL:-}" ] && pre=(-s "$ANDROID_SERIAL")
while [ $# -gt 0 ]; do
	case $1 in -s|-t|-H|-P|-L) pre+=("$1" "$2"); shift 2 ;; -*) pre+=("$1"); shift ;; *) break ;; esac
done
cmd=${1:-}; [ $# -gt 0 ] && shift
opts=() args=()
for a; do case $a in -*) opts+=("$a") ;; *) args+=("$a") ;; esac; done
online() { [ "$("$ADB_EXE" "${pre[@]}" get-state 2>/dev/null | tr -d '\r')" = device ]; }
# first try: keep its error until we know whether the staged retry follows
first() {
	local err rc
	err=$(mktemp) || { "$ADB_EXE" "$@"; return; }
	"$ADB_EXE" "$@" 2>"$err"; rc=$?
	[ $rc = 0 ] || online || cat "$err" >&2
	rm -f "$err"; return $rc
}
case $cmd in
push)
	n=${#args[@]}; [ "$n" -ge 2 ] || exec "$ADB_EXE" "${pre[@]}" push "$@"
	dst=${args[n-1]}; src=("${args[@]:0:n-1}"); w=()
	for s in "${src[@]}"; do w+=("$(winpath "$s")"); done
	first "${pre[@]}" push "${opts[@]}" "${w[@]}" "$dst" && exit 0
	rc=$?; online || exit $rc
	echo "adb: retrying through $STAGE" >&2
	mkdir -p "$STAGE" || exit $rc; w=()
	for s in "${src[@]}"; do cp -a "$(abs "$s")" "$STAGE/" || exit $rc; w+=("$(winpath "$STAGE/${s##*/}")"); done
	"$ADB_EXE" "${pre[@]}" push "${opts[@]}" "${w[@]}" "$dst"; rc=$?
	for s in "${src[@]}"; do rm -rf "${STAGE:?}/${s##*/}"; done
	exit $rc ;;
pull)
	n=${#args[@]}; [ "$n" -ge 1 ] || exec "$ADB_EXE" "${pre[@]}" pull "$@"
	if [ "$n" -ge 2 ]; then dst=${args[n-1]}; src=("${args[@]:0:n-1}"); else dst=.; src=("${args[@]}"); fi
	first "${pre[@]}" pull "${opts[@]}" "${src[@]}" "$(winpath "$dst")" && exit 0
	rc=$?; online || exit $rc
	echo "adb: retrying through $STAGE" >&2
	rm -rf "$STAGE/pull"; mkdir -p "$STAGE/pull" || exit $rc
	"$ADB_EXE" "${pre[@]}" pull "${opts[@]}" "${src[@]}" "$(winpath "$STAGE/pull")" || exit
	dst=$(abs "$dst")
	if [ "$n" -ge 2 ] && [ ! -d "$dst" ] && [ "${#src[@]}" = 1 ]; then mv "$STAGE/pull/"* "$dst"; else mv "$STAGE/pull/"* "$dst/"; fi
	rc=$?; rm -rf "$STAGE/pull"; exit $rc ;;
install)
	n=${#args[@]}; [ "$n" -ge 1 ] || exec "$ADB_EXE" "${pre[@]}" install "$@"
	exec "$ADB_EXE" "${pre[@]}" install "${opts[@]}" "$(winpath "${args[n-1]}")" ;;
shell)
	# a command without a terminal: no pty, no \r, keep our stdin
	if [ ${#args[@]} -gt 0 ] && [ -t 0 ]; then
		"$ADB_EXE" "${pre[@]}" shell -T "$@" </dev/null | tr -d '\r'; exit
	elif [ ${#args[@]} -gt 0 ]; then
		"$ADB_EXE" "${pre[@]}" shell "$@" | tr -d '\r'; exit
	fi
	exec "$ADB_EXE" "${pre[@]}" shell "$@" ;;
devices|get-state|version)
	"$ADB_EXE" "${pre[@]}" "$cmd" "$@" | tr -d '\r'; exit ;;
*)
	exec "$ADB_EXE" "${pre[@]}" ${cmd:+"$cmd"} "$@" ;;
esac
EOF
	chmod 755 "$WORK/bin/adb"
}

setup_adb() {
	if is_wsl; then
		local exe
		[ -x "$WORK/bin/adb" ] && [ -x "$(st_get adb_exe)" ] && { export PATH="$WORK/bin:$PATH"; return 0; }
		exe=$(find_adb_exe) || exe=
		while [ -z "$exe" ]; do
			[ $DRY = 1 ] && { say "  [dry-run] adb.exe not found; would ask for its path"; return 0; }
			cat <<EOF
WSL cannot see USB devices; this script uses the Windows adb.exe from Android platform-tools.
It was not found on the Windows PATH or in the usual folders. Either
  - install it in PowerShell:  winget install Google.PlatformTools
    then close this terminal, run "wsl --shutdown" in PowerShell and open Ubuntu again, or
  - unzip platform-tools (developer.android.com/tools/releases/platform-tools) and give its path,
    for example C:\\platform-tools\\adb.exe
EOF
			exe=$(win2wsl "$(ask "path of adb.exe (empty: quit)" "")")
			[ -n "$exe" ] || return 1
			[ -f "$exe" ] || { warn "no file $exe"; exe=; }
		done
		say "  adb: $exe (Windows), through $WORK/bin/adb"
		[ $DRY = 1 ] && return 0
		write_adb_wrapper "$exe"
		st_set adb_exe "$exe"
		export PATH="$WORK/bin:$PATH"
	else
		if [ -n "${ADB:-}" ]; then
			local adb_path=$ADB
			[[ $adb_path = /* ]] || adb_path=$PWD/$adb_path
			if [[ $DRY = 0 && ( ! -f $adb_path || ! -x $adb_path ) ]]; then
				warn "ADB is not an executable file: $adb_path"; return 1
			fi
			run mkdir -p "$WORK/bin" || return 1
			run ln -sfT "$adb_path" "$WORK/bin/adb" || return 1
			[ $DRY = 1 ] && return 0
			export PATH="$WORK/bin:$PATH"
		fi
		have adb || { warn "no adb: install your distribution's android-tools / adb package"; [ $DRY = 1 ] || return 1; }
	fi
	[ $DRY = 1 ] || adb version 2>/dev/null | sed -n "1,2s/^/  /p"
	return 0
}

# ---- steps ----------------------------------------------------------------------
step_host() {
	head_ "host: packages, arm64 through qemu, disk space, adb (1-10 min)"
	local os=linux pkgs miss=() p avail
	is_wsl && os=wsl
	say "This PC: $os, $(uname -m). Repository: $repo"
	if is_wsl && [ "${WSL_DISTRO_NAME:-}" != "$WSL_TEMP_DISTRO" ]; then
		say "  WSL distribution '${WSL_DISTRO_NAME:-?}': the packages below and about 30 GB in $WORK stay in it."
		say "  A separate one that you remove afterwards keeps yours as it is: docs/install-windows.md, step 1."
	fi
	say "Work directory: $WORK"
	case $WORK in /mnt/[a-z]/*) warn "WORK is on a Windows drive; the root image needs a Linux file system. Use the default (~/tb323fu-install)."; return 1 ;; esac
	run mkdir -p "$WORK"

	pkgs=(libarchive-tools gpg curl ca-certificates e2fsprogs gdisk python3 gzip pigz coreutils $(distro_host_packages))
	[ "$(uname -m)" = aarch64 ] || pkgs+=(qemu-user-binfmt)
	if have dpkg-query; then
		for p in "${pkgs[@]}"; do dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'ok installed' || miss+=("$p"); done
		if [ ${#miss[@]} -gt 0 ]; then
			say "Missing packages: ${miss[*]}"
			say "  qemu-user-binfmt: run arm64 programs on this PC; $(distro_host_packages | tr " " ","): the $DISTRO_TITLE builder;"
			say "  gdisk: the card's partition table; e2fsprogs: the root image; curl, gpg, python3, pigz: downloads, checks, packing."
			if yesno "install them now with apt (asks for your password)?"; then
				run $SUDO apt-get update || return 1
				run $SUDO apt-get install -y "${miss[@]}" || return 1
			else warn "cannot go on without them"; return 1; fi
		else say "packages: all there"; fi
	else
		warn "no dpkg here: install by hand: ${pkgs[*]} (names differ per distribution)"
	fi

	if [ "$(uname -m)" != aarch64 ]; then
		local bf=/proc/sys/fs/binfmt_misc/qemu-aarch64
		if [ $DRY = 0 ] && ! { grep -qx enabled $bf && grep -q '^flags:.*F' $bf; } 2>/dev/null; then
			warn "arm64 programs are not registered with the kernel (binfmt_misc qemu-aarch64)"
			say "  Usually fixed by: sudo systemctl restart systemd-binfmt"
			say "  (WSL without systemd: add [boot] systemd=true to /etc/wsl.conf, then wsl --shutdown in PowerShell)"
			if yesno "try that now?"; then
				[ -e /proc/sys/fs/binfmt_misc/register ] || run $SUDO mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
				run $SUDO systemctl restart systemd-binfmt
			fi
			{ grep -qx enabled $bf && grep -q '^flags:.*F' $bf; } 2>/dev/null || { warn "still not registered"; return 1; }
		fi
		say "arm64 through qemu: registered ($(sed -n 's/^interpreter //p' $bf 2>/dev/null))"
	fi

	local d=$WORK; while [ ! -d "$d" ]; do d=$(dirname "$d"); done
	avail=$(df -Pk "$d" 2>/dev/null | awk 'NR==2 {print $4 * 1024}')
	say "free space in $WORK: $(bytes "${avail:-0}") (needs about 30 GB)"
	[ $DRY = 1 ] || [ "${avail:-0}" -ge $((30 * 1024 * 1024 * 1024)) ] || warn "less than 30 GB free -- the build may run out of space"

	setup_adb || return 1
	return 0
}

adb_state() {
	adb devices 2>/dev/null | tr -d '\r' | awk -v s="${ANDROID_SERIAL:-}" 'NR>1 && NF>=2 && (s=="" || $1==s) {print $2}' | sort | uniq -c | awk '{print $2 ($1>1 ? "+" : "")}' | head -1
}

step_tablet() {
	head_ "tablet: rooted Android on USB (1 min)"
	[ $DRY = 1 ] && { say "  [dry-run] adb devices; getprop ro.product.model / ro.build.display.id / ro.boot.slot_suffix; su -c id; the microSD card"; return 0; }
	local st model slot vb fw id lvl sd
	while :; do
		st=$(adb_state)
		case $st in
		device) break ;;
		device+) warn "several Android devices are connected: unplug the others (or set ANDROID_SERIAL)" ;;
		unauthorized) say "The tablet asks whether to allow USB debugging from this computer: tick \"Always allow\" and tap Allow." ;;
		offline) say "The tablet is offline for adb: unplug and replug the cable." ;;
		*) cat <<'EOF'
No tablet on adb. Check:
  - The tablet runs Android. If it runs this project's Linux: open Open Device Helper -> Android ->
    Restart into Android (or the Android tile in the quick settings, or in a terminal
    sudo back-to-android $(cat /etc/tb323fu/android-boot.sha256)); wait for Android to start.
  - USB debugging is on: Settings -> About tablet -> tap the build number 7 times; then
    Settings -> System -> Developer options -> USB debugging.
  - A USB-C data cable to this PC (some cables only charge).
  - On Windows, `adb devices` in PowerShell should list it too; if not, it is a Windows driver
    or cable problem, not WSL.
EOF
			;;
		esac
		pause || return 1
	done
	model=$(adb_ shell getprop ro.product.model)
	slot=$(adb_ shell getprop ro.boot.slot_suffix)
	vb=$(adb_ shell getprop ro.boot.verifiedbootstate)
	say "  model $model, slot $slot, verified boot $vb"
	case $model in *TB323FU*) ;; *) warn "this is not a TB323FU ($model)"; return 1 ;; esac
	fw=$(adb_ shell getprop ro.build.display.id)
	say "  firmware $fw"
	case $fw in
	*_ZUI_18.0.12.104_* | *_ZUI_18.0.12.187_*) ;;
	*)
		warn "the kernel is tested on ZUI 18.0.12.104 and 18.0.12.187; this firmware is untested"
		say "  what to check and try: docs/firmware-updates.md"
		yesno "Install anyway?" ALLOW_UNTESTED_FIRMWARE || return 1 ;;
	esac
	[ "$slot" = _a ] || { warn "Android runs from slot $slot; everything here assumes slot _a (docs/recovery.md)"; return 1; }
	while :; do
		id=$(su_ id)
		case $id in uid=0*) break ;; esac
		say "No root for adb's shell. In the KernelSU app: Superuser -> Shell (com.android.shell) -> allow."
		say "(The tablet may also show a KernelSU prompt right now: allow it.)"
		pause || return 1
	done
	say "  root: yes"
	lvl=$(adb_ shell dumpsys battery | sed -n 's/^ *level: //p')
	[ -n "$lvl" ] && say "  battery: $lvl %"
	[ -n "$lvl" ] && [ "$lvl" -lt 50 ] && warn "battery below 50 %: charge it before writing anything"
	# shellcheck disable=SC2016
	sd=$(su_ 'for b in /sys/block/mmcblk*; do [ "$(cat $b/device/type 2>/dev/null)" = SD ] && echo ${b##*/} $(cat $b/size); done' | head -1)
	if [ -n "$sd" ]; then
		say "  microSD card: ${sd%% *}, $(bytes $(( ${sd##* } * 512 ))) (ERASE_CARD=${sd%% *}:${sd##* })"
		st_set sd_dev "${sd%% *}"
	elif [ "$TARGET" = sd ]; then warn "no microSD card found -- put one in (64 GB or more) before the sdcard step"; fi
	[ "$(st_get done_tablet)" = 1 ] && return 0
	say "Backups: this script assumes you have your own EDL dump (docs/rooting.md, step 1) stored off this PC."
	yesno "Do you have it?" HAVE_EDL_DUMP || { warn "make the dump first (docs/rooting.md, '1. Back up')"; return 1; }
}

step_firmware() {
	head_ "firmware: copy it from Android (1 min, nothing on the tablet changes)"
	say "Linux needs the tablet's firmware (Wi-Fi, GPU, audio DSP, touch ...). It is not distributed;"
	say "firmware/extract-on-device.sh copies the files listed in firmware/manifest.tsv from Android's /vendor."
	if [ $DRY = 0 ] && [ -d "$FW/qcom" ] && [ "$explicit" = 0 ]; then say "already here: $FW"; add_tplg; return 0; fi
	yesno "copy the firmware now?" || return 1
	local out rc
	run adb push "$repo/firmware/manifest.tsv" "$repo/firmware/extract-on-device.sh" $T/ || return 1
	out=$(su_ "sh $T/extract-on-device.sh $T/tb323fu-firmware > $T/tb323fu-firmware.log 2>&1; echo rc=\$?; tail -4 $T/tb323fu-firmware.log")
	say "$out" | sed 's/^/  /'
	rc=${out#*rc=}; rc=${rc%%[!0-9]*}
	[ $DRY = 1 ] || [ "$rc" = 0 ] || { warn "some files are missing (log on the tablet: $T/tb323fu-firmware.log); see firmware/README.md"; return 1; }
	su_ "tar -C $T -cf $T/tb323fu-firmware.tar tb323fu-firmware && chmod 644 $T/tb323fu-firmware.tar"
	run mkdir -p "$WORK/fw"
	run adb pull $T/tb323fu-firmware.tar "$WORK/fw/tb323fu-firmware.tar" || return 1
	run tar -C "$WORK/fw" -xmf "$WORK/fw/tb323fu-firmware.tar" || return 1
	su_ "rm -rf $T/tb323fu-firmware $T/tb323fu-firmware.tar"
	add_tplg
	say "firmware: $FW"
}
add_tplg() {
	say "audio topology (built in this repository, firmware/audio/README.md) -> $FW/qcom/kaanapali/"
	run mkdir -p "$FW/qcom/kaanapali"
	run cp "$repo/firmware/audio/LENOVO-TB323FU-tplg.bin" "$FW/qcom/kaanapali/"
}

module_installed() { su_ 'ksud module list 2>/dev/null' | grep -qi tb323fu-switch; }
# the installed module runs this repository's action.sh (an update waiting for Android's next start counts)
module_current() {
	local want have
	want=$(sed 's/\r$//' "$repo/android/switch-to-linux/action.sh" | sha256sum | cut -c1-64)   # as install-module.sh packs it
	have=$(su_ 'for d in modules_update modules; do f=/data/adb/$d/tb323fu-switch-to-linux/action.sh; [ -f $f ] && { sha256sum $f; break; }; done' | cut -c1-64)
	[ "$have" = "$want" ]
}

boot_hash() {
	local hash
	hash=$(su_ "sha256sum /dev/block/by-name/$1" | cut -c1-64) || return 1
	[ $DRY = 1 ] || [[ $hash =~ ^[0-9a-f]{64}$ ]] || return 1
	printf '%s\n' "$hash"
}

step_wayback() {
	head_ "wayback: Android's boot image in boot_b (1 min)"
	cat <<'EOF'
The tablet always boots slot _a. boot_b is never booted, so it keeps a copy of your Android boot
image; switching back to Android copies it into boot_a. Its SHA-256 goes into the Linux system,
and every tool refuses to write unless boot_b still matches it.
EOF
	local a bb pending
	a=$(boot_hash boot_a) || { warn "cannot read boot_a (root for Shell?)"; return 1; }
	bb=$(boot_hash boot_b) || { warn "cannot read boot_b (root for Shell?)"; return 1; }
	say "  boot_a ${a:-<hash>}"; say "  boot_b ${bb:-<hash>}"
	[ "$(st_get done_wayback)" != 1 ] || st_set done_wayback 0 || return 1
	pending=$(st_get boot_b_pending)
	if [ $DRY = 1 ] || [ "$a" != "$bb" ] || [ "$pending" = 1 ]; then
		local prepare=(bash "$repo/android/install-module.sh" prepare-boot-b)
		if [ "$pending" = 1 ]; then
			warn "the last boot_b write was not confirmed, even if the hashes now match"
			prepare+=(--rewrite)
		fi
		say "Copy the running Android boot image from boot_a into boot_b."
		warn "this WRITES boot_b (never booted; nothing that boots changes)"
		undo "not needed; your EDL dump also has boot_a.img and boot_b.img"
		confirm "WRITE BOOT_B" || return 1
		st_set boot_b_pending 1 || return 1
		if [ "$NONINTERACTIVE" = 1 ]; then
			run "${prepare[@]}" <<< yes || return 1
		else
			say "  (android/install-module.sh asks once more: type yes)"
			run "${prepare[@]}" || return 1
		fi
		bb=$(boot_hash boot_b) && [ "$bb" = "$a" ] || { warn "cannot verify the Android backup in boot_b"; return 1; }
		st_set boot_b_pending 0 || return 1
	else say "boot_b = boot_a: the way back is in place."; fi
	[ $DRY = 1 ] && bb='<sha256 of boot_b>'
	if [ $DRY = 1 ] || ! module_installed; then
		say "The 'Switch to Linux' KernelSU module brings you from Android back to Linux later (active after"
		say "Android's next start). It only writes boot_a, and only an image whose hash it checks."
		yesno "install the module?" && { run bash "$repo/android/install-module.sh" install || return 1; }
	elif ! module_current; then
		say "The installed 'Switch to Linux' module is an older version: updating it (active after Android's next start)."
		run bash "$repo/android/install-module.sh" install || return 1
	else say "Switch to Linux module: installed."; fi
	run mkdir -p "$WORK/config" || return 1
	[ $DRY = 1 ] || printf '%s\n' "$bb" > "$WORK/config/android-boot.sha256" || return 1
	st_set android_sha "$bb" || return 1
	say "Android boot hash -> $WORK/config/android-boot.sha256"

	local stock=${STOCK_BOOT:-}
	if [ -n "$stock" ]; then
		stock=$(win2wsl "$stock")
		[ $DRY = 1 ] || [ "$(sha "$stock")" = "$bb" ] || { warn "$stock is not the image in boot_b -- leave STOCK_BOOT empty to read boot_b"; return 1; }
		run cp "$stock" "$WORK/stock-boot.img" || return 1
	elif [ $DRY = 1 ] || [ ! -s "$WORK/stock-boot.img" ] || [ "$(sha "$WORK/stock-boot.img")" != "$bb" ]; then
		su_ "dd if=/dev/block/by-name/boot_b of=$T/stock-boot.img bs=1048576 2>/dev/null && chmod 644 $T/stock-boot.img" || return 1
		run adb pull $T/stock-boot.img "$WORK/stock-boot.img" || return 1
		su_ "rm -f $T/stock-boot.img"
	fi
	[ $DRY = 1 ] || [ "$(sha "$WORK/stock-boot.img")" = "$bb" ] || { warn "the copied stock boot image does not match boot_b"; return 1; }
	say "your stock boot image -> $WORK/stock-boot.img (keep it with your backup)"
}

# GitHub API: anonymous, or with GITHUB_TOKEN for a higher rate limit.
gh_auth_file() {
	local t f=$WORK/.gh-auth
	[ $DRY = 1 ] && return 1
	t=${GITHUB_TOKEN:-}
	rm -f "$f"
	[ -n "$t" ] || return 1
	(umask 077; printf 'Authorization: Bearer %s\n' "$t" > "$f")
	printf '%s\n' "$f"
}
gh_api() {
	local auth=$1; shift
	curl -fsSL --retry 2 -H 'X-GitHub-Api-Version: 2022-11-28' ${auth:+-H "@$auth"} "$@"
}
# pick_release JSON PREFIX [TAG] -> "tag" then "name<TAB>url" per asset
pick_release() {
	python3 - "$@" <<'EOF'
import json, sys
rels = json.load(open(sys.argv[1]))
prefix, want = sys.argv[2], (sys.argv[3] if len(sys.argv) > 3 else "")
rs = [r for r in rels if r["tag_name"].startswith(prefix) and not r.get("draft")]
if not want:
    rs = [r for r in rs if not r.get("prerelease")] or rs   # stable first, a pre-release only when none is
if want:
    rs = [r for r in rs if r["tag_name"] == want]
rs.sort(key=lambda r: r.get("published_at") or r["created_at"], reverse=True)
if not rs:
    sys.exit(1)
print(rs[0]["tag_name"])
for a in rs[0]["assets"]:
    print(a["name"] + "\t" + a["url"])
EOF
}
# check_sums DIR FILE...: every FILE listed in DIR/SHA256SUMS and matching
check_sums() {
	local d=$1 f want; shift
	[ -f "$d/SHA256SUMS" ] || { warn "no $d/SHA256SUMS"; return 1; }
	for f; do
		want=$(awk -v f="$f" '$2 == f || $2 == "*" f {print $1}' "$d/SHA256SUMS" | head -1)
		[ -n "$want" ] || { warn "$f is not listed in $d/SHA256SUMS"; return 1; }
		[ -f "$d/$f" ] || { warn "missing $d/$f"; return 1; }
		[ "$(sha "$d/$f")" = "$want" ] || { warn "$f: checksum does not match (damaged download?)"; return 1; }
	done
}
kernel_files() { local i; i=$(cd "$WORK/kernel" 2>/dev/null && ls Image-tb323fu-t* 2>/dev/null | grep -v '\.gz$' | sort -V | tail -1); [ -n "$i" ] && echo "$i"; }
# Keep API downloads, browser imports and checksum checks on the same set.
# The experimental PipeWire plugins are separate, distribution-specific installs.
deb_wanted() {
	case $1 in
	tb323fu-libcamera_*.deb) return 1 ;;
	tb323fu-*.deb) return 0 ;;
	*) return 1 ;;
	esac
}
deb_files() {
	local name
	[ -f "$WORK/debs/SHA256SUMS" ] || return 1
	awk '{sub(/^\*/, "", $2); print $2}' "$WORK/debs/SHA256SUMS" |
		while read -r name; do
			if deb_wanted "$name"; then echo "$name"; fi
		done
}
# more files of the kernel release that the distribution module asks for (DISTRO_KERNEL_ASSETS, glob patterns)
kernel_extra_wanted() { local p; for p in ${DISTRO_KERNEL_ASSETS:-}; do case $1 in $p) return 0 ;; esac; done; return 1; }
kernel_extra_files() {
	[ -f "$WORK/kernel/SHA256SUMS" ] || return 0
	awk '{sub(/^\*/, "", $2); print $2}' "$WORK/kernel/SHA256SUMS" | while read -r n; do kernel_extra_wanted "$n" && echo "$n"; done
	return 0
}
downloads_ok() {
	local k d e
	k=$(kernel_files) && check_sums "$WORK/kernel" "$k" 2>/dev/null || return 1
	e=$(kernel_extra_files)
	# shellcheck disable=SC2086
	[ -z "$e" ] || check_sums "$WORK/kernel" $e 2>/dev/null || return 1
	d=$(deb_files) && [ -n "$d" ] || return 1
	# shellcheck disable=SC2086
	check_sums "$WORK/debs" $d 2>/dev/null
}

fetch_api() {
	local auth=$1 json=$WORK/.releases.json kind prefix tag dir line name url want lines
	if [ $DRY = 1 ]; then
		say "  [dry-run] curl https://api.github.com/repos/$REPO_SLUG/releases (with your GitHub login if there is one)"
		say "  [dry-run] download Image-tb323fu-tNN + SHA256SUMS of the newest kernel-t* into $WORK/kernel"
		say "  [dry-run] download tb323fu-*.deb (except tb323fu-libcamera) + SHA256SUMS of the newest helper-v* into $WORK/debs"
		return 0
	fi
	gh_api "$auth" -o "$json" "https://api.github.com/repos/$REPO_SLUG/releases?per_page=50" || return 1
	for kind in kernel helper; do
		if [ $kind = kernel ]; then prefix=kernel-t; tag=${KERNEL_TAG:-}; dir=$WORK/kernel
		else prefix=helper-v; tag=${HELPER_TAG:-}; dir=$WORK/debs; fi
		mapfile -t lines < <(pick_release "$json" "$prefix" "$tag")
		[ ${#lines[@]} -gt 0 ] || { warn "no $prefix* release in $REPO_SLUG${tag:+ (wanted $tag)}"; return 1; }
		tag=${lines[0]}; say "  $kind release: $tag"; st_set ${kind}_tag "$tag"
		run rm -rf "$dir"; run mkdir -p "$dir"
		for line in "${lines[@]:1}"; do
			name=${line%%$'\t'*}; url=${line#*$'\t'}
			case $kind:$name in
			kernel:SHA256SUMS|kernel:Image-tb323fu-t*[0-9]) want=1 ;;
			helper:SHA256SUMS) want=1 ;;
			helper:*) want=0; deb_wanted "$name" && want=1 ;;
			kernel:*) want=0; kernel_extra_wanted "$name" && want=1 ;;
			*) want=0 ;;
			esac
			[ $want = 1 ] || continue
			printf '  %s ... ' "$name"
			gh_api "$auth" -H 'Accept: application/octet-stream' -o "$dir/$name.part" "$url" && mv "$dir/$name.part" "$dir/$name" && echo ok ||
				{ echo failed; return 1; }
		done
	done
	rm -f "$json"
}

fetch_browser() {
	local dl c k ks hs
	if is_wsl; then dl=$(win2wsl "$(winenv USERPROFILE)")/Downloads; else dl=${XDG_DOWNLOAD_DIR:-$HOME/Downloads}; fi
	cat <<EOF
Download these files in your browser:
  https://github.com/$REPO_SLUG/releases
  - from the newest "kernel-t.." release: Image-tb323fu-tNN (not the .gz) and SHA256SUMS${DISTRO_KERNEL_ASSETS:+
    and, for $DISTRO_TITLE: $DISTRO_KERNEL_ASSETS}
  - from the newest "helper-v.." release: SHA256SUMS and every tb323fu-*.deb except tb323fu-libcamera_*.deb
    (the browser may call the second one "SHA256SUMS (1)"; that is fine)
They are looked for in $dl.
EOF
	[ $DRY = 1 ] && return 0
	while :; do
		pause "Press Enter when the downloads are finished (Ctrl-C to quit)" || return 1
		k=$(cd "$dl" 2>/dev/null && ls -t Image-tb323fu-t* 2>/dev/null | grep -v '\.gz$' | head -1)
		ks='' hs=''
		for c in "$dl"/SHA256SUMS*; do
			[ -f "$c" ] || continue
			[ -z "$ks" ] && [ -n "$k" ] && grep -q " \*\{0,1\}$k\$" "$c" && ks=$c
			[ -z "$hs" ] && grep -q 'tb323fu-platform_' "$c" && hs=$c
		done
		[ -n "$k" ] && [ -n "$ks" ] && [ -n "$hs" ] && break
		c=''
		[ -n "$k" ] || c="$c Image-tb323fu-tNN,"
		[ -n "$ks" ] || c="$c the kernel's SHA256SUMS,"
		[ -n "$hs" ] || c="$c the helper's SHA256SUMS,"
		warn "not found yet in $dl:${c%,}"
	done
	rm -rf "$WORK/kernel" "$WORK/debs"; mkdir -p "$WORK/kernel" "$WORK/debs"
	cp "$dl/$k" "$WORK/kernel/" && cp "$ks" "$WORK/kernel/SHA256SUMS" && cp "$hs" "$WORK/debs/SHA256SUMS" || return 1
	for c in $(deb_files); do
		[ -f "$dl/$c" ] || { warn "missing $dl/$c"; return 1; }
		cp "$dl/$c" "$WORK/debs/"
	done
	for c in $(kernel_extra_files); do
		[ -f "$dl/$c" ] || { warn "missing $dl/$c"; return 1; }
		cp "$dl/$c" "$WORK/kernel/"
	done
	st_set kernel_tag "kernel-${k#Image-tb323fu-}"
}

step_download() {
	head_ "download: kernel and platform packages from GitHub Releases (1-3 min)"
	cat <<'EOF'
A kernel release is a kernel Image (its modules are inside) -- never a ready-made boot.img: the
boot image is made from YOUR stock one in the next step. The helper-v release has the Debian
packages for the tablet (audio, sensors, emergency key, Open Device Helper).
SHA256SUMS catches a damaged download; it is not a signature.
EOF
	if [ $DRY = 0 ] && [ "$explicit" = 0 ] && [ "$(st_get inputs_download)" = "$(step_inputs download)" ] && downloads_ok; then say "already here and checked: $WORK/kernel/$(kernel_files), $(deb_files | wc -l) packages"; return 0; fi
	local auth=''
	auth=$(gh_auth_file) && say "  (using GITHUB_TOKEN)"
	if ! fetch_api "$auth"; then
		warn "the GitHub API did not answer${auth:+ with GITHUB_TOKEN} (offline, or its rate limit?)"
		say "  Instead: run this step again later, set GITHUB_TOKEN, or download the files in a browser."
		fetch_browser || { rm -f "$WORK/.gh-auth"; return 1; }
	fi
	[ $DRY = 1 ] && return 0
	rm -f "$WORK/.gh-auth"
	downloads_ok || { check_sums "$WORK/kernel" "$(kernel_files)"; warn "the downloads do not check out; delete $WORK/kernel and $WORK/debs and run this step again"; return 1; }
	say "checked: $WORK/kernel/$(kernel_files); packages: $(deb_files | tr '\n' ' ')"
}

step_bootimg() {
	head_ "bootimg: pack the kernel into your stock boot image (seconds)"
	say "Only the kernel is replaced; header, Lenovo's signature blobs and the AVB footer stay your own."
	local k stock=$WORK/stock-boot.img hash
	hash=$(st_get android_sha)
	k=$(kernel_files) || k=''
	[ $DRY = 1 ] && { k=${k:-Image-tb323fu-tNN}; hash=${hash:-x}; }
	[ -n "$k" ] || { warn "no kernel in $WORK/kernel (download step)"; return 1; }
	[ $DRY = 1 ] || [ -s "$stock" ] || { warn "no $stock (wayback step)"; return 1; }
	[ $DRY = 1 ] || [ "$(sha "$stock")" = "$hash" ] || { warn "$stock does not match boot_b's hash -- run the wayback step again"; return 1; }
	run python3 "$repo/tools/boot-repack-kernel.py" "$stock" "$WORK/kernel/$k" "$LINUX_BOOT_IMG" || return 1
	[ $DRY = 1 ] || st_set linux_boot_sha "$(sha "$LINUX_BOOT_IMG")"
	say "Linux boot image -> $LINUX_BOOT_IMG"
}

# sizes in bytes from 64G / 512M / plain numbers
to_bytes() { numfmt --from=iec "${1%B}" 2>/dev/null; }

# TARGET=ufs: the partition exists already (Android's tools cannot change the internal
# storage's table); find it by name on the UFS disks
ufs_partition() {
	head_ "sdcard: TARGET=ufs, so the partition $ROOT_PARTLABEL on the internal storage"
	local found n dev size
	case $ROOT_PARTLABEL in baldur-root|tb323fu-?*) ;;
	*) warn "with TARGET=ufs, ROOT_PARTLABEL must be baldur-root or tb323fu-<name> (it is $ROOT_PARTLABEL)"; return 1 ;; esac
	if [ $DRY = 1 ]; then dev=sda18 size=255729624
	else
		found=$(su_ "grep -l \"^PARTNAME=$ROOT_PARTLABEL\$\" /sys/class/block/sd*/uevent 2>/dev/null")
		n=$(printf '%s\n' "$found" | grep -c uevent)
		[ "$n" = 1 ] || { warn "$n partitions named $ROOT_PARTLABEL on the internal storage (one is needed; docs/install-manual.md, 8)"; return 1; }
		dev=${found%/uevent}; dev=${dev##*/}
		size=$(su_ "cat /sys/class/block/$dev/size")
		[ "${size:-0}" -ge $((16 * 1024 * 1024 * 1024 / 512)) ] || { warn "$dev is smaller than 16G"; return 1; }
		! su_ "grep -q '^/dev/block/$dev ' /proc/mounts" || { warn "/dev/block/$dev is mounted in Android"; return 1; }
	fi
	st_set part_dev "/dev/block/$dev"
	st_set part_bytes $((size * 512))
	say "partition: /dev/block/$dev ($ROOT_PARTLABEL, $(bytes $((size * 512)))); in Linux it is /dev/$dev"
}

step_sdcard() {
	[ "$TARGET" = ufs ] && { ufs_partition; return; }
	head_ "sdcard: a partition table on the microSD card -- WIPES THE CARD (1 min)"
	cat <<EOF
Android's own tools cannot create partitions, so the table is built here, in an empty file the
size of the card, and only its first 34 and last 33 sectors are written to the card from Android.
One ext4-ready partition named $ROOT_PARTLABEL is created; the rest of the card stays free for
more systems later (docs/install-manual.md, Multiboot). Android will call the card "unsupported"; expected.
EOF
	local dev n part_n part_sz first last size size_b img=$WORK/sd-gpt.img
	dev=$(st_get sd_dev); dev=${dev:-mmcblk1}
	if [ $DRY = 1 ]; then n=250085376
	else
		n=$(su_ "cat /sys/block/$dev/size")
		[ "$(su_ "cat /sys/block/$dev/device/type")" = SD ] && [ "${n:-0}" -gt 0 ] ||
			{ warn "no microSD card at $dev (tablet step)"; return 1; }
		[ "$(su_ "cat /sys/block/$dev/queue/logical_block_size")" = 512 ] || { warn "the card does not use 512-byte sectors; not supported here"; return 1; }
		# already done: a partition with our name
		part_n=$(su_ "grep -l \"^PARTNAME=$ROOT_PARTLABEL\$\" /sys/block/$dev/${dev}p*/uevent 2>/dev/null" | head -1)
		if [ -n "$part_n" ]; then
			part_n=${part_n%/uevent}; part_n=${part_n##*p}
			part_sz=$(su_ "cat /sys/block/$dev/${dev}p$part_n/size")
			say "The card already has partition $part_n named $ROOT_PARTLABEL ($(bytes $((part_sz * 512))))."
			if [ "$explicit" = 0 ] || ! yesno "partition the card again anyway (WIPES IT)?" REPARTITION_CARD; then
				st_set part_dev "/dev/block/${dev}p$part_n"; st_set part_bytes $((part_sz * 512)); return 0
			fi
		fi
	fi
	say "  card: /dev/block/$dev, $(bytes $((n * 512))) ($n sectors)"
	if [ $DRY = 0 ]; then
		say "  what Android sees on it now:"
		su_ "sm list-volumes 2>/dev/null; ls /dev/block/${dev}p* 2>/dev/null" | sed 's/^/    /'
	fi
	size=${ROOT_SIZE:-}
	if [ -z "$size" ]; then
		if [ $((n * 512)) -gt $((100 * 1024 * 1024 * 1024)) ]; then size=64G; else size=0; fi
		size=$(ask "size of the Linux partition (e.g. 64G; 0 = the whole card)" "$size")
	fi
	if [ "$size" != 0 ]; then
		size_b=$(to_bytes "$size") || { warn "cannot read the size $size"; return 1; }
		[ "$size_b" -ge $((16 * 1024 * 1024 * 1024)) ] || { warn "at least 16G please (GNOME needs about 10 GB)"; return 1; }
		[ "$size_b" -lt $((n * 512 - 2 * 1024 * 1024)) ] || size=0
	fi
	run rm -f "$img"
	run truncate -s $((n * 512)) "$img" || return 1
	if [ "$size" = 0 ]; then run sgdisk -n 1:0:0 -t 1:8300 -c "1:$ROOT_PARTLABEL" "$img" || return 1
	else run sgdisk -n "1:0:+$size" -t 1:8300 -c "1:$ROOT_PARTLABEL" "$img" || return 1; fi
	if [ $DRY = 1 ]; then first=2048 last=134219775
	else
		first=$(sgdisk -i 1 "$img" | sed -n 's/^First sector: \([0-9]*\).*/\1/p')
		last=$(sgdisk -i 1 "$img" | sed -n 's/^Last sector: \([0-9]*\).*/\1/p')
		sgdisk -p "$img" | sed -n '/^Number/,$p' | sed 's/^/    /'
	fi
	run dd if="$img" of="$WORK/gpt-head.bin" bs=512 count=34 status=none
	run dd if="$img" of="$WORK/gpt-tail.bin" bs=512 skip=$((n - 33)) count=33 status=none
	run rm -f "$img"
	[ $DRY = 1 ] || cat > "$WORK/sd-write.sh" <<EOF
# written by install.sh, run on the tablet as root
D=/dev/block/$dev
[ "\$(cat /sys/block/$dev/size)" = $n ] || { echo "the card changed (size)"; exit 1; }
for v in \$(sm list-volumes public 2>/dev/null | grep -o 'public:179,[0-9]*'); do sm unmount \$v; done
sleep 1
if grep -q -e "^\$D" -e 'vold/public:179' /proc/mounts; then echo "the card is still mounted"; exit 1; fi
command -v sgdisk >/dev/null && sgdisk --zap-all \$D >/dev/null 2>&1
dd if=$T/gpt-head.bin of=\$D bs=512 conv=fsync 2>/dev/null || exit 1
dd if=$T/gpt-tail.bin of=\$D bs=512 seek=$((n - 33)) conv=fsync 2>/dev/null || exit 1
blockdev --rereadpt \$D
sleep 2
cat /sys/block/$dev/${dev}p1/size
grep '^PARTNAME=' /sys/block/$dev/${dev}p1/uevent
EOF
	warn "EVERYTHING ON THE CARD (/dev/block/$dev, $(bytes $((n * 512)))) WILL BE ERASED"
	undo "the old contents are gone for good. To give the card back to Android: Settings -> Storage -> the card -> Format"
	if [ "$NONINTERACTIVE" = 1 ] && [ $DRY = 0 ] && [ "${ERASE_CARD:-}" != "$dev:$n" ]; then
		say "  stopped, nothing written: ERASE_CARD must be $dev:$n to erase this card"; return 1
	fi
	confirm "ERASE" || return 1
	run adb push "$WORK/gpt-head.bin" "$WORK/gpt-tail.bin" "$WORK/sd-write.sh" $T/ || return 1
	local out
	out=$(su_ "sh $T/sd-write.sh; rm -f $T/sd-write.sh $T/gpt-head.bin $T/gpt-tail.bin")
	[ $DRY = 1 ] && out="$((last - first + 1))
PARTNAME=$ROOT_PARTLABEL"
	say "$out" | sed 's/^/  /'
	case $out in *"PARTNAME=$ROOT_PARTLABEL"*) ;; *) warn "the new partition did not show up; see the lines above"; return 1 ;; esac
	[ "$(printf '%s\n' "$out" | head -1)" = $((last - first + 1)) ] || { warn "the partition has an unexpected size"; return 1; }
	st_set part_dev "/dev/block/${dev}p1"
	st_set part_bytes $(((last - first + 1) * 512))
	say "partition: /dev/block/${dev}p1 ($ROOT_PARTLABEL, $(bytes $(((last - first + 1) * 512)))); in Linux it is /dev/mmcblk0p1"
}

growroot_into() {
	local m=$1
	run $SUDO install -m 644 "$repo/userspace/platform/optional/image/tb323fu-growroot.service" "$m/etc/systemd/system/"
	run $SUDO mkdir -p "$m/etc/systemd/system/multi-user.target.wants"
	run $SUDO ln -sf ../tb323fu-growroot.service "$m/etc/systemd/system/multi-user.target.wants/tb323fu-growroot.service"
}

# A service that starts in a mount namespace of its own while the image is mounted keeps a
# copy of that mount (WSL's wsl-pro-service did): unmount the copies, true when none is left.
release_image() {
	local dev p mp
	for dev in $(losetup -j "$1" | cut -d: -f1); do
		for p in $(grep -l " $dev " /proc/[0-9]*/mountinfo 2>/dev/null | cut -d/ -f3 | sort -u); do
			for mp in $(awk -v d=" $dev " 'index($0, d) {print $5}' "/proc/$p/mountinfo"); do
				say "  unmounting a leftover mount of the image ($mp) held by $(cat "/proc/$p/comm" 2>/dev/null) ($p)"
				$SUDO nsenter -t "$p" -m umount -R "$mp" || $SUDO nsenter -t "$p" -m umount -l "$mp"
			done
		done
	done
	sleep 1
	[ -z "$(losetup -j "$1")" ]
}

# run_builder SCRIPT MNT [VAR=VALUE ...]: a builder from rootfs/, as root, from $WORK.
# setsid: no controlling terminal for the build; on sudo-rs's pty, job control can stop apt-get under qemu
run_builder() {
	local s=$1 m=$2; shift 2
	if [ $DRY = 1 ]; then say "  [dry-run] $SUDO setsid -w env $* sh $s $m"; return 0; fi
	(cd "$WORK" && $SUDO setsid -w env "$@" sh "$s" "$m")
}

step_rootfs() {
	head_ "rootfs: build $DISTRO_TITLE ($DESKTOP) into an image file on this PC ($DISTRO_MINUTES)"
	local img=$WORK/root.img mnt=$WORK/mnt part_b size_b user bs minb tgt t0
	part_b=$(st_get part_bytes)
	[ $DRY = 1 ] && part_b=${part_b:-68719476736}
	[ -n "$part_b" ] || { warn "partition size unknown (sdcard step first)"; return 1; }
	[ $DRY = 1 ] || [ -d "$FW/qcom" ] || { warn "no firmware (firmware step)"; return 1; }
	[ $DRY = 1 ] || [ -s "$WORK/config/android-boot.sha256" ] || { warn "no Android boot hash (wayback step)"; return 1; }
	[ $DRY = 1 ] || [ -n "$(deb_files)" ] || { warn "no platform packages (download step)"; return 1; }
	size_b=$(to_bytes "$IMG_SIZE"); [ "$size_b" -gt "$part_b" ] && size_b=$part_b
	[ "$DISTRO_STATUS" = verified ] || warn "$DISTRO_TITLE is $DISTRO_STATUS: this module has not been followed end to end on a tablet"
	distro_about
	cat <<EOF
The root goes into an ext4 image of $(bytes "$size_b") on this PC (the PC stays usable; the tablet is
not needed meanwhile). Afterwards the image is shrunk to what it holds; on the tablet's first start
it grows to fill the partition by itself.
EOF
	user=${DISTRO_USER:-${DEV_USER:-$(st_get dev_user)}}
	[ -n "$user" ] || user=$(ask "your user name on the tablet" "$(id -un)")
	case $user in ''|root|*[!a-z0-9_-]*) warn "user name: lower-case letters, digits, - and _ only, not root"; return 1 ;; esac
	st_set dev_user "$user"
	yesno "build now?" || return 1
	[ $DRY = 1 ] || $SUDO true || return 1

	local build="$DISTRO_FILE ($DESKTOP)"
	if [ $DRY = 0 ] && [ -f "$img" ] && [ "$(st_get root_build)" != "$build" ]; then
		local was; was=$(st_get root_build)
		say "  $img was built as ${was:-something else}, not $build: starting over"
		if findmnt -n "$mnt" >/dev/null 2>&1; then run $SUDO umount -R "$mnt" || return 1; fi
		run rm -f "$img" "$img.gz"
	fi
	[ $DRY = 1 ] || st_set root_build "$build"
	if [ $DRY = 0 ] && findmnt -n "$mnt" >/dev/null 2>&1; then say "  $mnt is mounted already (an earlier run): building on"
	else
		if [ $DRY = 0 ] && [ -f "$img" ]; then
			say "  $img exists (an earlier run): building on in it"
			run truncate -s "$size_b" "$img" && run e2fsck -fy "$img" >/dev/null; run resize2fs "$img" >/dev/null 2>&1
		else
			run truncate -s "$size_b" "$img" || return 1
			run mkfs.ext4 -q -F -L "$ROOT_PARTLABEL" "$img" || return 1
		fi
		run mkdir -p "$mnt"
		run $SUDO mount -o loop "$img" "$mnt" || return 1
	fi
	t0=$(date +%s)
	say "  log: $WORK/rootfs-build.log"
	local log=$WORK/rootfs-build.log; [ $DRY = 1 ] && log=/dev/null
	if ! distro_build "$mnt" "$user" 2>&1 </dev/null | tee "$log"; then
		warn "the build failed (log: $WORK/rootfs-build.log). Often a network hiccup: run this step again, it goes on where it stopped."
		say "  To start over instead: sudo umount $mnt; rm $img"
		return 1
	fi
	[ $DRY = 1 ] || say "  built in $(( ($(date +%s) - t0) / 60 )) min"
	distro_growroot "$mnt"
	# the RTC counts from 1970; systemd starts the clock no earlier than this file's time
	[ $DRY = 1 ] || [ ! -d "$mnt/usr/lib" ] || $SUDO touch "$mnt/usr/lib/clock-epoch"
	say "Set a password for $user (for sudo and the lock screen; root stays locked):"
	run $SUDO mount --bind /dev "$mnt/dev"; run $SUDO mount -t proc proc "$mnt/proc"
	local try=0
	if [ $DRY = 1 ]; then say "  [dry-run] $SUDO chroot $mnt passwd $user"
	elif [ -n "${USER_PASSWORD:-}" ]; then
		printf '%s:%s\n' "$user" "$USER_PASSWORD" | distro_chpasswd "$mnt" && say "  password set (USER_PASSWORD)" ||
			warn "no password set: $user cannot use sudo until you set one (install.sh rootfs again)"
	else
		until distro_set_password "$mnt" "$user"; do
			try=$((try + 1)); [ $try -ge 3 ] && { warn "no password set: $user cannot use sudo until you set one (install.sh rootfs again)"; break; }
			warn "try again"
		done
	fi
	run $SUDO umount "$mnt/proc" "$mnt/dev"
	run $SUDO umount "$mnt" || return 1
	# shrinking a filesystem that is still mounted elsewhere leaves a superblock written back later
	if [ $DRY = 0 ] && [ -n "$(losetup -j "$img" 2>/dev/null)" ] && ! release_image "$img"; then
		warn "$img is still in use ($(losetup -j "$img" | cut -d: -f1)); unmount it, then run this step again"; return 1
	fi

	say "Shrinking the image to its contents plus 2 GiB ..."
	run e2fsck -fy "$img" >/dev/null
	if [ $DRY = 0 ]; then
		bs=$(dumpe2fs -h "$img" 2>/dev/null | sed -n 's/^Block size: *//p')
		minb=$(resize2fs -P "$img" 2>/dev/null | sed -n 's/.*: *\([0-9]*\)$/\1/p')
		if ! is_number "$bs" || [ "$bs" = 0 ] || ! is_number "$minb"; then
			warn "could not read the image's block size or minimum size (dumpe2fs, resize2fs)"; return 1
		fi
		tgt=$((minb + 2 * 1024 * 1024 * 1024 / bs))
		[ $((tgt * bs)) -lt "$size_b" ] && { resize2fs "$img" "$tgt" >/dev/null 2>&1 && truncate -s $((tgt * bs)) "$img" || return 1; }
	fi
	say "Packing it for the transfer (a few minutes) ..."
	local z=gzip; have pigz && z=pigz
	run sh -c "$z -1 -c '$img' > '$img.gz.part' && mv '$img.gz.part' '$img.gz'" || return 1
	if [ $DRY = 0 ]; then
		st_set root_img_bytes "$(stat -c %s "$img")"
		st_set root_img_sha "$(sha "$img")"
		st_set root_gz_sha "$(sha "$img.gz")"
		say "image: $(bytes "$(stat -c %s "$img")"), packed $(bytes "$(stat -c %s "$img.gz")")"
	fi
}

drop_copy() { su_ "rm -f $T/tb323fu-root.img.gz"; }

step_write() {
	head_ "write: put the root image into its partition on $WHERE, from Android (3-10 min)"
	local part gz=$WORK/root.img.gz isha ibytes gsha free got out
	part=$(st_get part_dev); isha=$(st_get root_img_sha); ibytes=$(st_get root_img_bytes); gsha=$(st_get root_gz_sha)
	[ $DRY = 1 ] && { part=${part:-/dev/block/mmcblk1p1}; ibytes=${ibytes:-1}; }
	[ -n "$part" ] || { warn "no partition (sdcard step)"; return 1; }
	[ $DRY = 1 ] || { [ -s "$gz" ] && [ -n "$isha" ]; } || { warn "no root image (rootfs step)"; return 1; }
	if [ $DRY = 0 ] && [ "$explicit" = 0 ] && [ "$(st_get written_sha)" = "$isha" ]; then say "this image is on $WHERE already"; return 0; fi
	if [ $DRY = 0 ]; then
		[ "$ibytes" -le "$(st_get part_bytes)" ] || { warn "the image is larger than the partition"; return 1; }
		free=$(adb_ shell df -k /data | awk 'NR==2 {print $4 * 1024}')
		[ "${free:-0}" -gt $(( $(stat -c %s "$gz") + 1024 * 1024 * 1024 )) ] ||
			{ warn "not enough free space in Android for $(bytes "$(stat -c %s "$gz")") (free: $(bytes "${free:-0}"))"; return 1; }
	fi
	say "1) copy the packed image to the tablet ($T, a few minutes)"
	run adb push "$gz" $T/tb323fu-root.img.gz || return 1
	got=$(su_ "sha256sum $T/tb323fu-root.img.gz" | cut -c1-64) || { warn "cannot check the packed copy"; drop_copy; return 1; }
	[ $DRY = 1 ] || [ "$got" = "$gsha" ] || { warn "the copy on the tablet is damaged; run this step again"; drop_copy; return 1; }
	say "2) unpack it into $part ($ROOT_PARTLABEL); 5-15 min on a card, less on the internal storage"
	warn "this OVERWRITES $part (the $ROOT_PARTLABEL partition on $WHERE)"
	if [ "$TARGET" = sd ]; then undo "nothing on the tablet itself changes; to clear the card: Android Settings -> Storage -> Format"
	else undo "only $ROOT_PARTLABEL changes; Android and the other partitions are not touched"; fi
	confirm "WRITE" || { drop_copy; return 1; }
	[ "$(st_get done_write)" != 1 ] || st_set done_write 0 || return 1
	[ -z "$(st_get written_sha)" ] || st_set written_sha "" || return 1
	out=$(su_ "set -o pipefail || exit 1; zcat $T/tb323fu-root.img.gz | dd of=$part bs=4194304 conv=fsync 2>&1") ||
		{ warn "could not unpack or write the root image: $out"; drop_copy; return 1; }
	say "  $out"
	say "3) read it back and compare (a few minutes)"
	got=$(su_ "set -o pipefail || exit 1; head -c $ibytes $part | sha256sum" | cut -c1-64) ||
		{ warn "cannot read back the root image"; drop_copy; return 1; }
	[ $DRY = 1 ] || [ "$got" = "$isha" ] || { warn "what is on $WHERE differs from the image; run this step again"; drop_copy; return 1; }
	drop_copy
	st_set written_sha "$isha" || return 1
	say "the root is on $WHERE."
}

write_boot_a() {
	local got
	# A matching readback alone does not tell us whether fsync succeeded.
	got=$(su_ "dd if=$1 of=/dev/block/by-name/boot_a bs=1048576 conv=fsync 2>/dev/null && sync && sha256sum /dev/block/by-name/boot_a" | cut -c1-64) || return 1
	[ $DRY = 1 ] || [ "$got" = "$2" ]
}

step_boot() {
	head_ "boot: write the Linux boot image to boot_a and start Linux (1 min)"
	local hash img=$LINUX_BOOT_IMG want bb
	hash=$(st_get android_sha); want=$(st_get linux_boot_sha)
	[ "$(st_get boot_b_pending)" != 1 ] || { warn "unconfirmed boot_b write -- run the wayback step again"; return 1; }
	[ $DRY = 1 ] && { hash=${hash:-'<sha256 of boot_b>'}; want=${want:-x}; }
	[ -n "$hash" ] || { warn "no Android boot hash (wayback step)"; return 1; }
	[ $DRY = 1 ] || { [ -s "$img" ] && [ "$(sha "$img")" = "$want" ]; } || { warn "no $img (bootimg step)"; return 1; }
	[ $DRY = 1 ] || [ "$(st_get written_sha)" = "$(st_get root_img_sha)" ] || warn "the root image has not been written to $WHERE (write step)"
	bb=$(boot_hash boot_b) || { warn "cannot read boot_b"; return 1; }
	[ $DRY = 1 ] || [ "$bb" = "$hash" ] || { warn "boot_b no longer holds the recorded Android image -- run the wayback step"; return 1; }
	say "Copying the image to the tablet and staging it for the Switch to Linux module (only /data/adb changes) ..."
	run bash "$repo/android/install-module.sh" stage "$img" || return 1
	cat <<EOF
Now boot_a gets the Linux boot image; then the tablet restarts into Linux. Android stays in boot_b:
  back to Android: Open Device Helper -> Android, the Android tile in the quick settings,
                   or hold volume up + volume down for 10 s (also when the desktop hangs)
  back to Linux:   KernelSU app -> Modules -> Switch to Linux -> Action
EOF
	undo "if Linux does not start: hold volume up + volume down 10 s; if nothing reacts: power + volume down to force it off, then docs/recovery.md (EDL, LTBox Flash Partitions boot_a <- your Android boot image)"
	confirm "FLASH BOOT_A" || return 1
	# An interrupted or failed explicit retry must not be skipped on resume.
	[ "$(st_get done_boot)" != 1 ] || st_set done_boot 0 || return 1
	[ -z "$(st_get boot_written)" ] || st_set boot_written "" || return 1
	if ! write_boot_a /data/adb/tb323fu/linux.img "$want"; then
		warn "boot_a write or verification failed -- putting Android back from boot_b, not rebooting"
		if write_boot_a /dev/block/by-name/boot_b "$hash"; then
			say "boot_a holds Android again"
		else
			warn "could not verify the Android restore to boot_a: do NOT reboot; get help (docs/recovery.md)"
		fi
		return 1
	fi
	st_set boot_written "$want" || return 1
	say "boot_a = Linux (${want:0:16}...)"
	yesno "restart into Linux now?" && run adb reboot
	return 0
}

step_firstboot() {
	head_ "firstboot: what to expect"
	cat <<EOF
1. Lenovo logo, then a text summary on the panel (kernel, CPUs, storage, battery) for a few seconds.
2. "switching to root $ROOT_PARTLABEL ..." and $DISTRO_TITLE starts. The first start takes longer: the root
   grows to fill its partition (tb323fu-growroot).
   If another root comes first ($([ "$TARGET" = ufs ] && echo "baldur-root, or ")an older one; tb323fu-ctl boot list), it starts
   instead: there, run tb323fu-ctl boot next $ROOT_PARTLABEL (or boot default) and restart.
3. With GNOME you are logged in automatically (user $(st_get dev_user || true)). Wi-Fi: top right -> Wi-Fi -> your network;
   the clock is wrong until the network is up.

Then, in a terminal:
  uname -r                                  # the release kernel ($(st_get kernel_tag || true))
  systemctl is-system-running               # running (or degraded: systemctl --failed)
  df -h /                                   # about the size of the partition
  cat /etc/tb323fu/android-boot.sha256      # $(st_get android_sha || true)
  tb323fu-ctl boot list                     # the systems the boot loader can see

Try the way back once while you are at the desk: Open Device Helper -> Android (or hold volume up +
volume down for 10 s). Android must come up; back to Linux with KernelSU -> Modules -> Switch to
Linux -> Action (a newly installed module is active from Android's next start).

If Linux does not come up: docs/recovery.md#linux-does-not-boot. Holding volume up during the
summary keeps the tablet in the initramfs. Power + volume down forces it off.
EOF
	keep_files
}

# The files worth keeping (the stock boot image, the Linux boot image, config/): in WSL they
# go to Windows too, so that the WSL distribution can be removed.
keep_files() {
	local f k=() dst
	for f in stock-boot.img linux-boot.img config; do { [ $DRY = 1 ] || [ -e "$WORK/$f" ]; } && k+=("$WORK/$f"); done
	if ! is_wsl; then
		say "Space on this PC: $WORK/root.img and root.img.gz can go now; keep stock-boot.img, linux-boot.img and config/."
		return 0
	fi
	dst=$(win2wsl "$(winenv USERPROFILE)")/tb323fu-install
	if [ ${#k[@]} -gt 0 ] && run mkdir -p "$dst" && run cp -r "${k[@]}" "$dst/"; then
		say "Kept on Windows: $(wslpath -w "$dst" 2>/dev/null || echo "$dst") (stock-boot.img, linux-boot.img, config)"
	else warn "could not copy stock-boot.img, linux-boot.img and config/ to Windows; copy them from $WORK yourself"; return 0; fi
	if [ "${WSL_DISTRO_NAME:-}" = "$WSL_TEMP_DISTRO" ]; then
		say "If you no longer need this WSL distribution, remove it with everything in it, in PowerShell:"
		say "  wsl --unregister $WSL_TEMP_DISTRO"
	else
		say "Space on this PC: $WORK can go now. The WSL disk does not shrink by itself after deleting (docs/install-windows.md)."
	fi
}

say "${b}TB323FU: $DISTRO_TITLE on $WHERE, guided ($DISTRO: $DISTRO_STATUS)${r}$([ $DRY = 1 ] && echo ' (dry run: nothing is executed)')"
say "Guide: docs/install.md (Windows, Linux, macOS); by hand: docs/install-manual.md. State: $STATE"
[ $DRY = 1 ] || mkdir -p "$WORK"
if is_wsl && [ -x "$WORK/bin/adb" ]; then
	[ $DRY = 1 ] || [ ! -x "$(st_get adb_exe)" ] || write_adb_wrapper "$(st_get adb_exe)"
	export PATH="$WORK/bin:$PATH"
fi
# the settings a step's result depends on: a finished step runs again when they change
step_inputs() {
	case $1 in
	host) distro_host_packages ;;
	download) printf '%s %s%s\n' "${KERNEL_TAG:-newest}" "${HELPER_TAG:-newest}" "${DISTRO_KERNEL_ASSETS:+ $DISTRO_KERNEL_ASSETS}" ;;
	sdcard) printf '%s %s\n' "$TARGET" "$ROOT_PARTLABEL" ;;
	rootfs) printf '%s %s %s %s\n' "$DISTRO_FILE" "$DESKTOP" "$ROOT_PARTLABEL" "$DEV_ACCESS" ;;
	esac
}
# the steps that use a step's result: they run again after it
step_dependents() {
	case $1 in
	firmware) echo rootfs ;;
	download) echo bootimg rootfs ;;
	bootimg|write) echo boot ;;
	sdcard|rootfs) echo write ;;
	esac
}
# state files from before inputs were recorded have none: those steps count as done
# (but host, which only checks, runs again)
is_done() {
	local recorded
	[ "$(st_get "done_$1")" = 1 ] || return 1
	recorded=$(st_get "inputs_$1")
	{ [ -z "$recorded" ] && [ "$1" != host ]; } || [ "$recorded" = "$(step_inputs "$1")" ]
}

# a shell error inside a step (bad arithmetic) leaves this loop without running its else branch
finished=0
for s in "${steps[@]}"; do
	if [ $explicit = 0 ] && [ $DRY = 0 ] && [ "$s" != firstboot ] && is_done "$s"; then
		say "-- $s: done earlier (run 'install.sh $s' to do it again)"; finished=$((finished + 1)); continue
	fi
	case $s in tablet|firmware|wayback|sdcard|write|boot)
		[ $DRY = 1 ] || have adb || setup_adb || exit 1
		[ $s = tablet ] || [ $DRY = 1 ] || [ "$(adb_state)" = device ] || step_tablet || exit 1 ;;
	esac
	if "step_$s"; then
		st_set "done_$s" 1
		[ -z "$(step_inputs "$s")" ] || st_set "inputs_$s" "$(step_inputs "$s")"
		for d in $(step_dependents "$s"); do [ "$(st_get "done_$d")" != 1 ] || st_set "done_$d" 0; done
	else warn "step '$s' stopped. Fix what it says and run the script again; finished steps are skipped."; exit 1; fi
	finished=$((finished + 1))
done
if [ "$finished" != ${#steps[@]} ]; then
	warn "step '$s' stopped on the error above. Run the script again; if it stops the same way, please open an issue."
	exit 1
fi
say ""
say "done."
