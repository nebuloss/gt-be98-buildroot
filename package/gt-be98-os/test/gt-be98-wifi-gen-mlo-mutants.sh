#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the MLO rules of sbin/gt-be98-wifi-gen (mld_ap=1): each mutant
# removes one rule; test/gt-be98-wifi-gen-test.sh must go RED on every one
# (a surviving mutant is a rule no test holds). No device, no root.
#   sh test/gt-be98-wifi-gen-mlo-mutants.sh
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
mutant "no MLO security rule (MLO-SEC)" 's/	if (!mldsecok(sec\[i\])) { nerrf(i, tag ": mld_ap=1 needs security=sae/	if (0) { nerrf(i, tag ": mld_ap=1 needs security=sae/'
mutant "MLO security takes psk2 (MLO-SEC)" 's/function mldsecok(s) { return issae(s) || s == "psk2sae" || s == "owe" || s == "wpa3-eap-192" }/function mldsecok(s) { return issae(s) || s == "psk2sae" || s == "owe" || s == "wpa3-eap-192" || s == "psk2" }/'
mutant "MLO security takes wpa3-eap, AKM 5 outside the firmware gate (MLO-SEC Enterprise)" 's/function mldsecok(s) { return issae(s) || s == "psk2sae" || s == "owe" || s == "wpa3-eap-192" }/function mldsecok(s) { return issae(s) || s == "psk2sae" || s == "owe" || iseap(s) }/'
mutant "EAP placeholder without its RADIUS server (MLO-SEC Enterprise)" 's/				rs\[ci\] = rs\[mldi\]; rp\[ci\]/				rp[ci]/'
mutant "no MLO-build rule" 's/	if (!mlocap) { nerrf/	if (0) { nerrf/'
mutant "no member-monitor rule (MLO build)" 's/		if (mlocap \&\& rmon\[b\] \&\& /		if (0 \&\& rmon[b] \&\& /'
mutant "no weather-block rule" 's/		if (BHI >= 120 \&\& BLO <= 128) { nerrf(i, tag ": mld_ap=1 refused with radio 5gh channel/		if (0) { nerrf(i, tag ": mld_ap=1 refused with radio 5gh channel/'
mutant "no ACS rule" 's/		if (racs\[b\]) { nerrf(i, tag ": mld_ap=1 refused with radio/		if (0) { nerrf(i, tag ": mld_ap=1 refused with radio/'
mutant "no zero-wait rule" 's/	if (rzw\["5gh"\]) { nerrf/	if (0) { nerrf/'
# several MLDs (MLDMAX): the limit, the id order, one interface/link id/plan line/address per MLD, per-radio placeholders
mutant "no MLDMAX limit" 's/	if (nml > mldmax) {/	if (0) {/'
mutant "MLDMAX raised to 4" 's/^MLDMAX=3$/MLDMAX=4/'
mutant "MLDs in list order, not network id order" 's/j > 0 \&\& net\[mldn\[j - 1\]\] + 0 > net\[i\] + 0; j--/j > 0 \&\& 0; j--/'
mutant "every MLD named mld0" 's/mlif\[ci\] = "mld" k;/mlif[ci] = "mld0";/'
mutant "one link id for every MLD" 's/newnet(mldid(k));/newnet(mldid(0));/'
mutant "a link id on a placeholder id" 's/^function mldid(k) { return k ? 100003 + k : 100001 }/function mldid(k) { return 100001 + k }/'
mutant "only the first MLD plan line" 's/	for (k = 0; k < nml; k++) if (mlkid\[k\] in onradio)/	for (k = 0; k < 1; k++) if (mlkid[k] in onradio)/'
mutant "every link with the mld_addr of mld0" 's/print "mld_addr=" bssid("6g", mi\["6g", id\]) > f/print "mld_addr=" bssid("6g", mi["6g", mlkid[0]]) > f/'
mutant "the later MLO networks kept as plain BSSes on 6g/5gh" 's/			for (k = 0; k < nml; k++) { delete hasb\[mldn\[k\], "6g"\]/			for (k = 0; k < 1; k++) { delete hasb[mldn[k], "6g"]/'
mutant "no net line for an MLO network on 5gh + 6g only" 's/			if (mlk\[i\]) mlon\[net\[mlof\[i\]\]\] = 1/			:/'
mutant "the link H2E line" 's/print "sae_pwe=" ((b == "6g" || mlk\[i\]) ? 1 : 2) > f/print "sae_pwe=" (b == "6g" ? 1 : 2) > f/'
mutant "rnr on the link" 's/if (rnr \&\& b != "6g" \&\& !bh\[i\] \&\& !mlk\[i\]) print "rnr=1" > f/if (rnr \&\& b != "6g" \&\& !bh[i]) print "rnr=1" > f/'
mutant "no mld plan line" 's/	for (k = 0; k < nml; k++) if (mlkid\[k\] in onradio)/	for (k = 0; k < nml; k++) if (0)/'
mutant "the link without mld_addr" 's/print "mld_ap=1" > f; print "mld_addr=" bssid("6g", mi\["6g", id\]) > f/print "mld_ap=1" > f/'
mutant "(b) instead of (c) (q469 r44 SS FAIL)" 's/^function mldprimary() { return "hidden" }$/function mldprimary() { return "own" }/'
mutant "no placeholder primary" 's/				if (m) continue$/				continue/'
# MLO-TWO-MEMBERS (MLO-PROD2 23): the group = 6g + 5gh; 2.4 GHz is a plain radio
mutant "2.4 GHz a member again (member loop)" 's/^	nl = 2$/	nl = 3/'
# [MLO-3LINK-2G4] mld_2g=1
mutant "3-link: the 2.4 GHz link rendered on a 2-member load (-G ignored)" 's/		if (mlomem == 3) { mlk3\[k\] = 1; ml3 = 1 }$/		if (1) { mlk3[k] = 1; ml3 = 1 }/'
mutant "3-link: no be=1 rule on radio 2g" 's/if (!(("2g") in rbe) || rbe\["2g"\] != 1) { nerrf(i, tag ": mld_2g=1 needs radio 2g be=1/if (0) { nerrf(i, tag ": mld_2g=1 needs radio 2g be=1/'
mutant "3-link: the plan's mld line without its 2.4 GHz field" 's/ (mlk3\[k\] ? " " dev\["2g"\] : "") > plan/ > plan/'
mutant "3-link: mld_2g without mld_ap accepted" 's/		else if (ml2\[i\]) nerrf(i, tag ": mld_2g=1 needs mld_ap=1/		else if (0) nerrf(i, tag ": mld_2g=1 needs mld_ap=1/'
mutant "2.4 GHz a member again (monitor refusal)" 's/(b == "6g" || b == "5gh")) err("radio " b ": monitor=1 refused/(b == "6g" || b == "5gh" || b == "2g")) err("radio " b ": monitor=1 refused/'
mutant "no member-enabled rule" 's/		if (renab\[b\] == "0") { nerrf(i, tag ": mld_ap=1 needs radio /		if (0) { nerrf(i, tag ": mld_ap=1 needs radio /'
mutant "no member-schedule rule" 's/		if (rsch\[b\] != "") { nerrf(i, tag ": mld_ap=1 refused with a schedule on radio /		if (0) { nerrf(i, tag ": mld_ap=1 refused with a schedule on radio /'
mutant "no member-station rule" 's/		if (nsta \&\& stenab \&\& (b in storder)) { nerrf/		if (0) { nerrf/'
# MLO-MAP-NO-UPR: no unsolicited probe responses / FILS discovery on the 6 GHz radio of the AP MLD; kept otherwise (both builds)
mutant "unsol probe responses under MLO (MLO-MAP-NO-UPR)" 's/			if (b == "6g" \&\& !bh\[i\] \&\& !mlor) {/			if (b == "6g" \&\& !bh[i]) {/'
mutant "the MLO-radio flag never set" 's/	for (k = 0; k < cap; k++) if (used\[b, k\] != "" \&\& mlk\[used\[b, k\]\]) mlor = 1/	mlor = 0/'
mutant "no 6 GHz discovery on the MLO build at all (the 17g rule: 6 GHz-only networks undiscoverable)" 's/			if (b == "6g" \&\& !bh\[i\] \&\& !mlor) {/			if (b == "6g" \&\& !bh[i] \&\& !mlocap) {/'
mutant "no 6 GHz discovery on any build" 's/			if (b == "6g" \&\& !bh\[i\] \&\& !mlor) {/			if (0) {/'
# MLO-STALE-MLD-DELETE-TRAP (-Z): an AP MLD address of this module load only for the MLO link on 6 GHz
mutant "-Z ignored" 's/^function zok(i, b, a) { return .*/function zok(i, b, a) { return 1 }/'
mutant "-Z: the MLO link refused its own address" 's/^function zok(i, b, a) { return .*/function zok(i, b, a) { return !(a in zres) }/'
mutant "-Z: a sticky index kept on the old MLD address" 's/				} else if (want > 0 \&\& !zok(i, b, a)) {/				} else if (0) {/'
mutant "-Z: a fresh index may take the old MLD address" 's/ \&\& !(bssid(b, s) in owner) \&\& zok(i, b, bssid(b, s))) break/ \&\& !(bssid(b, s) in owner)) break/'
echo "gt-be98-wifi-gen MLO mutants: $killed killed, $survived survived"
[ $survived = 0 ]
