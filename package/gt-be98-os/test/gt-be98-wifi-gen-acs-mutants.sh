#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the automatic channel rules of sbin/gt-be98-wifi-gen (acs_ch13=, acs_dfs=) and of beacon_int=, legacy_b=,
# opt_group_rekey=: each takes one rule out, and that
# part of test/gt-be98-wifi-gen-test.sh (its helpers, 6 GHz automatic, section 10b3c2) must go RED on every one. No device, no root;
# all at once, some seconds.   sh test/gt-be98-wifi-gen-acs-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="$here/../src/sbin/gt-be98-macalloc"
T=$(mktemp -d) || exit 2
trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/part"
{ sed '/^# ---- no installed script may/,$d' "$here/gt-be98-wifi-gen-test.sh"
  sed -n '/^net() {/p' "$here/gt-be98-wifi-gen-test.sh"
  echo 'refuse() { gen "$2"; r=$?; check "refused: $1" 1 "$r"; }'
  sed -n '/^# 6 GHz: the width from op_class/,/^check "channel= values refused/p' "$here/gt-be98-wifi-gen-test.sh"
  sed -n '/^# ---- 10b3c2\. what/,/^# ---- 10b3d\. 5gh/p' "$here/gt-be98-wifi-gen-test.sh"
  echo 'echo "$n checks"; exit $fail'; } > "$T/part/test.sh"
run() { mkdir -p "$T/$1/src/sbin" "$T/$1/test"; cp "$T/part/test.sh" "$T/$1/test/t.sh"; sh "$T/$1/test/t.sh" > "$T/$1/log" 2>&1; echo $? > "$T/$1/rc"; }
g=$here/../src/sbin/gt-be98-wifi-gen
mkdir -p "$T/given/src/sbin"; cp "$g" "$T/given/src/sbin/"; run given
[ "$(cat "$T/given/rc")" = 0 ] || { grep '^FAIL' "$T/given/log"; echo "RED: the generator as it is fails"; exit 1; }
k=0
mutant() {	# name sed-expression
	k=$((k + 1)); mkdir -p "$T/$k/src/sbin"; echo "$1" > "$T/$k/name"
	sed "$2" "$g" > "$T/$k/src/sbin/gt-be98-wifi-gen"
	if cmp -s "$g" "$T/$k/src/sbin/gt-be98-wifi-gen"; then echo same > "$T/$k/rc"; else run $k & fi
}
mutant "12 and 13 by default" 's/if (acs \&\& !racs13\[b\]) print/if (acs \&\& (b in racs13) \&\& !racs13[b]) print/'
mutant "acs_ch13=1 not read" 's/racs13\[cr\] = v + 0/racs13[cr] = 0/'
mutant "the list on a fixed 2.4 GHz channel" 's/if (acs \&\& !racs13\[b\]) print/if (!racs13[b]) print/'
mutant "no radar channels by default" 's/(b in racsdfs) \&\& !racsdfs\[b\])$/!racsdfs[b])/'
mutant "acs_dfs=0 on a fixed channel" 's/nodfs = (acs \&\& (b/nodfs = ((b/'
mutant "5gl stays at 160" 's/if (nodfs \&\& b == "5gl" \&\& w == 160) {/if (0) {/'
mutant "5gh without a radar-free channel" 's/^		if (nodfs \&\& b == "5gh" \&\& !nodfs5gh.*/		if (0) {/'
mutant "5gh: the country is not asked" 's/if (regok("5gh", c) \&\& regmiss("5gh", c, w) == "") return 1/return 1/'
mutant "5gh: a block that does not exist counts" 's/if (regok("5gh", c) \&\& regmiss/if (regmiss/'
mutant "5gl list one channel too long" 's/"5180-5240" : "5745-5885"/"5180-5260" : "5745-5885"/'
mutant "5gh keeps the radar channels" 's/"5180-5240" : "5745-5885"/"5180-5240" : "5500-5885"/'
mutant "beacon_int beside a multi-link network" 's/^			if (r) warn("radio " b ": beacon_int=.*/			if (0) ;/'
mutant "beacon_int 1001" 's/ v + 0 <= 1000) rbint/ v + 0 <= 1001) rbint/'
mutant "802.11b stays" 's/^			if (rnob\[b\]) {/			if (0) {/'
mutant "legacy_b=1 takes it away" 's/rnob\[cr\] = (v == "0")/rnob[cr] = 1/;s/^			if (rnob\[b\]) {/			if (b in rnob) {/'
mutant "the key interval of the links forgotten" 's/if (blof\[i\] in gtkre) print "wpa_group_rekey=" gtkre\[blof\[i\]\]/if (i in gtkre) print "wpa_group_rekey=" gtkre[i]/'
mutant "the key interval on every network" 's/if (blof\[i\] in gtkre) print "wpa_group_rekey=" gtkre\[blof\[i\]\]/print "wpa_group_rekey=" 3600/'
mutant "a key interval of 59 s" 's/ v + 0 >= 60 \&\& v + 0 <= 604800/ v + 0 >= 59 \&\& v + 0 <= 604800/'
mutant "6 GHz automatic on 59 channels: the service refuses the list" '/^		if (racs\[b\] \&\& b == "6g" \&\& T6 > 93) {$/,/^		}$/s/if (skipbad) {/if (0) {/'
mutant "6 GHz automatic on 59 channels: the check before a save accepts it" '/^		if (racs\[b\] \&\& b == "6g" \&\& T6 > 93) {$/,/^		}$/s/if (skipbad) {/if (1) {/'
mutant "6 GHz automatic on 59 channels: warned, but automatic" '/^		if (racs\[b\] \&\& b == "6g" \&\& T6 > 93) {$/,/^		}$/s/delete racs\[b\]/;/'
mutant "no feature word for group_rekey" '/^	feature group_rekey 1$/d'
mutant "no feature word" '/^	feature acs_dfs 1$/d'
wait
bad=0
for i in $(seq 1 $k); do
	case $(cat "$T/$i/rc") in
	same) echo "BAD      $(cat "$T/$i/name"): the expression changed nothing"; bad=$((bad + 1)) ;;
	0) echo "SURVIVED $(cat "$T/$i/name")"; bad=$((bad + 1)) ;;
	*) echo "killed   $(cat "$T/$i/name") ($(grep -c '^FAIL' "$T/$i/log") FAIL)" ;;
	esac
done
echo "given: $(tail -1 "$T/given/log"), $((k - bad)) of $k mutants killed"
[ $bad = 0 ]
