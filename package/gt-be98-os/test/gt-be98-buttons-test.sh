#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-buttons (no device, no root):
#   sh test/gt-be98-buttons-test.sh
# Fake wps/leds/reboot tools log their calls; the event device is found by
# name in a fake /sys/class/input; one real 24-byte input_event is decoded
# the way `run` decodes it (dd + od). Two boards: the RT-BE86U's descriptor
# (wps led reset on "keys"), then none = the GT-BE98's (wps only, on
# "gpio-keys-polled"), then the GT-BE98's own descriptor.
set -u
here=$(cd "$(dirname "$0")" && pwd)
B="$here/../src/sbin/gt-be98-buttons"
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() {	# name expected actual
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
mkdir -p "$T/bin" "$T/input/event0/device" "$T/input/event3/device" "$T/state"
for t in wps leds reboot; do printf '#!/bin/sh\necho "%s $*" >> "%s/log"\n[ "${FAKE_FAIL:-0}" = 1 ] && exit 1\nexit 0\n' "$t" "$T" > "$T/bin/$t"; chmod +x "$T/bin/$t"; done
printf '#!/bin/sh\nexit 0\n' > "$T/bin/logger"; chmod +x "$T/bin/logger"
echo "gpio_keys_other" > "$T/input/event0/device/name"; echo "keys" > "$T/input/event3/device/name"
export GT_BE98_INPUT="$T/input" GT_BE98_DEVDIR=/dev/input GT_BE98_BUTTONS_STATE="$T/state" \
	GT_BE98_WPS="$T/bin/wps" GT_BE98_LEDS_TOOL="$T/bin/leds" GT_BE98_REBOOT="$T/bin/reboot" PATH="$T/bin:$PATH" \
	GT_BE98_BUTTONS_SYNC=1 GT_BE98_BOARD_CONF="$here/../src/board/rt-be86u/board.conf"
ev() { : > "$T/log"; $SH "$B" event "$@" > "$T/out" 2>&1; echo "$? $(tr '\n' '|' < "$T/log" | sed 's/|$//')"; }

check "device: the input device named keys" "/dev/input/event3" "$($SH "$B" device)"
check "WPS press: gt-be98-wps button" "0 wps button" "$(ev 529 1 10)"
check "WPS release, autorepeat: nothing" "0 |0 " "$(ev 529 0 10)|$(ev 529 2 10)"
check "WPS press 1 s later (guard 3 s): ignored" "0 " "$(ev 529 1 11)"
check "WPS press at +3 s: runs again" "0 wps button" "$(ev 529 1 13)"
check "WPS refused by the helper: rc 0 all the same" "0 wps button" "$(FAKE_FAIL=1 ev 529 1 20)"
check "LED button: off" "0 leds off" "$(ev 542 0)"
check "LED button again: on (apply)" "0 leds apply" "$(ev 542 0)"
check "reset held 2 s: nothing" "0 |0 " "$(ev 408 1 100)|$(ev 408 0 102)"
check "reset held 6 s: reboot" "0 |0 reboot " "$(ev 408 1 200)|$(ev 408 0 206)"
check "reset release without a press: nothing" "0 " "$(ev 408 0 300)"
check "key repeat (2) of reset: nothing" "0 " "$(ev 408 2 301)"
check "an unknown key: nothing" "0 " "$(ev 30 0)"
check "a malformed code: refused" "2 " "$(ev 5x9 0)"
# control: the decoding of run (one input_event: tv 1/2, EV_KEY 1, code 529, value 1)
printf '\001\000\000\000\000\000\000\000\002\000\000\000\000\000\000\000\001\000\021\002\001\000\000\000' > "$T/evbin"
set -- $(dd if="$T/evbin" bs=24 count=1 2>/dev/null | od -An -v -t u2 | tr -s ' \n' '  ')
check "decode: 12 words, type 1, code 529, value 1" "12 1 529 1" "$# $9 ${10} ${11}"
# mutant: a hold of exactly RESET_HOLD s reboots (>=), one less does not
check "reset held exactly 5 s: reboot" "0 |0 reboot " "$(ev 408 1 400)|$(ev 408 0 405)"
check "reset held 4 s: nothing" "0 |0 " "$(ev 408 1 500)|$(ev 408 0 504)"
# ---- no descriptor = the GT-BE98: the WPS button only, input "gpio-keys-polled"
export GT_BE98_BOARD_CONF="$T/none"
rm -f "$T/state"/*
check "GT-BE98 (no descriptor): device named gpio-keys-polled, none here" "1" "$($SH "$B" device > /dev/null; echo $?)"
echo "gpio-keys-polled" > "$T/input/event0/device/name"
check "GT-BE98: the input device named gpio-keys-polled" "/dev/input/event0" "$($SH "$B" device)"
check "GT-BE98: WPS press runs gt-be98-wps button" "0 wps button" "$(ev 529 1 50)"
check "GT-BE98: no LED button" "0 " "$(ev 542 0 60)"
check "GT-BE98: no reset button (held 10 s: nothing)" "0 |0 " "$(ev 408 1 70)|$(ev 408 0 80)"
# ---- the GT-BE98's own descriptor: the same
export GT_BE98_BOARD_CONF="$here/../src/board/gt-be98/board.conf"
check "GT-BE98 descriptor: WPS press" "0 wps button" "$(ev 529 1 100)"
check "GT-BE98 descriptor: no LED button" "0 " "$(ev 542 0 110)"
check "GT-BE98 descriptor: device" "/dev/input/event0" "$($SH "$B" device)"
[ "$fail" = 0 ] && echo "ALL OK ($n checks)" || { echo "FAILED"; exit 1; }
