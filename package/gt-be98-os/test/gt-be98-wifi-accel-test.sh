#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Unit test of init.d/gt-be98-drivers' wifi_accel (the stored choice of Wi-Fi
# acceleration, applied after the driver's load) and of gt-be98-wifi-accel (full
# is on trial after each start) against a fake parameter directory, /jffs and
# /run: sh test/gt-be98-wifi-accel-test.sh   (no device, no root)
set -u
SRC=$(cd "$(dirname "$0")/../src" && pwd)
T=$(mktemp -d)
mkdir "$T/bin" "$T/jffs" "$T/run"
printf '#!/bin/sh\nshift 4; echo "$*" >> "%s/log"\n' "$T" > "$T/bin/logger"
printf '#!/bin/sh\n[ ! -e "%s/jffs/mainline-os/accel.trial" ] || echo marked >> "%s/synced"\n' "$T" "$T" > "$T/bin/sync"
chmod +x "$T/bin/logger" "$T/bin/sync"
export PATH="$T/bin:$SRC/sbin:$PATH"
export GT_BE98_JFFS="$T/jffs" GT_BE98_RUN="$T/run" GT_BE98_MOUNTS="$T/mounts" GT_BE98_ACCEL_TRIAL_S=600
echo 'ubi0:jffs2 /jffs ubifs rw,relatime 0 0' > "$T/mounts"
fail=0
ok() { echo "ok   $1"; }
ko() { echo "FAIL $1"; fail=$((fail + 1)); }
einfo() { echo "info $*"; }
ewarn() { echo "warn $*"; }
GT_BE98_RUNNER_PARAMS="$T/parameters" GT_BE98_ACCEL_CONF="$T/accel"
. "$SRC/init.d/gt-be98-drivers"

MARKER="$T/jffs/mainline-os/accel.trial" STATUS="$T/run/gt-be98-wifi-accel.status"
# the 600 s timers of this test end with it
trap 'for p in $(pgrep -f "gt-be98-wifi-accel 600 $SRC/sbin/gt-be98-wifi-accel"); do kill -- -$p; done; rm -rf "$T"' EXIT
forget() { rm -rf "$T/jffs/mainline-os" "$STATUS" "$T/log" "$T/synced"; }

# case <what> <conf text> <fc_wlan and fc_wlan_up after> <what is said, a pattern>
run() {
	forget
	mkdir -p "$T/parameters"
	echo 1 > "$T/parameters/fc_wlan"
	echo 1 > "$T/parameters/fc_wlan_up"
	printf "$2" > "$ACCEL_CONF"
	[ -z "${BREAK:-}" ] || { rm "$T/parameters/$BREAK"; mkdir "$T/parameters/$BREAK"; }	# every write fails
	said=$(wifi_accel) || said="rc $? $said"
	got="$(cat "$T/parameters/fc_wlan" 2>/dev/null) $(cat "$T/parameters/fc_wlan_up" 2>/dev/null)"
	rm -rf "$T/parameters"
	case "$said" in $4) [ "$got" = "$3" ] && { ok "$1"; return; } ;; esac
	ko "$1: parameters [$got], said [$said]"
}
run "off" 'WIFI_ACCEL=off\n' "0 0" "info *: off"
run "full" 'WIFI_ACCEL=full\n' "2 1" "info *: full"
run "standard: nothing written" 'WIFI_ACCEL=standard\n' "1 1" ""
run "an unknown word: as standard" 'WIFI_ACCEL=fast\n' "1 1" ""
run "a word with a command in it is only a word" 'WIFI_ACCEL=$(touch x)\n' "1 1" ""
run "the last line counts" 'WIFI_ACCEL=full\nWIFI_ACCEL=off\n' "0 0" "info *: off"
run "a comment does not" '# WIFI_ACCEL=off\n' "1 1" ""
run "no key" '' "1 1" ""
BREAK=fc_wlan run "a driver without full: warned, the start goes on" 'WIFI_ACCEL=full\n' " 1" 'warn *refused "full"'

ACCEL_CONF="$T/absent"
[ -z "$(wifi_accel 2>&1)" ] && ok "no file: nothing done, nothing said" || ko "no file"

