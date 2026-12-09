#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the REGULATORY rules of sbin/gt-be98-wifi-gen (q505: a channel
# and width the country or the radio does not allow): each mutant removes or
# bends one rule; test/gt-be98-wifi-gen-test.sh must go RED on every one (a
# surviving mutant is a rule no test holds). No device, no root.
#   sh test/gt-be98-wifi-gen-reg-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="$here/../src/sbin/gt-be98-macalloc"
src=$here/..
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
killed=0 survived=0
mutant() {	# name sed-expression: the expression must change the generator
	rm -rf "$T/p"; mkdir -p "$T/p/src/sbin" "$T/p/test"
	cp -R "$src/src/." "$T/p/src/"; cp "$here/gt-be98-wifi-gen-test.sh" "$T/p/test/"
	sed "$2" "$src/src/sbin/gt-be98-wifi-gen" > "$T/p/src/sbin/gt-be98-wifi-gen"
	if cmp -s "$src/src/sbin/gt-be98-wifi-gen" "$T/p/src/sbin/gt-be98-wifi-gen"; then
		echo "BAD  $1: the expression changed nothing"; survived=$((survived + 1)); return
	fi
	if sh "$T/p/test/gt-be98-wifi-gen-test.sh" > "$T/log" 2>&1; then
		echo "SURVIVED $1"; survived=$((survived + 1))
	else
		echo "killed   $1 ($(grep -c '^FAIL' "$T/log") FAIL)"; killed=$((killed + 1))
	fi
}
mutant "q505 back: ETSI 5gh up to 144" 's/: (c >= 100 \&\& c <= 140)$/: (c >= 100 \&\& c <= 144)/'
mutant "ETSI 5gh 149-165 allowed" 's/: (c >= 100 \&\& c <= 140)$/: ((c >= 100 \&\& c <= 140) || (c >= 149 \&\& c <= 165))/'
mutant "JP without 144" 's/country == "JP" ? (c >= 100 \&\& c <= 144)/country == "JP" ? (c >= 100 \&\& c <= 140)/'
mutant "US without 149-165" 's/country == "US" ? ((c >= 100 \&\& c <= 144) || (c >= 149 \&\& c <= 165))/country == "US" ? (c >= 100 \&\& c <= 144)/'
mutant "US 5gh up to 177" 's/(c >= 149 \&\& c <= 165)) : country == "JP"/(c >= 149 \&\& c <= 177)) : country == "JP"/'
mutant "2g US up to 13" 's/c <= (country == "US" ? 11 : 13)/c <= 13/'
mutant "6g past the country band" 's/^	return c >= 1 \&\& c <= T6$/	return c >= 1 \&\& c <= 233/'
mutant "the radio list (-A) ignored" 's/^function regok(b, c) { return regcountry(b, c) \&\& .*/function regok(b, c) { return regcountry(b, c) }/'
mutant "no block check (the channel only)" 's/	for (i = 1; i <= n; i++) if (!regok(b, t\[i\])) return t\[i\]/	for (i = 1; i <= 1; i++) if (!regok(b, t[i])) return t[i]/'
mutant "6g block half-width off by one block" 's/lo = c - (w \/ 10 - 2); hi = c + (w \/ 10 - 2)/lo = c - (w \/ 10 - 6); hi = c + (w \/ 10 - 6)/'
mutant "40 MHz pair the wrong way" 's/	else if (w == 40) { if (ht40(b, ch) == "") return ""; lo = (ht40(b, ch) == "+") ? ch : ch - 4; hi = lo + 4 }/	else if (w == 40) { if (ht40(b, ch) == "") return ""; lo = ch; hi = lo + 4 }/'
mutant "save path: a bad width only warned" 's/				} else err(m ": the widest width on channel " rch\[b\] " is " w " MHz")/				} else warn(m)/'
mutant "save path: a bad channel only warned" 's/			} else err(rt ": channel " rch\[b\] " is not allowed: " regwhy(b, rch\[b\]))/			} else warn(rt)/'
mutant "service (-S): a bad width refused" 's/				else if (skipbad || racs\[b\]) {/				else if (racs[b]) {/'
mutant "service (-S): a bad channel refused" 's/			else if (skipbad) {$/			else if (0) {/'
mutant "service (-S): the bad channel kept" 's/^				rch\[b\] = dc$/				rch[b] = rch[b]/'
mutant "a disabled radio refused" 's/			if (renab\[b\] == "0") warn(rt ": channel "/			if (0) warn(rt ": channel "/; s/				if (renab\[b\] == "0") warn(m "; the widest width/				if (0) warn(m "; the widest width/'
mutant "the station uplink width ignores the country" 's/		while (w > 20 \&\& (!widthok(b, ch, w) || regmiss(b, ch, w) != "")) w = narrower(w)/		while (w > 20 \&\& !widthok(b, ch, w)) w = narrower(w)/'
mutant "the wiphy never read by default" 's/^if \[ "\$LIVESET" = 0 \]; then LIVE=\$(live_chans); elif/if [ "$LIVESET" = 0 ]; then LIVE=; elif/'
mutant "the wiphy list keeps disabled channels" 's/			\/ MHz \\\[\[0-9\]+\\\]\/ \&\& !\/disabled\/ {/			\/ MHz \\[[0-9]+\\]\/ {/'
mutant "the wiphy list not split by band" 's/^				else if (b == "5gh") ok = f >= 5490 \&\& f <= 5895$/				else if (b == "5gh") ok = 1/'
mutant "-A - not understood" 's/elif \[ "\$LIVE" = - \]; then LIVE=.*; fi$/fi/'
echo "gt-be98-wifi-gen REGULATORY mutants: $killed killed, $survived survived"
[ $survived = 0 ]
