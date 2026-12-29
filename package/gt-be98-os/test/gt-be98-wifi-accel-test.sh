#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Unit test of init.d/gt-be98-drivers' wifi_accel (the stored choice of Wi-Fi
# acceleration, applied after the driver's load) against a fake parameter
# directory: sh test/gt-be98-wifi-accel-test.sh   (no device, no root)
set -u
SRC=$(cd "$(dirname "$0")/../src" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $1"; }
ko() { echo "FAIL $1"; fail=$((fail + 1)); }
einfo() { echo "info $*"; }
ewarn() { echo "warn $*"; }
GT_BE98_RUNNER_PARAMS="$T/parameters" GT_BE98_ACCEL_CONF="$T/accel"
. "$SRC/init.d/gt-be98-drivers"

# case <what> <conf text> <fc_wlan and fc_wlan_up after> <what is said, a pattern>
run() {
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

# the shipped file is the default, and the OS saves, watches and restores it
[ "$(sed -n 's/^WIFI_ACCEL=//p' "$SRC/conf.d/gt-be98-wifi-accel")" = standard ] && ok "shipped: standard" || ko "shipped file"
for key in ALLOW_PATHS AUTOSAVE_WATCH; do
	case " $(. "$SRC/conf.d/gt-be98-jffs"; eval echo "\$$key") " in
	*" etc/conf.d/gt-be98-wifi-accel "*) ok "$key has the file" ;;
	*) ko "$key lacks the file" ;;
	esac
done
# after the load, and only when it worked
awk '/^start\(\)/ { s = 1 } s && /set_macs$/ { m = NR } s && /wifi_accel$/ { exit !(m && NR == m + 1) } END { if (!m) exit 1 }' \
	"$SRC/init.d/gt-be98-drivers" && ok "start applies it after a good load" || ko "start does not call it after the load"
[ $fail = 0 ] && echo "all passed" || { echo "$fail FAILED"; exit 1; }
