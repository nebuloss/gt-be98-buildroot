#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-wifi-sched (no device, no root):
#   sh test/gt-be98-wifi-sched-test.sh
# The clock (GT_BE98_CLOCK), date (GT_BE98_DATE) and the reload
# (GT_BE98_RELOAD) are fakes; the generator is the real one.
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="$here/../src/sbin/gt-be98-macalloc"
S="$here/../src/sbin/gt-be98-wifi-sched"
G="$here/../src/sbin/gt-be98-wifi-gen"
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() {
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
export GT_BE98_CONFD="$T/confd" GT_BE98_RUN="$T/run" GT_BE98_WIFI_GEN="$G" FAKE="$T"
mkdir -p "$T/confd" "$T/run/gt-be98-wifi/gen" "$T/bin"
# date: prints $FAKE/date and records the TZ it ran with
printf '#!/bin/sh\necho "${TZ-unset}" > "$FAKE/tz"\nd=$(cat "$FAKE/date"); case $d in *:*" "*|garbage) echo "$d" ;; *) echo "$d 1767312000" ;; esac\n' > "$T/bin/date"
printf '#!/bin/sh\necho reload >> "$FAKE/reloads"\n' > "$T/bin/reload"
chmod +x "$T/bin/"*
export GT_BE98_DATE="$T/bin/date" GT_BE98_RELOAD="$T/bin/reload"
# shellcheck disable=SC2034 # read by the script
now() { $SH "$S" now; }

# ---- now ----
echo '3 14:05 1767312000' > "$T/date"
r=$(GT_BE98_CLOCK=synced now); check "now: prints D HH:MM" "3 14:05" "$r"
r=$(GT_BE98_CLOCK=synced $SH "$S" now epoch); check "now epoch: the seconds behind it" "3 14:05 1767312000" "$r"
r=$(GT_BE98_CLOCK=unsynced $SH "$S" now epoch); c=$?; check "now epoch: clock not synchronised -> nothing, exit 1" " 1" "$r $c"
r=$(GT_BE98_CLOCK=unsynced now); c=$?; check "now: clock not synchronised -> nothing, exit 1" " 1" "$r $c"
echo 'garbage' > "$T/date"
r=$(GT_BE98_CLOCK=synced now); c=$?; check "now: an unreadable date -> exit 1" " 1" "$r $c"
echo '3 14:05 1767312000' > "$T/date"
printf 'WIFI_SCHED_TZ="CET-1CEST,M3.5.0,M10.5.0/3"\n' > "$T/confd/gt-be98-wifi"
GT_BE98_CLOCK=synced now > /dev/null; check "now: TZ from conf.d" "CET-1CEST,M3.5.0,M10.5.0/3" "$(cat "$T/tz")"
printf 'WIFI_SCHED_TZ=UTC0\n' > "$T/confd/gt-be98-wifi-ap"
GT_BE98_CLOCK=synced now > /dev/null; check "now: the web UI file wins" "UTC0" "$(cat "$T/tz")"
printf 'WIFI_SCHED_TZ="UTC0; reboot"\n' > "$T/confd/gt-be98-wifi-ap"
GT_BE98_CLOCK=synced now > /dev/null; check "now: a TZ outside the charset is refused (UTC)" "unset" "$(cat "$T/tz")"
rm -f "$T/confd/gt-be98-wifi-ap" "$T/confd/gt-be98-wifi"

# ---- check ----
L="$T/nets"
printf 'WIFI_NETWORKS="%s"\n' "$L" > "$T/confd/gt-be98-wifi-ap"
{
	printf 'network=1\nssid=a\nsecurity=sae\npassphrase=password1\nbands=2g\nvlan=1\n'
	printf 'network=2\nssid=b\nsecurity=sae\npassphrase=password2\nbands=2g\nvlan=2\nschedule=weekdays@08:00-18:00\n'
} > "$L"
: > "$T/run/gt-be98-wifi/gen/plan"
tick() { : > "$T/reloads"; GT_BE98_CLOCK=${CLK:-synced} $SH "$S" check 2>/dev/null; echo "$? $(wc -l < "$T/reloads" | tr -d ' ')"; }
echo 'net 2 on' > "$T/run/gt-be98-wifi/gen/sched"
echo '1 09:00' > "$T/date"; check "check: running state = wanted: no reload" "0 0" "$(tick)"
echo '1 18:00' > "$T/date"; check "check: the window ended: one reload" "0 1" "$(tick)"
echo 'net 2 off' > "$T/run/gt-be98-wifi/gen/sched"
check "check: after that reload (state off): none" "0 0" "$(tick)"
echo '2 08:00' > "$T/date"; check "check: next window: one reload" "0 1" "$(tick)"
CLK=unsynced; check "check: clock lost: no reload (left as it runs)" "0 0" "$(tick)"; CLK=
mv "$T/run/gt-be98-wifi/gen/plan" "$T/plan.x"
check "check: the service runs no list: no reload" "0 0" "$(tick)"
mv "$T/plan.x" "$T/run/gt-be98-wifi/gen/plan"
cp "$L" "$L.keep"; printf 'radio=2g\nchannel=999\n' >> "$L"
check "check: a refused list: no reload" "0 0" "$(tick)"
cp "$L.keep" "$L"; printf 'network=3\nssid=c\nsecurity=psk2\npassphrase=password3\nbands=6g\nvlan=3\n' >> "$L"
check "check: a skipped network: the others' schedule still reloads" "0 1" "$(tick)"
sed '/^schedule=/d' "$L.keep" > "$L"
check "check: schedule removed while one is applied: one reload" "0 1" "$(tick)"
: > "$T/run/gt-be98-wifi/gen/sched"
check "check: no schedule, none applied: no reload, no generator run" "0 0" "$(GT_BE98_WIFI_GEN=/nonexistent tick)"
printf 'radio=2g\nschedule=daily@07:00-23:00\n' > "$L"; cat "$L.keep" >> "$L"
echo '1 23:30' > "$T/date"
check "check: a radio schedule off: one reload" "0 1" "$(tick)"
check "check: the generator's state for it" "net 2 off
radio 2g off" "$($SH "$G" -n "$L" -Q -T '1 23:30')"
# ---- until=: a network that ends by itself, without any schedule= in the list ----
{ sed '/^schedule=/d' "$L.keep"; echo until=1767312000; } > "$L"; echo 'net 2 on' > "$T/run/gt-be98-wifi/gen/sched"
echo '4 23:59 1767311999' > "$T/date"; check "until: a second before the end: no reload" "0 0" "$(tick)"
echo '5 00:00 1767312000' > "$T/date"; check "until: the end: one reload" "0 1" "$(tick)"
echo 'net 2 off' > "$T/run/gt-be98-wifi/gen/sched"; check "until: over: none any more" "0 0" "$(tick)"
: > "$T/run/gt-be98-wifi/gen/sched"; check "until: no schedule= in the list and none running: until= alone is looked at" "0 1" "$(tick)"; echo 'net 2 off' > "$T/run/gt-be98-wifi/gen/sched"
echo '4 20:00 1767300000' > "$T/date"; check "until: off since the start, now the clock is known and it is not over: one reload" "0 1" "$(tick)"
# ---- a client Wi-Fi bound to a network (station= vlan=): judged as the service judges it ----
export GT_BE98_NETWORKS="$T/objs" GT_BE98_LOG="$T/log"
printf 'network=10 vlan=10 mode=bridge\n' > "$GT_BE98_NETWORKS"
{ cat "$L.keep"; printf 'station=5gl\nssid=up\nsecurity=sae\npassphrase=password9\nrepeater=4addr\nvlan=10\n'; } > "$L"
echo 'net 2 on' > "$T/run/gt-be98-wifi/gen/sched"
echo '1 18:00' > "$T/date"; check "station vlan=: the window ended: one reload" "0 1" "$(tick)"
echo '1 09:00' > "$T/date"; check "station vlan=: inside the window: none" "0 0" "$(tick)"
echo '1 18:00' > "$T/date"
printf '%s\n' -C 4 -U '2g=2412 5gl=5180' -L "$GT_BE98_NETWORKS" -G 2 > "$T/run/gt-be98-wifi/gen/query"
check "the service's own options are used (a value with a space is one)" "0 1" "$(tick)"
printf '%s\n' -L "$T/none" > "$T/run/gt-be98-wifi/gen/query"
: > "$T/log"; check "refused with the service's options: no reload" "0 0" "$(tick)"
tick > /dev/null
check "  said once, with the reason" "1 1" "$(grep -c 'schedules stand still' "$T/log") $(grep -c 'vlan=10 is no network' "$T/log")"
rm "$T/run/gt-be98-wifi/gen/query"; tick > /dev/null
check "  accepted again: the mark is gone" no "$([ -e "$T/run/gt-be98-wifi/sched.refused" ] && echo yes || echo no)"
check "usage: exit 2" 2 "$($SH "$S" bogus > /dev/null 2>&1; echo $?)"

if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED"; fi
exit $fail
