#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the rules for several passwords (sbin/gt-be98-wifi-gen, network extra_password=): each takes one rule
# out, and that part of test/gt-be98-wifi-gen-test.sh (its helpers + section 10b9) must go RED on every one. No device, no root;
# all at once, some seconds.   sh test/gt-be98-wifi-gen-password-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="$here/../src/sbin/gt-be98-macalloc"
T=$(mktemp -d) || exit 2
trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/part"
{ sed '/^# ---- no installed script may/,$d' "$here/gt-be98-wifi-gen-test.sh"
  sed -n '/^net() {/p' "$here/gt-be98-wifi-gen-test.sh"
  sed -n '/^# ---- 10b9\. several passwords/,/^# steer=1 (gt-be98-wifi-steer)/p' "$here/gt-be98-wifi-gen-test.sh"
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
mutant "WPA2/WPA3 takes it" 's/if (s != "psk2") nerrf(i, tag ": extra_password= needs/if (s != "psk2" \&\& s != "psk2sae") nerrf(i, tag ": extra_password= needs/'
mutant "WPA3 takes it" 's/if (s != "psk2") nerrf(i, tag ": extra_password= needs/if (!issae(s) \&\& s != "psk2") nerrf(i, tag ": extra_password= needs/'
mutant "6 GHz not said" '/extra_password= is not possible on 6 GHz/d'
mutant "multi-link takes it" '/extra_password= refused with mld_ap=1/d'
mutant "802.11r takes it" '/extra_password= refused with ft=1/d'
mutant "WPS takes it" '/extra_password= refused with wps=1/d'
mutant "wds takes it" 's/if (wds\[i\] || parp\[i\]) nerrf(i, tag ": extra/if (parp[i]) nerrf(i, tag ": extra/'
mutant "proxy ARP takes it" 's/if (wds\[i\] || parp\[i\]) nerrf(i, tag ": extra/if (wds[i]) nerrf(i, tag ": extra/'
mutant "a rate limit takes it" '/extra_password= refused with rate_down/d'
mutant "the main password again" '/the same password as passphrase=/d'
mutant "a password twice" '/the same password as " pwn/d'
mutant "a name twice" '/" listed twice"$/d'
mutant "a VLAN of no network" '/": no network on VLAN "/d'
mutant "nine" 's/if (npw\[i\] >= pwmax) return.*/;/'
mutant "a short password" 's/|| length(w) < 8 || length(w) > 63) return m/|| length(w) > 63) return m/'
mutant "a long password" 's/|| length(w) < 8 || length(w) > 63) return m/|| length(w) < 8) return m/'
mutant "the password in the message" 's/return m ": the password must be/return m " (" w "): the password must be/'
mutant "the password trimmed" 's/ \&\& k != "extra_password") v = trim(v)/) v = trim(v)/'
mutant "vlanid for its own VLAN" 's/if (m == vlan\[i\] + 0) { print "00/if (0) { print "00/'
mutant "a VLAN line for each password" 's/if (!(m in pwseen)) { pwseen\[m\] = 1; n++; print m/if (1) { n++; print m/'
mutant "no VLAN file" 's/if (n) { close(vf); print "vlan_file=" vf > f }/;/'
mutant "no plan line" '/print "pwnet "/d'
mutant "isolate=1 not in the plan line" 's/pwv\[i, j\] " " iso\[i\] > plan/pwv[i, j] " 0" > plan/'
mutant "a changed password changes no sum" '/if \[ -f "\$OUT\/psk-\$b" \]; then s=/d'
mutant "another bridge changes no sum" 's/cat "\$OUT\/psk-\$b" "\$OUT\/vlan-\$b" 2>/cat "$OUT\/psk-$b" 2>/'
mutant "a driver without AP_VLAN is asked all the same" 's/if (npw\[i\] \&\& !(vsta + 0) \&\& !(i in bad))/if (0)/'
mutant "... its own VLAN left out too" 's/if (pwv\[i, j\] == vlan\[i\] + 0) { n++; pwv\[i, n\]/if (0) { n++; pwv[i, n]/'
mutant "the files for everybody" 's/^umask 077/umask 022/'
mutant "not offered" '/echo "feature extra_password \$/d'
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
