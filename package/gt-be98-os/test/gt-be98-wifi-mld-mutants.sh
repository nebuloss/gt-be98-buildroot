#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the AP MLD rules of init.d/gt-be98-wifi (MLD-RADIO-RESTART, the
# MAP-first order, the netdev ADD key on a shared wiphy, mld0 with its radio
# mask, the monitor's radios): each mutant removes one rule and
# test/gt-be98-wifi-service-test.sh must go RED. No device, no root.
#   sh test/gt-be98-wifi-mld-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
svc=$here/../src/init.d/gt-be98-wifi
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
killed=0 survived=0
mutant() {	# name sed-expression
	sed "$2" "$svc" > "$T/svc"
	if cmp -s "$svc" "$T/svc"; then echo "BAD  $1: the expression changed nothing"; survived=$((survived + 1)); return; fi
	if SVC="$T/svc" sh "$here/gt-be98-wifi-service-test.sh" > "$T/log" 2>&1; then
		echo "SURVIVED $1"; survived=$((survived + 1))
	else
		echo "killed   $1 ($(grep -c '^FAIL' "$T/log") FAIL)"; killed=$((killed + 1))
	fi
}
mutant "a link radio restarted alone" 's/	if mld_radio "$d" \&\& \[ "${MLD_FULL_DONE:-0}" != 1 \] \&\& \[ -f "$STATE\/mld" \]; then/	if false; then/'
mutant "no full restart on an MLD change" 's/			hap_daemon_stop\n			MLD_FULL_DONE=1//; /the AP MLD or one of its link radios changed: full hostapd restart/{n;s/.*hap_daemon_stop.*/			:/}'
mutant "the plan order (no MAP first)" 's/	for d in $(mld_order "$want"); do$/	for d in $want; do/'
mutant "the phy as the ADD key on a shared wiphy" 's/	if \[ "$n" -gt 1 \]; then echo "$d"; else echo "$phy"; fi/	echo "$phy"/'
mutant "mld0 without its radio mask" 's/	iw phy "$phy" interface add "$ifn" type __ap addr "$a" radios "$mask"/	iw phy "$phy" interface add "$ifn" type __ap addr "$a"/'
mutant "no wait for the old hostapd" 's|--retry "TERM/${HOSTAPD_STOP_WAIT:-30}/KILL/5"|--retry TERM/5/KILL/2|'
mutant "a monitor without radios" 's/		if \[ -n "$r" \]; then iw phy "$phy" interface add "$m" type monitor radios/		if false; then iw phy "$phy" interface add "$m" type monitor radios/'
mutant "mld0 kept when the MLD goes away" 's/	if \[ -e "$SYSNET\/$ifn" \]; then iw dev "$ifn" del 2>\/dev\/null || ewarn "MLD: $ifn not deleted"; fi/	:/'
mutant "no member netdev up (MLO-PROD2 20)" 's/^	members_up$/	:/'
mutant "a member up only when configured" 's/	for d in bcawl2 bcawl1; do$/	for d in; do/'
mutant "2.4 GHz a member again (bcawl3 set up, MLO-TWO-MEMBERS)" 's/	for d in bcawl2 bcawl1; do$/	for d in bcawl2 bcawl1 bcawl3; do/'
# several AP MLDs (mld0 mld1 ...): every one made up front, removed, noticed missing, accepted in a config
mutant "only the first planned MLD (mld_want reads one line)" "s/^mld_want() { awk '\$1 == \"mld\" { print \$2, \$3, \$4, \$5, \$6 }'/mld_want() { awk '\$1 == \"mld\" { print \$2, \$3, \$4, \$5, \$6; exit }'/"
mutant "mld_down removes mld0 only" 's/^		case "$ifn" in mld\[0-9\]) ;; \*) continue ;; esac$/		case "$ifn" in mld0) ;; *) continue ;; esac/'
mutant "a lost mld1 not noticed (mld0 only)" 's/	mld_want | { while read -r ifn rest; do \[ -e "$SYSNET\/$ifn" \] || exit 0; done; exit 1; }/	mld_want | { while read -r ifn rest; do [ -e "$SYSNET\/mld0" ] || exit 0; done; exit 1; }/'
mutant "a config with bss=mld1 refused (mld0 only)" 's/		bss:mld\[0-9\]) ;;/		bss:mld0) ;;/'
mutant "the MLD record keeps the last MLD only" 's/^		made="$made$ifn $a $d6 $d5 $nid$/		made="$ifn $a $d6 $d5 $nid/'
# MLO-STALE-MLD-DELETE-TRAP: the last MLD of a load gone -> the module reloaded, once; the address record
mutant "no module reload when the last MLD goes (reload)" 's/^	if mld_stale; then$/	if false; then/'
mutant "the module kept loaded at start (stale MLD)" 's/^	if wifi_loaded \&\& mld_stale; then$/	if false; then/'
mutant "a module reload on every MLO reload" 's/^	\[ -z "\$(mld_want)" \]$/	:/'
mutant "the record never cleared at a fresh load (every reload restarts)" 's/^		rm -f "\$STATE\/mld.load"$/		:/'
mutant "the MLD address never recorded" 's/^		grep -qx "\$a" "\$STATE\/mld.load" 2>\/dev\/null || echo "\$a" >> "\$STATE\/mld.load"$/		:/'
mutant "the recorded addresses not passed to the generator (-Z)" 's/ \${mz:+-Z "\$mz"} ||/ ||/'
mutant "the reload path keeps the module (stop without unload)" 's/^		WIFI_UNLOAD_ON_STOP=yes stop$/		stop/'
# RESTORE-LAST-GOOD (RC17): the previous settings put back once, not retried, said; never across an MLD change
mutant "RLG: no restore (the bounded retries only)" 's/		if prev_restore "$d" "$st" "$why"; then rm -f "$STATE\/failed\/$d"; return 1; fi/		:/'
mutant "RLG: restore of the very settings that failed" 's/	\[ "$(unit_line "$g\/unit" radio)" != "$(unit_line "$w" radio)" \] || return 1/	:/'
mutant "RLG: no bridge guard" 's/for o in $(sed -n .s\/^bridge=\/\/p. "$c"); do in_list " ${brs:-} " "$o" || return 1; done/:/'
mutant "RLG: a restore may bring an MLD back" 's/		\[ ! -f "$g\/mld" \] || return 1/		:/'
mutant "RLG: the failed settings retried (not kept on the previous ones)" 's/		if \[ "$(prev_get "$d" saved_key)" = "$(unit_line "$w" radio)" \] \&\& \[ -f "$a" \]; then/		if false; then/'
mutant "RLG: no good settings ever kept" 's/	\[ -d "$STATE\/cand\/$1" \] || return 0/	return 0/'
mutant "RLG: settings kept as good without being seen ENABLED" 's/\[ "$(bss_state "$(unit_first "$a" "$d")")" = ENABLED \]; then good_promote "$d"; fi/true; then good_promote "$d"; fi/'
mutant "RLG: a revert restarts the radio" 's/		case "$(unit_line "$a" conf)" in "$STATE\/good\/$d\/"\*) sed -i .*/		:/'
mutant "RLG: an MLD link restored alone (no full restart)" 's/	if \[ "$PREV_LINK" = 1 \]; then MLD_RESTORE=1; return 0; fi/	:/'
mutant "RLG: the unchanged MLD link also put on its previous settings" 's/			   { \[ -f "$STATE\/previous\/$d" \] || \[ "$(unit_line "$STATE\/good\/$d\/unit" radio)" != "$(unit_line "$STATE\/want\/$d" radio)" \]; }; then/			   true; then/'
mutant "RLG: a reload does not end with the line" '/^	leds_apply	# led= of the list may have changed$/{n;s/^	prev_report$/	:/}'
mutant "RLG: the record kept when the radio leaves the plan" '/previous-settings records of radios no longer planned/,/^	done$/s/in_list " $1 " "${f##\*\/}" || rm -f "$f"/:/'
mutant "RLG: stop keeps the records" 's/ "$STATE\/failed" "$STATE\/previous" "$STATE\/cand"$/ "$STATE\/failed" "$STATE\/cand"/'
mutant "RLG: previous settings that stopped kept as good" 's/			rm -f "$STATE\/applied\/$d"; rm -rf "$STATE\/good\/$d"$/			rm -f "$STATE\/applied\/$d"/'
mutant "RLG: no status line" '/^	for p in "$STATE"\/previous\/\*; do$/,/^	done$/s/^		rc=1$/		:/'
# RC17 b: return codes, the one automatic retry, the lab fault hook
mutant "RLG: a standing restore makes every reload fail" '/a standing condition, not a failure of this apply/{n;n;s/				return 0/				return 1/}'
mutant "RLG: the line always an error" 's/		if in_list " ${PREV_NEW:-} " "$d"; then/		if true; then/'
mutant "RLG: no automatic retry" 's/				if \[ "$(prev_get "$d" retry)" = pending \] \&\& \[ -n "$p" \] \&\& \[ "$(now_s)" -ge "$p" \]; then/				if false; then/'
mutant "RLG: the retry not marked running (it repeats)" 's/^					prev_set "$d" retry running$/					:/'
mutant "RLG: a failed retry scheduled again" 's/		rs=failed; ra=.*; note="the automatic retry failed too/		rs=pending; note="the automatic retry failed too/'
mutant "RLG: an MLD link retried too" 's/		rs=skipped; ra=.*; note="an AP MLD link radio: no automatic retry/		rs=pending; note="an AP MLD link radio: no automatic retry/'
mutant "RLG: a retry that worked keeps the record" '/the automatic retry of its saved settings worked (ENABLED)"$/{n;n;s/			rm -f "$STATE\/previous\/$d"/			:/}'
mutant "HOOK: honoured on a release image" 's/	if grep -q .release-mode yes. "${GT_BE98_RELEASE_FILE:-\/etc\/gt-be98-release}" 2>\/dev\/null; then/	if false; then/'
mutant "HOOK: any radio" 's/		\[ "$x" = "$d" \] || continue/		:/'
mutant "HOOK: also on the previous settings" 's/	\[ -n "${2:-}" \] || fault_inject "$c" "$d"/	fault_inject "$c" "$d"/'
echo "gt-be98-wifi MLD mutants: $killed killed, $survived survived"
[ $survived = 0 ]