# ---- full is on trial: gt-be98-wifi-accel -----------------------------------
# is <what> <marker there: yes|no> <status, a pattern>
is() {
	local m=no st
	[ ! -e "$MARKER" ] || m=yes
	st=$(cat "$STATUS" 2>/dev/null)
	case "$st" in $3) [ $m = "$2" ] && { ok "$1"; return; } ;; esac
	ko "$1: marker $m, status [$st]"
}
# boot <what> <stored choice> <fc_wlan and fc_wlan_up after>: a start of the router
boot() {
	rm -f "$T"/run/*	# in RAM
	load "$@"
}
load() {	# the same, of the driver only
	mkdir -p "$T/parameters"
	echo 1 | tee "$T/parameters/fc_wlan" > "$T/parameters/fc_wlan_up"
	echo "WIFI_ACCEL=$2" > "$ACCEL_CONF"
	said=$(wifi_accel)
	got="$(cat "$T/parameters/fc_wlan") $(cat "$T/parameters/fc_wlan_up")"
	[ "$got" = "$3" ] && ok "$1" || ko "$1: parameters [$got], said [$said]"
}
clean_stop() { ( runner_loaded() { return 1; }; stop ); }	# as the service ends
tool() { gt-be98-wifi-accel "$@"; }

forget
boot "a start with full: it runs" full "2 1"
is "  on trial, the mark is there" yes "trial *"
[ "$(cat "$T/synced")" = marked ] && ok "  and was on the flash before" || ko "  no sync after the mark"
boot "a crash in the trial: the next start runs standard" full "1 1"
is "  held, the mark stays" yes "held restart"
case "$said" in "warn "*"full is chosen but not used"*) ok "  said by the service" ;; *) ko "  said: $said" ;; esac
grep -q "crash or a power cut" "$T/log" && ok "  and in the log" || ko "  not in the log"
[ "$(cat "$ACCEL_CONF")" = WIFI_ACCEL=full ] && ok "  the stored choice is not touched" || ko "  the stored choice changed"
clean_stop
is "a clean stop does not lift it" yes "held restart"
boot "  so the start after it is standard too" full "1 1"
tool arm
is "chosen again: on trial" yes "trial *"
clean_stop
is "a clean stop in the trial: over, all well" no ""
boot "  so the next start runs full" full "2 1"

forget
boot "full, then the driver alone is loaded again without a stop" full "2 1"
load "  no crash of the router: full runs" full "2 1"
is "  on trial again" yes "trial *"

forget
GT_BE98_ACCEL_TRIAL_S=1 boot "a trial of 1 s" full "2 1"
tool arm	# 600 s
sleep 2
is "the timer of an old trial does not end a newer one" yes "trial *"
GT_BE98_ACCEL_TRIAL_S=1 tool arm
sleep 2
is "the time is over: no mark, nothing to say" no ""
boot "a power cut after it: full runs" full "2 1"

forget
tool arm
is "switched on while running: a trial" yes "trial *"
boot "a crash before the choice was saved: standard" standard "1 1"
is "  the page can say what happened" yes "held restart"
boot "a crash before the choice was saved, off stored: off" off "0 0"
is "  the same" yes "held restart"
tool clear
is "off or standard chosen: nothing left" no ""
boot "  and nothing comes back" standard "1 1"
is "  nothing to say" no ""

forget
echo 'ubi0:jffs2 /jffs ubifs ro,relatime 0 0' > "$T/mounts"
boot "/jffs read-only, full stored: standard" full "1 1"
is "  held: a crash would leave no trace" no "held store"
tool arm && ok "  chosen while running: allowed" || ko "  arm refused"
is "  without a mark" no ""
boot "/jffs read-only, off stored: off" off "0 0"
echo 'ubi0:jffs2 /jffs ubifs rw,relatime 0 0' > "$T/mounts"

# /jffs read-write, but nothing can be written
forget
touch "$T/jffs/mainline-os"
said=$(tool arm 2>&1) && ko "/jffs full: arm allowed" || ok "/jffs full: arm refuses"
case "$said" in *"is it full?"*) ok "  and says why" ;; *) ko "  said: $said" ;; esac
is "  nothing changed" no ""
boot "/jffs full at a start: standard" full "1 1"
is "  held" no "held store"
rm "$T/jffs/mainline-os"
# the same for a new try after a crash: the old mark stays
mkdir -p "$MARKER.new/x" "$T/jffs/mainline-os"; : > "$MARKER"; echo "held restart" > "$STATUS"
tool arm 2>/dev/null && ko "/jffs full, held: arm allowed" || ok "/jffs full, held: arm refuses"
is "  still held" yes "held restart"

forget
rm -rf "$T/parameters"; mkdir -p "$T/parameters/fc_wlan"; echo WIFI_ACCEL=full > "$ACCEL_CONF"
wifi_accel > /dev/null
is "a driver without full: nothing is on trial" no ""
rm -rf "$T/parameters"

# the web UI waits until the tool's output is closed: the timer must not hold it
t0=$(date +%s); said=$(tool arm 2>&1); t1=$(date +%s)
[ $((t1 - t0)) -lt 5 ] && ok "arm returns at once" || ko "arm held its caller for $((t1 - t0)) s"
flock -n "$T/run/gt-be98-wifi-accel.lock" true && ok "the timer does not hold the lock" || ko "the timer holds the lock"
tool bogus 2>/dev/null; [ $? = 2 ] && ok "an unknown word: refused" || ko "an unknown word"
forget
mkdir "$T/none"; for c in sed tail cat; do ln -s "$(command -v $c)" "$T/none/$c"; done
mkdir -p "$T/parameters"; echo 1 > "$T/parameters/fc_wlan"
( PATH="$T/none"; wifi_accel > /dev/null 2>&1 )
[ "$(cat "$T/parameters/fc_wlan")" = 1 ] && ok "an OS without the tool: standard, never full" || ko "full without the tool"
grep -q 'gt-be98-wifi-accel ' "$SRC/../gt-be98-os.mk" && ok "the tool is installed" || ko "the tool is not in gt-be98-os.mk"

# the shipped file is the default, and the OS saves, watches and restores it
[ "$(sed -n 's/^WIFI_ACCEL=//p' "$SRC/conf.d/gt-be98-wifi-accel")" = standard ] && ok "shipped: standard" || ko "shipped file"
case " $(. "$SRC/conf.d/gt-be98-jffs"; echo "$ALLOW_PATHS") " in
*" etc/conf.d/gt-be98-wifi-accel "*) ok "ALLOW_PATHS has the file" ;;
*) ko "ALLOW_PATHS lacks the file" ;;
esac
# after the load, and only when it worked
awk '/^start\(\)/ { s = 1 } s && /set_macs$/ { m = NR } s && /wifi_accel$/ { exit !(m && NR == m + 1) } END { if (!m) exit 1 }' \
	"$SRC/init.d/gt-be98-drivers" && ok "start applies it after a good load" || ko "start does not call it after the load"
[ $fail = 0 ] && echo "all passed" || { echo "$fail FAILED"; exit 1; }
