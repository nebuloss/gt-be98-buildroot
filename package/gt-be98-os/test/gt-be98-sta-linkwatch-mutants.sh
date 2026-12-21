#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the station link watchdog (sbin/gt-be98-wifi-sta linkwatch, 2026-12-11: a scan the driver
# ended as aborted left the leaf's wpa_supplicant with no next scan, 16 min off the bridge). Each mutant
# bends one rule; test/gt-be98-wifi-sta-test.sh (run against the mutant) must FAIL. No device, no root.
#   sh test/gt-be98-sta-linkwatch-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
src=$here/..
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
killed=0 survived=0
mutant() {	# name sed-expression (the station helper)
	rm -rf "$T/p"; mkdir -p "$T/p/src/sbin" "$T/p/test"
	cp -R "$src/src/." "$T/p/src/"; cp "$here/gt-be98-wifi-sta-test.sh" "$T/p/test/"
	sed "$2" "$src/src/sbin/gt-be98-wifi-sta" > "$T/p/src/sbin/gt-be98-wifi-sta"
	if cmp -s "$src/src/sbin/gt-be98-wifi-sta" "$T/p/src/sbin/gt-be98-wifi-sta"; then
		echo "BAD  $1: the expression changed nothing"; survived=$((survived + 1)); return
	fi
	if sh "$T/p/test/gt-be98-wifi-sta-test.sh" > "$T/log" 2>&1; then
		echo "SURVIVED $1"; survived=$((survived + 1))
	else
		echo "killed   $1 ($(grep -c '^FAIL' "$T/log") FAIL)"; killed=$((killed + 1))
	fi
}
mutant "idle threshold off by one" 's/\[ $((t - since)) -ge "$STA_LINK_IDLE" \] || return 0/[ $((t - since)) -gt "$STA_LINK_IDLE" ] || return 0/'
mutant "no step 1 reassociate" 's/^		wcli "$d" reassociate > \/dev\/null$/		:/'
mutant "no step 1 enable_network" 's/^		wcli "$d" enable_network all > \/dev\/null$/		:/'
mutant "step 2 does not restart the supplicant" 's/^	stop_pid "$S\/$d.wpa.pid"\n\tup "$d"//; s/^	up "$d" "$c" "$sum" > \/dev\/null 2>&1$/	:/'
mutant "step 3 never rate-limited" 's/		if \[ $((t - svc)) -ge "$gap" \]; then/		if true; then/'
mutant "the service gap never doubles" 's/lw_put "$d" "$t" 0 "$t" $((gap \* 2 > STA_LINK_SVC_MAX ? STA_LINK_SVC_MAX : gap \* 2))/lw_put "$d" "$t" 0 "$t" "$gap"/'
mutant "no cap on the gap" 's/lw_put "$d" "$t" 0 "$t" $((gap \* 2 > STA_LINK_SVC_MAX ? STA_LINK_SVC_MAX : gap \* 2))/lw_put "$d" "$t" 0 "$t" $((gap * 2))/'
mutant "an active state counts as idle" 's/^	\*)	# AUTHENTICATING, ASSOCIATING, the handshakes: it is working on it$/	XX)/'
mutant "association does not reset" 's/^		rm -f "$S\/$d.lw"$/		:/'
mutant "escalations not logged" 's/log "$d: linkwatch: not associated for $((t - since))s (wpa_state ${st:-none})${sig:+, firmware/echo "$d: linkwatch: not associated for $((t - since))s (wpa_state ${st:-none})${sig:+, firmware/'
mutant "STA_LINKWATCH=0 ignored" 's/^	\[ "$STA_LINKWATCH" = 1 \] || return 0$/	:/'
mutant "the monitor does not run it" 's/^			linkwatch "$d" "$c" "$s"$/			:/'
mutant "a stale state file survives a monitor restart" 's/^	rm -f "$S"\/\*.lw 2>\/dev\/null$/	:/'
# [LW-RATE] (leaf 12-21: the D4 stall restarted gt-be98-wifi every ~65 s)
mutant "LW-RATE: the -16 count reads the whole log (failures before the restart count)" 's/^	o=$(num "$(cat "$S\/$d.lwlog" 2>\/dev\/null)" 0)$/	o=0/'
mutant "LW-RATE: the monitor marks no log size" 's/^		wc -c < "$f" > "$S\/$d.lwlog"$/		:/'
mutant "LW-RATE: a step 3 keeps no limit for its restart" 's/^			! board_rtbe86u || printf .svc %s\\ngap %s\\n. "$t" "$(lw_get "$d" gap)" > "$S\/$d.lwsvc"$/			:/'
mutant "LW-RATE: the monitor does not carry the limit" 's/^		lw_put "$d" "" 0 "$(sed -n .s\/^svc \/\/p. "$f")" "$(sed -n .s\/^gap \/\/p. "$f")"$/		:/'
mutant "LW-RATE: the carry keeps the idle period" 's/^		lw_put "$d" "" 0 "$(sed/		lw_put "$d" 1 2 "$(sed/'
mutant "LW-RATE: the GT-BE98 carries too (no board gate)" 's/^	local f d\n//; /^lw_monitor_start() {$/,/^}$/ s/^	board_rtbe86u || return 0$/	:/'
mutant "LW-RATE: association keeps the carried limit" 's/^		rm -f "$S\/$d.lwsvc"$/		:/'
echo "linkwatch mutants: $killed killed, $survived survived"
[ $survived = 0 ]
