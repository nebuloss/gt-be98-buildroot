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
mutant "a stale state file survives a monitor restart" 's/^	lw_carry$/	:/'
# [LW-RATE] (leaf 12-21: the D4 stall restarted gt-be98-wifi every ~65 s)
mutant "LW-RATE: the -16 count reads the whole log (failures before the restart count)" 's/^	o=$(num "$(cat "$S\/$d.lwlog" 2>\/dev\/null)" 0)$/	o=0/'
mutant "LW-RATE: the monitor marks no log size" 's/^		wc -c < "$f" > "$S\/$d.lwlog"$/		:/'
mutant "LW-RATE: the GT-BE98 marks log sizes too (no board gate)" '/^lw_monitor_start() {$/,/^}$/ s/^	board_rtbe86u || return 0$/	:/'
mutant "LW-RATE: the stall shortcut ignores the hold (step 3 asked at every poll)" 's/ \&\& \[ "$(halt_ch "$d")" -le 0 \]; then$/; then/'
# the limit of step 3 across the monitor's restart (2026-12-23)
mutant "RATE: a new monitor forgets the limit (the defect)" 's/^	lw_carry$/	rm -f "$S"\/*.lw 2>\/dev\/null/'
CARRY='s/ lw_put "$d" "" 0 "$svc" "$gap"$/'
mutant "RATE: the idle period dated from the restart" "$CARRY"' lw_put "$d" "$svc" 0 "$svc" "$gap"/'
mutant "RATE: the step kept" "$CARRY"' lw_put "$d" "" 2 "$svc" "$gap"/'
mutant "RATE: the gap back to its first value" "$CARRY"' lw_put "$d" "" 0 "$svc" "$STA_LINK_SVC_MIN"/'
mutant "RATE: the gap counted from the new monitor" "$CARRY"' lw_put "$d" "" 0 "$t" "$gap"/'
mutant "RATE: a restart in the future kept" 's/^		\[ "$svc" -le "$t" \] \&\& /		/'
mutant "RATE: a restart of this second not kept" 's/^		\[ "$svc" -le "$t" \] /		[ "$svc" -lt "$t" ] /'
mutant "RATE: a gap over the maximum kept" 's/ \[ "$gap" -le "$STA_LINK_SVC_MAX" \] \&\& lw_put/ lw_put/'
mutant "RATE: the maximum gap not kept" 's/ \[ "$gap" -le "$STA_LINK_SVC_MAX" \] / [ "$gap" -lt "$STA_LINK_SVC_MAX" ] /'
mutant "RATE: any restart time taken" '/^		case "$svc" in /d'
mutant "RATE: any gap taken" '/^		case "$gap" in /d'
mutant "RATE: a gap of 0 taken" "s/^		case \"\$gap\" in ''|0\*|/		case \"\$gap\" in ''|/"
mutant "RATE: a file that is not kept stays" 's/^		rm -f "$f"$/		:/'
# step 3 held while the driver refuses a channel (2026-12-23)
HOLD='s/	if \[ $next -ge 3 \] \&\& ch=$(halt_ch "$d") \&\& \[ "$ch" -gt 0 \]; then/'
mutant "HOLD: never" "${HOLD}	if false; then/"
mutant "HOLD: always" "${HOLD}	ch=0; if [ \$next -ge 3 ]; then/"
mutant "HOLD: at 0 refused channels too" "${HOLD}	if [ \$next -ge 3 ] \&\& ch=\$(halt_ch \"\$d\") \&\& [ \"\$ch\" -ge 0 ]; then/"
mutant "HOLD: only for more than one channel" "${HOLD}	if [ \$next -ge 3 ] \&\& ch=\$(halt_ch \"\$d\") \&\& [ \"\$ch\" -gt 1 ]; then/"
mutant "HOLD: also steps 1 and 2" "${HOLD}	if ch=\$(halt_ch \"\$d\") \&\& [ \"\$ch\" -gt 0 ]; then/"
mutant "HOLD: the supplicant left alone (no step 1)" '/^		log "$d: linkwatch: .*step 3 held/{n;s/^		next=1$/		lw_put "$d" "$t" 2 "$svc" "$gap"; return 0/}'
mutant "HOLD: nothing noted (said at every poll)" '/^		log "$d: linkwatch: .*step 3 held/{n;s/^		next=1$/		return 0/}'
mutant "HOLD: counted as a restart" '/^		log "$d: linkwatch: .*step 3 held/{n;s/^		next=1$/		next=1; svc=$t/}'
mutant "HOLD: the gap doubles" '/^		log "$d: linkwatch: .*step 3 held/{n;s/^		next=1$/		next=1; gap=$((gap * 2))/}'
mutant "HOLD: not said" 's/^		log "$d: linkwatch: .*step 3 held.*$/		:/'
mutant "HOLD: after a failed read" 's/^	num "$p" 0$/	num "$p" 1/'
mutant "HOLD: without a device" 's/\*) echo 0; return ;; esac$/*) echo 1; return ;; esac/'
mutant "HOLD: the refused joins counted, not the channels" 's/ sta_halt_ch=\\(/ sta_join_refused=\\(/'
mutant "HOLD: a number with a tail taken" 's/\\{1,9\\}\\)\\( \.\*\\)\\{0,1\\}\$\//\\{1,9\\}\\).*\//'
mutant "HOLD: any line of the node" 's/s\/^RECOVERY \.\* sta_halt_ch/s\/^.* sta_halt_ch/'
mutant "HOLD: always radio 0" 's/dom$((0x${p%%:\*}))\/health/dom0\/health/'
mutant "HOLD: the domain read as decimal" 's/dom$((0x${p%%:\*}))\/health/dom${p%%:*}\/health/'
echo "linkwatch mutants: $killed killed, $survived survived"
[ $survived = 0 ]
