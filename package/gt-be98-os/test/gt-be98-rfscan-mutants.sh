#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutation check of test/gt-be98-rfscan-test.sh: each mutant (one rule of
# sbin/gt-be98-rfscan broken on a copy of the package) must turn the suite
# RED; the unmutated copy must be GREEN (the control).
#   sh test/gt-be98-rfscan-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
command -v python3 > /dev/null 2>&1 || { echo "REFUSED: the suite's JSON checks need python3 (the mutants would survive unseen)"; exit 3; }
k=0
# <label> <sed expression>: prepares one copy; all of them run side by side below, JOBS at a time (default: half the processors)
mutant() {
	k=$((k + 1)); d=$T/$(printf %02d $k); mkdir -p "$d/src/sbin" "$d/test"
	cp "$here/gt-be98-rfscan-test.sh" "$d/test/"; echo "$1" > "$d/label"
	sed "$2" "$here/../src/sbin/gt-be98-rfscan" > "$d/src/sbin/gt-be98-rfscan"
	[ -z "$2" ] || ! cmp -s "$here/../src/sbin/gt-be98-rfscan" "$d/src/sbin/gt-be98-rfscan" || echo "FAIL mutant '$1': the sed changed nothing (stale mutant)" > "$d/res"
}
mutant "control" ""
mutant "our own BSSIDs kept as neighbours" 's/{ if (!(\$1 in own)) r\[\$1\] = \$0 }/{ r[$1] = $0 }/'
mutant "every window cumulative (no delta)" 's/if (T + 0 > q\[4\] + 0) {/if (0) {/'
mutant "a reset read as a delta" 's/function dd(c, p) { if (c == "-" || p == "-" || c + 0 < p + 0) return "-"; return c - p }/function dd(c, p) { if (c == "-" || p == "-") return "-"; return c - p }/'
mutant "our own block scored on every piece" 's/if (mine \&\& f != p) continue/if (0) continue/'
mutant "our own traffic counted as interference" 's/if (mine \&\& WX\[f\] != "-" \&\& WS\[f\] != "-") b = b - WX\[f\] - WS\[f\]/if (0) b = b/'
mutant "6 GHz: every channel scanned, not the PSCs" 's/b == "6g" \&\& (\$2 - 5) % 16 != 0 \&\& \$1 != of { next }/0 { next }/'
mutant "NOP channels scanned" 's/\$5 == "unavailable" { next }/0 { next }/'
mutant "5gl: another band's channels in its list (tri-band wiphy)" 's/b == "5gl" \&\& (\$1 < 5150 || \$1 > 5350) \&\& !(w5 + 0 .*) { next }/0 { next }/'
mutant "6g: a 2.4 GHz channel 5 taken for a PSC" 's/b == "6g" \&\& \$1 < 5925 { next }/0 { next }/'
mutant "2g: 5/6 GHz channels in its list" 's/b == "2g" \&\& \$1 >= 3000 { next }/0 { next }/'
mutant "no neighbour ageing" 's/now - \$7 <= ttl/1/'
mutant "the traffic gate off" 's/if \[ "\$kbps" -gt "\$BG_MAX_KBPS" \] \&\& \[ "\$sk" -lt "\$BG_MAX_SKIP" \]; then/if false; then/'
mutant "the gate never gives up (no forced step)" 's/\[ "\$sk" -lt "\$BG_MAX_SKIP" \]/true/'
mutant "the lock ignored" 's/lock_band "\$b" || { meta_set "\$b" scan_state busy; render "\$b" "\$d"; exit 0; }/lock_band "$b" || :/'
mutant "the margin ignored (any better block is a move)" 's/if (bs >= cs || gain \* 100 < margin || cs - bs < 0.05) {/if (bs >= cs) {/'
mutant "VHT 80 read as 40" 's/} else { w = 80; c = cf(vs1) }/} else { w = 40; c = cf(vs1) }/'
mutant "EHT width ignored" 's/if (ew > 0) { w = ew;/if (0) { w = ew;/'
mutant "a radar block not flagged" 's/if (RAD\[g\]) { rd++;/if (0) { rd++;/'
mutant "the noise term dropped" 's/: -95) + 100) \/ 30)$/: -95) + 100) \/ 30) * 0/'
mutant "a channel absent from one dump loses its record" 's/for (g in pc) if (!(g in seen) \&\& !(g in nd)) print pc\[g\] > out/;/'
mutant "re-ACS: a block that needs a CAC is a move target" 's/if (!KNA\[k\] \&\& allowed(k)/if (allowed(k)/'
mutant "re-ACS: a fixed channel is moved too" 's/if \[ "\$(conf_get "\$conf" channel)" != acs_survey \]; then/if false; then/'
mutant "re-ACS: the dwell ignored" 's/if \[ \$((t - since)) -lt "\$dwell" \]; then/if false; then/'
mutant "re-ACS: one congested window moves" 's/if \[ "\$hot" -lt "\$REACS_HOT" \]; then/if false; then/'
mutant "re-ACS: our own traffic counted as others" 's/clamp((WB\[of\] - WX\[of\] - WS\[of\]) \/ WT\[of\])/clamp(WB[of] \/ WT[of])/'
mutant "re-ACS: hostapd state not checked" 's/if \[ "\$st" != ENABLED \]; then/if false; then/'
mutant "re-ACS: the chanlist ignored" 's/if (!inlist(chn(f), chl)) return 0/;/'
mutant "re-ACS: a refused switch retried at once" 's/# a refused switch backs off a whole dwell too (no retry storm)/if [ "$r" != OK ]; then return 0; fi/'
mutant "chan_switch without sec_channel_offset" 's/return (int((ch - base) \/ 4) % 2 == 0) ? " sec_channel_offset=1" : " sec_channel_offset=-1"/return ""/'
mutant "re-ACS: an accepted switch counted as a move" 's/if \[ "\$op" = "\$want" \]; then/if true; then/'
mutant "re-ACS: no back-off after a switch that was not made" 's/dwell=\$((REACS_DWELL \* (fl + 1)))/dwell=$REACS_DWELL/'
mutant "re-ACS: reacs=0 ignored" 's/if \[ "\$(conf_get "\$conf" .#reacs.)" = 0 \]; then/if false; then/'
mutant "re-ACS: traffic never holds a move" 's/if \[ "\$kb" -gt "\$BG_MAX_KBPS" \] \&\& \[ "\$hold" -lt "\$REACS_HOLD" \]; then/if false; then/'
mutant "re-ACS: traffic holds a move for ever" 's/\[ "\$hold" -lt "\$REACS_HOLD" \]/true/'
mutant "re-ACS: a block that failed is tried again and again" 's/if (tried(k)) nt++/if (0) nt++/'
mutant "re-ACS: a block that failed is left out for ever" 's/r\[1\] == KP\[k\] "\/" KW\[k\] \&\& r\[2\] + 0 > now) return 1/r[1] == KP[k] "\/" KW[k]) return 1/'
mutant "re-ACS: a refused block is not remembered" 's/^\t\tbad_add "\$b" \$(args_op "\$args") "\$t"$/\t\t:/'
mutant "re-ACS: the back-off outlives the channel" 's/^\t\tfl=0; meta_set "\$b" reacs_fails 0$/\t\t:/'
[ -n "${JOBS:-}" ] || JOBS=$(($(nproc 2>/dev/null || echo 2) / 2)); [ "$JOBS" -ge 1 ] || JOBS=1
# shellcheck disable=SC2016 # expanded by the inner sh
for d in "$T"/[0-9]*; do [ -f "$d/res" ] || echo "$d"; done | xargs -P "$JOBS" -n 1 sh -c 'd=$1; l=$(cat "$d/label"); [ "$l" = control ] || export STOP=1
timeout 300 sh "$d/test/gt-be98-rfscan-test.sh" > "$d/out" 2>&1; r=$?; f=$(grep -m1 "^FAIL" "$d/out" | cut -c6-60)
if [ "$l" = control ]; then [ $r = 0 ] && echo "ok   control: green" || echo "FAIL control: red ($f)"
elif [ $r != 0 ] && [ -n "$f" ]; then echo "ok   mutant killed: $l ($f)"; else echo "FAIL mutant SURVIVED: $l (rc $r)"; fi > "$d/res"' sh
cat "$T"/*/res
f=$(cat "$T"/*/res | grep -c '^FAIL'); echo "$(cat "$T"/*/res | grep -c '^ok') of $k ok, $f failed"
[ "$f" = 0 ]
