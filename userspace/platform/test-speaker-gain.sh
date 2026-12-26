#!/bin/sh
# SPDX-License-Identifier: MIT
# Exercise speaker-gain attenuation with a fake ALSA card, mixer and PipeWire session.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
cd "$t"
sed -e 's|/proc/asound/cards|./cards|g' -e 's|/dev/snd/controlC|./controlC|g' \
	-e 's|/etc/tb323fu/audio.conf|./audio.conf|g' "$here/libexec/tb323fu-speaker-gain" > gain
for cmd in awk grep cut; do ln -s "$(command -v "$cmd")" "$cmd"; done
cat > mock <<'MOCK'
#!/bin/sh
case ${0##*/} in
sleep) ;;
amixer)
	[ "$1" = -c ] && exit 0
	echo "$*" >> log
	[ "$5" != "name=aw_dev_${FAIL}_volume" ] || exit 7
	echo "$6" > "$5" ;;
systemctl) echo 42 ;;
pw-metadata) echo '{"name":"bluez_output.headset"}' ;;
pw-cli) [ "$SCENE" = missing-sink ] && echo 'node.name = "effect_output.speakers"' || echo 'node.name = "effect_input.speakers"' ;;
esac
MOCK
chmod +x mock
for cmd in amixer systemctl pw-cli pw-metadata sleep; do ln -s mock "$cmd"; done
echo ' 3 [LENOVO ]: LENOVO-TB323FU' > cards
: > controlC3
check() { # scene action expected-exit expected-log [failing-amp]
	: > log
	rc=0
	PATH=$t SCENE=$1 FAIL=${5:-} /bin/sh ./gain "$2" > out 2>&1 || rc=$?
	if [ "$rc" != "$3" ] || [ "$(cat log)" != "$4" ]; then
		echo "FAIL ($1 $2 fail=${5:-none}): got exit $rc, log:" >&2; cat out log >&2; exit 1
	fi
}
levels() {
	read -r a < name=aw_dev_0_volume; read -r b < name=aw_dev_1_volume
	[ "$a $b" = "$1 $2" ] || { echo "FAIL: attenuation $a $b != $1 $2" >&2; exit 1; }
}
c0='-q -c 3 cset name=aw_dev_0_volume'
c1='-q -c 3 cset name=aw_dev_1_volume'
check ready on 0 "$c0 21
$c1 21"
levels 21 21
check ready off 7 "$c0 159
$c1 159" 0; levels 21 159
check ready on 0 "$c0 21
$c1 21"
check ready off 7 "$c0 159
$c1 159" 1; levels 159 21
check ready off 0 "$c0 159
$c1 159"; levels 159 159
check ready on 7 "$c0 21" 0; levels 159 159
echo SPEAKER_ATTEN=180 > audio.conf
check ready on 0 "$c0 21
$c1 21"
check missing-sink on 1 "$c0 180
$c1 180" 0; levels 21 180
check missing-sink on 1 "$c0 180
$c1 180"; levels 180 180
echo 'speaker gain: 8 checks passed'
