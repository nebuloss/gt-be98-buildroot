#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the 802.11r rules of sbin/gt-be98-wifi-gen (network ft=1): each takes one rule out, and the 802.11r
# part of test/gt-be98-wifi-gen-test.sh (its helpers + section 10b8) must go RED on every one. No device, no root;
# all at once, some seconds.   sh test/gt-be98-wifi-gen-ft-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d) || exit 2
trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/part"
{ sed '/^# ---- no installed script may/,$d' "$here/gt-be98-wifi-gen-test.sh"
  sed -n '/^net() {/p' "$here/gt-be98-wifi-gen-test.sh"
  sed -n '/^# ---- 10b8\. 802\.11r/,/^# steer=1 (gt-be98-wifi-steer)/p' "$here/gt-be98-wifi-gen-test.sh"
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
mutant "FT off by default" 's/^FT=\${GT_BE98_FT:-1}/FT=${GT_BE98_FT:-0}/'
mutant "no feature word for FT-SAE" '/echo "feature ft_sae/d'
mutant "sae-ext takes ft" 's/if (ft\[i\] && sec\[i\] != "psk2" && sec\[i\] != "psk2sae" && sec\[i\] != "sae")/if (ft[i] \&\& !issae(sec[i]) \&\& sec[i] != "psk2" \&\& sec[i] != "psk2sae")/'
mutant "owe and open take ft" 's/if (ft\[i\] && sec\[i\] != "psk2" && sec\[i\] != "psk2sae" && sec\[i\] != "sae")/if (ft[i] \&\& sec[i] ~ \/ext\/)/'
mutant "sae_pk takes ft" 's/if (ft\[i\] && sepk\[i\] != "")/if (0)/'
mutant "FT-PSK on psk2sae" 's/print "wpa_key_mgmt=WPA-PSK SAE" (ft\[i\] ? " FT-SAE" : "")/print "wpa_key_mgmt=WPA-PSK SAE" (ft[i] ? " FT-PSK FT-SAE" : "")/'
mutant "no FT-SAE on psk2sae" 's/print "wpa_key_mgmt=WPA-PSK SAE" (ft\[i\] ? " FT-SAE" : "")/print "wpa_key_mgmt=WPA-PSK SAE"/'
mutant "no FT-SAE on sae" 's/print "wpa_key_mgmt=SAE" (ft\[i\] ? " FT-SAE" : "")/print "wpa_key_mgmt=SAE"/'
mutant "local PMK-R1 with SAE" 's/if (s == "psk2") print "ft_psk_generate_local=1"/print "ft_psk_generate_local=1"/'
mutant "no local PMK-R1" 's/if (s == "psk2") print "ft_psk_generate_local=1" > f/;/'
mutant "FT lines without ft=1" 's/^				if (ft\[i\]) {$/				if (1) {/'
mutant "over the DS" 's/print "ft_over_ds=0"/print "ft_over_ds=1"/'
mutant "no R0KH-ID" '/print "nas_identifier=/d'
mutant "a R0KH-ID per band" 's/print "nas_identifier=" "ft-" mdid(ssid\[i\])/print "nas_identifier=" ifn/'
mutant "one mobility domain for all" 's/print "mobility_domain=" mdid(ssid\[i\])/print "mobility_domain=a1b2"/'
mutant "ocv not said" 's/^		if (ocv\[i\]) warn(/		if (0) warn(/'
mutant "FT beside an MLO network" 's/^	if (fm) for (i = 1/	if (0) for (i = 1/'
mutant "a skipped MLO network does not count" 's/if (mld\[i\]) { fm = i; break }/if (mld[i] \&\& !(i in bad)) { fm = i; break }/'
mutant "FT off without an MLO network" 's/^	fm = 0$/	fm = 1/'
mutant "FT_MLO not read" 's/^FTMLO=\${GT_BE98_FT_MLO:-1}/FTMLO=1/'
mutant "FT_MLO off by default" 's/^FTMLO=\${GT_BE98_FT_MLO:-1}/FTMLO=${GT_BE98_FT_MLO:-0}/'
mutant "ft_mlo offered without ft" 's/echo "feature ft_mlo .*/echo "feature ft_mlo $FTMLO"/'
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
