#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutation check of test/gt-be98-rfscan-punct-test.sh: each mutant (one rule of the puncturing in sbin/gt-be98-rfscan
# broken on a copy) must turn the suite RED; the unmutated copy must be GREEN. The mutants run side by side, JOBS at a
# time (default: half the processors).
#   [JOBS=N] sh test/gt-be98-rfscan-punct-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
command -v python3 > /dev/null 2>&1 || { echo "REFUSED: the suite's JSON checks need python3"; exit 3; }
k=0
mutant() {	# <label> <sed expression>
	k=$((k + 1)); d=$T/$(printf %02d $k); mkdir -p "$d/src/sbin" "$d/test"
	cp "$here/gt-be98-rfscan-punct-test.sh" "$d/test/"; echo "$1" > "$d/label"
	sed "$2" "$here/../src/sbin/gt-be98-rfscan" > "$d/src/sbin/gt-be98-rfscan"
	[ -z "$2" ] || ! cmp -s "$here/../src/sbin/gt-be98-rfscan" "$d/src/sbin/gt-be98-rfscan" || echo "FAIL mutant '$1': the sed changed nothing (stale mutant)" > "$d/res"
}
mutant "control" ""
mutant "on without the switch" 's/(pu == "auto") ? 1 : 0/1/'
mutant "a quiet network is enough" 's/if \[ "\$busy" -ge \$((PUNCT_BUSY_PCT \* 10)) \]; then/if true; then/'
mutant "above the limit, not at it" 's/if \[ "\$busy" -ge \$((PUNCT_BUSY_PCT/if [ "$busy" -gt $((PUNCT_BUSY_PCT/'
mutant "one busy window is enough" 's/if \[ "\$n" -lt "\$PUNCT_HOT" \]; then/if [ "$n" -lt 1 ]; then/'
mutant "the same window counted at every tick" 's/^\t\tif \[ "\$win" != "\${M_punct_seen:-}" \]; then/\t\tif true; then/'
mutant "a free window does not end the count of busy ones" 's/n=\$((n + 1)); else n=0; fi$/n=$((n + 1)); fi/'
mutant "the windows of two pieces counted together" 's/\[ "\${M_punct_to:-}" = "\$to" \] ||/true ||/'
mutant "no waiting between changes" 's/if \[ \$((t - since)) -lt "\$PUNCT_DWELL" \]; then/if false; then/'
mutant "the waiting is not restarted by another channel" 's/^\tif \[ "\${M_punct_op:-}" != "\$op \$cur" \]; then/\tif [ -z "${M_punct_op:-}" ]; then/'
mutant "a weak network counts" 's/if (sg(i) < pdbm) continue/if (0) continue/'
mutant "the limit itself does not count" 's/if (sg(i) < pdbm) continue/if (sg(i) <= pdbm) continue/'
mutant "the primary 20 MHz left out" 's/if (pb >= sb \&\& pb < sb + n) return 0/if (0) return 0/'
mutant "the primary 80 of 320 left out" 's/if (ow == 320 \&\& int(sb \/ 4) == int(pb \/ 4)) return 0/if (0) return 0/'
mutant "the primary 80 of 160 kept too" 's/if (ow == 320 \&\& int(sb \/ 4) == int(pb \/ 4)) return 0/if (int(sb \/ 4) == int(pb \/ 4)) return 0/'
mutant "20 MHz left out of 320" 's/if (ow == 320 \&\& n == 1) {/if (0) {/'
mutant "40 MHz left out of 80" 's/if (n == 2 \&\& (ow == 80 || sb % 2)) return 0/if (n == 2 \&\& sb % 2) return 0/'
mutant "a wide network makes a hole" 's/if (NW\[i\] != 20 \&\& NW\[i\] != 40) return 0/;/'
# (no mutant for the edges of our channel in hole(): every 20 and 40 MHz channel lies on the grid, and holebusy() reads our own pieces only)
mutant "the first of two, not the busier" 's/if (p > bp) { bp = p;/if (bp < 0) { bp = p;/'
mutant "a radar channel in the block" 's/if (RAD\[f\]) why = "a radar channel in our block"/if (0) why = ""/'
mutant "a 40 MHz channel" 's/else if (band == "2g" || ow < 80) why/else if (band == "2g") why/'
mutant "a radio without Wi-Fi 7" 's/else if (modes !~ \/ eht\/) why/else if (0) why/'
mutant "all airtime counted, not that of other networks" 's/|| WT\[f\] <= 0 || WO\[f\] == "-") continue/|| WT[f] <= 0) continue; if (WO[f] == "-") WO[f] = WB[f]/'
mutant "never taken back when free" 's/if \[ "\$busy" -lt \$((PUNCT_FREE_PCT \* 10)) \]; then/if false; then/'
mutant "taken back below the first limit" 's/if \[ "\$busy" -lt \$((PUNCT_FREE_PCT \* 10)) \]; then/if [ "$busy" -lt $((PUNCT_BUSY_PCT * 10)) ]; then/'
mutant "never taken back when nobody is heard" 's/if \[ "\$Q_heard" != 1 \]; then n=\$PUNCT_HOT/if false; then :/'
mutant "a network inside the hole still counts in the score" 's/if (mine \&\& op_ \&\& inhole(i, op_)) continue/;/'
mutant "hostapd not asked for its state" 's/!= "ENABLED\/\${op%% \*}" \]; then/!= "$(echo "$st" | sed -n "s\/^state=\/\/p" | head -n1)\/${op%% *}" ]; then/'
mutant "hostapd not asked for its channel" 's/!= "ENABLED\/\${op%% \*}" \]; then/!= "ENABLED\/$(echo "$st" | sed -n "s\/^freq=\/\/p" | head -n1)" ]; then/'
mutant "a move under way ignored" 's/\[ -z "\${M_reacs_want:-}" \] ||/true ||/'
mutant "asked is done" 's/if \[ "\$want" = "\$op \$cur" \]; then/if true; then/'
mutant "a change that did not come is asked for again" 's/^\t\t\tmeta_set punct_bad "\$want@.*/\t\t\t:/'
mutant "a refused change is asked for again" 's/; meta_set punct_bad "\$op \$to@\$((t + REACS_BAD))"$//'
mutant "a network that left is believed for ever" 's/page == "policy" \&\& now - \$7 > ttl { next }/0 { next }/'
mutant "a step where no hole is possible" 's/\[ -z "\$Q_why\${M_punct_want:-}/[ -z "${M_punct_want:-}/'
mutant "a step while the change is under way" 's/\[ -z "\$Q_why\${M_punct_want:-}\${M_reacs_want:-}" \]/[ -z "$Q_why" ]/'
mutant "the step gate off" 's/if traffic \&\& \[ "\$sk" -lt "\$BG_MAX_SKIP" \]; then/if false; then/'
mutant "the step gate never gives up" 's/\[ "\$sk" -lt "\$BG_MAX_SKIP" \]/true/'
mutant "steps on the primary" 's/k == "own" \&\& (\$1 < lo || \$1 > hi || \$1 == of) { next }/k == "own" \&\& ($1 < lo || $1 > hi) { next }/'
mutant "steps outside our channel" 's/k == "own" \&\& (\$1 < lo || \$1 > hi || \$1 == of) { next }/k == "own" \&\& $1 == of { next }/'
mutant "the short dwell of re-ACS" 's/own "\$PUNCT_TU"/own "$STEP_TU"/'
mutant "never asked again" 's/\&\& \[ "\${r##\*@}" -gt "\$t" \]; then/; then/'
mutant "the bitmap in hex (hostapd reads a number)" 's/punct_bitmap="\$to" 2>&1/punct_bitmap="$(printf 0x%x "$to")" 2>\&1/'
[ -n "${JOBS:-}" ] || JOBS=$(($(nproc 2>/dev/null || echo 2) / 2)); [ "$JOBS" -ge 1 ] || JOBS=1
# shellcheck disable=SC2016 # expanded by the inner sh
for d in "$T"/[0-9]*; do [ -f "$d/res" ] || echo "$d"; done | xargs -P "$JOBS" -n 1 sh -c 'd=$1; l=$(cat "$d/label"); [ "$l" = control ] || export STOP=1
timeout 300 sh "$d/test/gt-be98-rfscan-punct-test.sh" > "$d/out" 2>&1; r=$?; f=$(grep -m1 "^FAIL" "$d/out" | cut -c6-60)
if [ "$l" = control ]; then [ $r = 0 ] && echo "ok   control: green" || echo "FAIL control: red ($f)"
elif [ $r != 0 ] && [ -n "$f" ]; then echo "ok   mutant killed: $l ($f)"; else echo "FAIL mutant SURVIVED: $l (rc $r)"; fi > "$d/res"' sh
cat "$T"/*/res
f=$(cat "$T"/*/res | grep -c '^FAIL'); echo "$(cat "$T"/*/res | grep -c '^ok') of $k ok, $f failed"
[ "$f" = 0 ]
