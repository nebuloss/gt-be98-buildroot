#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-wifi-gen (no device, no root):
#   sh test/gt-be98-wifi-gen-test.sh [HOSTAPD_CONFCHECK]
# Runs the whole suite once per awk found (busybox awk = the box's, mawk,
# gawk; SH="busybox sh" runs the generator with the box's shell). With
# HOSTAPD_CONFCHECK (test/build-hostapd-confcheck.sh: hostapd's
# own parser and checks, from the OS's hostapd source), every generated
# config must also parse with hostapd. With WPA_CONFCHECK=
# (test/build-wpa-confcheck.sh: wpa_supplicant's own parser), every
# station config must parse with wpa_supplicant.
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [BOARD-GATE] these checks exercise the RT-BE86U leaf line (one-radio board, MAC-ALLOC
# blocks): its image's release file says "board RT-BE86U". The GT-BE98's side:
# the merge-base checks (RC rule) and gt-be98-wifi-service-test.sh's GT-BE98 case
BG86=$(mktemp); printf 'release=test\nboard RT-BE86U\n' > "$BG86"; export GT_BE98_RELEASE_FILE="$BG86"
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="${GT_BE98_MACALLOC:-$here/../src/sbin/gt-be98-macalloc}"
G="$here/../src/sbin/gt-be98-wifi-gen"
CONFCHECK=${1:-${HOSTAPD_CONFCHECK:-}}
WPA_CONFCHECK=${WPA_CONFCHECK:-}
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
# no radio netdev: the generator reads no wiphy channel list (-A default)
# unless a test points it at a fake one
mkdir -p "$T/nosys"; export GT_BE98_SYSNET="$T/nosys"
fail=0 n=0
check() {	# name expected actual
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
# the radios' own addresses: RFC 7042 documentation MACs, consecutive like a board MAC block
M="2g=00:00:5e:00:53:a0 5gl=00:00:5e:00:53:a4 5gh=00:00:5e:00:53:a8 6g=00:00:5e:00:53:ac"
gen() {	# gen LIST [extra options]: output in $T/o, slots in $T/slots
	l=$1; shift
	$SH "$G" -n "$l" -o "$T/o" -s "$T/slots" -m "$M" "$@" 2> "$T/err"
}
plan_bss() { awk '$1 == "bss" { print $3, $4, $5, $6, $7, $8 }' "$T/o/plan"; }
# BSSID of ifname $1
bssid_of() { awk -v i="$1" '$1 == "bss" && $3 == i { print $7 }' "$T/o/plan"; }
has() { grep -qx "$2" "$T/o/sec-$1" && echo yes || echo no; }
# the number of sae_require_mfp=1 lines in the section of each ifname, "-" for none (another value shows as it is)
mfpl() { for x in "$@"; do awk '/^sae_require_mfp/ { n++; if ($0 != "sae_require_mfp=1") bad = bad $0 } END { printf "%s ", bad != "" ? bad : n ? n : "-" }' "$T/o/sec-$x"; done | sed 's/ $//'; }
# cpconf SRC DST: a generated config kept beyond the next run, its deny file
# (deny_mac_file=, lane clients; the next run removes OUTDIR/deny-*) with it
cpconf() { : > "$2.deny"; : > "$2.allow"; sed "s#^deny_mac_file=.*#deny_mac_file=$2.deny#;s#^accept_mac_file=.*/allow-.*#accept_mac_file=$2.allow#" "$1" > "$2"; }
conf_ok() {	# every generated config parses with hostapd (when available)
	[ -n "$CONFCHECK" ] || { echo "skip $1 (no hostapd-confcheck)"; return 0; }
	if "$CONFCHECK" "$T"/o/hostapd-*.conf "$T"/o/bss-*.conf > "$T/cc" 2>&1; then
		check "$1: hostapd parses $(grep -c '^OK' "$T/cc") configs" 0 0
	else
		check "$1: hostapd parses every config" ok "$(grep -E 'FAIL|rror' "$T/cc" | head -3 | tr '\n' ' ')"
	fi
}
# every BSSID once over all radios, none is another radio's own address
# unless it is that radio's anchor, the secondaries follow the firmware's
# mbss8 rule: one block per radio (octets 0-4 + octet 5 & 0xf8), a ucode
# index (octet 5 & 7) of their own, never the anchor's
bssid_rules() {
	check "$1: no BSSID twice" "" "$(awk '$1 == "bss" { print $7 }' "$T/o/plan" | sort | uniq -d | tr '\n' ' ')"
	check "$1: mbss8 rule" "" "$(echo "$M" | tr ' ' '\n' | awk -F= -v plan="$T/o/plan" '
		function h(x) { return index("0123456789abcdef", tolower(x)) - 1 }
		function byte(s) { return h(substr(s, 1, 1)) * 16 + h(substr(s, 2, 1)) }
		{ base[$1] = $2 }
		# is any of the 8 addresses of block (pfx, b5) a radio address or a
		# BSSID of a radio other than d?
		function taken(pfx, b5, d,    i, x) {
			for (i = 0; i < 8; i++) {
				x = pfx ":" sprintf("%02x", b5 + i)
				for (r in bdev) if (bdev[r] == x) return 1
				if ((x in bown) && bown[x] != d) return 1
			}
			return 0
		}
		END {
			dev["2g"] = "bcawl3"; dev["5gl"] = "bcawl0"; dev["5gh"] = "bcawl1"; dev["6g"] = "bcawl2"
			for (b in base) bdev[dev[b]] = base[b]
			while ((getline l < plan) > 0) { split(l, f, " "); if (f[1] == "bss") { L[++nl] = l; bown[f[7]] = f[2] } }
			for (li = 1; li <= nl; li++) {
				l = L[li]
				split(l, f, " ")
				m = bdev[f[2]]; a = f[7]; s = f[6]
				split(m, mo, ":"); split(a, ao, ":")
				if (s == 0) { if (a != m) print f[3] ":anchor!=radio"; continue }
				# 6 GHz: nontransmitted BSSIDs keep the anchor octet 0
				if (f[2] == "bcawl2") { if (ao[1] != mo[1]) print f[3] ":6g-octet0" }
				else if (byte(ao[1]) % 4 != 2) print f[3] ":not-LA/unicast"
				adj = (byte(mo[1]) == 96 && byte(mo[6]) % 15 == 0) ? 1 : 0
				# [MAC-ALLOC] the stock prefix, or another stock LA prefix when
				# the stock block holds a taken address (a radio address or a
				# BSSID of another radio): a move must be justified
				so = 96 + ((byte(mo[6]) + adj) % 15) * 8 + 2
				if (f[2] != "bcawl2" && byte(ao[1]) != so) {
					if ((byte(ao[1]) - 96) % 8 != 2 || byte(ao[1]) > 214) print f[3] ":octet0"
					else if (!taken(sprintf("%02x", so) ":" mo[2] ":" mo[3] ":" mo[4] ":" mo[5], byte(mo[6]) - byte(mo[6]) % 8, f[2])) print f[3] ":octet0-moved-unjustified"
				}
				if (int(byte(ao[6]) / 8) != int(byte(mo[6]) / 8)) print f[3] ":block"
				if (byte(ao[6]) % 8 != (byte(mo[6]) + s) % 8) print f[3] ":index"
				if (byte(ao[6]) % 8 == byte(mo[6]) % 8) print f[3] ":anchor-index"
				if ((f[2], byte(ao[6]) % 8) in seen) print f[3] ":index-twice"
				seen[f[2], byte(ao[6]) % 8] = 1
				if (s < 1 || s > 7) print f[3] ":index-range"
				if (ao[2] ao[3] ao[4] ao[5] != mo[2] mo[3] mo[4] mo[5]) print f[3] ":octets1-4"
				for (r in bdev) if (a == bdev[r]) print f[3] ":radio-address"
			}
		}' | tr '\n' ' ')"
}

# ---- no installed script may hand a command one argument near Linux's limit (MAX_ARG_STRLEN, 128 KiB: past it
# the command does not start at all). A quoted text has no such quote inside, so the longest stretch between
# two quote characters is an upper bound of the longest quoted argument in a file. '\'' and '"'"' (one
# argument in pieces) are taken out first; so is the generator's program, which is read from fd 3.
ARGMAX=65536 argn=0
quoted_max() {	# quoted_max FILE: that bound in bytes, for ' and for "
	sed '/3<<.GEN-AWK-END/,/^GEN-AWK-END$/d' "$1" > "$T/qm"
	sed "s/'\\\\''//g; s/'\"'\"'//g" "$T/qm" | LC_ALL=C awk 'BEGIN { RS = "\047" } length($0) > m { m = length($0) } END { print m + 0 }'
	sed 's/\\"//g' "$T/qm" | LC_ALL=C awk 'BEGIN { RS = "\"" } length($0) > m { m = length($0) } END { print m + 0 }'
}
arg_rules() {
	nf=0 top=0 topf=- long=
	for f in $(find "$here/../src" -type f ! -name '*.c' ! -name '*.h' ! -name Makefile | sort); do
		nf=$((nf + 1))
		for q in $(quoted_max "$f"); do
			[ "$q" -gt $top ] && { top=$q; topf=${f##*/}; }
			[ "$q" -ge $ARGMAX ] && long="$long ${f##*/}:$q"
		done
	done
	[ $nf -ge 40 ] || long="$long only-$nf-files-found"
	check "no installed script has a quoted argument of $ARGMAX bytes or more ($nf files, the longest at most $top: $topf)" "" "$long"
	for q in "'" '"'; do
		{ printf '#!/bin/sh\nawk %s\n' "$q"; awk 'BEGIN { for (i = 0; i < 1000; i++) printf "# %070d\n", i }'; echo "$q x"; } > "$T/longarg"
		check "control: a script with one argument of 73 KB in $q is caught" yes "$(for x in $(quoted_max "$T/longarg"); do [ "$x" -ge $ARGMAX ] && echo yes; done | sort -u)"
	done
}
arg_rules

suite() {
rm -rf "$T/o" "$T/slots"

# ---- 0. the awk program is no argument: Linux caps one at 128 KiB, and the program is about that long ----
{ sed '/3<<.GEN-AWK-END/q' "$G"; awk 'BEGIN { for (i = 0; i < 2000; i++) printf "# %070d\n", i }'; sed '1,/3<<.GEN-AWK-END/d' "$G"; } > "$T/big"
printf 'network=1\nssid=a\nsecurity=psk2\npassphrase=password1\nbands=2g\nvlan=1\n' > "$T/n0"
check "an awk program 140 KiB longer (over the limit of one argument) still renders" "0 1" \
	"$($SH "$T/big" -n "$T/n0" -o "$T/o" -m "$M" > /dev/null 2>&1; echo $?) $(grep -c '^bss ' "$T/o/plan" 2>/dev/null)"
rm -rf "$T/o" "$T/slots"

# what awk and sed are really given: the longest argument of a run, and whether one holds the program's
# first function (whatever the program's size, and however it is written into the script)
mk=$(grep -m1 '^function ' "$G"); mk=${mk%%'{'*}; argn=$((argn + 1)); mkdir -p "$T/argbin"
for c in awk sed; do
	printf '#!/bin/sh\nfor a; do case $a in *"%s"*) echo "PROGRAM %s";; esac; echo ${#a}; done >> "$ARGLOG"\nexec %s "$@"\n' \
		"$mk" "$c" "$(command -v $c)" > "$T/argbin/$c"; chmod +x "$T/argbin/$c"
done
args_of() {	# args_of GENERATOR TAG (one run each): BSS rendered [the command that was given the program] longest argument short|LONG
	export ARGLOG="$T/args.$2"
	PATH="$T/argbin:$PATH" $SH "$1" -n "$T/n0" -o "$T/ao.$2" -m "$M" > /dev/null 2>&1
	echo "$(grep -c '^bss ' "$T/ao.$2/plan" 2>/dev/null) [$(grep PROGRAM "$ARGLOG" 2>/dev/null | sort -u)]" \
		"$(awk -v m="$ARGMAX" '$1 + 0 > x { x = $1 + 0 } END { if (!NR) print "none-seen"; else if (x < m / 4) print "short"; else print "LONG " x }' "$ARGLOG" 2>/dev/null)"
}
if [ "$(ARGLOG=/dev/null PATH="$T/argbin:$PATH" $SH -c 'command -v awk')" = "$T/argbin/awk" ]; then
	check "the generator's program is in no argument of awk or sed, and no argument is near the limit" "1 [] short" "$(args_of "$G" $argn)"
	{ sed '/^LC_ALL=C awk /,$d' "$G"; echo "PROG=\$(cat <<'GEN-AWK-END'"; sed '1,/3<<.GEN-AWK-END/d' "$G" | sed 20q; echo GEN-AWK-END; echo ')'
		sed -n '/^LC_ALL=C awk /,/3<<.GEN-AWK-END/p' "$G" | sed 's#-f /proc/self/fd/3 \(.*\) 3<<.*#"$PROG" \1 || exit 1#'; } > "$T/asarg"
	check "control: a program of 20 lines given as an argument is caught too" "[PROGRAM awk]" "$(args_of "$T/asarg" $argn.c | grep -o '\[.*\]')"
else echo "skip the arguments awk is given (this shell runs its own awk)"; fi

# ---- 1. the three networks of the spec ----
cat > "$T/n1" <<'EOF'
# guest open/OWE on all bands, home WPA2/WPA3 on 2.4/5, iot WPA2 2.4 only
radio=5gl
channel=40
width=80
network=30
ssid=guest
security=open-owe
bands=2g 5gl 5gh 6g
vlan=30
isolate=1
network=10
ssid=home
security=psk2sae
passphrase=correct horse battery
bands=2g 5gl 5gh
vlan=10
network=20
ssid=iot
security=psk2
passphrase=iotpass123
bands=2g
vlan=20
EOF
gen "$T/n1"; check "3 nets: accepted" 0 $?
check "3 nets: BSSes" "bcawl3 0 30 0 00:00:5e:00:53:a0 brwifi30
bcawl3-1 1 10 1 b2:00:5e:00:53:a1 brwifi10
bcawl3-2 2 20 2 b2:00:5e:00:53:a2 brwifi20
bcawl0 0 30 0 00:00:5e:00:53:a4 brwifi30
bcawl0-1 1 10 1 d2:00:5e:00:53:a5 brwifi10
bcawl1 0 30 0 00:00:5e:00:53:a8 brwifi30
bcawl1-1 1 10 1 7a:00:5e:00:53:a9 brwifi10
bcawl2 0 30 0 00:00:5e:00:53:ac brwifi30" "$(plan_bss)"
check "3 nets: networks (id bridge vlan isolate)" "net 30 brwifi30 30 1
net 10 brwifi10 10 0
net 20 brwifi20 20 0" "$(grep '^net ' "$T/o/plan")"
bssid_rules "3 nets"
check "6g guest = OWE, PMF required" "yes yes yes no" \
	"$(has bcawl2 wpa_key_mgmt=OWE) $(has bcawl2 ieee80211w=2) $(has bcawl2 wpa=2) $(has bcawl2 wpa=0)"
check "2.4 guest = open" "yes" "$(has bcawl3 wpa=0)"
check "rnr=1 on 2.4/5, not 6" "yes yes yes no" \
	"$(has bcawl3 rnr=1) $(has bcawl0-1 rnr=1) $(has bcawl1 rnr=1) $(has bcawl2 rnr=1)"
check "6 GHz discovery on a PSC channel (default 37): probe responses, 6 GHz only" "yes no no no no" \
	"$(has bcawl2 unsol_bcast_probe_resp_interval=20) $(has bcawl2 fils_discovery_max_interval=20) $(has bcawl3 unsol_bcast_probe_resp_interval=20) $(has bcawl0-1 unsol_bcast_probe_resp_interval=20) $(has bcawl1 unsol_bcast_probe_resp_interval=20)"
check "home transition: PSK+SAE, PMF optional, H2E+HnP" "yes yes yes" \
	"$(has bcawl0-1 'wpa_key_mgmt=WPA-PSK SAE') $(has bcawl0-1 ieee80211w=1) $(has bcawl0-1 sae_pwe=2)"
# WPA2/WPA3: a WPA3 (SAE) client must have PMF, a WPA2 one need not
check "home transition: sae_require_mfp=1 on 2.4, 5 low and 5 high, once; none on the open guest and the WPA2 iot" "1 1 1 - -" \
	"$(mfpl bcawl3-1 bcawl0-1 bcawl1-1 bcawl3 bcawl3-2)"
check "home transition: in the single-BSS config (ADD bss_config) too, in no other of this list" "bss-bcawl0-1.conf bss-bcawl1-1.conf bss-bcawl3-1.conf" \
	"$(cd "$T/o" && grep -l '^sae_require_mfp=1$' bss-*.conf | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "isolate -> ap_isolate=1 (guest only)" "yes no" "$(has bcawl3 ap_isolate=1) $(has bcawl3-1 ap_isolate=1)"
check "wmm_enabled=1 everywhere" "" "$(for f in "$T"/o/sec-*; do grep -qx wmm_enabled=1 "$f" || echo "${f##*/}"; done)"
check "5gl radio lines (ch 40, 80 MHz)" "channel=40 ht_capab=[HT40-] vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42" \
	"$(grep -E '^(channel|ht_capab|vht_oper)' "$T/o/hdr-bcawl0" | tr '\n' ' ' | sed 's/ $//')"
check "6g radio lines (no width: the 6 GHz default, 320 MHz)" "op_class=137 channel=37 ieee80211ax=1" \
	"$(grep -E '^(op_class|channel|ieee80211ax)' "$T/o/hdr-bcawl2" | tr '\n' ' ' | sed 's/ $//')"
check "no country_code without -c" "" "$(grep -l country_code "$T"/o/hdr-* | tr '\n' ' ')"
check "radio conf: interface= then bss= in slot order" "interface=bcawl3 bss=bcawl3-1 bss=bcawl3-2" \
	"$(grep -E '^(interface|bss)=' "$T/o/hostapd-bcawl3.conf" | tr '\n' ' ' | sed 's/ $//')"
check "bss conf: its own interface=, radio lines, one section" "interface=bcawl3-2 hw_mode=g 1" \
	"$(grep -E '^(interface|bss)=' "$T/o/bss-bcawl3-2.conf") $(grep '^hw_mode' "$T/o/bss-bcawl3-2.conf") $(grep -c '^ssid=' "$T/o/bss-bcawl3-2.conf")"
check "configs 0600" "600" "$(stat -c %a "$T/o/hostapd-bcawl3.conf")"
conf_ok "3 nets"
gen "$T/n1"; check "no country_code without -c (no regdb), even by default" "" "$(grep -l country_code "$T"/o/hdr-* | tr '\n' ' ')"
# owner D20: a list without country= is FR
gen "$T/n1" -c; check "no country= + -c: FR (default): 2.4 d, 5 d+h" "country_code=FR ieee80211d=1 | country_code=FR ieee80211d=1 ieee80211h=1" \
	"$(grep -E '^(country_code|ieee80211[dh])' "$T/o/hdr-bcawl3" | tr '\n' ' ')| $(grep -E '^(country_code|ieee80211[dh])' "$T/o/hdr-bcawl0" | tr '\n' ' ' | sed 's/ $//')"
check "the default reaches every radio (4 x country_code=FR)" 4 "$(grep -l '^country_code=FR$' "$T"/o/hdr-* | wc -l | tr -d ' ')"
conf_ok "country default"
sed '1i country=DE' "$T/n1" > "$T/n1de"
gen "$T/n1de" -c; check "explicit country=DE stays DE (no FR anywhere)" "4 0" \
	"$(grep -l '^country_code=DE$' "$T"/o/hdr-* | wc -l | tr -d ' ') $(grep -l '^country_code=FR$' "$T"/o/hdr-* | wc -l | tr -d ' ')"
sed -i '1i country=FR' "$T/n1"
gen "$T/n1" -c; check "explicit country=FR: same as the default" 4 "$(grep -l '^country_code=FR$' "$T"/o/hdr-* | wc -l | tr -d ' ')"
conf_ok "country"
gen "$T/n1"
check "slots remembered" "2g 0 30 0
2g 1 10 1
2g 2 20 2
5gl 0 30 0
5gl 1 10 1
5gh 0 30 0
5gh 1 10 1
6g 0 30 0" "$(grep -v '^#' "$T/slots")"

# ---- 2. WPA3 on 6 GHz: SAE only, H2E only, PMF required ----
sed 's/^bands=2g 5gl 5gh$/bands=2g 5gl 5gh 6g/' "$T/n1" > "$T/n2"
gen "$T/n2"; check "home on 6g: accepted" 0 $?
check "6g home: SAE, H2E only, PMF required, no PSK" "yes yes yes yes no" \
	"$(has bcawl2-1 wpa_key_mgmt=SAE) $(has bcawl2-1 sae_pwe=1) $(has bcawl2-1 ieee80211w=2) $(has bcawl2-1 sae_require_mfp=1) $(grep -q WPA-PSK "$T/o/sec-bcawl2-1" && echo yes || echo no)"
check "home on 6g: sae_require_mfp=1 once on each of its four BSSes" "1 1 1 1" "$(mfpl bcawl3-1 bcawl0-1 bcawl1-1 bcawl2-1)"
check "home keeps its slots/BSSIDs elsewhere" "b2:00:5e:00:53:a1 d2:00:5e:00:53:a5" "$(bssid_of bcawl3-1) $(bssid_of bcawl0-1)"
conf_ok "6g SAE"
# the instrument's negative control: hostapd must refuse WPA2 / no PMF on 6 GHz
if [ -n "$CONFCHECK" ]; then
	sed 's/^wpa_key_mgmt=SAE$/wpa_key_mgmt=WPA-PSK/' "$T/o/bss-bcawl2-1.conf" > "$T/bad1.conf"
	sed 's/^ieee80211w=2$/ieee80211w=1/' "$T/o/bss-bcawl2-1.conf" > "$T/bad2.conf"
	sed 's/^bssid=.*/bssid=zz/' "$T/o/bss-bcawl3-1.conf" > "$T/bad3.conf"
	check "hostapd refuses WPA2 on 6 GHz, PMF optional on 6 GHz, a bad bssid" "FAIL FAIL FAIL" \
		"$("$CONFCHECK" "$T/bad1.conf" "$T/bad2.conf" "$T/bad3.conf" 2>/dev/null | grep -E '^(OK|FAIL) ' | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ $//')"
fi

# ---- 3. sticky slots: delete home, iot keeps slot 2 and its BSSID ----
gen "$T/n1"
awk '/^network=10$/ { skip = 1; next } /^network=/ { skip = 0 } !skip' "$T/n1" > "$T/n3"
gen "$T/n3"; check "delete home: accepted" 0 $?
check "iot keeps bcawl3-2 + BSSID" "bcawl3-2 2 20 2 b2:00:5e:00:53:a2 brwifi20" "$(plan_bss | grep ' 20 ')"
check "slot 1 now free on 2g" "" "$(plan_bss | grep '^bcawl3-1 ')"
check "home's bridge gone" "" "$(grep '^net 10 ' "$T/o/plan")"
printf 'network=40\nssid=cam\nsecurity=sae\npassphrase=camera-pass\nbands=2g 5gh\nvlan=40\n' >> "$T/n3"
gen "$T/n3"
check "new network takes the lowest free slot" "bcawl3-1 1 40 1 b2:00:5e:00:53:a1 brwifi40
bcawl1-1 1 40 1 7a:00:5e:00:53:a9 brwifi40" "$(plan_bss | grep ' 40 ')"
check "iot still slot 2" "bcawl3-2 2 20 2" "$(plan_bss | grep ' 20 ' | cut -d' ' -f1-4)"

# ---- 4. the anchor leaves: the lowest slot becomes the anchor ----
awk '/^network=30$/ { skip = 1; next } /^network=/ { skip = 0 } !skip' "$T/n3" > "$T/n4"
gen "$T/n4" -K 1 -N
check "-K 1: the promoted anchor keeps its index" "bcawl3 0 40 1 b2:00:5e:00:53:a1" "$(plan_bss | grep '^bcawl3 ' | cut -d' ' -f1-5)"
# the slot file of a real run: every later run of the same list gives the same plan
cp "$T/slots" "$T/slots.k"
gen "$T/n4" -K 1; plan_bss > "$T/k1"; gen "$T/n4" -K 1
check "-K 1: the next run changes nothing (no BSSID change, no radio restart)" "$(cat "$T/k1")" "$(plan_bss)"
check "  and it is the index it was promoted with" "bcawl3 0 40 1 b2:00:5e:00:53:a1" "$(plan_bss | grep '^bcawl3 ' | cut -d' ' -f1-5)"
sed 's/^ssid=cam$/&\nbssid.2g=02:00:5e:10:20:31/' "$T/n4" > "$T/n4b"
cp "$T/slots.k" "$T/slots"; gen "$T/n4b" -K 1
check "-K 1: a promoted network with its own address has that address" "bcawl3 0 40 0 02:00:5e:10:20:31" "$(plan_bss | grep '^bcawl3 ' | cut -d' ' -f1-5)"
cp "$T/slots.k" "$T/slots"
gen "$T/n4"; check "delete guest (anchor everywhere): accepted" 0 $?
check "2g: cam promoted to slot 0 = radio address; iot unchanged" "bcawl3 0 40 0 00:00:5e:00:53:a0 brwifi40
bcawl3-2 2 20 2 b2:00:5e:00:53:a2 brwifi20" "$(plan_bss | grep '^bcawl3')"
check "radios without networks are not rendered" "" "$(for f in "$T"/o/*bcawl[02].conf "$T"/o/*bcawl[02]-*.conf; do [ -e "$f" ] && echo "${f##*/}"; done)"
bssid_rules "after promotion"
conf_ok "promotion"

# ---- 5. refusals: nothing written to the slot file ----
cp "$T/slots" "$T/slots.keep"
refuse() {	# name list-file
	gen "$2"; r=$?
	check "refused: $1" "1 same" "$r $(cmp -s "$T/slots" "$T/slots.keep" && echo same || echo changed)"
}
net() { printf 'network=%s\nssid=%s\nsecurity=%s\npassphrase=%s\nbands=%s\nvlan=%s\n' "$@"; }
net 1 a psk2 password1 "2g 6g" 5 > "$T/r"; refuse "WPA2 on 6 GHz" "$T/r"
printf 'network=1\nssid=a\nsecurity=open\nbands=6g\nvlan=5\n' > "$T/r"; refuse "open on 6 GHz" "$T/r"
# ---- 5a. one network, several SSIDs (owner 11-23, feature shared_vlan): every
# SSID on VLAN V joins ONE bridge, the network object's (-L) or, without one,
# the first SSID's; dry runs (-N): the slot file of the refusals stays as kept
sh_br() { awk '$1 == "bss" { printf "%s %s %s|", $3, $5, $8 }' "$T/o/plan"; }
sh_net() { awk '$1 == "net" { printf "%s|", $0 }' "$T/o/plan"; }
{ net 1 a sae password1 2g 5; net 2 b sae password2 "2g 5gl" 5; } > "$T/r"
gen "$T/r" -N; check "shared VLAN: two SSIDs on VLAN 5 accepted (no -L)" 0 $?
check "... every BSS of both in ONE bridge, the first SSID's (brwifi1)" "bcawl3 1 brwifi1|bcawl3-1 2 brwifi1|bcawl0 2 brwifi1|" "$(sh_br)"
check "... one net line per SSID, the same bridge" "net 1 brwifi1 5 0|net 2 brwifi1 5 0|" "$(sh_net)"
check "... the hostapd sections name that bridge" "bridge=brwifi1 bridge=brwifi1 bridge=brwifi1" "$(cat "$T/o/sec-bcawl3" "$T/o/sec-bcawl3-1" "$T/o/sec-bcawl0" | grep '^bridge=' | tr '\n' ' ' | sed 's/ $//')"
check "... slot file untouched (-N)" same "$(cmp -s "$T/slots" "$T/slots.keep" && echo same || echo changed)"
conf_ok "shared VLAN"
# the network objects (-L): the bridge is the network's, brwifi<100000 + id>,
# whatever SSID comes first; keys in any order, comments and VLAN 1 ignored
printf '# networks\nnetwork=1 name=Default vlan=1\nmode=vlan vlan=5 name=lan network=7 subnet=\nnetwork=8 name=x vlan=9\n' > "$T/objs"
gen "$T/r" -N -L "$T/objs"; check "-L: accepted" 0 $?
check "-L: both SSIDs in the network bridge brwifi100007" "bcawl3 1 brwifi100007|bcawl3-1 2 brwifi100007|bcawl0 2 brwifi100007|" "$(sh_br)"
check "-L: net lines" "net 1 brwifi100007 5 0|net 2 brwifi100007 5 0|" "$(sh_net)"
# controls: no object on VLAN 5 (only 9), a missing file, the first line of a VLAN wins
printf 'network=8 name=x vlan=9\n' > "$T/objs2"
gen "$T/r" -N -L "$T/objs2"; check "control -L without VLAN 5: the first SSID's bridge" "net 1 brwifi1 5 0|net 2 brwifi1 5 0|" "$(sh_net)"
gen "$T/r" -N -L "$T/nonexistent"; check "control -L missing: the first SSID's bridge" "0 net 1 brwifi1 5 0|net 2 brwifi1 5 0|" "$? $(sh_net)"
printf 'network=3 vlan=5\nnetwork=4 vlan=5\nnetwork=0 vlan=9\nnetwork=900001 vlan=9\n' > "$T/objs3"
gen "$T/r" -N -L "$T/objs3"; check "-L: the first line of VLAN 5 wins (network 3)" "net 1 brwifi100003 5 0|net 2 brwifi100003 5 0|" "$(sh_net)"
# an SSID on another VLAN keeps its own bridge (no object): two bridges
{ net 1 a sae password1 2g 5; net 2 b sae password2 2g 5; net 3 c sae password3 2g 6; } > "$T/r"
gen "$T/r" -N -L "$T/objs"; check "-L: VLAN 6 (no object) keeps brwifi3" "net 1 brwifi100007 5 0|net 2 brwifi100007 5 0|net 3 brwifi3 6 0|" "$(sh_net)"
# isolation stays per SSID: isolate=1 on b only (ap_isolate on its BSS only, its net line 1)
{ net 1 a sae password1 2g 5; net 2 b sae password2 2g 5; echo isolate=1; } > "$T/r"
gen "$T/r" -N -L "$T/objs"; check "per-SSID isolate on a shared network: net lines" "net 1 brwifi100007 5 0|net 2 brwifi100007 5 1|" "$(sh_net)"
check "... ap_isolate on b's BSS only" "no yes" "$(grep -qx ap_isolate=1 "$T/o/sec-bcawl3" && echo yes || echo no) $(grep -qx ap_isolate=1 "$T/o/sec-bcawl3-1" && echo yes || echo no)"
# -S: the first SSID skipped (a bad passphrase): the next one of the VLAN
# takes the bridge (no object), or the object keeps it (-L)
{ net 1 a sae short 2g 5; net 2 b sae password2 2g 5; } > "$T/r"
gen "$T/r" -N -S; check "-S first SSID of the VLAN skipped: the second runs in its own brwifi2" "0 net 2 brwifi2 5 0|" "$? $(sh_net)"
gen "$T/r" -N -S -L "$T/objs"; check "-S with -L: the second runs in the network bridge" "0 net 2 brwifi100007 5 0|" "$? $(sh_net)"
# 4-address (WDS) clients (owner 11-23): wds=1 -> wds_sta=1 + wds_bridge=<the network bridge>
{ net 1 a sae password1 "2g 5gl" 5; echo wds=1; net 2 b sae password2 2g 5; } > "$T/r"
gen "$T/r" -N -L "$T/objs"; check "wds=1: accepted" 0 $?
check "... multi_ap=3 + wds_sta=1 + wds_bridge=brwifi100007 on a's BSSes, none on b's" "yes yes yes yes yes no no no" \
	"$(has bcawl3 multi_ap=3) $(has bcawl3 wds_sta=1) $(has bcawl3 wds_bridge=brwifi100007) $(has bcawl0 multi_ap=3) $(has bcawl0 wds_bridge=brwifi100007) $(has bcawl3-1 multi_ap=3) $(has bcawl3-1 wds_sta=1) $(has bcawl3-1 wds_bridge=brwifi100007)"
conf_ok "wds=1"
{ net 1 a sae password1 2g 5; echo wds=2; } > "$T/r"; gen "$T/r" -N; check "wds=2 refused" 1 $?
{ printf 'station=5gl\nssid=up\nsecurity=sae\npassphrase=password9\nnetwork=1\nssid=a\nsecurity=sae\npassphrase=password1\nbands=2g\nrouted=192.168.50.1/24\nwds=1\n'; } > "$T/r"
gen "$T/r" -N; check "wds=1 on a routed network refused" "1 yes" "$? $(grep -q 'wds=1 only on a vlan= network' "$T/err" && echo yes || echo no)"
# the CLIENT Wi-Fi bound to a network object (station vlan=, owner 11-23)
STA='station=5gl\nssid=up\nsecurity=sae\npassphrase=password9\nrepeater=4addr\n'
{ printf "${STA}vlan=5\n"; net 1 a sae password1 2g 5; } > "$T/r"
gen "$T/r" -N -L "$T/objs"; check "station vlan=5: accepted, its repeater line names the network bridge" "0 repeater bcawl0 4addr brwifi100007" "$? $(grep '^repeater ' "$T/o/plan")"
{ printf "${STA}vlan=6\n"; net 1 a sae password1 2g 5; } > "$T/r"
gen "$T/r" -N -L "$T/objs"; check "station vlan=6 (no network object): refused" "1 yes" "$? $(grep -q 'vlan=6 is no network' "$T/err" && echo yes || echo no)"
{ printf 'station=5gl\nssid=up\nsecurity=sae\npassphrase=password9\nvlan=5\n'; net 1 a sae password1 2g 5; } > "$T/r"
gen "$T/r" -N -L "$T/objs"; check "station vlan= without repeater= (3-address): refused" "1 yes" "$? $(grep -q 'vlan= needs repeater' "$T/err" && echo yes || echo no)"
check "-F says shared_vlan 1" 1 "$($SH "$G" -F | awk '$1 == "feature" && $2 == "shared_vlan" { print $3 }')"
{ net 1 a sae password1 2g 5; net 2 a sae password2 2g 6; } > "$T/r"; refuse "one SSID twice" "$T/r"
net 1 a sae short 2g 5 > "$T/r"; refuse "passphrase < 8" "$T/r"
net 1 a sae "$(printf '%064d' 0)" 2g 5 > "$T/r"; refuse "SAE with a raw 64-hex PSK" "$T/r"
net 1 a sae password1 2g 0 > "$T/r"; refuse "VLAN 0" "$T/r"
net 1 a sae password1 "2g 7g" 5 > "$T/r"; refuse "unknown band" "$T/r"
{ net 1 a sae password1 2g 1; printf 'slot.2g=1\n'; net 2 b sae password2 2g 2; printf 'slot.2g=1\n'; } > "$T/r"; refuse "explicit slot twice" "$T/r"
{ net 1 a sae password1 2g 1; printf 'slot.2g=4\n'; } > "$T/r"; refuse "explicit slot >= cap" "$T/r"
{ printf 'radio=5gl\nchannel=100\n'; net 1 a sae password1 5gl 1; } > "$T/r"; refuse "5gl channel 100" "$T/r"
for cw in 6g:233:40 6g:225:80 6g:229:160 6g:233:320 6g:37:60 6g:37:640 5gl:36:320 5gh:132:160 5gh:149:160 5gh:100:320 2g:6:80 2g:6:160; do
	b=${cw%%:*}; c=${cw#*:}; w=${c#*:}; c=${c%%:*}
	{ printf 'radio=%s\nchannel=%s\nwidth=%s\n' "$b" "$c" "$w"; net 1 a sae password1 "$b" 1; } > "$T/r"; refuse "$b channel $c at $w MHz" "$T/r"
done
{ printf 'radio=6g\nchannel=233\nwidth=40\n'; net 1 a sae password1 6g 1; } > "$T/r"; gen "$T/r"
check "the width refusal says why" "yes" "$(grep -q 'radio 6g: channel 233 has no 40 MHz block' "$T/err" && echo yes || echo no)"
for i in 1 2 3 4 5; do net $i n$i sae password$i 2g $i; done > "$T/r"; refuse "5 networks on a 4-BSS radio" "$T/r"
check "the refusal says why" "yes" "$(grep -q 'at most 4 per radio' "$T/err" && echo yes || echo no)"
net 1 a sae password1 2g 5 | sed 's/^ssid=a$/ssid=0123456789abcdef0123456789abcdefX/' > "$T/r"; refuse "SSID of 33 bytes" "$T/r"
printf 'network=1\nssid=a\nsecurity=sae\npassphrase=password1\nbands=2g\nvlan=5\nfoo=1\n' > "$T/r"; refuse "unknown key" "$T/r"
check "a refused passphrase is not echoed" "no" "$(net 1 a sae short 2g 5 > "$T/r"; printf 'passphrase2=secret-x\n' >> "$T/r"; gen "$T/r"; grep -q secret-x "$T/err" && echo yes || echo no)"

# ---- 6. options ----
{ net 7 "caf$(printf '\303\251') wifi" sae password7 "2g 5gl" 7; printf 'hidden=1\nmax_clients=12\n'; } > "$T/o6"
rm -f "$T/slots"; gen "$T/o6"; check "options: accepted" 0 $?
check "UTF-8 SSID -> ssid2 hex" "ssid2=636166c3a92077696669" "$(grep '^ssid' "$T/o/sec-bcawl3")"
check "hidden, max_clients" "yes yes" "$(has bcawl3 ignore_broadcast_ssid=1) $(has bcawl0 max_num_sta=12)"
{ net 7 seen sae password7 "2g 5gl" 7; printf 'hidden=0\nisolate=0\n'; } > "$T/o6z"
rm -f "$T/slots"; gen "$T/o6z"; check "hidden=0 isolate=0: accepted" 0 $?
check "hidden=0 isolate=0 -> SSID broadcast, no isolation" "no no" "$(has bcawl3 ignore_broadcast_ssid=1) $(has bcawl3 ap_isolate=1)"
net 8 hex psk2 "$(printf '%064d' 7 | tr 0 a)" 2g 8 > "$T/o6b"
rm -f "$T/slots"; gen "$T/o6b"
check "WPA2 raw PSK -> wpa_psk" "yes" "$(grep -q '^wpa_psk=a\{63\}7$' "$T/o/sec-bcawl3" && echo yes || echo no)"
conf_ok "options"
{ net 1 a sae password1 "2g 5gh" 1; printf 'slot.2g=3\nmac.2g=5\n'; } > "$T/o6c"
rm -f "$T/slots"; gen "$T/o6c"
check "explicit slot/index (no anchor: promoted, index 0)" "bcawl3 0 1 0" "$(plan_bss | grep '^bcawl3' | cut -d' ' -f1-4)"
{ net 1 a sae password1 "2g" 1; printf 'slot.2g=0\n'; net 2 b sae password2 "2g" 2; printf 'slot.2g=3\nmac.2g=5\n'; } > "$T/o6d"
rm -f "$T/slots"; gen "$T/o6d"
check "explicit slot 3 + index 5" "bcawl3-3 3 2 5 b2:00:5e:00:53:a5" "$(plan_bss | grep ' 2 5 ' | cut -d' ' -f1-5)"
sed 's/^mac.2g=5$/mac.2g=8/' "$T/o6d" > "$T/o6d8"
rm -f "$T/slots"; gen "$T/o6d8"; check "explicit index 8 refused (mbss8: 1..7)" 1 $?
# a slot file of the old 4-bit rule: index 9 is reallocated, the slot kept
printf '2g 0 1 0\n2g 3 2 9\n' > "$T/slots"; sed '/^slot\./d; /^mac\./d' "$T/o6d" > "$T/o6f"; gen "$T/o6f"
check "old sticky index 9: reallocated to 1, slot 3 kept, said so" "0 bcawl3-3 3 2 1 b2:00:5e:00:53:a1 yes" \
	"$? $(plan_bss | grep '^bcawl3-3 ' | cut -d' ' -f1-5) $(grep -q 'outside 1..7' "$T/err" && echo yes || echo no)"
cp "$T/slots" "$T/slots.keep"; gen "$T/n1" -N
check "-N: slot file untouched, slots.new written" "same yes" \
	"$(cmp -s "$T/slots" "$T/slots.keep" && echo same || echo changed) $([ -s "$T/o/slots.new" ] && echo yes || echo no)"
{ cat "$T/n2"; printf 'radio=6g\nenabled=0\n'; } > "$T/o6e"
rm -f "$T/slots"; gen "$T/n2"; gen "$T/o6e"
check "radio disabled: not rendered, its slots kept" "none 6g 0 30 0" \
	"$(ls "$T/o/hostapd-bcawl2.conf" 2>/dev/null || echo none) $(grep '^6g 0 ' "$T/slots")"

# ---- 7. 8 BSS per radio (the firmware's mbss8), the four radios ----
: > "$T/s8x4"
for i in $(seq 1 8); do
	case $((i % 4)) in 0) s=sae ;; 1) s=psk2sae ;; 2) s=owe ;; 3) s=open-owe ;; esac
	if [ "$s" = owe ] || [ "$s" = open-owe ]; then
		printf 'network=%s\nssid=net%s\nsecurity=%s\nbands=2g 5gl 5gh 6g\nvlan=%s\n' $((100 + i)) "$i" "$s" $((100 + i))
	else net $((100 + i)) "net$i" "$s" "password$i" "2g 5gl 5gh 6g" $((100 + i)); fi >> "$T/s8x4"
done
# 6 GHz secondaries are nontransmitted BSSIDs of the anchor's block (10b4):
# with the consecutive board MACs the 6g block (..:a8-af) holds the 5gh
# radio's address (..:a8), so 8 on 6g cannot be: the 6g radio moves to its
# own block here (the board shape is tested in 10b4)
M0=$M; M="2g=00:00:5e:00:53:a0 5gl=00:00:5e:00:53:a4 5gh=00:00:5e:00:53:a8 6g=00:00:5e:00:53:b0"
rm -f "$T/slots"; gen "$T/s8x4" -C 8; check "8x4: accepted with -C 8" 0 $?
check "8x4: 32 BSSes" 32 "$(plan_bss | wc -l | tr -d ' ')"
check "8x4: slots 0..7 on every radio" "8 8 8 8" "$(for d in bcawl3 bcawl0 bcawl1 bcawl2; do plan_bss | awk -v d="$d" '$1 == d || index($1, d "-") == 1 { print $2 }' | sort -un | wc -l | tr -d ' '; done | tr '\n' ' ' | sed 's/ $//')"
check "8x4: ifnames bcawlN-1..7" "bcawl3-7" "$(plan_bss | awk '{ print $1 }' | grep -x 'bcawl3-7')"
# by hand: 6g radio ..:b0 (index 0), its nontransmitted BSSIDs ..:b1-b7, octet 0 kept
check "8x4: 6 GHz BSSIDs by hand (anchor ..:b0, nontransmitted ..:b1-b7)" \
	"00:00:5e:00:53:b0 00:00:5e:00:53:b1 00:00:5e:00:53:b2 00:00:5e:00:53:b3 00:00:5e:00:53:b4 00:00:5e:00:53:b5 00:00:5e:00:53:b6 00:00:5e:00:53:b7" \
	"$(awk '$1 == "bss" && $2 == "bcawl2" { print $7 }' "$T/o/plan" | sort | tr '\n' ' ' | sed 's/ $//')"
# by hand, 5gh radio ..:a8: prefix 0x60 + (0xa8 % 15) * 8 = 0x60 + 3 * 8 = 0x78, LA => 7a
check "8x4: 5gh secondaries keep the LA prefix (control)" "7a:00:5e:00:53:a9" "$(bssid_of bcawl1-1)"
bssid_rules "8x4"
check "8x4: 6g never WPA2/open" "" "$(grep -lE '^(wpa=0|wpa_key_mgmt=WPA-PSK.*)$' "$T"/o/sec-bcawl2* | tr '\n' ' ')"
conf_ok "8x4"
gen "$T/s8x4"; check "8 networks on a 4-BSS radio: refused" 1 $?
{ cat "$T/s8x4"; net 999 extra sae password9 2g 999; } > "$T/s9"
gen "$T/s9" -C 8; check "9th network on an 8-BSS radio: refused" 1 $?
gen "$T/s8x4" -C 9; check "-C 9 refused (mbss8)" 1 $?
# the board shape (6g ..:ac, 5gh ..:a8 in its block): 7 on 6g fit, the 8th is refused
M=$M0
gen "$T/s8x4" -C 8; check "board MACs: 8 on 6g refused (no free BSSID: ..:a8 is the 5gh radio)" "1 yes" \
	"$? $(grep -q 'radio 6g: no free BSSID' "$T/err" && echo yes || echo no)"
awk '/^network=108$/ { exit } { print }' "$T/s8x4" > "$T/s7"
rm -f "$T/slots"; gen "$T/s7" -C 8; check "board MACs: 7 on every radio: accepted, 7 on 6g" "0 7" "$? $(awk '$1 == "bss" && $2 == "bcawl2"' "$T/o/plan" | wc -l | tr -d ' ')"
bssid_rules "board MACs, 7 per radio"

# ---- 8. radios whose BSSIDs would collide under the rule ----
# 2g 60:..:00 (adj 1) and 5gl 02:..:01 get the same prefix 6a and block ..:00;
# 5gh's own address 6a:..:05 lies in that block too
M="2g=60:00:00:00:00:00 5gl=02:00:00:00:00:01 5gh=6a:00:00:00:00:05 6g=02:00:00:00:00:40"
for i in 1 2 3 4; do net $((200 + i)) "c$i" sae "password$i" "2g 5gl 5gh 6g" $((200 + i)); done > "$T/s4c"
rm -f "$T/slots"; gen "$T/s4c" -C 4; check "colliding bases, 4 networks: accepted" 0 $?
bssid_rules "colliding bases"
# [MAC-ALLOC] avoided by moving the blocks (gt-be98-macalloc), not by
# sharing one: 2g's stock block 6a:..:00-07 holds 5gh's own address -> the
# next prefix 72; 5gl's (also 6a) -> 7a (72 is 2g's now); 5gh keeps its own
check "collisions were avoided by moving the blocks (2g 72, 5gl 7a, 5gh stock)" "72 7a" \
	"$(bssid_of bcawl3-1 | cut -c1-2) $(bssid_of bcawl0-1 | cut -c1-2)"
check "the moves were reported" "2" "$(grep -c 'gt-be98-macalloc: radio \(2g\|5gl\): .* is taken' "$T/err")"
conf_ok "colliding bases"
for i in 1 2 3 4 5 6 7 8; do net $((200 + i)) "c$i" sae "password$i" "2g 5gl 5gh 6g" $((200 + i)); done > "$T/s8c"
rm -f "$T/slots"; gen "$T/s8c" -C 8
check "colliding bases, 8 networks: accepted (each radio a block of its own)" "0 no" "$? $(grep -q 'no free BSSID' "$T/err" && echo yes || echo no)"
bssid_rules "colliding bases, 8 networks"
M="2g=00:00:5e:00:53:a0 5gl=00:00:5e:00:53:a4 5gh=00:00:5e:00:53:a8 6g=00:00:5e:00:53:ac"

# ---- 9. Enterprise (802.1X, external RADIUS): RFC 5737/3849 addresses ----
eap() {	# eap ID SSID SECURITY BANDS VLAN SERVER SECRET [extra lines]
	printf 'network=%s\nssid=%s\nsecurity=%s\nbands=%s\nvlan=%s\nradius_server=%s\nradius_secret=%s\n' \
		"$1" "$2" "$3" "$4" "$5" "$6" "$7"
	[ $# -gt 7 ] && printf '%s\n' "$8"
	return 0
}
{
	eap 50 corp2 wpa2-eap "2g 5gl" 50 192.0.2.10 'rad-secret 50'
	eap 51 corp3 wpa3-eap "5gh 6g" 51 2001:db8::10 rad-secret-51 'radius_port=11812'
	eap 52 corpt wpa2-wpa3-eap "2g 5gl 5gh 6g" 52 192.0.2.10 rad-secret-52 'radius_acct_server=192.0.2.11'
	printf 'radius_acct_port=11813\n'
} > "$T/e1"
rm -f "$T/slots"; gen "$T/e1"; check "enterprise: accepted" 0 $?
check "wpa2-eap: WPA-EAP, no PMF, 802.1X to the server" \
	"yes no yes yes yes yes no no" \
	"$(has bcawl3 wpa_key_mgmt=WPA-EAP) $(grep -q '^ieee80211w=' "$T/o/sec-bcawl3" && echo yes || echo no) $(has bcawl3 ieee8021x=1) $(has bcawl3 auth_server_addr=192.0.2.10) $(has bcawl3 auth_server_port=1812) $(has bcawl3 'auth_server_shared_secret=rad-secret 50') $(grep -q '^acct_server' "$T/o/sec-bcawl3" && echo yes || echo no) $(grep -qE '^wpa_(passphrase|psk)=' "$T/o/sec-bcawl3" && echo yes || echo no)"
check "wpa3-eap: WPA-EAP-SHA256, PMF required, IPv6 server, port" "yes yes yes yes" \
	"$(has bcawl1 wpa_key_mgmt=WPA-EAP-SHA256) $(has bcawl1 ieee80211w=2) $(has bcawl1 auth_server_addr=2001:db8::10) $(has bcawl1 auth_server_port=11812)"
check "wpa2-wpa3-eap: both AKMs, PMF optional (2.4/5 GHz)" "yes yes yes yes" \
	"$(has bcawl3-1 'wpa_key_mgmt=WPA-EAP WPA-EAP-SHA256') $(has bcawl3-1 ieee80211w=1) $(has bcawl0-1 'wpa_key_mgmt=WPA-EAP WPA-EAP-SHA256') $(has bcawl1-1 ieee80211w=1)"
check "wpa2-wpa3-eap on 6 GHz: WPA3-Enterprise only, PMF required" "yes yes no" \
	"$(has bcawl2-1 wpa_key_mgmt=WPA-EAP-SHA256) $(has bcawl2-1 ieee80211w=2) $(has bcawl2-1 ieee80211w=1)"
check "accounting: own port, secret defaults to radius_secret" "yes yes yes" \
	"$(has bcawl3-1 acct_server_addr=192.0.2.11) $(has bcawl3-1 acct_server_port=11813) $(has bcawl3-1 acct_server_shared_secret=rad-secret-52)"
check "RADIUS secrets only in 0600 files" "" \
	"$(for f in "$T"/o/*; do grep -q rad-secret "$f" && [ "$(stat -c %a "$f")" != 600 ] && echo "${f##*/}"; done)"
check "secrets not in the plan" "no" "$(grep -q rad-secret "$T/o/plan" && echo yes || echo no)"
conf_ok "enterprise"
if [ -n "$CONFCHECK" ]; then
	"$CONFCHECK" "$T/o/bss-bcawl3.conf" "$T/o/bss-bcawl1.conf" "$T/o/bss-bcawl3-1.conf" > "$T/cc" 2>&1
	# akm bits (src/common/defs.h): IEEE8021X 0x1, IEEE8021X_SHA256 0x80
	check "hostapd reads the AKM/PMF the generator meant" "akm=0x1/mfp=0 akm=0x80/mfp=2 akm=0x81/mfp=1" \
		"$(grep -o 'akm=0x[0-9a-f]*/mfp=[0-9]' "$T/cc" | tr '\n' ' ' | sed 's/ $//')"
	# negative controls: hostapd must refuse 802.1X with no server, PMF
	# optional on 6 GHz, and an unparsable server address
	sed '/^auth_server_addr=/d' "$T/o/bss-bcawl3.conf" > "$T/bad4.conf"
	sed 's/^ieee80211w=2$/ieee80211w=1/' "$T/o/bss-bcawl2.conf" > "$T/bad5.conf"
	sed 's/^auth_server_addr=.*/auth_server_addr=radius.example/' "$T/o/bss-bcawl3.conf" > "$T/bad6.conf"
	check "hostapd refuses 802.1X without a server, PMF optional on 6 GHz, a host name" "FAIL FAIL FAIL" \
		"$("$CONFCHECK" "$T/bad4.conf" "$T/bad5.conf" "$T/bad6.conf" 2>/dev/null | grep -E '^(OK|FAIL) ' | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ $//')"
fi
cp "$T/slots" "$T/slots.keep"
refuse1() {	# name, then the eap() args
	nm=$1; shift; eap "$@" > "$T/r"; refuse "$nm" "$T/r"
}
refuse1 "wpa2-eap on 6 GHz" 1 a wpa2-eap "5gl 6g" 5 192.0.2.10 secret1
refuse1 "eap without radius_server" 1 a wpa3-eap 2g 5 "" secret1
refuse1 "eap without radius_secret" 1 a wpa3-eap 2g 5 192.0.2.10 ""
refuse1 "eap with a host name" 1 a wpa3-eap 2g 5 radius.example secret1
refuse1 "eap with 0.0.0.0" 1 a wpa3-eap 2g 5 0.0.0.0 secret1
refuse1 "eap with a multicast server" 1 a wpa3-eap 2g 5 224.0.0.1 secret1
refuse1 "eap with an IPv6 multicast server" 1 a wpa3-eap 2g 5 ff02::1 secret1
refuse1 "eap with an IPv6 link-local server" 1 a wpa3-eap 2g 5 fe80::1 secret1
refuse1 "eap with a bad IPv6 address" 1 a wpa3-eap 2g 5 2001:db8::1::2 secret1
refuse1 "eap with a leading-zero octet" 1 a wpa3-eap 2g 5 192.0.2.010 secret1
refuse1 "radius_port 0" 1 a wpa3-eap 2g 5 192.0.2.10 secret1 radius_port=0
refuse1 "radius_port 65536" 1 a wpa3-eap 2g 5 192.0.2.10 secret1 radius_port=65536
refuse1 "eap with a passphrase" 1 a wpa3-eap 2g 5 192.0.2.10 secret1 passphrase=password1
refuse1 "accounting port without server" 1 a wpa3-eap 2g 5 192.0.2.10 secret1 radius_acct_port=1813
refuse1 "secret with a trailing space" 1 a wpa3-eap 2g 5 192.0.2.10 'secret1 '
refuse1 "secret of 129 characters" 1 a wpa3-eap 2g 5 192.0.2.10 "$(printf '%0129d' 0)"
{ net 1 a sae password1 2g 5; printf 'radius_server=192.0.2.10\n'; } > "$T/r"; refuse "radius_* on an SAE network" "$T/r"
eap 1 a wpa3-eap 2g 5 radius.example 'Very-Secret-X' > "$T/r"; printf 'radius_acct_secret=Acct-Secret-Y \n' >> "$T/r"; gen "$T/r"
check "a refused list never echoes a RADIUS secret" "1 no" \
	"$? $(grep -qE 'Very-Secret-X|Acct-Secret-Y' "$T/err" && echo yes || echo no)"
eap 1 a wpa3-eap 2g 5 192.0.2.10 'Very-Secret-X' > "$T/r"; gen "$T/r"
check "an accepted list never prints a RADIUS secret" "0 " "$? $(cat "$T/err")"
cp "$T/slots" "$T/slots.e192"
# [MLO-SEC Enterprise] WPA3-Enterprise 192-bit: Suite-B-192, GCMP-256, BIP-GMAC-256, PMF required
{ eap 53 corp192 wpa3-eap-192 "2g 6g" 53 192.0.2.10 rad-secret-53; } > "$T/e192"
rm -f "$T/slots"; gen "$T/e192"
check "wpa3-eap-192: accepted on 2.4 and 6 GHz; WPA-EAP-SUITE-B-192, GCMP-256, BIP-GMAC-256, PMF required, 802.1X" "0 yes yes yes yes yes yes yes yes yes" \
	"$? $(has bcawl3 wpa_key_mgmt=WPA-EAP-SUITE-B-192) $(has bcawl2 wpa_key_mgmt=WPA-EAP-SUITE-B-192) $(has bcawl3 rsn_pairwise=GCMP-256) $(has bcawl2 rsn_pairwise=GCMP-256) $(has bcawl3 group_mgmt_cipher=BIP-GMAC-256) $(has bcawl3 ieee80211w=2) $(has bcawl2 ieee80211w=2) $(has bcawl3 ieee8021x=1) $(has bcawl2 auth_server_addr=192.0.2.10)"
conf_ok "wpa3-eap-192"
{ eap 1 a wpa3-eap-192 2g 5 192.0.2.10 secret1 passphrase=password1; } > "$T/e192p"; rm -f "$T/slots"; gen "$T/e192p"
check "wpa3-eap-192 with a passphrase: refused" "1 yes" "$? $(grep -qF 'takes no passphrase' "$T/err" && echo yes || echo no)"
cp "$T/slots.e192" "$T/slots"

# ---- 10. max_clients, both ways (the awk string-truth trap: a key cut out
# of a line is a string, "0" is true; every numeric key is stored as v + 0) ----
cp "$T/slots" "$T/slots.keep"
{ net 1 a sae password1 "2g 5gl" 1; printf 'max_clients=1\n'; net 2 b sae password2 "2g" 2; } > "$T/m1"
rm -f "$T/slots"; gen "$T/m1"; check "max_clients=1: accepted" 0 $?
check "max_clients=1 -> max_num_sta=1 on both of its BSSes, none on the other network" "yes yes no" \
	"$(has bcawl3 max_num_sta=1) $(has bcawl0 max_num_sta=1) $(grep -q '^max_num_sta' "$T/o/sec-bcawl3-1" && echo yes || echo no)"
check "max_clients=1 also in the single-BSS config (ADD bss_config)" "1" "$(grep -c '^max_num_sta=1$' "$T/o/bss-bcawl0.conf")"
{ net 1 a sae password1 2g 1; printf 'max_clients=2007\n'; } > "$T/m2"
rm -f "$T/slots"; gen "$T/m2"; check "max_clients=2007 (the limit) -> max_num_sta=2007" "0 yes" "$? $(has bcawl3 max_num_sta=2007)"
conf_ok "max_clients"
for v in 0 2008 012 x -1; do
	{ net 1 a sae password1 2g 1; printf 'max_clients=%s\n' "$v"; } > "$T/r"; refuse "max_clients=$v" "$T/r"
done

# ---- 10b. airtime policy (hostapd CONFIG_AIRTIME_POLICY) ----
hdr_has() { grep -qx "$2" "$T/o/hdr-$1" && echo yes || echo no; }
{ printf 'radio=2g\nairtime=1\n'; net 1 a sae password1 "2g 5gl" 1
  printf 'airtime_sta_weight=02:00:5E:00:53:01 768\nairtime_sta_weight=02:00:5e:00:53:02 256\n'; } > "$T/a1"
rm -f "$T/slots"; gen "$T/a1"; check "airtime=1 + two station weights: accepted" 0 $?
check "airtime=1 -> airtime_mode=1 on that radio only" "yes no" "$(hdr_has bcawl3 airtime_mode=1) $(grep -q '^airtime_mode' "$T/o/hdr-bcawl0" && echo yes || echo no)"
check "station weights rendered (MAC lower case), in order" "airtime_sta_weight=02:00:5e:00:53:01 768|airtime_sta_weight=02:00:5e:00:53:02 256" \
	"$(grep '^airtime_sta_weight=' "$T/o/sec-bcawl3" | tr '\n' '|' | sed 's/|$//')"
check "no airtime line on the radio whose airtime is off" "" "$(grep '^airtime' "$T/o/sec-bcawl0")"
check "airtime=1 without airtime_weight: no airtime_bss_weight" "no" "$(grep -q '^airtime_bss_weight' "$T/o/sec-bcawl3" && echo yes || echo no)"
check "the single-BSS config carries the mode and the weights" "1 2" \
	"$(grep -c '^airtime_mode=1$' "$T/o/bss-bcawl3.conf") $(grep -c '^airtime_sta_weight=' "$T/o/bss-bcawl3.conf")"
conf_ok "airtime static"
# the string-truth trap, both ways: airtime=0 and airtime_limit=0 must render NOTHING
{ printf 'radio=2g\nairtime=0\n'; net 1 a sae password1 2g 1; printf 'airtime_weight=5\nairtime_limit=0\n'; } > "$T/a0"
rm -f "$T/slots"; gen "$T/a0"; check "airtime=0: accepted" 0 $?
check "airtime=0 -> no airtime_mode, no airtime_* in the section" "no " \
	"$(hdr_has bcawl3 airtime_mode=0) $(grep '^airtime' "$T/o/sec-bcawl3" "$T/o/hdr-bcawl3")"
{ printf 'radio=2g\nairtime=3\n'; net 1 a sae password1 2g 1; printf 'airtime_weight=3\nairtime_limit=1\n'
  net 2 b sae password2 2g 2; printf 'airtime_limit=0\n'; } > "$T/a3"
rm -f "$T/slots"; gen "$T/a3"; check "airtime=3, two networks: accepted" 0 $?
check "airtime=3 -> airtime_mode=3" "yes" "$(hdr_has bcawl3 airtime_mode=3)"
check "airtime_weight=3 airtime_limit=1 -> bss weight 3, limited" "yes yes" "$(has bcawl3 airtime_bss_weight=3) $(has bcawl3 airtime_bss_limit=1)"
check "airtime_limit=0 -> not limited; no weight given -> airtime_bss_weight=1 (needed in 2|3)" "no yes" \
	"$(has bcawl3-1 airtime_bss_limit=1) $(has bcawl3-1 airtime_bss_weight=1)"
conf_ok "airtime limit"
rm -f "$T/slots"; gen "$T/a0"	# the refusals below compare the slot file with this one-network state
for v in 4 -1 x 01; do
	{ printf 'radio=2g\nairtime=%s\n' "$v"; net 1 a sae password1 2g 1; } > "$T/r"; refuse "airtime=$v" "$T/r"
done
for v in 0 1001 x 07; do
	{ net 1 a sae password1 2g 1; printf 'airtime_weight=%s\n' "$v"; } > "$T/r"; refuse "airtime_weight=$v" "$T/r"
done
{ net 1 a sae password1 2g 1; printf 'airtime_limit=2\n'; } > "$T/r"; refuse "airtime_limit=2" "$T/r"
for v in "02:00:5e:00:53:01" "02:00:5e:00:53:01 0" "02:00:5e:00:53:01 65536" "03:00:5e:00:53:01 5" "02:00:5e:00:53 5" "02:00:5e:00:53:01 5 6"; do
	{ net 1 a sae password1 2g 1; printf 'airtime_sta_weight=%s\n' "$v"; } > "$T/r"; refuse "airtime_sta_weight=$v" "$T/r"
done
{ net 1 a sae password1 2g 1; printf 'airtime_sta_weight=02:00:5e:00:53:01 5\nairtime_sta_weight=02:00:5E:00:53:01 6\n'; } > "$T/r"
refuse "one station weighted twice" "$T/r"
{ net 1 a sae password1 2g 1; i=0; while [ $i -lt 65 ]; do printf 'airtime_sta_weight=02:00:5e:00:%02x:%02x 5\n' $((i / 256)) $((i % 256)); i=$((i + 1)); done; } > "$T/r"
refuse "65 station weights in one network" "$T/r"

# ---- 10a2. blocked clients (block=, lane clients): every BSS gets its deny file ----
{ net 1 a sae password1 "2g 5gl" 1; printf 'block=02:00:5E:00:53:01\nblock=02:00:5e:00:53:02\n'; net 2 b sae password2 2g 2; } > "$T/b1"
rm -f "$T/slots"; gen "$T/b1"; check "block: two blocked clients: accepted" 0 $?
check "block: deny_mac_file on every BSS of both networks (OUTDIR/deny-<if>)" "yes yes yes" \
	"$(has bcawl3 "deny_mac_file=$T/o/deny-bcawl3") $(has bcawl0 "deny_mac_file=$T/o/deny-bcawl0") $(has bcawl3-1 "deny_mac_file=$T/o/deny-bcawl3-1")"
check "block: the lists, lower case, in order; network 2's empty" "02:00:5e:00:53:01|02:00:5e:00:53:02 02:00:5e:00:53:01|02:00:5e:00:53:02 0" \
	"$(tr '\n' '|' < "$T/o/deny-bcawl3" | sed 's/|$//') $(tr '\n' '|' < "$T/o/deny-bcawl0" | sed 's/|$//') $(wc -c < "$T/o/deny-bcawl3-1" | tr -d ' ')"
check "block: macaddr_acl stays 0 (no line): deny mode" "" "$(grep '^macaddr_acl' "$T/o/sec-bcawl3" "$T/o/sec-bcawl0")"
check "block: the single-BSS config carries it too" "1" "$(grep -c "^deny_mac_file=$T/o/deny-bcawl3-1$" "$T/o/bss-bcawl3-1.conf")"
s1=$(grep -v '^#' "$T/o/sec-bcawl3" | cksum)
{ net 1 a sae password1 "2g 5gl" 1; printf 'block=02:00:5e:00:53:03\n'; net 2 b sae password2 2g 2; } > "$T/b2"
gen "$T/b2"
check "block: another list changes the file, never the BSS config (no restart)" "same 02:00:5e:00:53:03" \
	"$([ "$(grep -v '^#' "$T/o/sec-bcawl3" | cksum)" = "$s1" ] && echo same || echo changed) $(cat "$T/o/deny-bcawl3")"
check "block: the plan's BSS checksums do not move with the list" "same" \
	"$(gen "$T/b1"; awk '$1 == "bss" { print $10 }' "$T/o/plan" > "$T/ck1"; gen "$T/b2"; awk '$1 == "bss" { print $10 }' "$T/o/plan" | cmp -s - "$T/ck1" && echo same || echo changed)"
check "block: feature block, block_mlo, client_move 1 (gt-be98-wifi-steer move)" "3" "$($SH "$G" -F | grep -c '^feature \(block\|block_mlo\|client_move\) 1$')"
{ printf 'country=DE\n'; net 1 a sae password1 "2g 5gh 6g" 1; printf 'mld_ap=1\nblock=02:00:5e:00:53:01\n'; } > "$T/b4"; rm -f "$T/slots"; gen "$T/b4" -c -M 1
check "block: on a multi-link network every link names the one list of its MLD, the plain BSS its own" "0 2 yes 02:00:5e:00:53:01 02:00:5e:00:53:01" \
	"$? $(cat "$T"/o/sec-*-mld0 | grep -cxF "deny_mac_file=$T/o/deny-mld0") $(has bcawl3 "deny_mac_file=$T/o/deny-bcawl3") $(cat "$T/o/deny-mld0") $(cat "$T/o/deny-bcawl3")"
check "block: no BSS of the box is open to the client that the only network blocks (the placeholders have its password)" "yes 0" \
	"$(grep -qs '^ssid=gt-be98-mlo-' "$T"/o/sec-* && echo yes || echo 'no placeholder') $(for f in "$T"/o/deny-*; do grep -qx 02:00:5e:00:53:01 "$f" || echo "$f"; done | wc -l | tr -d ' ')"
conf_ok "block"
{ net 1 a owe-transition - "2g 5gl" 1; printf 'block=02:00:5e:00:53:01\n'; net 2 b sae password2 2g 2; } | grep -v '^passphrase=-$' > "$T/b5"; rm -f "$T/slots"; gen "$T/b5"
check "block: owe-transition: the hidden OWE BSS has the list too, network 2 none" "0 4 1" \
	"$? $(grep -lx 02:00:5e:00:53:01 "$T"/o/deny-* | wc -l | tr -d ' ') $(for f in "$T"/o/deny-*; do [ -s "$f" ] || echo; done | wc -l | tr -d ' ')"
rm -f "$T/slots"; gen "$T/a0"
printf 'network=5 name=x vlan=5\n' > "$T/objs5"
{ printf 'country=DE\nstation=5gl\nssid=up\nsecurity=sae\npassphrase=saepassword1\nrepeater=ap\nvlan=5\n'; net 1 a sae password1 2g 1; echo block=02:00:5e:00:53:01; net 2 b sae password2 2g 5; echo block=02:00:5e:00:53:02; } > "$T/b6"
rm -f "$T/slots"; gen "$T/b6" -c -L "$T/objs5"; check "block: the repeater's own AP has the list of the network it leads into, not another's" "0 02:00:5e:00:53:02" \
	"$? $(cat $(grep -l '^ssid=up$' "$T"/o/sec-bcawl0* | sed 's,/sec-,/deny-,'))"
# only these devices (allow=): hostapd's accept list on every BSS block= covers; nothing of it without the key
al() { tr '\n' '|' < "$T/o/allow-$1" | sed 's/|$//'; }
{ net 1 a sae password1 "2g 5gl" 1; printf 'allow=02:00:5E:00:53:01\nallow=02:00:5e:00:53:02\n'; net 2 b sae password2 2g 2; } > "$T/w1"
rm -f "$T/slots"; gen "$T/w1"; check "allow: two devices, lower case, in order, on both BSSes of network 1; the mode and the file in both configs" \
	"0 02:00:5e:00:53:01|02:00:5e:00:53:02 02:00:5e:00:53:01|02:00:5e:00:53:02 yes yes yes yes" \
	"$? $(al bcawl3) $(al bcawl0) $(has bcawl3 macaddr_acl=1) $(has bcawl3 "accept_mac_file=$T/o/allow-bcawl3") $(has bcawl0 macaddr_acl=1) $(has bcawl0 "accept_mac_file=$T/o/allow-bcawl0")"
check "allow: network 2 has no list and no mode (its single-BSS config neither)" "0 no" "$(cat "$T/o/sec-bcawl3-1" "$T/o/bss-bcawl3-1.conf" | grep -c '^macaddr_acl\|^accept_mac') $([ -e "$T/o/allow-bcawl3-1" ] && echo yes || echo no)"
conf_ok "allow"
awk '$1 == "bss" { print $10 }' "$T/o/plan" > "$T/ck1"
{ net 1 a sae password1 "2g 5gl" 1; printf 'allow=02:00:5e:00:53:03\n'; net 2 b sae password2 2g 2; } > "$T/w2"; gen "$T/w2"
check "allow: another list changes the file, no BSS (no restart)" "02:00:5e:00:53:03 same" "$(al bcawl3) $(awk '$1 == "bss" { print $10 }' "$T/o/plan" | cmp -s - "$T/ck1" && echo same || echo changed)"
{ net 1 a sae password1 "2g 5gl" 1; net 2 b sae password2 2g 2; } > "$T/w2"; gen "$T/w2"
check "allow: the last one gone: another BSS config, the old file gone" "changed no" "$(awk '$1 == "bss" { print $10 }' "$T/o/plan" | cmp -s - "$T/ck1" && echo same || echo changed) $([ -e "$T/o/allow-bcawl3" ] && echo yes || echo no)"
{ net 1 a sae password1 2g 1; printf 'allow=02:00:5e:00:53:01\nblock=02:00:5e:00:53:01\nallow=02:00:5e:00:53:02\n'; } > "$T/w2"; rm -f "$T/slots"; gen "$T/w2"
check "allow: a device that is blocked too stays out (hostapd asks the accept list first)" "0 02:00:5e:00:53:02 02:00:5e:00:53:01" "$? $(al bcawl3) $(cat "$T/o/deny-bcawl3")"
{ net 1 a sae password1 2g 1; printf 'allow=02:00:5e:00:53:01\nblock=02:00:5e:00:53:01\n'; } > "$T/w2"; rm -f "$T/slots"; gen "$T/w2"
check "allow: the only one blocked: an empty list, the mode stays (nobody, not everybody)" "0 0 yes" "$? $(wc -c < "$T/o/allow-bcawl3" | tr -d ' ') $(has bcawl3 macaddr_acl=1)"
{ printf 'country=DE\n'; net 1 a sae password1 "2g 5gh 6g" 1; printf 'mld_ap=1\nallow=02:00:5e:00:53:01\n'; } > "$T/w4"; rm -f "$T/slots"; gen "$T/w4" -c -M 1
check "allow: a multi-link network: both links, the plain BSS and the placeholders (they have its password): no BSS without it" "0 2 yes 0 02:00:5e:00:53:01" \
	"$? $(cat "$T"/o/sec-*-mld0 | grep -cxF "accept_mac_file=$T/o/allow-mld0") $(grep -qs '^ssid=gt-be98-mlo-' "$T"/o/sec-* && echo yes || echo 'no placeholder') $(grep -L '^macaddr_acl=1$' "$T"/o/sec-* | wc -l | tr -d ' ') $(cat "$T"/o/allow-* | sort -u)"
{ net 1 a owe-transition - "2g 5gl" 1; printf 'allow=02:00:5e:00:53:01\n'; net 2 b sae password2 2g 2; } | grep -v '^passphrase=-$' > "$T/w5"; rm -f "$T/slots"; gen "$T/w5"
check "allow: owe-transition: the hidden OWE BSS has the list too, network 2 none" "0 4 1" "$? $(cat "$T"/o/allow-* | grep -cx 02:00:5e:00:53:01) $(grep -L '^macaddr_acl=1$' "$T"/o/sec-* | wc -l | tr -d ' ')"
rep() { printf 'country=DE\nstation=5gl\nssid=up\nsecurity=sae\npassphrase=saepassword1\nrepeater=ap\nvlan=5\n'; net 1 a sae password1 2g 1; echo allow=02:00:5e:00:53:09; net 2 b sae password2 2g 5; echo allow=02:00:5e:00:53:02; net 3 c sae password3 2g 5; [ -z "$1" ] || echo "$1"; }
rap() { rm -f "$T/slots"; gen "$T/w6" -c -L "$T/objs5" ${1:-}; echo "$? $(r=$(grep -l '^ssid=up$' "$T"/o/sec-bcawl0* | sed 's,/sec-,/allow-,'); [ -e "$r" ] && tr '\n' '|' < "$r" || echo none)"; }
rep allow=02:00:5e:00:53:03 > "$T/w6"; check "allow: the repeater's own AP, all networks of its bridge have a list: theirs together, not network 1's" "0 02:00:5e:00:53:02|02:00:5e:00:53:03|" "$(rap)"
rep "" > "$T/w6"; check "allow: ... one of them is open to everybody: so is the AP" "0 none" "$(rap)"
rep allow=junk > "$T/w6"; check "allow: ... a list of them that cannot be read opens nothing" "0 02:00:5e:00:53:02|" "$(rap -S)"
rm -f "$T/slots"; gen "$T/a0"
check "allow: feature allow 1" 1 "$($SH "$G" -F | grep -c '^feature allow 1$')"
{ net 1 a sae password1 2g 1; echo allow=02:00:5e:00:53; net 2 b sae password2 2g 2; } > "$T/w7"; rm -f "$T/slots"; gen "$T/w7" -S
check "allow: a value that cannot be read: the network is off with -S, the other runs" "0 1 1" "$? $(grep -c '^skipped 1$' "$T/o/plan") $(grep -c '^bss ' "$T/o/plan")"
rm -f "$T/slots"; gen "$T/a0"
{ net 1 a psk2sae password1 2g 1; printf 'wps=1\nallow=02:00:5e:00:53:01\n'; } > "$T/w8"; rm -f "$T/slots"; gen "$T/w8"
check "allow + wps: said that the device must be on the list" "0 1" "$? $(grep -c 'allow=: a device that joins by WPS or a QR code must be on the list too' "$T/err")"
rm -f "$T/slots"; gen "$T/a0"
for v in "" "03:00:5e:00:53:01" "02:00:5e:00:53" "nomac" "02:00:5e:00:53:01 x"; do
	{ net 1 a sae password1 2g 1; printf 'allow=%s\n' "$v"; } > "$T/r"; refuse "allow=$v" "$T/r"
done
{ net 1 a sae password1 2g 1; printf 'allow=02:00:5e:00:53:01\nallow=02:00:5E:00:53:01\n'; } > "$T/r"; refuse "one device allowed twice" "$T/r"
macs() { i=0; while [ $i -lt "$1" ]; do printf 'allow=02:00:5e:00:%02x:%02x\n' $((i / 256)) $((i % 256)); i=$((i + 1)); done; }
{ net 1 a sae password1 2g 1; macs 65; } > "$T/r"; refuse "65 allowed devices in one network" "$T/r"
{ net 1 a sae password1 2g 1; macs 64; } > "$T/b3"; rm -f "$T/slots"; gen "$T/b3"; check "64 allowed devices: accepted, 64 lines" "0 64" "$? $(wc -l < "$T/o/allow-bcawl3" | tr -d ' ')"
rm -f "$T/slots"; gen "$T/a0"
# a key of a later system: opt_* restricts nothing and is left out with a warning; any other keeps its network off
{ net 1 a sae password1 2g 1; printf 'opt_later=SECRETvalue\nblock=02:00:5e:00:53:01\n'; net 2 b sae password2 2g 2; } > "$T/o1"
for f in "" -S; do rm -f "$T/slots"; gen "$T/o1" $f; echo "$? $(grep -c '^ssid=[ab]$' "$T/o/sec-bcawl3" "$T/o/sec-bcawl3-1" | sed 's/.*://' | tr '\n' ' ')$(cat "$T/o/deny-bcawl3") $(grep -c 'warning: network 1: opt_later ignored' "$T/err") $(grep -c SECRET "$T/err")"; done > "$T/o1.out"
check "a later opt_ key: both networks run, the list stays, one warning without the value; with and without -S" \
	"0 1 1 02:00:5e:00:53:01 1 0|0 1 1 02:00:5e:00:53:01 1 0|" "$(tr '\n' '|' < "$T/o1.out")"
for k in later optlater opt_ opt_La.ter xopt_later; do sed "s/^opt_later=/$k=/" "$T/o1" > "$T/o2"; rm -f "$T/slots"; gen "$T/o2" -S; printf '%s ' "$? $(grep -c '^skipped 1$' "$T/o/plan")"; done > "$T/o2.out"
check "any other later key: the network is skipped with -S (later, optlater, opt_, opt_La.ter, xopt_later)" "0 1 0 1 0 1 0 1 0 1 " "$(cat "$T/o2.out")"
rm -f "$T/slots"; gen "$T/a0"
{ net 1 a sae password1 2g 1; echo later=1; } > "$T/r"; refuse "a later key that is not opt_, without -S" "$T/r"
for v in "03:00:5e:00:53:01" "02:00:5e:00:53" "nomac" "02:00:5e:00:53:01 x"; do
	{ net 1 a sae password1 2g 1; printf 'block=%s\n' "$v"; } > "$T/r"; refuse "block=$v" "$T/r"
done
{ net 1 a sae password1 2g 1; printf 'block=02:00:5e:00:53:01\nblock=02:00:5E:00:53:01\n'; } > "$T/r"; refuse "one client blocked twice" "$T/r"
{ net 1 a sae password1 2g 1; i=0; while [ $i -lt 65 ]; do printf 'block=02:00:5e:00:%02x:%02x\n' $((i / 256)) $((i % 256)); i=$((i + 1)); done; } > "$T/r"
refuse "65 blocked clients in one network" "$T/r"
{ net 1 a sae password1 2g 1; i=0; while [ $i -lt 64 ]; do printf 'block=02:00:5e:00:%02x:%02x\n' $((i / 256)) $((i % 256)); i=$((i + 1)); done; } > "$T/b3"
rm -f "$T/slots"; gen "$T/b3"; check "64 blocked clients: accepted, 64 lines" "0 64" "$? $(wc -l < "$T/o/deny-bcawl3" | tr -d ' ')"
rm -f "$T/slots"; gen "$T/a0"

# ---- 10b1. rate limits (rate_down/rate_up/rate_sta -> plan rate/ratesta, per BSS) ----
plan_rate() { awk '$1 == "rate" || $1 == "ratesta"' "$T/o/plan" | tr '\n' '|' | sed 's/|$//'; }
{ net 1 a sae password1 "2g 5gl" 1; printf 'rate_down=20000\nrate_up=5000\nrate_sta=02:00:5E:00:53:01 4000 0\nrate_sta=02:00:5e:00:53:02 0 1000\n'
  net 2 b sae password2 2g 2; } > "$T/rl"
rm -f "$T/slots"; gen "$T/rl"; check "rate_down/rate_up + two rate_sta: accepted" 0 $?
check "rate + ratesta lines on each BSS of network 1 (MAC lower case, in order), none for network 2" \
	"rate bcawl3 20000 5000|ratesta bcawl3 02:00:5e:00:53:01 4000 0|ratesta bcawl3 02:00:5e:00:53:02 0 1000|rate bcawl0 20000 5000|ratesta bcawl0 02:00:5e:00:53:01 4000 0|ratesta bcawl0 02:00:5e:00:53:02 0 1000" \
	"$(plan_rate)"
check "rate limits write nothing into hostapd's configs" "" "$(grep -h '^rate' "$T"/o/sec-* "$T"/o/hdr-*)"
{ net 1 a sae password1 2g 1; printf 'rate_sta=02:00:5e:00:53:01 64 0\n'; } > "$T/rl"
rm -f "$T/slots"; gen "$T/rl"; check "rate_sta alone (no network cap): accepted" 0 $?
check "rate_sta alone -> rate line with 0 0, then the station" "rate bcawl3 0 0|ratesta bcawl3 02:00:5e:00:53:01 64 0" "$(plan_rate)"
{ net 1 a sae password1 2g 1; printf 'rate_down=0\nrate_up=0\n'; } > "$T/rl"
rm -f "$T/slots"; gen "$T/rl"; check "rate_down=0 rate_up=0: accepted" 0 $?
check "rate_down=0 rate_up=0 (the string-truth trap): no rate line" "" "$(plan_rate)"
for v in 63 10000001 x 064 -5; do
	{ net 1 a sae password1 2g 1; printf 'rate_down=%s\n' "$v"; } > "$T/r"; refuse "rate_down=$v" "$T/r"
	{ net 1 a sae password1 2g 1; printf 'rate_up=%s\n' "$v"; } > "$T/r"; refuse "rate_up=$v" "$T/r"
done
for v in "02:00:5e:00:53:01 0 0" "02:00:5e:00:53:01 63 0" "02:00:5e:00:53:01 100" "03:00:5e:00:53:01 100 100" "02:00:5e:00:53:01 100 100 1"; do
	{ net 1 a sae password1 2g 1; printf 'rate_sta=%s\n' "$v"; } > "$T/r"; refuse "rate_sta=$v" "$T/r"
done
{ net 1 a sae password1 2g 1; printf 'rate_sta=02:00:5e:00:53:01 100 0\nrate_sta=02:00:5E:00:53:01 200 0\n'; } > "$T/r"
refuse "one station rate-limited twice" "$T/r"
{ net 1 a sae password1 2g 1; printf 'wds=1\nrate_down=1000\n'; } > "$T/r"; refuse "rate_down on a wds=1 network" "$T/r"
{ net 1 a sae password1 2g 1; i=0; while [ $i -lt 65 ]; do printf 'rate_sta=02:00:5e:00:%02x:%02x 100 0\n' $((i / 256)) $((i % 256)); i=$((i + 1)); done; } > "$T/r"
refuse "65 rate_sta in one network" "$T/r"

# ---- 10b2. OWE: no PMKSA caching (open-wifi ledger FSEC-N2) ----
{ printf 'network=1\nssid=o\nsecurity=owe\nbands=2g 6g\nvlan=1\n'
  printf 'network=2\nssid=oo\nsecurity=open-owe\nbands=2g 6g\nvlan=2\n'
  net 3 s sae password3 "2g 6g" 3; net 4 p psk2 password4 2g 4; } > "$T/ow"
rm -f "$T/slots"; gen "$T/ow"; check "owe, open-owe, sae, psk2: accepted" 0 $?
ifo() { awk -v n="$1" -v d="$2" '$1 == "bss" && $5 == n && $2 == d { print $3 }' "$T/o/plan"; }
check "OWE (2g, 6g) and open-owe on 6 GHz (OWE there): disable_pmksa_caching=1" "yes yes yes" \
	"$(has "$(ifo 1 bcawl3)" disable_pmksa_caching=1) $(has "$(ifo 1 bcawl2)" disable_pmksa_caching=1) $(has "$(ifo 2 bcawl2)" disable_pmksa_caching=1)"
check "open-owe on 2.4 GHz (open), SAE, WPA2: no disable_pmksa_caching" "" \
	"$(grep -l '^disable_pmksa_caching' "$T/o/sec-$(ifo 2 bcawl3)" "$T/o/sec-$(ifo 3 bcawl3)" "$T/o/sec-$(ifo 3 bcawl2)" "$T/o/sec-$(ifo 4 bcawl3)" 2>/dev/null)"
check "the single-BSS config of an OWE BSS carries it too" 1 "$(grep -c '^disable_pmksa_caching=1$' "$T/o/bss-$(ifo 1 bcawl2).conf")"
conf_ok "owe pmksa"

# ---- 10b2b. security=owe-transition [OWE-TM]: the open BSS and its hidden OWE BSS on 2.4/5 GHz ----
owetm() { printf 'network=%s\nssid=%s\nsecurity=owe-transition\nbands=%s\nvlan=%s\n' "$1" "$2" "$3" "$4"; }
val() { sed -n "s/^$2=//p" "$T/o/sec-$1"; }
{ net 1 h psk2 password1 "2g 5gl" 1
  owetm 3 guest "2g 5gl 6g" 3; printf 'isolate=1\nmax_clients=20\nrate_down=5000\ndtim_period=3\n'; } > "$T/tm"
rm -f "$T/slots"; gen "$T/tm"; check "owe-transition: accepted, no warning" "0 " "$? $(cat "$T/err")"
check "owe-transition: an open and an OWE BSS on 2g and 5gl, one BSS on 6g (network 3 = its OWE)" \
	"bcawl3-1 3|bcawl3-2 200003|bcawl0-1 3|bcawl0-2 200003|bcawl2 3|" \
	"$(awk '$1 == "bss" && $5 != 1 { printf "%s %s|", $3, $5 }' "$T/o/plan")"
bssid_rules "owe-transition"
for d in bcawl3 bcawl0; do
	o=$(ifo 3 $d) h=$(ifo 200003 $d)
	check "owe-transition $d: the open BSS is open, visible, and names the OWE BSS (address, SSID guest_owe)" \
		"yes no $(bssid_of "$h") 67756573745f6f7765" "$(has "$o" wpa=0) $(has "$o" ignore_broadcast_ssid=1) $(val "$o" owe_transition_bssid) $(val "$o" owe_transition_ssid)"
	check "owe-transition $d: the OWE BSS is hidden, PMF required, no PMKSA caching, and names the open BSS (address, SSID guest)" \
		"yes yes yes yes $(bssid_of "$o") 6775657374" "$(has "$h" ignore_broadcast_ssid=1) $(has "$h" wpa_key_mgmt=OWE) $(has "$h" ieee80211w=2) $(has "$h" disable_pmksa_caching=1) $(val "$h" owe_transition_bssid) $(val "$h" owe_transition_ssid)"
	check "owe-transition $d: the OWE BSS has the settings of the network" "yes yes yes yes" \
		"$(has "$h" ssid=guest_owe) $(has "$h" ap_isolate=1) $(has "$h" max_num_sta=20) $(has "$h" dtim_period=3)"
	check "owe-transition $d: the rate limit is on both BSSes" "5000|5000|" \
		"$(awk -v o="$o" -v h="$h" '$1 == "rate" && ($2 == o || $2 == h) { printf "%s|", $3 }' "$T/o/plan")"
done
check "owe-transition 6g: OWE with its own SSID, visible, no transition element" "yes yes no 0" \
	"$(has bcawl2 wpa_key_mgmt=OWE) $(has bcawl2 ssid=guest) $(has bcawl2 ignore_broadcast_ssid=1) $(grep -c '^owe_transition' "$T/o/sec-bcawl2")"
check "owe-transition: both SSIDs on the bridge of the network, isolated" "net 1 brwifi1 1 0|net 3 brwifi3 3 1|net 200003 brwifi3 3 1|" "$(sh_net)"
conf_ok "owe-transition"
# the pair is sticky, and a rename of the network changes the element of the OWE BSS
cp "$T/o/plan" "$T/tmp1"; gen "$T/tm"
check "owe-transition: the same list again, the same plan" "" "$(diff "$T/tmp1" "$T/o/plan")"
sed 's/^ssid=guest$/ssid=visitors/' "$T/tm" > "$T/tm2"; gen "$T/tm2"
check "owe-transition: a rename reaches the element of the peer, and its checksum" "76697369746f7273 1" \
	"$(val "$(ifo 200003 bcawl3)" owe_transition_ssid) $(awk -v h="$(ifo 200003 bcawl3)" 'NR == FNR { if ($1 == "bss" && $3 == h) c = $10; next } $1 == "bss" && $3 == h { print (c != $10) }' "$T/tmp1" "$T/o/plan")"
# 6 GHz only, a long SSID, a taken name
rm -f "$T/slots"; owetm 4 g6 6g 4 > "$T/tm"; gen "$T/tm"
check "owe-transition on 6 GHz only: one OWE BSS, warned" "0 1 yes 1" "$? $(grep -c '^bss ' "$T/o/plan") $(has bcawl2 wpa_key_mgmt=OWE) $(grep -c 'rendered as OWE' "$T/err")"
rm -f "$T/slots"; owetm 4 a2345678901234567890123456789 2g 4 > "$T/tm"; gen "$T/tm"
check "owe-transition with a 29-byte SSID: the hashed name (8 bytes)" "0 1" "$? $(sed -n 's/^ssid=//p' "$T/o/sec-$(ifo 200004 bcawl3)" | grep -cE '^owe-[0-9a-f]{4}$')"
rm -f "$T/slots"; { owetm 4 g 2g 4; net 5 g_owe psk2 password5 2g 5; } > "$T/tm"; gen "$T/tm"
check "owe-transition: g_owe is a network of the list: the hashed name" "0 1" "$? $(sed -n 's/^ssid=//p' "$T/o/sec-$(ifo 200004 bcawl3)" | grep -cE '^owe-[0-9a-f]{4}$')"
# scheduled off: the pair leaves and returns together with the same sections; one sched line
rm -f "$T/slots"; { owetm 6 s 2g 6; printf 'schedule=daily@08:00-22:00\n'; net 7 t psk2 password7 2g 7; } > "$T/tm"
gen "$T/tm" -T "1 12:00"; cp "$T/o/sec-bcawl3" "$T/tms"; grep '^bss ' "$T/o/plan" > "$T/tmp1"
gen "$T/tm" -T "1 23:00"
check "owe-transition off, its open BSS the anchor: parked, its section unchanged (the radio is not restarted)" "park 2g bcawl3 bcawl3 6|net 6 off|0" \
	"$(grep '^park ' "$T/o/plan")|$(cat "$T/o/sched")|$(cmp -s "$T/tms" "$T/o/sec-bcawl3"; echo $?)"
check "owe-transition off: the OWE BSS is not rendered" "" "$(ifo 200006 bcawl3)"
gen "$T/tm" -T "2 12:00"; check "owe-transition on again: the same BSSes" "" "$(grep '^bss ' "$T/o/plan" | diff "$T/tmp1" -)"
# refused
rm -f "$T/slots"; { owetm 8 g 2g 8; printf 'hidden=1\n'; } > "$T/tm"; gen "$T/tm"; check "owe-transition with hidden=1: refused, named" "1 1" "$? $(grep -c 'hidden=1 refused with security owe-transition' "$T/err")"
{ owetm 8 g 2g 8; printf 'passphrase=password8\n'; } > "$T/tm"; gen "$T/tm"; check "owe-transition with a passphrase: refused, named" "1 1" "$? $(grep -c 'security owe-transition takes no passphrase' "$T/err")"
{ net 1 a psk2 password1 2g 1; net 2 b psk2 password2 2g 2; net 3 c psk2 password3 2g 3; owetm 4 g 2g 4; } > "$T/tm"
rm -f "$T/slots"; gen "$T/tm" -C 4; check "owe-transition as the 4th network of a 4-BSS radio: refused, says it counts twice" "1 1" "$? $(grep -c 'counts twice here' "$T/err")"
rm -f "$T/slots"; gen "$T/tm" -C 5; check "... and accepted at 5" 0 $?
rm -f "$T/slots"

# ---- 10b3. DFS channels need the country (IEEE 802.11h); soak 1102-1259:
# 5gh ch100 without a country never started ----
{ printf 'radio=5gh\nchannel=100\nwidth=20\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/d0"
rm -f "$T/slots"; gen "$T/d0" -c; check "5gh ch100, no country= (D20 default FR) + -c: no warning, country_code=FR + 11d + 11h" "0 no yes yes yes" \
	"$? $(grep -q 'DFS (radar)' "$T/err" && echo yes || echo no) $(hdr_has bcawl1 country_code=FR) $(hdr_has bcawl1 ieee80211d=1) $(hdr_has bcawl1 ieee80211h=1)"
conf_ok "5gh ch100, default country"
rm -f "$T/slots"; gen "$T/d0"; check "5gh ch100 without -c (no regdb): warned, no ieee80211h" "0 yes no" \
	"$? $(grep -q '5gh: channel 100 is a DFS (radar) channel and the regulatory database is not loaded' "$T/err" && echo yes || echo no) $(hdr_has bcawl1 ieee80211h=1)"
check "5gl ch36 (not DFS): no warning" "no" "$(grep -q '5gl: channel 36 is a DFS' "$T/err" && echo yes || echo no)"
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=20\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/d1"
rm -f "$T/slots"; gen "$T/d1" -c; check "5gh ch100 + country=DE + -c: no warning; country_code, 11d, 11h on 5gh" "0 no yes yes yes" \
	"$? $(grep -q 'DFS (radar)' "$T/err" && echo yes || echo no) $(hdr_has bcawl1 country_code=DE) $(hdr_has bcawl1 ieee80211d=1) $(hdr_has bcawl1 ieee80211h=1)"
conf_ok "5gh ch100 DFS with country"
if [ -n "$CONFCHECK" ]; then
	sed '/^\(country_code\|ieee80211d\)=/d' "$T/o/hostapd-bcawl1.conf" > "$T/d1-no11d.conf"
	"$CONFCHECK" "$T/d1-no11d.conf" > "$T/d1cc" 2>&1
	check "control: hostapd refuses ieee80211h without 11d/country (why the country is required)" "1 yes" \
		"$(grep -c '^FAIL ' "$T/d1cc") $(grep -q '802.11h without' "$T/d1cc" && echo yes || echo no)"
fi
# a radar's move stays in the radio's band: hostapd's DFS pick reads chanlist
# (run 1104-2058: 5gh ch100 -> radar during the CAC -> hostapd picked 36/80, 5gl's block)
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=80\n'; net 1 a sae password1 "2g 5gl 5gh 6g" 1; } > "$T/d3"
hcl() { [ -f "$T/o/hdr-$1" ] || { echo absent; return; }; grep '^chanlist=' "$T/o/hdr-$1" | tr '\n' ' ' | sed 's/ $//'; }
rm -f "$T/slots"; gen "$T/d3" -c
check "chanlist per 5 GHz radio: 5gh its own channels (DE, ETSI: no 116/80 weather block), 5gl its own, none on 2.4/6 (headers present)" \
	"0|chanlist=36-64|chanlist=100-112 132-144 149-177||" "$?|$(hcl bcawl0)|$(hcl bcawl1)|$(hcl bcawl3)|$(hcl bcawl2)"
conf_ok "chanlist on 5gl/5gh"
rm -f "$T/slots"; gen "$T/d1"; check "country=DE without -c (no regdb): warned" "0 yes" \
	"$? $(grep -q '5gh: channel 100 is a DFS (radar) channel and the regulatory database is not loaded' "$T/err" && echo yes || echo no)"
{ printf 'radio=5gh\nchannel=100\nmonitor=1\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/d2"
rm -f "$T/slots"; gen "$T/d2" -c; check "a monitor on ch100: no DFS warning" "no" "$(grep -q 'DFS (radar)' "$T/err" && echo yes || echo no)"

# ---- 10b3b. the 5 GHz-low default width (owner batch 1, 11-13): 160 MHz
# (36-64, centre 50) when the country is written (-c), 80 without it (52-64
# are DFS channels: hostapd disables them without ieee80211h); an explicit
# width= is kept, 5gh/2g keep 20, a monitor keeps 20 ----
r5() { grep -E '^(channel|ht_capab|vht_oper|vht_capab|he_oper_chwidth|he_oper_centr|eht_oper_chwidth|eht_oper_centr)' "$T/o/hdr-$1" | tr '\n' ' ' | sed 's/ $//'; }
B5='[SU-BEAMFORMER][SU-BEAMFORMEE][MU-BEAMFORMER]'
net 1 a sae password1 "5gl 5gh" 1 > "$T/w0"
rm -f "$T/slots"; gen "$T/w0" -c
check "5gl no width + -c: 160 MHz, centre 50, [VHT160], HE/EHT 160; no DFS warning" \
	"0|channel=36 ht_capab=[HT40+] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=50 vht_capab=$B5[VHT160] he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=50 eht_oper_chwidth=2 eht_oper_centr_freq_seg0_idx=50|no" \
	"$?|$(r5 bcawl0)|$(grep -q 'DFS (radar)' "$T/err" && echo yes || echo no)"
check "5gl default 160 + -c: country_code, 11d, 11h (the CAC of 52-64 runs)" "yes yes yes" \
	"$(hdr_has bcawl0 country_code=FR) $(hdr_has bcawl0 ieee80211d=1) $(hdr_has bcawl0 ieee80211h=1)"
check "5gh no width: still 20 MHz" "channel=100 vht_oper_chwidth=0 vht_capab=$B5 he_oper_chwidth=0 eht_oper_chwidth=0" "$(r5 bcawl1)"
conf_ok "5gl default 160"
rm -f "$T/slots"; gen "$T/w0"
check "5gl no width, no -c (no regdb): 80 MHz on 36-48 (UNII-1, non-DFS), no DFS warning for 5gl" \
	"0|channel=36 ht_capab=[HT40+] vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42 vht_capab=$B5 he_oper_chwidth=1 he_oper_centr_freq_seg0_idx=42 eht_oper_chwidth=1 eht_oper_centr_freq_seg0_idx=42|no" \
	"$?|$(r5 bcawl0)|$(grep -q 'radio 5gl: .*DFS (radar)' "$T/err" && echo yes || echo no)"
conf_ok "5gl default without -c"
# the user override: an explicit width (what the web UI writes) is kept
for w in 20 40 80 160; do
	{ printf 'radio=5gl\nchannel=36\nwidth=%s\n' "$w"; net 1 a sae password1 5gl 1; } > "$T/w1"
	rm -f "$T/slots"; gen "$T/w1" -c; printf '%s:%s ' "$w" "$(grep '^vht_oper_chwidth=' "$T/o/hdr-bcawl0")"
done > "$T/w1.out"
check "5gl explicit width kept with -c: 20/40 -> 0, 80 -> 1, 160 -> 2" \
	"20:vht_oper_chwidth=0 40:vht_oper_chwidth=0 80:vht_oper_chwidth=1 160:vht_oper_chwidth=2 " "$(cat "$T/w1.out")"
{ printf 'radio=5gl\nchannel=36\nwidth=160\n'; net 1 a sae password1 5gl 1; } > "$T/w2"
rm -f "$T/slots"; gen "$T/w2"; check "5gl explicit width=160 without -c: kept (the user's), warned (DFS block, no country)" "0 vht_oper_chwidth=2 yes" \
	"$? $(grep '^vht_oper_chwidth=' "$T/o/hdr-bcawl0") $(grep -q 'radio 5gl: the 160 MHz block of channel 36 (36-64) holds DFS' "$T/err" && echo yes || echo no)"
{ printf 'radio=5gl\nchannel=52\n'; net 1 a sae password1 5gl 1; } > "$T/w3"
rm -f "$T/slots"; gen "$T/w3" -c; check "5gl ch52 no width + -c: 160, centre 50" "0 channel=52 ht_capab=[HT40+] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=50" \
	"$? $(r5 bcawl0 | cut -d' ' -f1-4)"
for c in 36 40 44 48 52 56 60 64; do
	{ printf 'radio=5gl\nchannel=%s\n' "$c"; net 1 a sae password1 5gl 1; } > "$T/w4"
	rm -f "$T/slots"; gen "$T/w4" -c && printf '%s:%s ' "$c" "$(grep '^vht_oper_centr_freq_seg0_idx=' "$T/o/hdr-bcawl0" | cut -d= -f2)"
done > "$T/w4.out"
check "5gl default 160 on every 5gl channel: centre 50" "36:50 40:50 44:50 48:50 52:50 56:50 60:50 64:50 " "$(cat "$T/w4.out")"
{ printf 'radio=5gl\nmonitor=1\nchannel=36\n'; net 1 a sae password1 2g 1; } > "$T/w5"
rm -f "$T/slots"; gen "$T/w5" -c; check "5gl monitor no width: 20 MHz (unchanged)" "monitor 5gl bcawl0 5180 20 5180" "$(grep '^monitor ' "$T/o/plan")"

# ---- 10b3c. channel=auto: hostapd ACS (channel=acs_survey) on 2g/5gl/5gh,
# box-proven 1027-1233 (2.4 GHz ch 13, 5 GHz ch 48: ACS-COMPLETED, AP-ENABLED);
# refused on 6g (no survey there, open-wifi ACS-1) ----
ra() { grep -E '^(channel|acs_num_scans|ht_capab|vht_oper|he_oper_c|eht_oper_c|chanlist|ieee80211h)' "$T/o/hdr-$1" | tr '\n' ' ' | sed 's/ $//'; }
{ printf 'radio=2g\nchannel=auto\nradio=5gl\nchannel=auto\nradio=5gh\nchannel=auto\nwidth=80\n'; net 1 a sae password1 "2g 5gl 5gh" 1; } > "$T/acs1"
rm -f "$T/slots"; gen "$T/acs1" -c
check "auto + -c: accepted, no warning" "0|" "$?|$(cat "$T/err")"
check "2g auto: channel=acs_survey, acs_num_scans=2" "channel=acs_survey acs_num_scans=2" "$(ra bcawl3)"
check "5gl auto (default 160): acs_survey, [HT40+], chwidth 2 with NO centre index (ACS sets it), chanlist 36-64, 11h" \
	"channel=acs_survey ht_capab=[HT40+] vht_oper_chwidth=2 he_oper_chwidth=2 eht_oper_chwidth=2 chanlist=36-64 acs_num_scans=2 ieee80211h=1" "$(ra bcawl0)"
check "5gl auto 160: [VHT160]" "yes" "$(grep -q '^vht_capab=.*\[VHT160\]' "$T/o/hdr-bcawl0" && echo yes || echo no)"
check "5gh auto 80: acs_survey, chwidth 1, no centre index, its own chanlist (FR: no weather block)" \
	"channel=acs_survey ht_capab=[HT40+] vht_oper_chwidth=1 he_oper_chwidth=1 eht_oper_chwidth=1 chanlist=100-112 132-144 149-177 acs_num_scans=2 ieee80211h=1" "$(ra bcawl1)"
check "auto: no centre index line anywhere" "" "$(grep -l 'centr_freq_seg0_idx' "$T"/o/hdr-bcawl3 "$T"/o/hdr-bcawl0 "$T"/o/hdr-bcawl1 | tr '\n' ' ')"
conf_ok "channel=auto 2g/5gl/5gh"
{ printf 'radio=5gl\nchannel=auto\nwidth=40\nradio=5gh\nchannel=auto\nwidth=20\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/acs2"
rm -f "$T/slots"; gen "$T/acs2" -c
check "5gl auto 40: [HT40+], chwidth 0; 5gh auto 20: no ht_capab" \
	"channel=acs_survey ht_capab=[HT40+] vht_oper_chwidth=0 he_oper_chwidth=0 eht_oper_chwidth=0 chanlist=36-64 acs_num_scans=2 ieee80211h=1|channel=acs_survey vht_oper_chwidth=0 he_oper_chwidth=0 eht_oper_chwidth=0 chanlist=100-116 132-144 149-177 acs_num_scans=2 ieee80211h=1" \
	"$(ra bcawl0)|$(ra bcawl1)"
conf_ok "channel=auto 40/20"
# control: a numeric channel renders no ACS line
{ printf 'radio=2g\nchannel=11\nradio=5gl\nchannel=44\nwidth=80\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/acs3"
rm -f "$T/slots"; gen "$T/acs3" -c
check "control: numeric channels: no acs_ line, 2g channel=11, 5gl 44 with its centre" "0 1 channel=44 ht_capab=[HT40+] vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42" \
	"$(cat "$T"/o/hdr-* | grep -c acs_) $(grep -c '^channel=11$' "$T/o/hdr-bcawl3") $(ra bcawl0 | cut -d' ' -f1-4)"
# the last channel= of a radio block wins
{ printf 'radio=5gl\nchannel=auto\nchannel=44\nwidth=80\nradio=2g\nchannel=1\nchannel=auto\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/acs4"
rm -f "$T/slots"; gen "$T/acs4" -c
check "the last channel= wins: 5gl auto then 44 -> 44; 2g 1 then auto -> ACS" "channel=44|channel=acs_survey" \
	"$(grep '^channel=' "$T/o/hdr-bcawl0")|$(grep '^channel=' "$T/o/hdr-bcawl3")"
# without the country (no regdb): hostapd leaves the radar channels out
{ printf 'radio=5gl\nchannel=auto\nradio=5gh\nchannel=auto\nwidth=80\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/acs5"
rm -f "$T/slots"; gen "$T/acs5"
check "auto without -c: 5gl (default 80, 36-48 non-DFS) not warned; 5gh warned (every channel DFS); rc 0" "0 no yes" \
	"$? $(grep -q 'radio 5gl:.*DFS' "$T/err" && echo yes || echo no) $(grep -q 'radio 5gh: channel=auto: every channel of this radio is a DFS (radar) channel' "$T/err" && echo yes || echo no)"
{ printf 'radio=5gl\nchannel=auto\nwidth=160\n'; net 1 a sae password1 5gl 1; } > "$T/acs6"
rm -f "$T/slots"; gen "$T/acs6"
check "5gl auto width=160 without -c: warned (every 160 block holds DFS channels)" "0 yes" \
	"$? $(grep -q 'radio 5gl: channel=auto at 160 MHz: every block holds DFS (radar) channels' "$T/err" && echo yes || echo no)"
# 6 GHz: the width from op_class, no centre index, a PSC primary, the pick stays; only where the band ends at 93
a6() { grep -E '^(op_class|channel|acs_|he_oper|eht_oper|no_pri|#reacs)' "$T/o/hdr-bcawl2" 2>/dev/null | tr '\n' ' '; }
for w in 20 40 80 160 320; do
	{ printf 'country=DE\nradio=6g\nchannel=auto\nwidth=%s\n' "$w"; net 1 a sae password1 6g 1; } > "$T/acs7"
	rm -f "$T/slots"; gen "$T/acs7" -c; echo "$w $? $(a6)"; conf_ok "6g auto $w" >&3
done 3>&1 > "$T/acs7.out"
check "6g auto (DE): acs_survey, op_class and widths, PSC, no centre index, no_pri_sec_switch absent, #reacs=0" \
	"20 0 op_class=131 channel=acs_survey acs_exclude_6ghz_non_psc=1 acs_num_scans=2 #reacs=0 |40 0 op_class=132 channel=acs_survey acs_exclude_6ghz_non_psc=1 he_oper_chwidth=0 eht_oper_chwidth=0 acs_num_scans=2 #reacs=0 |80 0 op_class=133 channel=acs_survey acs_exclude_6ghz_non_psc=1 he_oper_chwidth=1 eht_oper_chwidth=1 acs_num_scans=2 #reacs=0 |160 0 op_class=134 channel=acs_survey acs_exclude_6ghz_non_psc=1 he_oper_chwidth=2 eht_oper_chwidth=2 acs_num_scans=2 #reacs=0 |320 0 op_class=137 channel=acs_survey acs_exclude_6ghz_non_psc=1 he_oper_chwidth=2 eht_oper_chwidth=9 acs_num_scans=2 #reacs=0 |" \
	"$(tr '\n' '|' < "$T/acs7.out")"
sed 's/^radio=6g/&\nreacs=1/' "$T/acs7" > "$T/acs7b"; rm -f "$T/slots"; gen "$T/acs7b" -c
check "6g auto with reacs=1: the pick stays all the same" "0 1" "$? $(grep -c '^#reacs=0$' "$T/o/hdr-bcawl2")"
sed 's/^country=DE/country=US/' "$T/acs7" > "$T/acs7c"; rm -f "$T/slots"; gen "$T/acs7c" -c
check "6g auto (US): refused (59 channels, never tried)" "1 yes" "$? $(grep -q 'radio 6g: channel=auto refused' "$T/err" && echo yes || echo no)"
rm -f "$T/slots"; gen "$T/acs7c" -c -S; check "6g auto (US) with -S, the service: runs on channel 37, warned" "0 1 channel=37 0" \
	"$? $(grep -c 'radio 6g: channel=auto was never tried .*: running on channel 37 instead' "$T/err") $(grep '^channel=' "$T/o/hdr-bcawl2") $(cat "$T"/o/*bcawl2* | grep -c acs_)"
sed 's/^country=DE/country=CA/' "$T/acs7" > "$T/acs7e"; rm -f "$T/slots"; gen "$T/acs7e" -c -S -6 233; x="$? $(grep '^channel=' "$T/o/hdr-bcawl2")"; rm -f "$T/slots"; gen "$T/acs7e" -c -6 233
check "6g auto (CA, top channel 233): with -S on channel 37, without -S refused" "0 channel=37 1" "$x $?"
rm -f "$T/slots"; gen "$T/acs7" -c -S; check "6g auto (DE) with -S: stays automatic" "0 1" "$? $(grep -c '^channel=acs_survey' "$T/o/hdr-bcawl2")"
{ printf 'country=DE\nradio=6g\nchannel=auto\n'; printf 'station=6g\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; net 1 a sae password1 6g 1; } > "$T/acs7d"
rm -f "$T/slots"; gen "$T/acs7d" -c
check "6g auto on a station radio: the default channel 37 with its centre, no ACS" "0 channel=37 0 yes" \
	"$? $(grep '^channel=' "$T/o/hdr-bcawl2") $(grep -c acs_ "$T/o/hdr-bcawl2") $(grep -q '^he_oper_centr_freq_seg0_idx=' "$T/o/hdr-bcawl2" && echo yes || echo no)"
for v in Auto acs 0 -1 'auto 36'; do
	{ printf 'radio=5gl\nchannel=%s\n' "$v"; net 1 a sae password1 5gl 1; } > "$T/acs8"
	rm -f "$T/slots"; gen "$T/acs8" -c; printf '%s ' "$?"
done > "$T/acs8.out"
check "channel= values refused: Auto, acs, 0, -1, 'auto 36'" "1 1 1 1 1 " "$(cat "$T/acs8.out")"
{ printf 'radio=5gl\nmonitor=1\nchannel=auto\n'; net 1 a sae password1 2g 1; } > "$T/acs9"
rm -f "$T/slots"; gen "$T/acs9" -c
check "monitor + auto: the default channel (36, 20 MHz), warned" "0 monitor 5gl bcawl0 5180 20 5180 yes" \
	"$? $(grep '^monitor ' "$T/o/plan") $(grep -q 'radio 5gl: channel=auto on a monitor radio' "$T/err" && echo yes || echo no)"
# a station radio: no ACS (its APs share the uplink channel)
{ printf 'radio=5gh\nchannel=auto\nwidth=80\n'; printf 'station=5gh\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; net 1 a sae password1 5gh 1; } > "$T/acs10"
rm -f "$T/slots"; gen "$T/acs10" -c -U "5gh=5600"
check "station radio + auto, associated (-U 5600): the uplink channel 120, no ACS, warned" "0 channel=120 0 yes" \
	"$? $(grep '^channel=' "$T/o/hdr-bcawl1") $(grep -c acs_ "$T/o/hdr-bcawl1") $(grep -q 'radio 5gh: channel=auto on a station radio: its APs run on the uplink channel 120' "$T/err" && echo yes || echo no)"
rm -f "$T/slots"; gen "$T/acs10" -c
check "station radio + auto, not associated: the default channel 100, no ACS, warned" "0 channel=100 0 yes" \
	"$? $(grep '^channel=' "$T/o/hdr-bcawl1") $(grep -c acs_ "$T/o/hdr-bcawl1") $(grep -q 'radio 5gh: channel=auto on a station radio: its APs run on channel 100 until the uplink associates' "$T/err" && echo yes || echo no)"
# 5gh ACS never picks a block holding the weather-radar channels 120-128 (600 s
# CAC): freqlist= leaves out every channel of such a block at the width
# (hostapd acs.c applies the list per primary only); chanlist (radar moves): 10b3d
fq() { grep '^freqlist=' "$T/o/hdr-bcawl1" 2>/dev/null; }
for w in 20 40 80 160; do
	{ printf 'radio=5gh\nchannel=auto\nwidth=%s\n' "$w"; net 1 a sae password1 5gh 1; } > "$T/acsw"
	rm -f "$T/slots"; gen "$T/acsw" -c; printf '%s:%s:%s:%s ' "$w" "$?" "$(fq)" "$(grep '^vht_oper_chwidth=' "$T/o/hdr-bcawl1")"
done > "$T/acsw.out"
check "5gh auto: freqlist per width (20: 100-116; 40/80: 100-112; 160 -> 80), 132-144 and 149-177 kept" \
	"20:0:freqlist=5500-5580,5660-5720,5745-5885:vht_oper_chwidth=0 40:0:freqlist=5500-5560,5660-5720,5745-5885:vht_oper_chwidth=0 80:0:freqlist=5500-5560,5660-5720,5745-5885:vht_oper_chwidth=1 160:0:freqlist=5500-5560,5660-5720,5745-5885:vht_oper_chwidth=1 " \
	"$(cat "$T/acsw.out")"
check "5gh auto 160: warned, no [VHT160], chanlist at 80 (FR: no weather block)" "yes no chanlist=100-112 132-144 149-177" \
	"$(grep -q 'radio 5gh: channel=auto at 160 MHz: the only 5gh 160 MHz block' "$T/err" && echo yes || echo no) $(grep -q 'VHT160' "$T/o/hdr-bcawl1" && echo yes || echo no) $(grep '^chanlist=' "$T/o/hdr-bcawl1")"
conf_ok "5gh auto 160 -> 80 with freqlist"
# the excluded set, re-derived from the 5 GHz block geometry: no freqlist channel
# may share a 20/40/80 block with 120-128
check "freqlist: no channel shares a block with 120-128 (20/40/80)" "" "$(for w in 20 40 80; do
	case $w in 20) f=5500-5580 ;; *) f=5500-5560 ;; esac
	lo=${f%-*}; hi=${f#*-}; c=$(( (lo - 5000) / 5 )); e=$(( (hi - 5000) / 5 ))
	while [ $c -le $e ]; do
		n=$((w / 20)); b=$(( 100 + ((c - 100) / (4 * n)) * 4 * n ))
		[ $b -le 128 ] && [ $((b + 4 * n - 4)) -ge 120 ] && printf '%s@%s ' "$c" "$w"
		c=$((c + 4))
	done
done)"
check "control: 5gh numeric channel, 5gl auto: no freqlist" "0|0" \
	"$({ printf 'radio=5gh\nchannel=116\nwidth=80\nradio=5gl\nchannel=auto\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/acsx"; rm -f "$T/slots"; gen "$T/acsx" -c; cat "$T"/o/hdr-* | grep -c '^freqlist=')|$(grep -c 'weather' "$T/err")"
# ---- 10b3c2. what channel=auto may pick: acs_ch13= (2g), acs_dfs= (5gl, 5gh) ----
ap() { { [ "$1" = - ] || printf 'country=%s\n' "$1"; printf "$2"; net 1 a sae password1 "2g 5gl 5gh" 1; } > "$T/ap"; rm -f "$T/slots"; gen "$T/ap" -c; r=$?; }
fl() { for x in bcawl3 bcawl0 bcawl1; do v=$(sed -n 's/^freqlist=//p' "$T/o/hdr-$x"); printf '%s ' "${v:--}"; done; }
ap US 'radio=2g\nchannel=auto\nradio=5gl\nchannel=auto\nwidth=80\nradio=5gh\nchannel=auto\nwidth=80\n'
check "auto: 2.4 GHz without 12 and 13 (the default), 5 GHz as before" "0 2412-2462 - 5500-5560,5660-5720,5745-5885  0" "$r $(fl) $(grep -c acs_ "$T/err")"
ap DE 'radio=2g\nchannel=auto\nacs_ch13=1\nradio=5gl\nchannel=auto\nacs_dfs=1\nwidth=160\n'
check "acs_ch13=1: no list on 2.4 GHz; acs_dfs=1: 160 MHz stays" "0 - - -  0 1" "$r $(fl) $(grep -c acs_ "$T/err") $(grep -c '^vht_oper_chwidth=2$' "$T/o/hdr-bcawl0")"
ap US 'radio=2g\nchannel=auto\nacs_dfs=0\nradio=5gl\nchannel=auto\nwidth=80\nacs_dfs=0\nradio=5gh\nchannel=auto\nwidth=80\nacs_dfs=0\nacs_ch13=0\n'
check "acs_dfs=0 in the US: 36-48 and 149 up, no warning" "0 2412-2462 5180-5240 5745-5885  0" "$r $(fl) $(grep -c acs_ "$T/err")"
conf_ok "acs_dfs=0"
for c in DE JP; do
	ap $c 'radio=5gh\nchannel=auto\nwidth=80\nacs_dfs=0\n'
	check "acs_dfs=0 on 5gh in $c: every channel is a radar channel: ignored, said once" "0 - - 5500-5560,5660-5720,5745-5885  1" "$r $(fl) $(grep -c "radio 5gh: acs_dfs=0 ignored: every channel of this radio is a radar channel in country $c" "$T/err")"
done
ap US 'radio=5gh\nchannel=auto\nwidth=160\nacs_dfs=0\n'
check "acs_dfs=0 on 5gh at 160 in the US: 80 MHz on 149 up" "0 - - 5745-5885  1" "$r $(fl) $(grep -c '^vht_oper_chwidth=1$' "$T/o/hdr-bcawl1")"
ap DE 'radio=5gl\nchannel=auto\nwidth=160\nacs_dfs=0\n'
check "acs_dfs=0 on 5gl at 160: 80 MHz on 36-48, said" "0 - 5180-5240 -  1 1 0" "$r $(fl) $(grep -c 'radio 5gl: acs_dfs=0 at 160 MHz' "$T/err") $(grep -c '^vht_oper_chwidth=1$' "$T/o/hdr-bcawl0") $(grep -c 'VHT160' "$T/o/hdr-bcawl0")"
ap DE 'radio=2g\nchannel=13\nacs_ch13=0\nradio=5gl\nchannel=52\nwidth=80\nacs_dfs=0\n'
check "a fixed channel: neither key does anything" "0 - - -  0 1 1" "$r $(fl) $(grep -c acs_ "$T/err") $(grep -c '^channel=13$' "$T/o/hdr-bcawl3") $(grep -c '^channel=52$' "$T/o/hdr-bcawl0")"
ap DE 'radio=2g\nchannel=auto\nacs_ch13=2\n'; check "acs_ch13=2: refused" "1" "$r"
ap DE 'radio=5gl\nchannel=auto\nacs_dfs=no\n'; check "acs_dfs=no: refused" "1" "$r"
check "-F: feature acs_ch13, acs_dfs" "2" "$($SH "$G" -F | grep -cE '^feature (acs_ch13|acs_dfs) 1$')"
# ---- 10b3c3. beacon_int= (every radio), legacy_b= (2g), opt_group_rekey= (a network) ----
b8() { grep -c "^$2" "$T/o/hdr-$1"; }
{ net 1 a sae password1 "2g 5gl" 1; net 2 b psk2 password2 2g 2; net 3 o open - 2g 3; } | grep -v '^passphrase=-$' > "$T/e0"; rm -f "$T/slots"; gen "$T/e0"
check "row 8: without the keys: none of their lines" "0 0" "$? $(cat "$T"/o/hdr-* "$T"/o/sec-* | grep -c '^beacon_int\|^supported_rates\|^basic_rates\|^wpa_group_rekey')"
{ printf 'radio=2g\nbeacon_int=200\nlegacy_b=0\nradio=5gl\nlegacy_b=1\n'; sed 's/^ssid=b$/&\nopt_group_rekey=3600/;s/^ssid=o$/&\nopt_group_rekey=3600/' "$T/e0"; } > "$T/e1"; rm -f "$T/slots"; gen "$T/e1"
check "beacon_int=200: on its radio alone" "0 1 0" "$? $(b8 bcawl3 'beacon_int=200$') $(b8 bcawl0 beacon_int)"
check "legacy_b=0: the rates from 6 Mbit/s up, 6, 12 and 24 basic; 5 GHz has no such line" "supported_rates=60 90 120 180 240 360 480 540|basic_rates=60 120 240| 0" \
	"$(grep '^supported_rates\|^basic_rates' "$T/o/hdr-bcawl3" | tr '\n' '|') $(b8 bcawl0 supported_rates)"
{ printf 'radio=2g\nlegacy_b=1\n'; net 1 a sae password1 2g 1; } > "$T/e4"; rm -f "$T/slots"; gen "$T/e4"; check "legacy_b=1: no such line (the default)" "0 0" "$? $(b8 bcawl3 supported_rates)"; rm -f "$T/slots"; gen "$T/e1"
check "opt_group_rekey: on its network alone, nothing on an open one" "1 0 0" "$(grep -c '^wpa_group_rekey=3600$' "$T/o/sec-bcawl3-1") $(grep -c '^wpa_group_rekey' "$T/o/sec-bcawl3") $(grep -c '^wpa_group_rekey' "$T/o/sec-bcawl3-2")"
conf_ok "row 8"
{ printf 'country=DE\nradio=6g\nbeacon_int=200\nradio=2g\nbeacon_int=200\n'; net 1 a sae password1 "2g 5gh 6g" 1; printf 'mld_ap=1\nopt_group_rekey=0\n'; } > "$T/e2"; rm -f "$T/slots"; gen "$T/e2" -c -M 1
check "multi-link network: beacon_int is ignored on the radio of a link, with a warning, not on 2.4 GHz; the key interval on both links" "0 0 1 1 2" \
	"$? $(b8 bcawl2 beacon_int) $(b8 bcawl3 'beacon_int=200$') $(grep -c 'radio 6g: beacon_int=200 ignored' "$T/err") $(cat "$T"/o/sec-*-mld0 | grep -cx 'wpa_group_rekey=0')"
check "row 8: features" 3 "$($SH "$G" -F | grep -c '^feature \(beacon_int\|legacy_b\|group_rekey\) 1$')"
rm -f "$T/slots"; gen "$T/a0"
for v in beacon_int=49 beacon_int=1001 beacon_int=x beacon_int= legacy_b=2 legacy_b=; do { printf 'radio=2g\n%s\n' "$v"; net 1 a sae password1 2g 1; } > "$T/r"; refuse "radio $v" "$T/r"; done
for v in 59 604801 x; do { net 1 a sae password1 2g 1; echo "opt_group_rekey=$v"; } > "$T/r"; rm -f "$T/slots"; gen "$T/r"; printf '%s ' "$? $(cat "$T"/o/sec-* | grep -c '^wpa_group_rekey')"; done > "$T/e3"
check "opt_group_rekey out of range: left out, the network runs" "0 0 0 0 0 0 " "$(cat "$T/e3")"
rm -f "$T/slots"; gen "$T/a0"
# ---- 10b3c4. opt_pmf= (psk2, wpa2-eap): ieee80211w=1 and nothing else ----
pm() { grep -hE '^(wpa_key_mgmt|ieee80211w|sae_require_mfp|ocv|beacon_prot)=' "$T/o/sec-$1" | tr '\n' '|'; }
{ net 1 a psk2 password1 "2g 5gl" 1; echo opt_pmf=1; net 2 b psk2 password2 2g 2; echo opt_pmf=0; net 3 c psk2 password3 2g 3; } > "$T/p1"; rm -f "$T/slots"; gen "$T/p1"
check "opt_pmf=1 on psk2: offered on both radios; 0 and no key: no line" "0 wpa_key_mgmt=WPA-PSK|ieee80211w=1| wpa_key_mgmt=WPA-PSK|ieee80211w=1| wpa_key_mgmt=WPA-PSK| wpa_key_mgmt=WPA-PSK| 0" \
	"$? $(pm bcawl3) $(pm bcawl0) $(pm bcawl3-1) $(pm bcawl3-2) $(grep -c pmf "$T/err")"
conf_ok "opt_pmf psk2"
{ printf 'network=1\nssid=e\nsecurity=wpa2-eap\nbands=2g\nvlan=1\nradius_server=192.0.2.10\nradius_secret=secret1\nopt_pmf=1\n'; } > "$T/p2"; rm -f "$T/slots"; gen "$T/p2"
check "opt_pmf=1 on wpa2-eap" "0 wpa_key_mgmt=WPA-EAP|ieee80211w=1|" "$? $(pm bcawl3)"
conf_ok "opt_pmf wpa2-eap"
{ net 1 a sae password1 2g 1; echo opt_pmf=0; net 2 b psk2sae password2 2g 2; echo opt_pmf=1; net 3 o open - 2g 3; echo opt_pmf=1; } | grep -v '^passphrase=-$' > "$T/p3"; rm -f "$T/slots"; gen "$T/p3"
check "opt_pmf never weakens WPA3, adds no second line to psk2sae, is ignored with a warning on an open network" "0 1 1 0 1" \
	"$? $(grep -c '^ieee80211w=2$' "$T/o/sec-bcawl3") $(grep -c '^ieee80211w=' "$T/o/sec-bcawl3-1") $(grep -c '^ieee80211w=' "$T/o/sec-bcawl3-2") $(grep -c 'opt_pmf=1 ignored' "$T/err")"
{ net 1 a psk2 password1 2g 1; echo opt_pmf=2; } > "$T/p4"; rm -f "$T/slots"; gen "$T/p4"; check "opt_pmf=2: left out, the network runs" "0 wpa_key_mgmt=WPA-PSK|" "$? $(pm bcawl3)"
check "-F: feature pmf 1" 1 "$($SH "$G" -F | grep -c '^feature pmf 1$')"
rm -f "$T/slots"; gen "$T/a0"
# ---- 10b3d. 5gh chanlist in every country (owner 11-17): no block holding
# the weather-radar channels 120-128 (600 s CAC), so a move after a radar never
# lands on one. hostapd 2.12 dfs.c checks chanlist on a block's FIRST channel
# only (dfs_find_channel: is_in_chanlist(first)), at the width and at each
# narrower one down to 40 (dfs_downgrade_bandwidth): the list leaves out the
# first channel of every such block. The configured block stays (the user
# chose it). US and JP too (coordinator 11-17): the driver regdom gives
# 120-128 a 600 s CAC in every country ----
W20='100-116 132-144 149-177' W40='100-112 132-144 149-177' FULL='100-144 149-177'
for cc in DE US JP; do for cw in 100:20 116:20 120:20 124:20 128:20 132:20 100:40 116:40 120:40 124:40 128:40 132:40 100:80 116:80 120:80 128:80 132:80 149:80 100:160 124:160 auto:20 auto:40 auto:80 auto:160; do
	{ printf 'country=%s\nradio=5gh\nchannel=%s\nwidth=%s\n' "$cc" "${cw%:*}" "${cw#*:}"; net 1 a sae password1 5gh 1; } > "$T/wx"
	rm -f "$T/slots"; gen "$T/wx" -c; printf '%s/%s:%s:%s\n' "$cc" "$cw" "$?" "$(grep '^chanlist=' "$T/o/hdr-bcawl1" | cut -d= -f2)"
done; done > "$T/wx.out"
check "5gh chanlist DE: 20 drops 120-128, 40/80 drop 116-128, the configured block kept (120/20, 124/20, 128/20, 116/40, 120/40, 124/40, 128/40, 116/80, 120/80, 128/80, 160); 132/80 and 149/80 refused (REGULATORY: 144, 149-161 not channels of DE)" \
"DE/100:20:0:$W20 DE/116:20:0:$W20 DE/120:20:0:100-120 132-144 149-177 DE/124:20:0:100-116 124 132-144 149-177 DE/128:20:0:100-116 128-144 149-177 DE/132:20:0:$W20 DE/100:40:0:$W40 DE/116:40:0:100-120 132-144 149-177 DE/120:40:0:100-120 132-144 149-177 DE/124:40:0:100-112 124-144 149-177 DE/128:40:0:100-112 124-144 149-177 DE/132:40:0:$W40 DE/100:80:0:$W40 DE/116:80:0:$FULL DE/120:80:0:$FULL DE/128:80:0:$FULL DE/132:80:1: DE/149:80:1: DE/100:160:0:$FULL DE/124:160:0:$FULL DE/auto:20:0:$W20 DE/auto:40:0:$W40 DE/auto:80:0:$W40 DE/auto:160:0:$W40" \
	"$(grep '^DE/' "$T/wx.out" | tr '\n' ' ' | sed 's/ $//')"
for cc in US JP; do
	check "5gh chanlist $cc (non-ETSI DFS region, same 600 s weather CAC): the DE list on every channel/width but 132/80 and 149/80, the configured block kept" \
		"$(grep '^DE/' "$T/wx.out" | grep -Ev '^DE/(132|149):80:' | cut -d/ -f2- | tr '\n' ' ')" "$(grep "^$cc/" "$T/wx.out" | grep -Ev "^$cc/(132|149):80:" | cut -d/ -f2- | tr '\n' ' ')"
done
check "REGULATORY in the chanlist matrix: US 132/80 and 149/80 accepted (the DE 40 MHz list), JP 132/80 accepted, JP 149/80 refused" \
	"0:$W40|0:$W40|0:$W40|1:" \
	"$(grep '^US/132:80:' "$T/wx.out" | cut -d: -f3-)|$(grep '^US/149:80:' "$T/wx.out" | cut -d: -f3-)|$(grep '^JP/132:80:' "$T/wx.out" | cut -d: -f3-)|$(grep '^JP/149:80:' "$T/wx.out" | cut -d: -f3-)"
check "US: 100/80 drops 116-128; 120/20 (a user-chosen weather channel) kept" "0:$W40|0:100-120 132-144 149-177" \
	"$(grep '^US/100:80:' "$T/wx.out" | cut -d: -f3-)|$(grep '^US/120:20:' "$T/wx.out" | cut -d: -f3-)"
check "JP: auto 20 drops 120-128; 116/80 (a user-chosen weather block) keeps the full list" "0:$W20|0:$FULL" \
	"$(grep '^JP/auto:20:' "$T/wx.out" | cut -d: -f3-)|$(grep '^JP/116:80:' "$T/wx.out" | cut -d: -f3-)"
check "control: the matrix ran (72 configs)" "72" "$(grep -c . "$T/wx.out")"
# the rule re-derived from hostapd dfs.c geometry, not from the generator: for
# every fixed config (DE, US, JP) and every width hostapd may reach from it (w, then
# 80, 40), no block whose first channel is in the chanlist holds 120-128 unless
# it is (inside) the configured block; and every non-weather block start of
# 100-144 stays in. dfs.c starts: 20 every channel; 40 100 108 116 124 132 140;
# 80 100 116 132; 160 100
inl() {	# inl LIST CH: 1 if CH is in the hostapd range list
	for r in $1; do lo=${r%-*}; hi=${r#*-}; [ "$2" -ge "$lo" ] && [ "$2" -le "$hi" ] && { echo 1; return; }; done; echo 0; }
wxgeo() { while IFS=: read -r cfg w rc l; do
	ch=${cfg#DE/}
	case $w in 20) blo=$ch bhi=$ch ;; 40) blo=$(( ch - (ch - 100) % 8 )) bhi=$(( blo + 4 )) ;; 80) blo=$(( ch - (ch - 100) % 16 )) bhi=$(( blo + 12 )) ;; 160) blo=100 bhi=128 ;; esac
	[ "$ch" -ge 149 ] && { blo=0; bhi=0; }
	for rw in 20 40 80 160; do
		[ "$rw" -gt "$w" ] && continue; [ "$rw" = 20 ] && [ "$w" != 20 ] && continue
		n=$(( rw / 20 )); s=100
		while [ $s -le 144 ]; do
			e=$(( s + 4 * n - 4 ))
			if [ $e -le 144 ] && [ "$(inl "$l" $s)" = 1 ]; then
				[ $s -le 128 ] && [ $e -ge 120 ] && ! { [ $s -ge $blo ] && [ $e -le $bhi ]; } && printf '%s/%s:%s@%s ' "$ch" "$w" "$s" "$rw"
			elif [ $e -le 144 ]; then
				{ [ $e -lt 120 ] || [ $s -gt 128 ]; } && printf '%s/%s:lost%s@%s ' "$ch" "$w" "$s" "$rw"
			fi
			s=$(( s + 4 * n ))
		done
	done
done; }
check "chanlist: no reachable dfs.c block with 120-128 outside the configured block; no clean block start lost" "" "$(grep -E '^(DE|US|JP)/[0-9]+:[0-9]+:0:' "$T/wx.out" | sed 's,^[A-Z]*/,DE/,' | wxgeo)"
check "control: that check flags the old full list at 100/80 (116@80, 116@40, 124@40) and a list without 132 (lost)" \
	"100/80:116@40 100/80:124@40 100/80:116@80 100/20:lost132@20 " \
	"$(printf 'DE/100:80:0:100-144 149-177\nDE/100:20:0:100-116 136-144 149-177\n' | wxgeo)"
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=80\n'; net 1 a sae password1 5gh 1; } > "$T/wx"
rm -f "$T/slots"; gen "$T/wx" -c; conf_ok "5gh chanlist without the weather blocks (DE 100/80)"
{ printf 'country=DE\nradio=5gh\nchannel=124\nwidth=20\n'; net 1 a sae password1 5gh 1; } > "$T/wx"
rm -f "$T/slots"; gen "$T/wx" -c; conf_ok "5gh chanlist with a lone kept channel (DE 124/20)"
# a station radio on a weather channel: the uplink's block is the configured one
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=80\n'; printf 'station=5gh\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; net 1 a sae password1 5gh 1; } > "$T/wx"
rm -f "$T/slots"; gen "$T/wx" -c -U "5gh=5620"
check "station radio on the uplink 124 (80 MHz, 116-128): its block kept" "0 channel=124 chanlist=$FULL" \
	"$? $(grep '^channel=' "$T/o/hdr-bcawl1") $(grep '^chanlist=' "$T/o/hdr-bcawl1")"
# ---- 10b3e. a numeric channel keeps its primary (owner 11-17, rebind lane:
# 36/80 came up on 5200 in 4 of 60 starts): no_pri_sec_switch=1 on every fixed
# 5gl/5gh/6g radio, never with channel=auto, never on 2g (its 20/40 scan is
# the coexistence rule) ----
nps() { [ -f "$T/o/hdr-$1" ] || { echo absent; return; }; grep -c '^no_pri_sec_switch=1$' "$T/o/hdr-$1"; }
{ printf 'country=DE\nradio=2g\nchannel=6\nradio=5gl\nchannel=36\nwidth=80\nradio=5gh\nchannel=100\nwidth=80\nradio=6g\nchannel=37\n'; net 1 a sae password1 "2g 5gl 5gh 6g" 1; } > "$T/np"
rm -f "$T/slots"; gen "$T/np" -c
check "fixed channels: no_pri_sec_switch=1 once on 5gl, 5gh, 6g; none on 2g" "0 1 1 1 0" "$? $(nps bcawl0) $(nps bcawl1) $(nps bcawl2) $(nps bcawl3)"
conf_ok "no_pri_sec_switch on 5gl/5gh/6g"
if [ -n "$CONFCHECK" ]; then
	sed 's/^no_pri_sec_switch=1$/no_pri_sec_switchX=1/' "$T/o/hostapd-bcawl0.conf" > "$T/np-bad.conf"
	"$CONFCHECK" "$T/np-bad.conf" > "$T/npcc" 2>&1
	check "control: the parser refuses an unknown key beside it (so its OK reads the key)" "1 yes" \
		"$(grep -c '^FAIL ' "$T/npcc") $(grep -q "unknown configuration item 'no_pri_sec_switchX'" "$T/npcc" && echo yes || echo no)"
fi
for w in 20 40 160; do
	{ printf 'country=DE\nradio=5gl\nchannel=40\nwidth=%s\n' "$w"; net 1 a sae password1 5gl 1; } > "$T/np"
	rm -f "$T/slots"; gen "$T/np" -c; printf '%s:%s ' "$w" "$(nps bcawl0)"
done > "$T/np.out"
check "5gl ch40 at every width: written (20 too: a no-op there, no secondary)" "20:1 40:1 160:1 " "$(cat "$T/np.out")"
{ printf 'country=DE\nradio=2g\nchannel=auto\nradio=5gl\nchannel=auto\nradio=5gh\nchannel=auto\nwidth=80\nradio=6g\nchannel=37\n'; net 1 a sae password1 "2g 5gl 5gh 6g" 1; } > "$T/np"
rm -f "$T/slots"; gen "$T/np" -c
check "channel=auto: none on 2g/5gl/5gh (ACS sets the primary); fixed 6g still written" "0 0 0 0 1" "$? $(nps bcawl3) $(nps bcawl0) $(nps bcawl1) $(nps bcawl2)"
conf_ok "no_pri_sec_switch beside ACS"
{ printf 'country=DE\nradio=5gh\nchannel=auto\nwidth=80\n'; printf 'station=5gh\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; net 1 a sae password1 5gh 1; } > "$T/np"
rm -f "$T/slots"; gen "$T/np" -c -U "5gh=5620"
check "station radio + auto (uplink 124): fixed to the uplink, so written" "0 channel=124 1" "$? $(grep '^channel=' "$T/o/hdr-bcawl1") $(nps bcawl1)"
# reacs= (gt-be98-rfscan's later moves of a channel=auto radio): only 0 is written, only with auto
{ printf 'country=DE\nradio=2g\nchannel=auto\nreacs=0\nradio=5gl\nchannel=auto\nreacs=1\nradio=5gh\nchannel=100\nwidth=80\nreacs=0\n'; net 1 a sae password1 "2g 5gl 5gh" 1; } > "$T/ra"
rm -f "$T/slots"; gen "$T/ra" -c
check "reacs=0 with channel=auto: the comment line; reacs=1 and a fixed channel: none" "0 1 0 0" \
	"$? $(grep -c '^#reacs=0$' "$T/o/hdr-bcawl3") $(grep -c 'reacs' "$T/o/hdr-bcawl0") $(grep -c 'reacs' "$T/o/hdr-bcawl1")"
conf_ok "reacs"
sed 's/^reacs=0/reacs=2/' "$T/ra" > "$T/ra2"; rm -f "$T/slots"; gen "$T/ra2" -c; check "reacs=2: refused" "yes" "$([ $? != 0 ] && echo yes || echo no)"
check "-F: feature dpp_new 1 (gt-be98-wifi-dpp new)" "feature dpp_new 1" "$($SH "$G" -F | grep "^feature dpp_new")"
check "-F: feature flow_queues 1 (WIFI_FLOW_QUEUES of the service)" "feature flow_queues 1" "$($SH "$G" -F | grep '^feature flow_queues')"
check "-F: feature reacs 1" "feature reacs 1" "$($SH "$G" -F | grep '^feature reacs ')"
check "-F: feature acs 1, acs 2g 5gl 5gh 6g" "feature acs 1|acs 2g 5gl 5gh 6g" "$($SH "$G" -F | grep -E '^(feature acs|acs) ' | tr '\n' '|' | sed 's/|$//')"

# ---- 10b4. 6 GHz secondaries = the anchor's nontransmitted BSSIDs (soak
# 1102-1500: OWE on bcawl2-1 unreachable) ----
{ net 1 s sae password1 "5gl 6g" 1; printf 'network=2\nssid=o\nsecurity=owe\nbands=5gl 6g\nvlan=2\n'; } > "$T/m6"
rm -f "$T/slots"; gen "$T/m6"; check "sae + owe on 5gl and 6g: accepted" 0 $?
check "6g: anchor = radio address, the OWE secondary = radio octets 0-4, index 1 (00:00:5e:00:53:ad)" "00:00:5e:00:53:ac 00:00:5e:00:53:ad" \
	"$(bssid_of bcawl2) $(bssid_of bcawl2-1)"
check "5gl (control): the secondary keeps the LA-prefixed block (octet 0 != the radio's)" "yes" \
	"$([ "$(bssid_of bcawl0-1 | cut -d: -f1)" != 00 ] && [ "$(bssid_of bcawl0-1 | cut -d: -f2-5)" = 00:5e:00:53 ] && echo yes || echo no)"
check "6g: the secondary's section carries that bssid=" "yes" "$(has bcawl2-1 bssid=00:00:5e:00:53:ad)"
bssid_rules "6g nontransmitted"
# a 6g index that would land on another radio's address is skipped (5gl = :a4 is
# in the 6g block only if the blocks overlap; here: 6g radio :a8, 5gl radio :ac)
M0=$M; M="2g=00:00:5e:00:53:a0 5gl=00:00:5e:00:53:ac 5gh=00:00:5e:00:53:a4 6g=00:00:5e:00:53:a8"
{ for i in 1 2 3 4 5; do net $i n$i sae password$i 6g $i; done; } > "$T/m6b"
rm -f "$T/slots"; gen "$T/m6b" -C 8; check "6g radio :a8, 5gl radio :ac in its block: 5 BSSes, none on :ac" "0 5 no" \
	"$? $(awk '$1 == "bss" && $2 == "bcawl2"' "$T/o/plan" | wc -l | tr -d ' ') $(awk '$1 == "bss" { print $7 }' "$T/o/plan" | grep -qx 00:00:5e:00:53:ac && echo yes || echo no)"
bssid_rules "6g block shared with a radio"
M=$M0
conf_ok "6g nontransmitted"

# ---- 10b5. custom BSS addresses (bssid=, bssid.<band>=) and the 6 GHz
# LA anchor with -K ----
# 5gl radio ..:a4 = anchor index 4
{ net 1 a sae password1 5gl 1; net 2 b sae password2 5gl 2; printf 'bssid.5gl=06:11:22:33:44:51\n'; net 3 c sae password3 5gl 3; } > "$T/c1"
rm -f "$T/slots"; gen "$T/c1"; check "custom 5gl secondary: accepted, no warning" "0 no" "$? $(grep -q warning "$T/err" && echo yes || echo no)"
check "custom address honoured (plan + bssid= in the section)" "06:11:22:33:44:51 yes" "$(bssid_of bcawl0-1) $(has bcawl0-1 bssid=06:11:22:33:44:51)"
check "the auto secondary moves into the custom block (06:11:22:33:44:5x, not index 4 or 1)" "yes" \
	"$(a=$(bssid_of bcawl0-2); case $a in 06:11:22:33:44:5[0235-7]) echo yes ;; *) echo "no $a" ;; esac)"
check "the anchor stays the radio address" "00:00:5e:00:53:a4" "$(bssid_of bcawl0)"
conf_ok "custom 5gl"
{ net 1 a sae password1 5gl 1; net 2 b sae password2 5gl 2; printf 'bssid=06:11:22:33:44:51\n'; } > "$T/c2"
rm -f "$T/slots"; gen "$T/c2"; check "bssid= on a one-band network: the same" "0 06:11:22:33:44:51" "$? $(bssid_of bcawl0-1)"
{ net 1 a sae password1 2g 1; net 2 b sae password2 2g 2; printf 'bssid.2g=00:11:22:33:44:51\n'; } > "$T/c3"
rm -f "$T/slots"; gen "$T/c3"; check "a universal (not LA) address: accepted, warned" "0 yes" "$? $(grep -q 'is not locally administered' "$T/err" && echo yes || echo no)"
{ net 1 a sae password1 "2g 5gl" 1; net 2 b sae password2 "2g 5gl" 2; printf 'bssid.2g=06:11:22:33:44:51\nbssid.5gl=06:11:22:33:55:51\n'; } > "$T/c4"
rm -f "$T/slots"; gen "$T/c4"; check "one address per radio on a two-band network: both honoured" "0 06:11:22:33:44:51 06:11:22:33:55:51" "$? $(bssid_of bcawl3-1) $(bssid_of bcawl0-1)"
rm -f "$T/slots"; gen "$T/c1"; cp "$T/slots" "$T/slots.keep0"; cp "$T/slots.keep" "$T/slots.keep1"; cp "$T/slots" "$T/slots.keep"
for c in "multicast|net 1 a sae password1 5gl 1; net 2 b sae password2 5gl 2; printf 'bssid.5gl=07:11:22:33:44:51\\n'" \
	"a radio address|net 1 a sae password1 5gl 1; net 2 b sae password2 5gl 2; printf 'bssid.5gl=00:00:5e:00:53:a0\\n'" \
	"the anchor index|net 1 a sae password1 5gl 1; net 2 b sae password2 5gl 2; printf 'bssid.5gl=06:11:22:33:44:54\\n'" \
	"twice on two radios|net 1 a sae password1 2g 1; net 2 b sae password2 2g 2; printf 'bssid.2g=06:11:22:33:44:51\\n'; net 3 c sae password3 5gl 3; net 4 d sae password4 5gl 4; printf 'bssid.5gl=06:11:22:33:44:51\\n'" \
	"two blocks on one radio|net 1 a sae password1 5gl 1; net 2 b sae password2 5gl 2; printf 'bssid.5gl=06:11:22:33:44:51\\n'; net 3 c sae password3 5gl 3; printf 'bssid.5gl=06:11:22:33:66:52\\n'" \
	"bssid= on two bands|net 1 a sae password1 2g 1; net 2 b sae password2 \"2g 5gl\" 2; printf 'bssid=06:11:22:33:44:51\\n'" \
	"on the anchor without -K|net 1 a sae password1 5gl 1; printf 'bssid.5gl=06:11:22:33:44:51\\n'" \
	"a 6 GHz secondary|net 1 a sae password1 6g 1; net 2 b sae password2 6g 2; printf 'bssid.6g=06:11:22:33:44:51\\n'" \
	"a band the network is not on|net 1 a sae password1 2g 1; net 2 b sae password2 2g 2; printf 'bssid.5gl=06:11:22:33:44:51\\n'"; do
	eval "{ ${c#*|}; }" > "$T/r"; refuse "bssid: ${c%%|*}" "$T/r"
done
{ net 1 a sae password1 6g 1; net 2 b sae password2 6g 2; printf 'bssid.6g=06:11:22:33:44:51\n'; } > "$T/r"
gen "$T/r" -K 1; check "a 6 GHz secondary with -K too: refused, said why" "1 yes" "$? $(grep -q 'nontransmitted BSSIDs' "$T/err" && echo yes || echo no)"
cp "$T/slots.keep1" "$T/slots.keep"
# -K: a custom anchor; the 6 GHz LA anchor and 8 networks on board MACs
{ net 1 a sae password1 5gl 1; printf 'bssid.5gl=06:11:22:33:44:50\n'; net 2 b sae password2 5gl 2; } > "$T/c5"
rm -f "$T/slots"; gen "$T/c5" -K 1; check "-K: custom anchor honoured, the secondary avoids its index 0" "0 06:11:22:33:44:50 yes" \
	"$? $(bssid_of bcawl0) $(a=$(bssid_of bcawl0-1); [ "${a##*:}" != 50 ] && [ "${a##*:}" != a4 ] && echo yes || echo "no $a")"
conf_ok "custom anchor"
: > "$T/k8"; for i in 1 2 3 4 5 6 7 8; do
	if [ $i = 1 ]; then net $i n$i sae password$i 6g $i; else printf 'network=%s\nssid=n%s\nsecurity=owe\nbands=6g\nvlan=%s\n' $i $i $i; fi >> "$T/k8"
done
rm -f "$T/slots"; gen "$T/k8" -C 8; check "board MACs, no -K: 8 on 6g still refused (control)" 1 $?
rm -f "$T/slots"; gen "$T/k8" -C 8 -K 1; check "board MACs, -K: 8 on 6g accepted" "0 8" "$? $(awk '$1 == "bss" && $2 == "bcawl2"' "$T/o/plan" | wc -l | tr -d ' ')"
check "-K: 6 GHz anchor = the radio address with the LA bit, low 3 bits 0 (02:00:5e:00:53:a8)" "02:00:5e:00:53:a8" "$(bssid_of bcawl2)"
check "-K: the 8 6 GHz BSSIDs are its block a8-af, none twice, none a radio address" "02:00:5e:00:53:a8 02:00:5e:00:53:a9 02:00:5e:00:53:aa 02:00:5e:00:53:ab 02:00:5e:00:53:ac 02:00:5e:00:53:ad 02:00:5e:00:53:ae 02:00:5e:00:53:af|" \
	"$(awk '$1 == "bss" && $2 == "bcawl2" { print $7 }' "$T/o/plan" | sort | tr '\n' ' ' | sed 's/ $//')|$(awk '$1 == "bss" { print $7 }' "$T/o/plan" | grep -E '00:00:5e:00:53:(a0|a4|a8|ac)$')"
conf_ok "6g 8 with -K"
{ net 1 a sae password1 6g 1; printf 'bssid.6g=06:11:22:33:44:48\n'; net 2 b sae password2 6g 2; } > "$T/c6"
rm -f "$T/slots"; gen "$T/c6" -K 1; check "-K: a custom 6 GHz anchor; the secondary = its nontransmitted BSSID (index 1)" "0 06:11:22:33:44:48 06:11:22:33:44:49" \
	"$? $(bssid_of bcawl2) $(bssid_of bcawl2-1)"
check "-F: feature bssid 1" "feature bssid 1" "$($SH "$G" -F | grep '^feature bssid ')"

# ---- 10b6. beacon protection (open-wifi SD-BCNPROT): -B lists the radios
# whose driver advertises NL80211_EXT_FEATURE_BEACON_PROTECTION; there SAE
# (sae, psk2sae) and OWE BSSes get beacon_prot=1, as stock (bcnprot 1 on
# SAE, 0 on WPA2); WPA2, Enterprise, open never; no -B: none ----
check "-F: feature beacon_prot 1" "feature beacon_prot 1" "$(grep '^feature beacon_prot ' "$T/feat" 2>/dev/null || $SH "$G" -F | grep '^feature beacon_prot ')"
{ net 1 s sae password1 "2g 5gl 6g" 1; net 2 m psk2sae password2 "2g 5gl 6g" 2; net 3 w psk2 password3 "2g 5gl" 3
  printf 'network=4\nssid=o\nsecurity=open-owe\nbands=2g 6g\nvlan=4\n'; printf 'network=5\nssid=e\nsecurity=owe\nbands=5gl\nvlan=5\n'
  printf 'network=6\nssid=x\nsecurity=wpa3-eap\nbands=5gl\nvlan=6\nradius_server=192.0.2.10\nradius_secret=s3cret\n'; } > "$T/bp"
bpl() {	# the BSSes (net@ifname) whose section has beacon_prot=1, plan order
	awk '$1 == "bss" { print $5 "@" $3 }' "$T/o/plan" | while read -r x; do
		grep -qx 'beacon_prot=1' "$T/o/sec-${x#*@}" && printf '%s ' "$x"; done | sed 's/ $//'
}
rm -f "$T/slots"; gen "$T/bp" -C 8; check "beacon protection, no -B: accepted, none" "0 " "$? $(bpl)"
gen "$T/bp" -C 8 -B "2g 5gl 5gh 6g"
check "-B all radios: SAE, WPA2/WPA3 and OWE BSSes only (not WPA2, open, open-owe on 2.4, WPA3-Enterprise)" \
	"0 1@bcawl3 2@bcawl3-1 1@bcawl0 2@bcawl0-1 5@bcawl0-3 1@bcawl2 2@bcawl2-1 4@bcawl2-2" "$? $(bpl)"
check "-B: the single-BSS config carries it too (bss-bcawl2-2, OWE on 6 GHz)" "1" "$(grep -c '^beacon_prot=1$' "$T/o/bss-bcawl2-2.conf")"
check "-B: every beacon_prot BSS has PMF (ieee80211w 1 or 2)" "" \
	"$(for f in "$T"/o/sec-*; do grep -q '^beacon_prot=1$' "$f" && ! grep -qE '^ieee80211w=[12]$' "$f" && echo "${f##*/}"; done)"
conf_ok "beacon protection"
gen "$T/bp" -C 8 -B "6g"; check "-B 6g: the 6 GHz BSSes only" "0 1@bcawl2 2@bcawl2-1 4@bcawl2-2" "$? $(bpl)"
gen "$T/bp" -C 8 -B "2g,5gl"; check "-B comma-separated: 2.4 and 5 GHz-low" "0 1@bcawl3 2@bcawl3-1 1@bcawl0 2@bcawl0-1 5@bcawl0-3" "$? $(bpl)"
# hostapd 2.12's own rule (ap_config.c): on an EHT radio (be=1; the default
# on 5gl/5gh/6g) every BSS with PMF gets beacon protection whatever
# beacon_prot says; on an HE-only radio (be=0; the 2g default) only
# beacon_prot=1 asks for it. Both ways, no -B
if [ -n "$CONFCHECK" ]; then
	{ printf 'radio=2g\nbe=1\nradio=5gl\nbe=0\n'; net 1 s sae password1 "2g 5gl" 1; } > "$T/bpe"
	rm -f "$T/slots"; gen "$T/bpe"
	"$CONFCHECK" "$T/o/hostapd-bcawl3.conf" > "$T/cce" 2>&1; "$CONFCHECK" "$T/o/hostapd-bcawl0.conf" > "$T/cch" 2>&1
	check "hostapd itself: EHT 2g (be=1) SAE BSS gets beacon protection without beacon_prot=1; HE-only 5gl does not" "1 0" \
		"$(grep -c 'Enabling beacon protection as IEEE 802.11be is enabled' "$T/cce") $(grep -c 'Enabling beacon protection' "$T/cch")"
	{ net 1 s sae password1 "2g 5gl" 1; } > "$T/bpd"
	rm -f "$T/slots"; gen "$T/bpd"
	"$CONFCHECK" "$T/o/hostapd-bcawl3.conf" > "$T/cce" 2>&1; "$CONFCHECK" "$T/o/hostapd-bcawl0.conf" > "$T/cch" 2>&1
	check "hostapd itself, default list: 2g (HE only) SAE BSS without -B gets no beacon protection; 5gl (EHT) does" "0 1" \
		"$(grep -c 'Enabling beacon protection' "$T/cce") $(grep -c 'Enabling beacon protection as IEEE 802.11be is enabled' "$T/cch")"
	gen "$T/bp" -C 8
fi
cp "$T/slots" "$T/slots.bp"; gen "$T/bp" -C 8 -B "2g 7g"
check "-B with an unknown band: refused, said why, slots untouched" "1 yes same" \
	"$? $(grep -q -- '-B 7g: a band' "$T/err" && echo yes || echo no) $(cmp -s "$T/slots" "$T/slots.bp" && echo same || echo changed)"

# ---- 10b7. 802.11k/v (network kv=1; open-wifi INV-T6, owner OD4 (a)):
# on by default since the driver pin carries the frames. KV=0: -F feature kv 0, kv=1 accepted and
# DROPPED with a warning; KV=1: rrm_neighbor_report=1 + rrm_beacon_report=1 +
# bss_transition=1 on every BSS of the network, none elsewhere, and a plan
# line "kv <id> <steer>" (gt-be98-wifi-steer); steer=1 only with kv=1 ----
check "-F: feature kv 1 (the default)" "feature kv 1" "$($SH "$G" -F | grep '^feature kv ')"
check "-F with KV=0: feature kv 0" "feature kv 0" "$(GT_BE98_KV=0 $SH "$G" -F | grep '^feature kv ')"
check "-F with KV=1: feature kv 1" "feature kv 1" "$(GT_BE98_KV=1 $SH "$G" -F | grep '^feature kv ')"
{ net 1 a sae password1 "2g 5gl 6g" 1; printf 'kv=1\n'; net 2 b sae password2 "2g 5gl" 2; printf 'kv=0\n'; net 3 c psk2 password3 2g 3; } > "$T/kv"
kvl() {	# the BSSes (net@ifname) whose section has all three 11k/v lines
	awk '$1 == "bss" { print $5 "@" $3 }' "$T/o/plan" | while read -r x; do
		grep -qx 'rrm_neighbor_report=1' "$T/o/sec-${x#*@}" && grep -qx 'rrm_beacon_report=1' "$T/o/sec-${x#*@}" &&
			grep -qx 'bss_transition=1' "$T/o/sec-${x#*@}" && printf '%s ' "$x"; done | sed 's/ $//'
}
kvp() { awk '$1 == "kv" { printf "%s%s %s", s, $2, $3; s = "|" }' "$T/o/plan"; }	# the plan's kv lines
rm -f "$T/slots"; GT_BE98_KV=0 gen "$T/kv"
check "KV=0: kv=1 accepted, nothing written, one warning naming network 1 and INV-T6" "0 0 1" \
	"$? $(cat "$T"/o/sec-* | grep -cE '^(rrm_neighbor_report|rrm_beacon_report|bss_transition)=') $(grep -c 'warning: network 1: kv=1 ignored: .*INV-T6' "$T/err")"
check "KV=0: no kv line in the plan (no steering daemon)" "" "$(kvp)"
check "KV=0: kv=0 says nothing" "0" "$(grep -c 'network 2: kv' "$T/err")"
rm -f "$T/slots"; GT_BE98_KV=1 gen "$T/kv"
check "KV=1: network 1 on its three radios only, no warning" "0 1@bcawl3 1@bcawl0 1@bcawl2 0" "$? $(kvl) $(grep -c 'kv=' "$T/err")"
check "KV=1: exactly three 11k/v lines per kv BSS (3 BSSes: 9)" "9" "$(cat "$T"/o/sec-* | grep -cE '^(rrm_|bss_transition)')"
check "KV=1: only those lines added (network 2, kv=0: none)" "" "$(grep -hE '^(rrm_|bss_transition)' "$T/o/sec-bcawl3-1" "$T/o/sec-bcawl0-1")"
check "KV=1: one plan line kv 1 0 (steer off by default), none for network 2" "1 0" "$(kvp)"
cp "$T/o/plan" "$T/plan.kv0"
# hostapd's own reading: bss_transition= exists only with CONFIG_WNM_AP (the
# OS option BR2_PACKAGE_GT_BE98_OS_HOSTAPD_WNM, off today); a hostapd without
# it refuses the whole config. So with the OS's hostapd the ONLY error must
# be that key (every other line parses); with a WNM hostapd every config
if [ -n "$CONFCHECK" ]; then
	"$CONFCHECK" "$T"/o/hostapd-*.conf "$T"/o/bss-*.conf > "$T/cckv" 2>&1
	if grep -q "unknown configuration item 'bss_transition'" "$T/cckv"; then
		check "KV=1, a hostapd without CONFIG_WNM: bss_transition is the only error (KV=1 needs BR2_PACKAGE_GT_BE98_OS_HOSTAPD_WNM)" "" \
			"$(grep -E '^Line [0-9]+:' "$T/cckv" | grep -v "unknown configuration item 'bss_transition'" | head -3)"
	else
		conf_ok "kv (hostapd with CONFIG_WNM)"
	fi
else
	echo "skip kv hostapd reading (no hostapd-confcheck)"
fi
GT_BE98_KV=0 gen "$T/kv"; conf_ok "kv=1 dropped (KV=0): the shipped path parses"
rm -f "$T/slots"; GT_BE98_KV=1 gen "$T/kv" -S; check "KV=1 -S: the same" "0 1@bcawl3 1@bcawl0 1@bcawl2" "$? $(kvl)"
{ net 1 a sae password1 2g 1; printf 'kv=2\n'; } > "$T/r"; rm -f "$T/slots"; gen "$T/r"
check "kv=2: refused, said why" "1 yes" "$? $(grep -q 'network 1: kv=2 refused' "$T/err" && echo yes || echo no)"
check "KV=x: refused" "1" "$(GT_BE98_KV=x $SH "$G" -n "$T/kv" -o "$T/o" -s "$T/slots" -m "$M" > /dev/null 2>&1; echo $?)"
# ---- 10b8. 802.11r (network ft=1): FT-PSK beside WPA-PSK, FT-SAE beside SAE, mobility
# domain from the SSID, one key holder per network, over the air; refused on sae-ext / sae_pk / owe / Enterprise / MLO ----
{ net 1 a psk2 password1 "2g 5gl" 1; printf 'ft=1\n'; net 2 b psk2sae password2 "2g 6g" 2; printf 'ft=1\n'; net 3 c psk2 password3 2g 3; } > "$T/ft"
ftf() { $SH "$G" -F | sed -n 's/^feature \(ft[a-z_]*\) /\1=/p' | tr '\n' ' '; }
check "-F: ft, ft_sae and ft_mlo 1 | FT=0: all 0" "ft=1 ft_sae=1 ft_mlo=1 |ft=0 ft_sae=0 ft_mlo=0 " \
	"$(ftf)|$(GT_BE98_FT=0; export GT_BE98_FT; ftf)"
rm -f "$T/slots"; GT_BE98_FT=0 gen "$T/ft"
check "FT=0: ft=1 accepted, dropped, one warning per network, no FT line" "0 2 0" \
	"$? $(grep -c 'ft=1 ignored: 802.11r' "$T/err") $(cat "$T"/o/sec-* | grep -cE '^(mobility_domain|ft_|r[01]kh|wpa_key_mgmt=.*FT)')"
rm -f "$T/slots"; gen "$T/ft"; check "ft=1: accepted, no warning" "0 0" "$? $(grep -c 'ft=1' "$T/err")"
nid() { sed -n 's/^nas_identifier=//p' "$T/o/sec-$1"; }
check "ft=1 psk2: FT-PSK beside WPA-PSK, MDID, over the air, local, no key holder list" "yes yes yes yes 0" \
	"$(has bcawl3 'wpa_key_mgmt=WPA-PSK FT-PSK') $(grep -qE '^mobility_domain=[0-9a-f]{4}$' "$T/o/sec-bcawl3" && echo yes || echo no) $(has bcawl3 ft_over_ds=0) $(has bcawl3 ft_psk_generate_local=1) $(cat "$T"/o/sec-* | grep -c '^r[01]kh=')"
check "ft=1: the R0KH-ID is the mobility domain's, the same on every band of a network" "ft-$(sed -n 's/^mobility_domain=//p' "$T/o/sec-bcawl3") yes yes" \
	"$(nid bcawl3) $([ "$(nid bcawl3)" = "$(nid bcawl0)" ] && echo yes || echo no) $([ -n "$(nid bcawl2)" ] && [ "$(nid bcawl3-1)" = "$(nid bcawl2)" ] && echo yes || echo no)"
check "ft=1: one mobility domain per network, on every radio of it" "1 1" \
	"$(grep -h '^mobility_domain=' "$T/o/sec-bcawl3" "$T/o/sec-bcawl0" | sort -u | wc -l | tr -d ' ') $(grep -h '^mobility_domain=' "$T/o/sec-bcawl3-1" "$T/o/sec-bcawl2" | sort -u | wc -l | tr -d ' ')"
check "ft=1 psk2sae: FT-SAE and no FT-PSK on 2.4 GHz, FT-SAE on the 6 GHz SAE BSS" "yes yes" \
	"$(has bcawl3-1 'wpa_key_mgmt=WPA-PSK SAE FT-SAE') $(has bcawl2 'wpa_key_mgmt=SAE FT-SAE')"
check "ft=1 with SAE: no local PMK-R1" "no no" "$(has bcawl3-1 ft_psk_generate_local=1) $(has bcawl2 ft_psk_generate_local=1)"
check "ft=1: sae_require_mfp=1 on the psk2sae BSS, none on the two WPA2 networks (FT or not)" "1 - -" "$(mfpl bcawl3-1 bcawl3 bcawl3-2)"
check "ft=0 (network 3): no FT line" "" "$(grep -hE '^(mobility_domain|ft_|nas_identifier|r[01]kh)|FT' "$T/o/sec-bcawl3-2")"
check "ft=1: the MDID is the SSID's (networks a and b differ)" "2" "$(grep -h '^mobility_domain=' "$T"/o/sec-* | sort -u | wc -l | tr -d ' ')"
conf_ok "ft"
cp "$T/o/plan" "$T/ftplan"; gen "$T/ft"; check "ft=1: the same list, the same plan (no BSS is made again)" "" "$(diff "$T/ftplan" "$T/o/plan")"
{ net 1 a sae password1 "2g 5gh 6g" 1; printf 'ft=1\nocv=1\n'; } > "$T/fts"
rm -f "$T/slots"; gen "$T/fts"
check "ft=1 on sae: FT-SAE on its three bands, PMF required, OCV said" "0 3 3 1" \
	"$? $(cat "$T"/o/sec-* | grep -cx 'wpa_key_mgmt=SAE FT-SAE') $(cat "$T"/o/sec-* | grep -cx 'ieee80211w=2') $(grep -c 'ft=1 with ocv=1' "$T/err")"
conf_ok "ft on sae"
for x in "sae-ext password1" "sae-ext-only password1" "owe -" "open -"; do
	{ net 1 a ${x% *} "${x#* }" 6g 1; printf 'ft=1\n'; } | sed '/passphrase=-$/d' > "$T/ftx"; rm -f "$T/slots"; gen "$T/ftx"
	check "ft=1 on ${x% *}: refused, naming the securities" "1" "$(grep -c 'network 1: ft=1 (802.11r) needs security=psk2, psk2sae or sae' "$T/err")"
done
{ net 1 a sae password1 2g 1; printf 'ft=1\nsae_pk=00112233445566778899aabbccddeeff:AAAA\n'; } > "$T/ftx"; rm -f "$T/slots"; gen "$T/ftx"
check "ft=1 with sae_pk=: refused" "1" "$(grep -c 'network 1: ft=1 (802.11r) and sae_pk= exclude each other' "$T/err")"
# ---- 10b9. several passwords for one name (network extra_password=VLAN|NAME|PASSWORD): the password file and the
# AP_VLAN file of each BSS, the plan's pwnet lines; every refusal is of that network alone and says no password ----
printf 'network=1 name=Default vlan=1\nnetwork=2 name=kids vlan=20\nnetwork=3 name=work vlan=30\nnetwork=4 name=lan vlan=5\n' > "$T/pwo"
xp() { printf 'extra_password=%s\n' "$@"; }
pw() { rm -f "$T/slots"; GT_BE98_VSTA=${V:-1} gen "$1" -L "$T/pwo"; r=$?; }
modes() { (cd "$T/o" && ls -l psk-* vlan-* 2>/dev/null | cut -c1-10 | sort -u | tr '\n' ' '); }
{ net 1 a psk2 password1 "2g 5gl" 5; net 2 b sae password2 "2g 6g" 5; } > "$T/pw0"
{ net 1 a psk2 password1 "2g 5gl" 5; xp '20|the kids|  kid pass|word ' '30|work|password3' '5|cleaner|password4' '20|kids 2|vlanid=30 x'; net 2 b sae password2 "2g 6g" 5; } > "$T/pw1"
check "-F: extra_password as the driver can, 8 per network" "feature extra_password 1 feature extra_password_max 8 |feature extra_password 0 feature extra_password_max 8 " \
	"$(GT_BE98_VSTA=1 $SH "$G" -F | grep '^feature extra_pass' | tr '\n' ' ')|$(GT_BE98_VSTA=0 $SH "$G" -F | grep '^feature extra_pass' | tr '\n' ' ')"
pw "$T/pw0"; cat "$T"/o/sec-* > "$T/pw0.sec"; cp "$T/o/plan" "$T/pw0.plan"
check "extra_password: none: no file, no line" "0  0" "$r $(ls "$T/o" | grep -E '^(psk|vlan)-') $(cat "$T/o/plan" "$T"/o/sec-* | grep -cE 'pwnet|wpa_psk_file|vlan_file')"
pw "$T/pw1"; check "extra_password: four taken, no warning" "0 0" "$r $(grep -c . "$T/err")"
check "extra_password: the password file: the VLAN, any device, the password to the last space; its own VLAN has none" \
	"vlanid=20 00:00:00:00:00:00   kid pass|word /vlanid=30 00:00:00:00:00:00 password3/00:00:00:00:00:00 password4/vlanid=20 00:00:00:00:00:00 vlanid=30 x/" "$(tr '\n' / < "$T/o/psk-bcawl3")"
check "extra_password: the VLAN file: each VLAN once, its port, the network's bridge" "20 bcawl3.v20 brwifi100002/30 bcawl3.v30 brwifi100003/" "$(tr '\n' / < "$T/o/vlan-bcawl3")"
check "extra_password: on every radio of the network, with its own ports; the other network has none" "psk-bcawl0 psk-bcawl3 vlan-bcawl0 vlan-bcawl3 |20 bcawl0.v20 brwifi100002" \
	"$(ls "$T/o" | grep -E '^(psk|vlan)-' | tr '\n' ' ')|$(head -n1 "$T/o/vlan-bcawl0")"
check "extra_password: the files are for root alone" "-rw------- " "$(modes)"
check "extra_password: the sections gain the two lines and nothing else" "> vlan_file=$T/o/vlan-bcawl0/> vlan_file=$T/o/vlan-bcawl3/> wpa_psk_file=$T/o/psk-bcawl0/> wpa_psk_file=$T/o/psk-bcawl3/" \
	"$(cat "$T"/o/sec-* | diff "$T/pw0.sec" - | grep '^[<>]' | sort | tr '\n' /)"
check "extra_password: the plan: the bridges that hostapd needs, once each" "pwnet 1 brwifi100002 20 0/pwnet 1 brwifi100003 30 0/" "$(grep '^pwnet' "$T/o/plan" | tr '\n' /)"
check "extra_password: in no plan line" 0 "$(grep -cE 'password[34]|kid pass' "$T/o/plan")"
conf_ok "extra_password"
sums() { awk '$1 == "bss" { printf "%s=%s ", $3, $NF }' "$1"; }
sums "$T/o/plan" > "$T/pws1"; sed 's/^extra_password=30|work|password3$/extra_password=30|work|password5/' "$T/pw1" > "$T/pw2"; pw "$T/pw2"; sums "$T/o/plan" > "$T/pws2"
check "extra_password: another password: the BSSes of that network change, the others do not" "bcawl0 bcawl3 " "$(tr ' ' '\n' < "$T/pws1" > "$T/pwa"; tr ' ' '\n' < "$T/pws2" | diff "$T/pwa" - | sed -n 's/^> \(.*\)=.*/\1/p' | sort | tr '\n' ' ')"
pw "$T/pw1"; sums "$T/o/plan" | cmp -s - "$T/pws1"; check "extra_password: the same list, the same sums" 0 $?
sed 's/^network=2 name=kids/network=9 name=kids/' "$T/pwo" > "$T/pwo2"; rm -f "$T/slots"; GT_BE98_VSTA=1 gen "$T/pw1" -L "$T/pwo2"; sums "$T/o/plan" | tr ' ' '\n' > "$T/pws2"
check "extra_password: another bridge for its VLAN: the BSSes change too" "bcawl0 bcawl3 " "$(diff "$T/pwa" "$T/pws2" | sed -n 's/^> \(.*\)=.*/\1/p' | sort | tr '\n' ' ')"
sed '1,/^vlan=5$/s/^vlan=5$/vlan=5\nisolate=1/' "$T/pw1" > "$T/pw2"; pw "$T/pw2"; check "extra_password: isolate=1 goes into the plan's lines" "pwnet 1 brwifi100002 20 1/pwnet 1 brwifi100003 30 1/" "$(grep '^pwnet' "$T/o/plan" | tr '\n' /)"
V=0 pw "$T/pw1"
check "extra_password: a driver without AP_VLAN: the own VLAN's stays, the three others are left out, said" "0 00:00:00:00:00:00 password4/ no 1" \
	"$r $(tr '\n' / < "$T/o/psk-bcawl3") $([ -e "$T/o/vlan-bcawl3" ] && echo yes || echo no) $(grep -c 'network 1: 3 extra_password= for another VLAN ignored' "$T/err")"
check "extra_password: ... no bridge asked for" 0 "$(grep -c '^pwnet' "$T/o/plan")"
{ net 1 a psk2 password1 2g 5; xp '20|k|password3'; } > "$T/pw2"; V=0 pw "$T/pw2"
check "extra_password: ... none left: as without" "0  0" "$r $(ls "$T/o" | grep -E '^(psk|vlan)-') $(cat "$T"/o/sec-* | grep -cE 'wpa_psk_file|vlan_file')"
xp 1 2 3 4 5 6 7 8 | awk -F= '{ print $1 "=20|n" $2 "|password9" $2 }' > "$T/pw8"
{ net 1 a psk2 password1 2g 5; cat "$T/pw8"; } > "$T/pw2"; pw "$T/pw2"; check "extra_password: eight taken" "0 8" "$r $(wc -l < "$T/o/psk-bcawl3" | tr -d ' ')"
# refused: that network alone (-S), the list at a save; never with a password in the message
pwno() {	# name message lines... (after network 1's own six)
	w=$1 m=$2; shift 2
	{ printf '%s\n' "$@"; net 2 b sae password2 2g 5; } > "$T/pw2"
	rm -f "$T/slots"; GT_BE98_VSTA=1 gen "$T/pw2" -L "$T/pwo"; r=$?
	check "extra_password refused: $w" "1 1 0" "$r $(grep -cF -- "network 1: $m" "$T/err") $(grep -cE 'password[1-9]|secret' "$T/err")"
	rm -f "$T/slots"; GT_BE98_VSTA=1 gen "$T/pw2" -L "$T/pwo" -S; r=$?
	check "... and the other network runs" "0 skipped 1 bcawl3 2" "$r $(grep '^skipped' "$T/o/plan") $(awk '$1 == "bss" { print $3, $5 }' "$T/o/plan")"
}
P1='extra_password=20|k|password3'; N1=$(net 1 a psk2 password1 2g 5)
pwno "WPA2/WPA3" "extra_password= needs security=psk2" "$(net 1 a psk2sae password1 2g 5)" "$P1"
pwno "WPA3" "extra_password= needs security=psk2" "$(net 1 a sae password1 2g 5)" "$P1"
pwno "an open network" "extra_password= needs security=psk2" "$(net 1 a open x 2g 5 | sed '/^passphrase/d')" "$P1"
pwno "6 GHz" "extra_password= is not possible on 6 GHz" "$(net 1 a psk2 password1 "2g 6g" 5)" "$P1"
pwno "multi-link" "extra_password= refused with mld_ap=1" "$N1" mld_ap=1 "$P1"
pwno "802.11r" "extra_password= refused with ft=1" "$N1" ft=1 "$P1"
pwno "WPS" "extra_password= refused with wps=1" "$N1" wps=1 "$P1"
pwno "4-address clients" "extra_password= refused with wds=1 and proxy_arp=1" "$N1" wds=1 "$P1"
pwno "proxy ARP" "extra_password= refused with wds=1 and proxy_arp=1" "$N1" proxy_arp=1 "$P1"
pwno "a rate limit" "extra_password= refused with rate_down" "$N1" rate_down=10000 "$P1"
pwno "the main password again" "extra_password= k: the same password as passphrase=" "$N1" 'extra_password=20|k|password1'
pwno "a password twice" "extra_password= l: the same password as k" "$N1" "$P1" 'extra_password=30|l|password3'
pwno "a name twice" "extra_password= refused: name k listed twice" "$N1" "$P1" 'extra_password=30|k|password4'
pwno "a VLAN of no network" "extra_password= k: no network on VLAN 40" "$N1" 'extra_password=40|k|password3'
pwno "nine" "extra_password= refused: at most 8 per network" "$N1" "$(cat "$T/pw8")" "$P1"
pwno "a short password" "extra_password= refused: k: the password must be 8-63" "$N1" 'extra_password=20|k|secret'
pwno "a password of 64" "extra_password= refused: k: the password must be 8-63" "$N1" "extra_password=20|k|secret$(printf '%058d' 0)"
pwno "no name" "extra_password= refused: its name must be 1-32 bytes" "$N1" 'extra_password=20| |password3'
pwno "a long name" "extra_password= refused: its name must be 1-32 bytes" "$N1" "extra_password=20|$(printf '%033d' 0)|password3"
pwno "VLAN 0" "extra_password= refused: its VLAN must be 1..4094" "$N1" 'extra_password=0|k|password3'
pwno "no VLAN" "extra_password= refused: its VLAN must be 1..4094" "$N1" 'extra_password=|k|password3'
pwno "two fields" "extra_password= refused: VLAN|NAME|PASSWORD" "$N1" 'extra_password=20|password3'
# beside a multi-link network (the MLO build of the module, open-wifi eedfb720, qwf163): ft=1 stays
ftl() { cat "$T"/o/sec-* "$T"/o/bss-*.conf "$T"/o/hostapd-*.conf 2>/dev/null | grep -cE '^(mobility_domain|ft_|nas_identifier=ft-|wpa_key_mgmt=.*FT)'; }
{ printf 'country=DE\n'; net 1 a psk2 password1 "2g 5gl" 1; printf 'ft=1\n'; net 2 m sae password2 "5gh 6g" 2; printf 'mld_ap=1\n'; net 3 b psk2sae password3 2g 3; printf 'ft=1\n'; net 4 c psk2 password4 2g 4; } > "$T/ftm"
rm -f "$T/slots"; gen "$T/ftm" -M 1; a="$? $(grep -c 'ft=1 ignored' "$T/err") $([ "$(ftl)" -gt 0 ] && echo yes || echo no)"; cat "$T"/o/sec-* | grep FT | sort > "$T/ftmsec"
sed 's/^mld_ap=1$/mld_ap=0/' "$T/ftm" > "$T/ftmn"; rm -f "$T/slots"; gen "$T/ftmn" -M 1
check "ft=1 beside an MLO network: kept, no warning, the same 802.11r lines as beside none" "0 0 yes same" "$a $(cat "$T"/o/sec-* | grep FT | sort | cmp -s - "$T/ftmsec" && echo same)"
# steer=1 (gt-be98-wifi-steer): only with kv=1; the BSS sections do not
# change: the plan's kv line, and hostapd's station tracking on its radios
check "-F: feature steer follows KV (0 | 1)" "feature steer 0|feature steer 1" \
	"$(GT_BE98_KV=0 $SH "$G" -F | grep '^feature steer ')|$($SH "$G" -F | grep '^feature steer ')"
sed '/^kv=1$/a steer=1' "$T/kv" > "$T/kvs"
rm -f "$T/slots"; GT_BE98_KV=1 gen "$T/kvs"
check "KV=1 steer=1: plan line kv 1 1, the same three BSSes, no warning" "0 1 1 1@bcawl3 1@bcawl0 1@bcawl2 0" "$? $(kvp) $(kvl) $(grep -c 'steer' "$T/err")"
check "KV=1 steer=1: every BSS line as with steer=0" \
	"$(grep '^bss ' "$T/plan.kv0" | sed 's#/[^ ]*/##g')" "$(grep '^bss ' "$T/o/plan" | sed 's#/[^ ]*/##g')"
check "KV=1 steer=1: track_sta_max_num=100 + track_sta_max_age=180 once in each of the 3 radio configs" "3 3" \
	"$(grep -l '^track_sta_max_num=100$' "$T"/o/hostapd-*.conf | wc -l | tr -d ' ') $(grep -l '^track_sta_max_age=180$' "$T"/o/hostapd-*.conf | wc -l | tr -d ' ')"
# (no conf_ok: the confcheck builds lack CONFIG_WNM_AP, so kv=1 configs do not parse there)
rm -f "$T/slots"; GT_BE98_KV=1 gen "$T/kv"
check "KV=1 steer=0: no station tracking in any config" "0" "$(cat "$T"/o/hostapd-*.conf | grep -c '^track_sta_')"
rm -f "$T/slots"; GT_BE98_KV=0 gen "$T/kvs"
check "KV=0 steer=1: dropped with kv=1, said in the same warning, no kv line" "0 1 " \
	"$? $(grep -c 'network 1: kv=1 ignored: .*steer=1 (client steering) is ignored with it' "$T/err") $(kvp)"
{ net 1 a sae password1 "2g 5gl" 1; printf 'steer=1\n'; net 2 b sae password2 2g 2; printf 'kv=1\nsteer=0\n'; } > "$T/r"
rm -f "$T/slots"; GT_BE98_KV=1 gen "$T/r"
check "KV=1 steer=1 without kv=1: refused, said why" "1 yes" "$? $(grep -q 'network 1: steer=1 needs kv=1' "$T/err" && echo yes || echo no)"
rm -f "$T/slots"; GT_BE98_KV=1 gen "$T/r" -S
check "  -S: that network skipped, the other runs (kv 2 0)" "0 yes 2 0" "$? $(grep -q 'network 1 skipped: steer=1 needs kv=1' "$T/err" && echo yes || echo no) $(kvp)"
{ net 1 a sae password1 2g 1; printf 'kv=1\nsteer=2\n'; } > "$T/r"; rm -f "$T/slots"; GT_BE98_KV=1 gen "$T/r"
check "steer=2: refused, said why" "1 yes" "$? $(grep -q 'network 1: steer=2 refused' "$T/err" && echo yes || echo no)"

# ---- 10b8. U-APSD advertised on every BSS (open-wifi INV-UAPSD: the driver
# follows hostapd's per-BSS setting, hostapd's default is off; stock on) ----
{ net 1 s sae password1 "2g 5gl 5gh 6g" 1; net 2 w psk2 password2 "2g 5gl" 2
  printf 'network=3\nssid=o\nsecurity=open\nbands=2g\nvlan=3\n'; printf 'network=4\nssid=e\nsecurity=owe\nbands=6g\nvlan=4\n'; } > "$T/ua"
rm -f "$T/slots"; gen "$T/ua"
check "U-APSD: every BSS section once, every single-BSS config once (8 BSSes)" "0 8 8" \
	"$? $(cat "$T"/o/sec-* | grep -cx 'uapsd_advertisement_enabled=1') $(cat "$T"/o/bss-*.conf | grep -cx 'uapsd_advertisement_enabled=1')"
check "U-APSD: each radio config carries it once per BSS (2g: 3)" "3" "$(grep -cx 'uapsd_advertisement_enabled=1' "$T/o/hostapd-bcawl3.conf")"
check "U-APSD: never =0 anywhere" "" "$(grep -l 'uapsd_advertisement_enabled=0' "$T"/o/* 2>/dev/null)"
conf_ok "U-APSD"

# ---- 10c. radio features: HE (ax=), TWT responder (twt=), zero-wait DFS
# (zwdfs=), monitor (monitor=), LED (led=) ----
# HE/EHT (ax=, be=): HE on by default on every radio; EHT on by default on
# 5gl/5gh/6g, OFF on 2g (owner 2026-11-19, open-wifi DN24-1: the 2.4 GHz
# firmware never sounds an EHT client); each both ways
{ printf 'radio=2g\nax=1\nradio=5gl\nchannel=36\nwidth=80\nradio=5gh\nchannel=100\nwidth=40\n'
  net 1 a sae password1 "2g 5gl 5gh" 1; } > "$T/x1"
rm -f "$T/slots"; gen "$T/x1"; check "ax=1 on 2g, no ax key on 5gl/5gh: accepted" 0 $?
check "default: ieee80211ax=1 on 2g, 5gl and 5gh; ieee80211be=1 on 5gl and 5gh only (2g: none), once each" "1 0 1 1 1 1" \
	"$(for d in bcawl3 bcawl0 bcawl1; do grep -c '^ieee80211ax=1$' "$T/o/hdr-$d"; grep -c '^ieee80211be=1$' "$T/o/hdr-$d"; done | tr '\n' ' ' | sed 's/ $//')"
check "default 2g: no eht_* line and no ieee80211be line at all (be=0 is not written either)" "" "$(grep -E '^(eht_|ieee80211be)' "$T/o/hdr-bcawl3")"
# the 2g default with no radio=2g block at all (a list without radio blocks)
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/x1n"
rm -f "$T/slots"; gen "$T/x1n"; check "no radio=2g block: accepted, 2g HE without EHT, 5gl EHT" "0 1 0 1" \
	"$? $(grep -c '^ieee80211ax=1$' "$T/o/hdr-bcawl3") $(grep -c '^ieee80211be' "$T/o/hdr-bcawl3") $(grep -c '^ieee80211be=1$' "$T/o/hdr-bcawl0")"
# an explicit be=1 brings 2g EHT back (and its SU beamformer); be=1 with ax=0 still refused below
{ printf 'radio=2g\nbe=1\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/x1e"
rm -f "$T/slots"; gen "$T/x1e"; check "2g be=1 (explicit): accepted, ieee80211be=1 and eht_su_beamformer=1 once, no eht_mu" "0 1 1 0" \
	"$? $(grep -c '^ieee80211be=1$' "$T/o/hdr-bcawl3") $(grep -c '^eht_su_beamformer=1$' "$T/o/hdr-bcawl3") $(grep -c '^eht_mu_beamformer' "$T/o/hdr-bcawl3")"
conf_ok "2g be=1"
{ printf 'radio=2g\nax=0\nbe=1\n'; net 1 a sae password1 2g 1; } > "$T/x1f"
rm -f "$T/slots"; gen "$T/x1f"; check "2g ax=0 be=1: refused (EHT needs HE)" "1" "$?"
rm -f "$T/slots"; gen "$T/x1"	# back to the default list
check "5gl EHT at 80 MHz: eht_oper width/centre = the VHT ones (1/42); 5gh at 40: eht_oper_chwidth=0, no centre" "yes yes yes no" \
	"$(hdr_has bcawl0 eht_oper_chwidth=1) $(hdr_has bcawl0 eht_oper_centr_freq_seg0_idx=42) $(hdr_has bcawl1 eht_oper_chwidth=0) $(grep -q '^eht_oper_centr' "$T/o/hdr-bcawl1" && echo yes || echo no)"
check "2g EHT at 20 MHz: no operation width lines" "" "$(grep -E '^(he|eht)_oper' "$T/o/hdr-bcawl3")"
{ printf 'radio=2g\nax=1\nbe=0\nwidth=40\nradio=5gl\nax=0\nchannel=36\nwidth=80\nradio=5gh\nax=1\nbe=1\nchannel=100\nwidth=80\n'
  net 1 a sae password1 "2g 5gl 5gh" 1; } > "$T/xb"
rm -f "$T/slots"; gen "$T/xb"; check "2g ax=1 be=0 (40 MHz), 5gl ax=0 (be follows), 5gh ax=1 be=1: accepted" 0 $?
check "be=0 (a string \"0\"): 2g HE without EHT; ax=0: 5gl neither, nor any he/eht_oper line; 5gh both" "1 0 0 0 - 1 1" \
	"$(grep -c '^ieee80211ax=1$' "$T/o/hdr-bcawl3") $(grep -c '^ieee80211be' "$T/o/hdr-bcawl3") $(grep -c '^ieee80211ax' "$T/o/hdr-bcawl0") $(grep -c '^ieee80211be' "$T/o/hdr-bcawl0") -$(grep -E '^(he|eht)_oper' "$T/o/hdr-bcawl0") $(grep -c '^ieee80211ax=1$' "$T/o/hdr-bcawl1") $(grep -c '^ieee80211be=1$' "$T/o/hdr-bcawl1")"
check "ax=0: still VHT 80 (vht_oper_chwidth=1, centre 42)" "yes yes" "$(hdr_has bcawl0 vht_oper_chwidth=1) $(hdr_has bcawl0 vht_oper_centr_freq_seg0_idx=42)"
conf_ok "ax/be off"
if [ -n "$CONFCHECK" ]; then
	"$CONFCHECK" "$T"/o/hostapd-*.conf > "$T/ccb" 2>/dev/null
	check "hostapd reads 5gl ax=0 as HE/EHT off, 5gh as EHT 80 MHz centre 106" "be=0/ be=1/1/106" \
		"$(grep 'hostapd-bcawl0.conf' "$T/ccb" | grep -o 'be=0/') $(grep 'hostapd-bcawl1.conf' "$T/ccb" | grep -o 'be=1/1/106')"
fi
rm -f "$T/slots"; gen "$T/x1"	# back to the default list
check "5gl HE at 80 MHz: HE width/centre = the VHT ones (36 -> 42)" "yes yes" \
	"$(hdr_has bcawl0 he_oper_chwidth=1) $(hdr_has bcawl0 he_oper_centr_freq_seg0_idx=42)"
check "no he_twt_responder line by default (hostapd's own default: on)" "" "$(grep -h '^he_twt_responder' "$T"/o/hdr-*)"
check "default led=1 on every radio of -d, in band order" "led 2g bcawl3 1|led 5gl bcawl0 1|led 5gh bcawl1 1|led 6g bcawl2 1" \
	"$(grep '^led ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "no monitor line without monitor=1" "" "$(grep '^monitor ' "$T/o/plan")"
conf_ok "ax"
# PHYF-5 (open-wifi ledger): stock's transmit-beamformer lines on every
# band; 5/6 GHz SU+MU, 2.4 GHz SU only (stock txbf_bfr_cap 37); each only
# with the generation it belongs to (VHT on 5 GHz, HE with ax, EHT with be)
bf() { grep -E '^(vht_capab|(he|eht)_(su|mu)_beamformer)=' "$T/o/hdr-$1" | tr '\n' ' ' | sed 's/ $//'; }
BF5='vht_capab=[SU-BEAMFORMER][SU-BEAMFORMEE][MU-BEAMFORMER] he_su_beamformer=1 he_mu_beamformer=1 eht_su_beamformer=1 eht_mu_beamformer=1'
BF6='he_su_beamformer=1 he_mu_beamformer=1 eht_su_beamformer=1 eht_mu_beamformer=1'
check "PHYF-5 2g default (ax=1, EHT off): he_su_beamformer=1 only, no eht_*, no MU, no VHT" "he_su_beamformer=1" "$(bf bcawl3)"
check "PHYF-5 5gl 80 MHz: VHT SU/SU-bfee/MU, HE SU+MU, EHT SU+MU" "$BF5" "$(bf bcawl0)"
check "PHYF-5 5gh 40 MHz: the same set" "$BF5" "$(bf bcawl1)"
rm -f "$T/slots"; gen "$T/x1e"
check "PHYF-5 2g be=1: he_su_beamformer=1 eht_su_beamformer=1, no MU, no VHT" "he_su_beamformer=1 eht_su_beamformer=1" "$(bf bcawl3)"
rm -f "$T/slots"; gen "$T/xb"; check "PHYF-5 off-generations list: accepted" 0 $?
check "PHYF-5 2g be=0: HE SU only (no eht_* line)" "he_su_beamformer=1" "$(bf bcawl3)"
check "PHYF-5 5gl ax=0: vht_capab only (no he_*/eht_* line)" "vht_capab=[SU-BEAMFORMER][SU-BEAMFORMEE][MU-BEAMFORMER]" "$(bf bcawl0)"
check "PHYF-5 5gh ax=1 be=1 80 MHz: the full set" "$BF5" "$(bf bcawl1)"
conf_ok "PHYF-5 off-generations"
{ printf 'radio=6g\nchannel=37\nwidth=160\n'; net 1 a sae password1 6g 1; } > "$T/xbf6"
rm -f "$T/slots"; gen "$T/xbf6"; check "PHYF-5 6g 160 MHz: accepted" 0 $?
check "PHYF-5 6g (default be=1): HE SU+MU, EHT SU+MU, no vht_capab" "$BF6" "$(bf bcawl2)"
{ printf 'radio=6g\nchannel=37\nwidth=320\n'; net 1 a sae password1 6g 1; } > "$T/xbf6"
rm -f "$T/slots"; gen "$T/xbf6"; check "PHYF-5 6g 320 MHz: accepted, the same set once" "0 $BF6" "$? $(bf bcawl2)"
{ printf 'radio=6g\nbe=0\nchannel=37\nwidth=160\n'; net 1 a sae password1 6g 1; } > "$T/xbf6"
rm -f "$T/slots"; gen "$T/xbf6"; check "PHYF-5 6g be=0: HE SU+MU only" "0 he_su_beamformer=1 he_mu_beamformer=1" "$? $(bf bcawl2)"
conf_ok "PHYF-5 6g"
rm -f "$T/slots"; gen "$T/x1"	# back to the default list
{ printf 'radio=5gh\nchannel=100\nwidth=40\n'; net 1 a sae password1 5gh 1; } > "$T/x2"
rm -f "$T/slots"; gen "$T/x2"; check "5gh HE at 40 MHz: he_oper_chwidth=0, no HE centre" "yes no" \
	"$(hdr_has bcawl1 he_oper_chwidth=0) $(grep -q '^he_oper_centr' "$T/o/hdr-bcawl1" && echo yes || echo no)"
{ printf 'radio=6g\nax=1\ntwt=0\nradio=2g\ntwt=1\nradio=5gl\ntwt=0\n'; net 1 a sae password1 "2g 5gl 6g" 1; } > "$T/x3"
rm -f "$T/slots"; gen "$T/x3"; check "6g ax=1 (implicit anyway) + twt on three radios: accepted" 0 $?
check "6g: one ieee80211ax=1 line" 1 "$(grep -c '^ieee80211ax=1$' "$T/o/hdr-bcawl2")"
check "twt=0 -> he_twt_responder=0 (6g, 5gl); twt=1 -> no line (2g)" "yes yes no" \
	"$(hdr_has bcawl2 he_twt_responder=0) $(hdr_has bcawl0 he_twt_responder=0) $(grep -q '^he_twt_responder' "$T/o/hdr-bcawl3" && echo yes || echo no)"
check "the single-BSS config carries he_twt_responder=0 too" 1 "$(grep -c '^he_twt_responder=0$' "$T/o/bss-bcawl2.conf")"
conf_ok "twt"
# [COLOR] bss_color: off by default = no line, a number as given, auto = from the radio address
{ printf 'radio=5gl\nbss_color=17\nradio=6g\nbss_color=auto\nradio=5gh\nbss_color=auto\n'; net 1 a sae password1 "2g 5gl 5gh 6g" 1; } > "$T/x3c"
rm -f "$T/slots"; gen "$T/x3c"; check "bss_color=17 (5gl), auto (5gh, 6g), no key (2g): accepted, no warning about it" "0 0" "$? $(grep -c bss_color "$T/err")"
check "5gl: he_bss_color=17 once, in the radio and in the single-BSS config; 2g: no line (the default)" "1 1 0" \
	"$(grep -c '^he_bss_color=17$' "$T/o/hdr-bcawl0") $(grep -c '^he_bss_color=17$' "$T/o/bss-bcawl0.conf") $(grep -c '^he_bss_color' "$T/o/hdr-bcawl3")"
c5=$(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl1") c6=$(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl2")
check "auto: 1..63, not the same on 5gh and 6g" yes "$([ "$c5" -ge 1 ] && [ "$c5" -le 63 ] && [ "$c6" -ge 1 ] && [ "$c6" -le 63 ] && [ "$c5" != "$c6" ] && echo yes || echo "no: $c5 $c6")"
conf_ok "bss_color"
rm -f "$T/slots"; gen "$T/x3c"; check "auto: the same colours at the next start" "$c5 $c6" \
	"$(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl1") $(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl2")"
check "auto: one value over every awk and shell (the documentation addresses of this test)" "27 7" "$c5 $c6"
{ net 1 a sae password1 "2g 5gl 5gh 6g" 1; net 2 b sae password1 "2g 5gl" 2; } > "$T/x3d"
rm -f "$T/slots"; gen "$T/x3d"; check "a list with no radio block at all: no radio gets a colour, no warning" "0 0 0" \
	"$? $(cat "$T"/o/hdr-bcawl* "$T"/o/bss-bcawl*.conf | grep -c '^he_bss_color') $(grep -c bss_color "$T/err")"
GT_BE98_BSS_COLOR=auto; export GT_BE98_BSS_COLOR # the default auto, kept working for the day it is switched on
rm -f "$T/slots"; gen "$T/x3d"; c2=$(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl3"); check "BSS_COLOR=auto: a list with no radio block at all: every radio gets the colour auto gives it, once, no warning" "0 ${c2:-none} 1 $c5 $c6 0" \
	"$? $(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl3") $(grep -c '^he_bss_color=' "$T/o/hdr-bcawl0") $(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl1") $(sed -n 's/^he_bss_color=//p' "$T/o/hdr-bcawl2") $(grep -c bss_color "$T/err")"
check "BSS_COLOR=auto: the default colour is the same in every single-BSS config of the radio" "1" "$(cat "$T"/o/bss-bcawl3*.conf | grep '^he_bss_color=' | sort -u | grep -c "^he_bss_color=$c2\$")"
{ net 1 a sae password1 "2g 5gl" 1; printf 'radio=2g\nbss_color=off\n'; } > "$T/x3d"; rm -f "$T/slots"; gen "$T/x3d"
check "BSS_COLOR=auto, bss_color=off: none on 2g, the default stays on 5gl" "0 1 0" "$? $(grep -c '^he_bss_color=' "$T/o/hdr-bcawl0") $(grep -c '^he_bss_color' "$T/o/hdr-bcawl3")"
{ printf 'radio=2g\nax=0\n'; net 1 a sae password1 2g 1; } > "$T/x3d"; rm -f "$T/slots"; gen "$T/x3d"
check "BSS_COLOR=auto, 2g ax=0: no colour, no warning" "0 0 0" "$? $(grep -c '^he_bss_color' "$T/o/hdr-bcawl3") $(grep -c bss_color "$T/err")"
unset GT_BE98_BSS_COLOR
{ printf 'radio=2g\nax=0\nbss_color=5\n'; net 1 a sae password1 2g 1; } > "$T/x3d"
rm -f "$T/slots"; gen "$T/x3d"; check "2g ax=0 + bss_color=5: accepted, warned, no line" "0 1 0" "$? $(grep -c 'bss_color=5 ignored with ax=0' "$T/err") $(grep -c '^he_bss_color' "$T/o/hdr-bcawl3")"
# [TWT-SR] HE spatial reuse (spr_*): hostapd he_spr_*, each field only with its SR Control bit
{ printf 'radio=5gl\nspr_ctrl=12\nspr_nsrg=10\nspr_srg_min=2\nspr_srg_max=15\nspr_srg_colors=1,2,10,63\nspr_srg_bssid=0 5\nradio=6g\nspr_ctrl=1\n'; net 1 a sae password1 "2g 5gl 6g" 1; } > "$T/x3s"
rm -f "$T/slots"; gen "$T/x3s"; check "spr_ctrl=12 with its fields (5gl) + spr_ctrl=1 (6g): accepted" 0 $?
check "5gl: the six he_spr_* lines, as given (lists space-separated)" "yes yes yes yes yes yes" \
	"$(hdr_has bcawl0 he_spr_sr_control=12) $(hdr_has bcawl0 he_spr_non_srg_obss_pd_max_offset=10) $(hdr_has bcawl0 he_spr_srg_obss_pd_min_offset=2) $(hdr_has bcawl0 he_spr_srg_obss_pd_max_offset=15) $(hdr_has bcawl0 'he_spr_srg_bss_colors=1 2 10 63') $(hdr_has bcawl0 'he_spr_srg_partial_bssid=0 5')"
check "6g spr_ctrl=1: the control line only; 2g without spr_ctrl: no he_spr line" "yes 1 0" \
	"$(hdr_has bcawl2 he_spr_sr_control=1) $(grep -c '^he_spr_' "$T/o/hdr-bcawl2") $(grep -c '^he_spr_' "$T/o/hdr-bcawl3")"
check "the single-BSS config carries he_spr_sr_control too" 1 "$(grep -c '^he_spr_sr_control=12$' "$T/o/bss-bcawl0.conf")"
conf_ok "spr"
{ printf 'radio=2g\nax=0\nspr_ctrl=2\n'; net 1 a sae password1 2g 1; } > "$T/x3t"
rm -f "$T/slots"; gen "$T/x3t"; check "2g ax=0 + spr_ctrl=2: accepted, warned, no he_spr line" "0 yes 0" \
	"$? $(grep -q 'spr_ctrl=2 ignored with ax=0' "$T/err" && echo yes || echo no) $(grep -c '^he_spr_' "$T/o/hdr-bcawl3")"
{ printf 'country=US\nradio=5gl\nzwdfs=1\nchannel=52\nwidth=80\nradio=5gh\nzwdfs=0\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/x4"
rm -f "$T/slots"; gen "$T/x4"; check "country=US: zwdfs=1 on 5gl, zwdfs=0 on 5gh: accepted, no zwdfs warning" "0 no" \
	"$? $(grep -q 'zwdfs' "$T/err" && echo yes || echo no)"
check "country=US: zwdfs=1 -> enable_background_radar=1 on 5gl only (zwdfs=0: none)" "yes no" \
	"$(hdr_has bcawl0 enable_background_radar=1) $(grep -q '^enable_background_radar' "$T/o/hdr-bcawl1" && echo yes || echo no)"
gen "$T/x4" -c; conf_ok "zwdfs"
# [open-wifi ZW-N3] an ETSI DFS region (every country but US and JP, as the
# driver labels it): zwdfs=1 is dropped with a warning, never written, and
# the radio still renders (an old stored zwdfs=1 after a country change)
sed 's/^country=US$/country=JP/' "$T/x4" > "$T/x4j"
rm -f "$T/slots"; gen "$T/x4j" -c; check "country=JP (DFS region JP): enable_background_radar=1 written, no warning" "0 yes no" \
	"$? $(hdr_has bcawl0 enable_background_radar=1) $(grep -q 'zwdfs' "$T/err" && echo yes || echo no)"
for cc in FR DE GB CA -; do
	ec=$cc
	if [ "$cc" = - ]; then ec=FR; sed '/^country=/d' "$T/x4" > "$T/x4e"; else sed "s/^country=US\$/country=$cc/" "$T/x4" > "$T/x4e"; fi
	rm -f "$T/slots"; gen "$T/x4e" -c; rc=$?
	check "country=$cc (ETSI region; - = absent, the FR default): accepted, no enable_background_radar anywhere" "0 " \
		"$rc $(grep -l '^enable_background_radar' "$T"/o/* 2>/dev/null | tr '\n' ' ')"
	check "country=$cc: the warning names radio 5gl, zwdfs and the country (5gh zwdfs=0: no warning)" "1 0" \
		"$(grep -c "warning: radio 5gl: zwdfs=1 ignored: .* in country $ec (an ETSI DFS region" "$T/err") $(grep -c 'radio 5gh: zwdfs' "$T/err")"
	check "country=$cc: the 5gl radio still renders on its DFS channel (channel=52, ieee80211h=1)" "yes yes" \
		"$(hdr_has bcawl0 channel=52) $(hdr_has bcawl0 ieee80211h=1)"
done
conf_ok "zwdfs dropped (ETSI)"
# [ZW80] chl_has <ifname> <channel>: the 5 GHz chanlist= of its header lists
# that channel (ranges a-b expanded); weather <ifname>: how many of 116-128
chl_has() { awk -F= -v c="$2" '$1 == "chanlist" { n = split($2, t, " "); for (i = 1; i <= n; i++) { split(t[i], r, "-"); hi = (r[2] == "") ? r[1] : r[2]; if (c + 0 >= r[1] + 0 && c + 0 <= hi + 0) f = 1 } } END { print f ? "yes" : "no" }' "$T/o/hdr-$1"; }
weather() { k=0; for c in 116 120 124 128; do [ "$(chl_has "$1" $c)" = yes ] && k=$((k + 1)); done; echo $k; }
zw80() {	# zw80 <label> <expected enable_background_radar>
	{ printf 'country=DE\nradio=5gh\nzwdfs=1\nchannel=100\nwidth=80\n'; net 1 a sae password1 5gh 1; } > "$T/x4w"
	rm -f "$T/slots"; gen "$T/x4w" -c
	check "ZW80 $1, country=DE, 5gh 100/80 zwdfs=1: accepted, enable_background_radar=$2, vht_oper_chwidth=1" "0 $2 yes" \
		"$? $(hdr_has bcawl1 enable_background_radar=1) $(hdr_has bcawl1 vht_oper_chwidth=1)"
	check "ZW80 $1: chanlist has 100 104 108 112 132 136, no weather-radar channel (116-128)" "yes yes yes yes yes yes 0" \
		"$(for c in 100 104 108 112 132 136; do chl_has bcawl1 $c; done | tr '\n' ' ')$(weather bcawl1)"
	conf_ok "zw80 $1"
}
# [open-wifi ZW-ETSI] 5gh in an ETSI region (function zwetsi5gh): on by default at 20 and 40 MHz, at 80 MHz only with
# a driver that carries ZW-HOME-RADAR (GT_BE98_ZWHOME), never at 160 MHz or on a block with 120-128
{ printf 'country=DE\nradio=5gl\nzwdfs=1\nchannel=52\nwidth=80\nradio=5gh\nzwdfs=1\nchannel=100\nwidth=40\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/x4z"
rm -f "$T/slots"; gen "$T/x4z" -c; check "ZW-ETSI country=DE, zwdfs=1 on both: 5gh 100/40 writes enable_background_radar=1, 5gl still dropped with a warning" "0 yes no 0 1" \
	"$? $(hdr_has bcawl1 enable_background_radar=1) $(hdr_has bcawl0 enable_background_radar=1) $(grep -c 'radio 5gh: zwdfs=1 ignored' "$T/err") $(grep -c 'radio 5gl: zwdfs=1 ignored' "$T/err")"
conf_ok "zwdfs 5gh ETSI"
sed 's/^country=DE$/country=US/' "$T/x4z" > "$T/x4zu"
rm -f "$T/slots"; gen "$T/x4zu" -c; check "ZW-ETSI country=US: both radios write it, no warning" "0 yes yes no" \
	"$? $(hdr_has bcawl1 enable_background_radar=1) $(hdr_has bcawl0 enable_background_radar=1) $(grep -q 'zwdfs' "$T/err" && echo yes || echo no)"
# zwd <country> <channel> <width> [more radio lines]: is it on, and is anything said about it?
zwd() {
	{ printf 'country=%s\nradio=5gh\nchannel=%s\nwidth=%s\n' "$1" "$2" "$3"; [ -n "${4:-}" ] && printf '%b' "$4"; net 1 a sae password1 5gh 1; } > "$T/x4d"
	rm -f "$T/slots"; gen "$T/x4d" -c || { echo refused; return; }
	echo "$(hdr_has bcawl1 enable_background_radar=1)$(grep -q 'zwdfs' "$T/err" && echo /warned)"
}
check "ZW-ETSI default (no zwdfs=), DE, 20 MHz on 100 116 132 140: on" "yes yes yes yes" "$(zwd DE 100 20) $(zwd DE 116 20) $(zwd DE 132 20) $(zwd DE 140 20)"
check "ZW-ETSI default, DE and FR, 40 MHz on 100 104 108 132 136: on" "yes yes yes yes yes" "$(zwd DE 100 40) $(zwd DE 104 40) $(zwd FR 108 40) $(zwd DE 132 40) $(zwd DE 136 40)"
conf_ok "zwdfs 5gh ETSI default"
check "ZW-ETSI default, 100/80: off without ZW-HOME-RADAR in the driver, on with it; nothing said" "no yes" "$(GT_BE98_ZWHOME=0; export GT_BE98_ZWHOME; zwd DE 100 80) $(GT_BE98_ZWHOME=1; export GT_BE98_ZWHOME; zwd DE 100 80)"
check "ZW-ETSI default, a block with 120-128 (120/20 128/20 116/40 124/40 116/80 100/160): off, nothing said, also with ZW-HOME-RADAR" "no no no no no no" \
	"$(GT_BE98_ZWHOME=1; export GT_BE98_ZWHOME; echo "$(zwd DE 120 20) $(zwd DE 128 20) $(zwd DE 116 40) $(zwd DE 124 40) $(zwd DE 116 80) $(zwd DE 100 160)")"
check "ZW-ETSI zwdfs=0: off at 20, 40, 80 MHz" "no no no" "$(zwd DE 100 20 'zwdfs=0\n') $(zwd DE 100 40 'zwdfs=0\n') $(GT_BE98_ZWHOME=1; export GT_BE98_ZWHOME; zwd DE 100 80 'zwdfs=0\n')"
check "ZW-ETSI zwdfs=1 where it is not offered (100/80 old driver, 120/20, 100/160): off, with a warning" "no/warned no/warned no/warned" \
	"$(GT_BE98_ZWHOME=0; export GT_BE98_ZWHOME; zwd DE 100 80 'zwdfs=1\n') $(zwd DE 120 20 'zwdfs=1\n') $(zwd DE 100 160 'zwdfs=1\n')"
check "ZW-ETSI default with punct= at 80 MHz: off" "no" "$(GT_BE98_ZWHOME=1; export GT_BE98_ZWHOME; zwd DE 100 80 'be=1\npunct=0x0008\n')"
check "ZW-ETSI default is for ETSI only: US and JP stay off without zwdfs=1" "no no" "$(zwd US 100 40) $(zwd JP 100 40)"
{ printf 'country=DE\nradio=5gh\nchannel=auto\nwidth=40\n'; net 1 a sae password1 5gh 1; } > "$T/x4a"
rm -f "$T/slots"; gen "$T/x4a" -c; check "ZW-ETSI default with channel=auto: off, nothing said" "0 no no" "$? $(hdr_has bcawl1 enable_background_radar=1) $(grep -q 'zwdfs' "$T/err" && echo yes || echo no)"
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=40\n'; net 1 a sae password1 5gh 1; } > "$T/x4n"
rm -f "$T/slots"; gen "$T/x4n"; check "ZW-ETSI default without -c (no 802.11h, so no radar handling): off" "no" "$(hdr_has bcawl1 enable_background_radar=1)"
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=40\n'; net 1 m sae password1 "5gh 6g" 1; printf 'mld_ap=1\n'; } > "$T/x4m"
rm -f "$T/slots"; gen "$T/x4m" -c -M 1; check "ZW-ETSI default beside an MLO network: the network is accepted, 5gh off" "0 no" "$? $(hdr_has bcawl1 enable_background_radar=1)"
sed 's/^radio=5gh$/radio=5gh\nzwdfs=1/' "$T/x4m" > "$T/x4m1"; rm -f "$T/slots"; gen "$T/x4m1" -c -M 1; check "ZW-ETSI zwdfs=1 beside an MLO network: still refused" "yes" "$([ $? != 0 ] && echo yes || echo no)"
{ cat "$T/x4m1"; net 2 p sae password1 5gh 2; } > "$T/x4m2"
rm -f "$T/slots"; gen "$T/x4m2" -c -M 1 -S; check "ZW-ETSI the same with -S (skip what is refused) and a plain network: the MLO network is skipped, zwdfs=1 stands" "0 yes yes" \
	"$? $(hdr_has bcawl1 enable_background_radar=1) $(grep -q 'network 1.*zero-wait DFS under an MLD link' "$T/err" && echo yes || echo no)"
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=40\nstation=5gh\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; net 1 a sae password1 5gh 1; } > "$T/x4s"
rm -f "$T/slots"; gen "$T/x4s" -c -U "5gh=5500"; check "ZW-ETSI default on the station radio: off" "no" "$(hdr_has bcawl1 enable_background_radar=1)"
# the same two radios with zwdfs=1 written by the user: dropped too, and the warning names the reason
sed 's/^radio=5gh$/radio=5gh\nzwdfs=1/' "$T/x4s" > "$T/x4s1"
rm -f "$T/slots"; gen "$T/x4s1" -c -U "5gh=5500"; check "ZW-ETSI zwdfs=1 on the station radio: dropped, the warning names the station" "0 no 1" \
	"$? $(hdr_has bcawl1 enable_background_radar=1) $(grep -c 'radio 5gh: zwdfs=1 ignored .*station radio' "$T/err")"
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=40\nbackhaul=5gh\nssid=bh\nsecurity=sae\npassphrase=saepassword1\n'; net 1 a sae password1 5gh 1; } > "$T/x4b"
rm -f "$T/slots"; gen "$T/x4b" -c; check "a backhaul on 5gh is refused (so zero-wait never meets one)" "yes" "$([ $? != 0 ] && grep -q 'backhaul 2g|5gl|6g' "$T/err" && echo yes || echo no)"
{ printf 'country=DE\nradio=5gh\nchannel=100\nwidth=40\nmonitor=1\n'; net 1 a sae password1 "2g 5gh" 1; } > "$T/x4o"
rm -f "$T/slots"; gen "$T/x4o" -c; check "ZW-ETSI default on a monitor: the radio has no hostapd config at all" "0 none" \
	"$? $(grep -l '^enable_background_radar' "$T"/o/* 2>/dev/null || ls "$T"/o/*bcawl1* 2>/dev/null || echo none)"
check "-F: feature zwdfs_etsi_5gh 1" "feature zwdfs_etsi_5gh 1" "$($SH "$G" -F | grep '^feature zwdfs_etsi_5gh ')"
# [ZW80] 5gh at 80 MHz with zero-wait (buildroot hostapd 0005: an 80 MHz AP keeps a 40 MHz standby):
# enable_background_radar=1, 80 MHz, and a chanlist with 100-112 and 132-136 and no weather-radar channel
# (120-128, nor 116: the primary of the 116/40 and 116/80 blocks)
GT_BE98_ZWHOME=1; export GT_BE98_ZWHOME; zw80 "driver with ZW-HOME-RADAR" "yes"
GT_BE98_ZWHOME=0; zw80 "driver without it" "no"
unset GT_BE98_ZWHOME
# monitor: the radio carries no BSS, its networks keep their slots
{ net 1 a sae password1 "2g 5gh" 1; net 2 b sae password2 5gh 2; } > "$T/x5"
rm -f "$T/slots"; gen "$T/x5"; check "monitor control: 5gh carries two BSSes" "bcawl1 bcawl1-1" \
	"$(awk '$1 == "bss" && $2 == "bcawl1" { print $3 }' "$T/o/plan" | tr '\n' ' ' | sed 's/ $//')"
{ printf 'country=US\nradio=5gh\nmonitor=1\nchannel=149\nwidth=80\n'; cat "$T/x5"; } > "$T/x6"
gen "$T/x6"; check "monitor=1 on 5gh: accepted, warned" "0 yes" "$? $(grep -q '5gh (bcawl1) is a monitor' "$T/err" && echo yes || echo no)"
check "monitor=1: no BSS and no config on bcawl1, 2g untouched" "- none bcawl3" \
	"-$(awk '$1 == "bss" && $2 == "bcawl1"' "$T/o/plan") $(ls "$T"/o/*bcawl1* 2>/dev/null || echo none) $(awk '$1 == "bss" { print $3 }' "$T/o/plan" | tr '\n' ' ' | sed 's/ $//')"
check "monitor line: 5gh bcawl1 149 (5745 MHz) at 80, centre 155 (5775 MHz)" "monitor 5gh bcawl1 5745 80 5775" "$(grep '^monitor ' "$T/o/plan")"
check "monitor=1: the 5gh slots are kept" "5gh 0 1 0|5gh 1 2 1" "$(grep '^5gh ' "$T/slots" | tr '\n' '|' | sed 's/|$//')"
gen "$T/x5"; check "monitor off again: the same two BSSes" "bcawl1 bcawl1-1" \
	"$(awk '$1 == "bss" && $2 == "bcawl1" { print $3 }' "$T/o/plan" | tr '\n' ' ' | sed 's/ $//')"
{ printf 'radio=5gh\nmonitor=0\n'; cat "$T/x5"; } > "$T/x7"
gen "$T/x7"; check "monitor=0 (a string \"0\"): BSSes rendered, no monitor line" "2 0" \
	"$(awk '$1 == "bss" && $2 == "bcawl1"' "$T/o/plan" | wc -l | tr -d ' ') $(grep -c '^monitor ' "$T/o/plan")"
mon() {	# band channel width -> the monitor line
	printf 'radio=%s\nmonitor=1\nchannel=%s\nwidth=%s\n' "$1" "$2" "$3" > "$T/xm"; net 1 a sae password1 2g 1 >> "$T/xm"
	rm -f "$T/slots"; [ "$1" = 2g ] && { printf 'radio=%s\nmonitor=1\nchannel=%s\nwidth=%s\n' "$1" "$2" "$3"; net 1 a sae password1 5gl 1; } > "$T/xm"
	gen "$T/xm" && grep '^monitor ' "$T/o/plan"
}
check "monitor freq/centre (HT40_2G=1): 2g 6/40, 2g 11/40, 5gl 40/40, 6g 37/320, 6g 5/20" \
	"monitor 2g bcawl3 2437 40 2447|monitor 2g bcawl3 2462 40 2452|monitor 5gl bcawl0 5200 40 5190|monitor 6g bcawl2 6135 320 6105|monitor 6g bcawl2 5975 20 5975" \
	"$(export GT_BE98_HT40_2G=1; { mon 2g 6 40; mon 2g 11 40; mon 5gl 40 40; mon 6g 37 320; mon 6g 5 20; } | tr '\n' '|' | sed 's/|$//')"
check "monitor 2g 6/40 with HT40_2G=0 (the default): at 20 MHz" "monitor 2g bcawl3 2437 20 2437" "$(mon 2g 6 40)"
{ printf 'radio=5gh\nmonitor=1\nenabled=0\n'; net 1 a sae password1 5gh 1; } > "$T/x8"
rm -f "$T/slots"; gen "$T/x8"; check "monitor=1 with enabled=0: no monitor" "0 0" "$? $(grep -c '^monitor ' "$T/o/plan")"
{ printf 'radio=2g\nled=0\nradio=6g\nled=1\n'; net 1 a sae password1 2g 1; } > "$T/x9"
rm -f "$T/slots"; gen "$T/x9"; check "led=0 on 2g (a string \"0\"), led=1 on 6g" "led 2g bcawl3 0|led 6g bcawl2 1" \
	"$(grep -E '^led (2g|6g) ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "no txpower line by default (auto)" "" "$(grep '^txpower ' "$T/o/plan")"
# [THERMAL/TXPWR] txpower=auto|1..31 dBm: a plan line per radio with a value
{ printf 'radio=5gl\ntxpower=20\nradio=6g\ntxpower=auto\nradio=2g\ntxpower=31\n'; net 1 a sae password1 2g 1; } > "$T/xt"
rm -f "$T/slots"; gen "$T/xt"; check "txpower=20 on 5gl, 31 on 2g, auto on 6g: two plan lines in band order" \
	"0 txpower 2g bcawl3 31|txpower 5gl bcawl0 20" "$? $(grep '^txpower ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "txpower: nothing in the hostapd configs" "" "$(grep -h txpower "$T"/o/hostapd-*.conf)"
check "-F: feature txpower 1, range 1 31" "feature txpower 1|txpower 1 31" \
	"$($SH "$G" -F | grep -E '^(feature )?txpower ' | tr '\n' '|' | sed 's/|$//')"
rm -f "$T/slots"; gen "$T/x9"; cp "$T/slots.keep" "$T/slots.keep0"; cp "$T/slots" "$T/slots.keep"	# refuse() compares with this state
for kv in 'radio=6g ax=0' 'radio=2g ax=2' 'radio=5gl be=2' 'radio=5gl twt=x' 'radio=2g zwdfs=1' 'radio=6g zwdfs=1' 'radio=5gl zwdfs=01' \
	'radio=5gl bss_color=0' 'radio=5gl bss_color=64' 'radio=5gl bss_color=x' 'radio=5gh monitor=yes' 'radio=2g led=2' 'radio=5gl txpower=0' 'radio=5gl txpower=32' 'radio=6g txpower=020' 'radio=2g txpower=max'; do
	{ printf '%s\n%s\n' "${kv%% *}" "${kv#* }"; net 1 a sae password1 2g 1; } > "$T/r"; refuse "$kv" "$T/r"
done
{ net 1 a sae password1 2g 1; printf 'twt=1\n'; } > "$T/r"; refuse "network twt=1 (TWT is radio-wide)" "$T/r"
# [TWT-SR] spr_*: out of range, or a field without its SR Control bit (or the bit without its field)
for kv in 'spr_ctrl=32' 'spr_ctrl=x' 'spr_nsrg=21' 'spr_srg_min=-1' 'spr_srg_colors=64' 'spr_srg_bssid=a' \
	'spr_ctrl=4' 'spr_nsrg=5' 'spr_ctrl=8\nspr_srg_min=1' 'spr_srg_colors=1' 'spr_ctrl=8\nspr_srg_min=9\nspr_srg_max=3'; do
	{ printf 'radio=5gl\n'"$kv"'\n'; net 1 a sae password1 5gl 1; } > "$T/r"; refuse "radio=5gl $kv" "$T/r"
done
{ printf 'radio=5gl\nax=0\nbe=1\n'; net 1 a sae password1 2g 1; } > "$T/r"; refuse "be=1 with ax=0 (EHT needs HE)" "$T/r"
{ printf 'radio=6g\nbe=0\nchannel=37\nwidth=320\n'; net 1 a sae password1 6g 1; } > "$T/r"; refuse "6g be=0 at 320 MHz" "$T/r"
mv "$T/slots.keep0" "$T/slots.keep"

# ---- 11. -F: what the generator supports ----
check "-F: exit 0 without -n/-o" 0 "$($SH "$G" -F > "$T/feat" 2>&1; echo $?)"
check "-F: schedule and max_clients on, 6g up to 320 MHz, twt not yet, wds on" \
	"feature schedule 1|feature max_clients 1|width 6g 20 40 80 160 320|width 5gl 20 40 80 160|feature twt 0|feature wds 1|feature width320 1" \
	"$(for k in 'feature schedule ' 'feature max_clients ' 'width 6g ' 'width 5gl ' 'feature twt ' 'feature wds ' 'feature width320 '; do grep "^$k" "$T/feat"; done | tr '\n' '|' | sed 's/|$//')"
check "-F: the radio features he, eht, twt_responder, zwdfs, monitor, led" \
	"feature he 1|feature eht 1|feature twt_responder 1|feature zwdfs 1|feature monitor 1|feature led 1|" \
	"$(for k in he eht twt_responder zwdfs monitor led; do grep "^feature $k " "$T/feat"; done | tr '\n' '|')"
check "-F: feature airtime 1" "feature airtime 1" "$(grep '^feature airtime' "$T/feat")"
check "-F: feature bss_color 1" "feature bss_color 1" "$(grep '^feature bss_color ' "$T/feat")"
check "-F: feature spr 1 (HE spatial reuse, TWT-SR)" "feature spr 1" "$(grep '^feature spr ' "$T/feat")"
check "-F: station and routed networks, the station security modes" "feature station 1|feature routed 1|station_security psk2 psk2sae sae owe" \
	"$(grep -E '^(feature (station|routed)|station_security) ' "$T/feat" | tr '\n' '|' | sed 's/|$//')"
check "-F: the security list is the one the checks take" "open owe open-owe owe-transition psk2 psk2sae sae sae-ext sae-ext-only wpa2-eap wpa3-eap wpa2-wpa3-eap wpa3-eap-192" \
	"$(sed -n 's/^security //p' "$T/feat")"
# the manifest both ways: every band x width the generator accepts on the
# band's default channel is listed by -F, and nothing else
cp "$T/slots" "$T/slots.f"	# restored after 11b (the refusals below compare to it)
for b in 2g 5gl 5gh 6g; do
	listed=$(sed -n "s/^width $b //p" "$T/feat")
	took=''
	for w in 20 40 60 80 160 320; do
		{ printf 'radio=%s\nwidth=%s\n' "$b" "$w"; net 1 a sae password1 "$b" 1; } > "$T/r"
		rm -f "$T/slots"; gen "$T/r" && took="$took $w"
	done
	check "-F: width $b lists exactly what the generator accepts" "$listed" "${took# }"
done

# ---- 11b. 6 GHz widths: op_class + HE/EHT centre indices ----
# expected values by hand from 802.11ax Annex E / 802.11be (op_class 131-134,
# 137; blocks from channel 1; 320-1 centres 31/95/159 first, else 320-2 191)
w6() {	# channel width [be] -> the 6g radio lines after channel=
	{ printf 'radio=6g\nchannel=%s\nwidth=%s\n%s' "$1" "$2" "${3:+be=$3
}"; net 1 a sae password1 6g 1; } > "$T/w6"
	rm -f "$T/slots"; gen "$T/w6" -6 "${W6TOP:-233}" || { echo refused; return; }
	grep -E '^(op_class|he_oper|ieee80211be|eht_oper)' "$T/o/hdr-bcawl2" | tr '\n' ' ' | sed 's/ $//'
}
for t in \
	"37 20|op_class=131" \
	"37 40|op_class=132 he_oper_chwidth=0 he_oper_centr_freq_seg0_idx=35" \
	"37 80|op_class=133 he_oper_chwidth=1 he_oper_centr_freq_seg0_idx=39" \
	"37 160|op_class=134 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=47" \
	"37 320|op_class=137 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=47 ieee80211be=1 eht_oper_chwidth=9 eht_oper_centr_freq_seg0_idx=31" \
	"33 160|op_class=134 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=47" \
	"33 320|op_class=137 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=47 ieee80211be=1 eht_oper_chwidth=9 eht_oper_centr_freq_seg0_idx=31" \
	"1 40|op_class=132 he_oper_chwidth=0 he_oper_centr_freq_seg0_idx=3" \
	"5 80|op_class=133 he_oper_chwidth=1 he_oper_centr_freq_seg0_idx=7" \
	"1 320|op_class=137 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=15 ieee80211be=1 eht_oper_chwidth=9 eht_oper_centr_freq_seg0_idx=31" \
	"65 320|op_class=137 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=79 ieee80211be=1 eht_oper_chwidth=9 eht_oper_centr_freq_seg0_idx=95" \
	"189 320|op_class=137 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=175 ieee80211be=1 eht_oper_chwidth=9 eht_oper_centr_freq_seg0_idx=159" \
	"193 320|op_class=137 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=207 ieee80211be=1 eht_oper_chwidth=9 eht_oper_centr_freq_seg0_idx=191" \
	"221 320|op_class=137 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=207 ieee80211be=1 eht_oper_chwidth=9 eht_oper_centr_freq_seg0_idx=191" \
	"213 80|op_class=133 he_oper_chwidth=1 he_oper_centr_freq_seg0_idx=215" \
	"229 40|op_class=132 he_oper_chwidth=0 he_oper_centr_freq_seg0_idx=227" \
	"233 20|op_class=131" \
	"225 80|refused"; do
	# the table is HE-only (be=0); by default (be=1) the EHT lines follow
	# the HE ones below 320 MHz (the same centre), at 20 MHz only be=1
	he=${t#*|}; cw=${t%%|*}
	case "$he" in
	refused|*ieee80211be*) eht=$he ;;
	op_class=131) eht="$he ieee80211be=1" ;;
	*) eht="$he ieee80211be=1 $(echo "$he" | sed 's/.*he_oper_chwidth=\([0-9]*\) he_oper_centr_freq_seg0_idx=\([0-9]*\).*/eht_oper_chwidth=\1 eht_oper_centr_freq_seg0_idx=\2/')" ;;
	esac
	check "6g ch $cw MHz (default be=1)" "$eht" "$(w6 $cw)"
	case "$cw" in *320) check "6g ch $cw MHz be=0: refused" refused "$(w6 $cw 0)" ;;
	*) check "6g ch $cw MHz be=0" "$he" "$(w6 $cw 0)" ;; esac
done
# every 6 GHz channel x width: accepted iff the band has the block
# (59 channels; blocks: 29 x 40, 14 x 80, 7 x 160, 56 channels under 320);
# EHT only at 320; with hostapd, its own reading of every config
mkdir -p "$T/w6all"; rm -f "$T"/w6all/*
acc=''
for w in 20 40 80 160 320; do
	k=0
	c=1; while [ $c -le 233 ]; do
		{ printf 'radio=6g\nchannel=%s\nwidth=%s\n' "$c" "$w"; net 1 a sae password1 6g 1; } > "$T/w6"
		rm -f "$T/slots"
		if gen "$T/w6" -6 233; then
			k=$((k + 1)); cpconf "$T/o/hostapd-bcawl2.conf" "$T/w6all/c$c-w$w.conf"
		fi
		c=$((c + 4))
	done
	acc="$acc $w:$k"
done
check "6g: channels accepted per width" "20:59 40:58 80:56 160:56 320:56" "${acc# }"
check "6g: ieee80211be=1 in every config by default (285), eht_oper_chwidth=9 at 320 only (56)" "285 56 0" \
	"$(grep -l '^ieee80211be=1$' "$T"/w6all/*.conf | wc -l | tr -d ' ') $(grep -l '^eht_oper_chwidth=9$' "$T"/w6all/*.conf | grep -c 'w320\.conf$') $(grep -l '^eht_oper_chwidth=9$' "$T"/w6all/*.conf | grep -vc 'w320\.conf$')"
# hostapd reads the width from the op_class AND from the centre index it puts
# on the air (bw6=<op_class MHz>/<centre index MHz>/<index>): both must be
# the asked width, and the primary channel inside the block; at 320 the HE
# half (he=2/<idx>) must be the 160 MHz block of the primary
bw6_bad() {	# confcheck output on stdin -> one line per config that fails
	awk '/^OK / {
		f = $2; sub(/.*\/c/, "", f); split(f, cw, /-w|\.conf/); ch = cw[1] + 0; w = cw[2] + 0
		bw = ""; he = ""
		for (i = 3; i <= NF; i++) { if ($i ~ /^bw6=/) bw = substr($i, 5); if ($i ~ /^he=/) he = substr($i, 4) }
		if (split(bw, p, "/") != 3) { print "c" ch "/" w ": no bw6"; next }
		half = w / 10 - 2; d = ch - p[3]; if (d < 0) d = -d
		if (p[1] + 0 != w || p[2] + 0 != w || d > half) { print "c" ch "/" w ": " bw; next }
		if (w == 320) {
			split(he, h, "/"); d = ch - h[2]; if (d < 0) d = -d
			if (h[1] + 0 != 2 || d > 14) print "c" ch "/320: he " he
		}
	} /^FAIL / { print $0 }'
}
if [ -n "$CONFCHECK" ]; then
	"$CONFCHECK" "$T"/w6all/*.conf > "$T/cc6" 2>/dev/null
	check "hostapd parses the 285 6 GHz channel x width configs" "285 0" "$(grep -c '^OK ' "$T/cc6") $(grep -c '^FAIL ' "$T/cc6")"
	check "hostapd reads each at its width, primary inside the block" "" "$(bw6_bad < "$T/cc6" | head -5 | tr '\n' ' ')"
	# the instrument's negative controls: EHT off at 320 (hostapd then runs
	# the HE 160 index), an 80 MHz config with the 160 index, a primary
	# outside its block: each must be flagged
	mkdir -p "$T/w6bad"; rm -f "$T"/w6bad/*
	sed '/^ieee80211be=1$/d' "$T/w6all/c37-w320.conf" > "$T/w6bad/c37-w320.conf"
	# (be=1: hostapd reads the EHT centre, so both indices get the 160 one)
	sed 's/^\(he\|eht\)_oper_centr_freq_seg0_idx=39$/\1_oper_centr_freq_seg0_idx=47/' "$T/w6all/c37-w80.conf" > "$T/w6bad/c37-w80.conf"
	sed 's/^channel=37$/channel=53/' "$T/w6all/c37-w80.conf" > "$T/w6bad/c53-w80.conf"
	# only the EHT centre wrong: hostapd must read it (be=1 takes the width from it)
	sed 's/^eht_oper_centr_freq_seg0_idx=39$/eht_oper_centr_freq_seg0_idx=47/' "$T/w6all/c37-w80.conf" > "$T/w6bad/c37-w80e.conf"
	check "negative controls: no EHT at 320, a 160 index at 80 (HE+EHT, EHT alone), a primary off its block: 4 flagged" 4 \
		"$("$CONFCHECK" "$T"/w6bad/*.conf 2>/dev/null | bw6_bad | wc -l | tr -d ' ')"
else
	echo "skip hostapd 6 GHz width reading (no hostapd-confcheck)"
fi

# ---- 11b2. 2.4 GHz 40 MHz (open-wifi INV-HT40-2G, interim): the driver
# advertises HT20 only on 2.4 GHz, hostapd would refuse [HT40+/-] and the
# radio stay dark. HT40_2G=0 (the default) renders width=40 at 20 with a
# warning; HT40_2G=1 (one line in the generator) brings HT40 back ----
check "-F: feature ht40_2g 0, width 2g still offers 40" "width 2g 20 40|feature ht40_2g 0" \
	"$(grep -E '^(feature ht40_2g|width 2g) ' "$T/feat" | tr '\n' '|' | sed 's/|$//')"
check "-F with HT40_2G=1: feature ht40_2g 1" "feature ht40_2g 1" "$(GT_BE98_HT40_2G=1 $SH "$G" -F | grep '^feature ht40_2g ')"
{ printf 'radio=2g\nchannel=6\nwidth=40\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/h40"
rm -f "$T/slots"; gen "$T/h40"
check "2g width=40, HT40_2G=0: accepted, no ht_capab anywhere on 2g, warned once naming INV-HT40-2G" "0 0 1" \
	"$? $(grep -c '^ht_capab' "$T/o/hdr-bcawl3") $(grep -c 'warning: radio 2g: width=40 rendered at 20 MHz: .*INV-HT40-2G' "$T/err")"
check "2g width=40, HT40_2G=0: the BSS configs carry no HT40 either" "" "$(grep -l 'HT40' "$T"/o/hostapd-bcawl3.conf "$T"/o/bss-bcawl3*.conf 2>/dev/null)"
check "2g width=40, HT40_2G=0: the 5gl radio untouched (no warning about it)" "0" "$(grep -c 'radio 5gl' "$T/err")"
conf_ok "2g 40 at 20"
rm -f "$T/slots"; GT_BE98_HT40_2G=1 gen "$T/h40"
check "2g width=40, HT40_2G=1: ht_capab=[HT40+] (ch 6), no warning" "0 ht_capab=[HT40+] 0" \
	"$? $(grep '^ht_capab' "$T/o/hdr-bcawl3") $(grep -c 'width=40 rendered at 20' "$T/err")"
{ printf 'radio=2g\nchannel=6\nwidth=20\n'; net 1 a sae password1 2g 1; } > "$T/h20"
rm -f "$T/slots"; gen "$T/h20"
check "2g width=20 (control): no warning, no ht_capab" "0 0" "$(grep -c 'width=40' "$T/err") $(grep -c '^ht_capab' "$T/o/hdr-bcawl3")"
{ printf 'radio=2g\nenabled=0\nwidth=40\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/h40d"
rm -f "$T/slots"; gen "$T/h40d"
check "2g width=40 on a disabled radio: no warning" "0" "$(grep -c 'width=40' "$T/err")"
check "HT40_2G=x: refused" "1" "$(GT_BE98_HT40_2G=x $SH "$G" -n "$T/h40" -o "$T/o" -s "$T/slots" -m "$M" > /dev/null 2>&1; echo $?)"

# ---- 11b3. 6 GHz 320 MHz as the product default (owner 11-10) and the
# country band: a 320 block must end inside the top 6 GHz channel (-6, else
# 233 for US and 93 elsewhere: 5945-6425 MHz). DE/FR: ch 1-61 -> centre 31,
# ch 65-93 -> centre 63, never 95 (65-125 runs past 6425); no block that
# fits -> 160 with a warning ----
w6d() {	# channel [extra list lines] [gen options...] -> op_class, EHT centre, warning yes|no
	c=$1; x=${2:-}; shift; [ $# -gt 0 ] && shift
	{ printf 'country=DE\nradio=6g\nchannel=%s\n%s' "$c" "$x"; net 1 a sae password1 6g 1; } > "$T/w6d"
	rm -f "$T/slots"; gen "$T/w6d" "$@" || { echo refused; return; }
	echo "$(sed -n 's/^op_class=//p' "$T/o/hdr-bcawl2") $(sed -n 's/^eht_oper_centr_freq_seg0_idx=//p' "$T/o/hdr-bcawl2") $(grep -q 'has no 320 MHz block' "$T/err" && echo warned || echo -)"
}
check "6g no width, DE, ch 37: 320 MHz (op_class 137), centre 31" "137 31 -" "$(w6d 37)"
check "6g no width, DE, ch 1 / 61: centre 31" "137 31 -|137 31 -" "$(w6d 1)|$(w6d 61)"
check "6g no width, DE, ch 65 / 93: centre 63 (block 33-93 ends at 6425), never 95" "137 63 -|137 63 -" "$(w6d 65)|$(w6d 93)"
check "6g width=320, DE, ch 65: centre 63 (explicit width, same rule)" "137 63 -" "$(w6d 65 'width=320
')"
check "6g -6 233 (US-like band), ch 65: centre 95 (the 320-1 block fits)" "137 95 -" "$(w6d 65 '' -6 233)"
check "6g -6 61 (a band ending at ch 61), ch 65 (outside the band): refused (REGULATORY)" "refused" "$(w6d 65 '' -6 61)"
check "6g -6 109, ch 97: no 320 block, 160 (97-125) past the band: refused, the widest width is 80" "refused yes" \
	"$(w6d 97 '' -6 109) $(grep -q 'radio 6g: channel 97 at 160 MHz needs channels 97 101 105 109 113 117 121 125, and 113 is not allowed (it is not a channel of country DE): the widest width on channel 97 is 80 MHz' "$T/err" && echo yes || echo no)"
check "6g -6 61, ch 37: 320 still fits (centre 31)" "137 31 -" "$(w6d 37 '' -6 61)"
check "6g country=US without -6: band 233, ch 189 -> 159" "137 159 -" "$(c=189; { printf 'country=US\nradio=6g\nchannel=189\n'; net 1 a sae password1 6g 1; } > "$T/w6d"; rm -f "$T/slots"; gen "$T/w6d"; echo "$(sed -n 's/^op_class=//p' "$T/o/hdr-bcawl2") $(sed -n 's/^eht_oper_centr_freq_seg0_idx=//p' "$T/o/hdr-bcawl2") -")"
check "6g DE ch 189 (outside the band): refused, saying the channel is not one of DE" "refused yes" \
	"$(w6d 189) $(grep -q 'radio 6g: channel 189 is not allowed: it is not a channel of country DE' "$T/err" && echo yes || echo no)"
check "6g DE ch 189 with -S (the service): the default channel 37 at 320 (centre 31), warned" "137 31 yes" \
	"$(w6d 189 '' -S | cut -d' ' -f1-2) $(grep -q 'warning: radio 6g: channel 189 is not allowed (it is not a channel of country DE): running on channel 37 instead' "$T/err" && echo yes || echo no)"
check "6g width=160 kept (160 and below stay selectable): op_class 134" "134 47 -" "$(w6d 37 'width=160
')"
check "6g be=0, no width: 160 (no EHT: centre line absent)" "134  -" "$(w6d 37 'be=0
')"
check "6g width=20 kept: op_class 131" "131  -" "$(w6d 37 'width=20
')"
check "-6 300: refused" "1" "$(printf 'radio=6g\n' > "$T/r6"; net 1 a sae password1 6g 1 >> "$T/r6"; gen "$T/r6" -6 300; echo $?)"
for c in 1 33 61 65 93; do w6d $c > /dev/null; [ -f "$T/o/hostapd-bcawl2.conf" ] && cpconf "$T/o/hostapd-bcawl2.conf" "$T/w6de-$c.conf"; done
if [ -n "$CONFCHECK" ]; then
	check "hostapd parses the DE 320 configs (ch 1 33 61 65 93)" "5" "$("$CONFCHECK" "$T"/w6de-*.conf 2>/dev/null | grep -c '^OK ')"
fi
rm -f "$T"/w6de-*.conf

# ---- 11b4. REGULATORY (q505: 5gh 132/80 in DE accepted, saved, and the
# radio never came up: the 80 MHz block 132-144 needs 144, not a channel of
# DE). Without -S (the web UI dry run) refused with the reason and the widest
# width; with -S (the service) lowered / moved to the default channel, warned ----
rg() {	# rg NAME WANT LIST-LINES [gen options]: "rc" + the radio lines of hdr of the band's dev
	rgn=$1; want=$2; l=$3; shift 3
	printf '%s' "$l" > "$T/rg"; rm -f "$T/slots"; gen "$T/rg" "$@"; rc=$?
	check "$rgn" "$want" "$rc $(cat "$T"/o/hdr-* 2>/dev/null | grep -E '^(channel|vht_oper_chwidth|he_oper_chwidth|op_class|ht_capab)=' | tr '\n' ' ' | sed 's/ $//')"
}
N5="$(net 1 a sae password1 5gh 1)
"
rg "q505: DE 5gh 132/80: refused" "1 " "country=DE
radio=5gh
channel=132
width=80
$N5" -c
check "q505: the refusal names the missing channel and the widest width" "yes" \
	"$(grep -q 'gt-be98-wifi-gen: radio 5gh: channel 132 at 80 MHz needs channels 132 136 140 144, and 144 is not allowed (it is not a channel of country DE): the widest width on channel 132 is 40 MHz' "$T/err" && echo yes || echo no)"
rg "q505 -S (the service): DE 5gh 132/80 runs at 40 MHz" "0 channel=132 ht_capab=[HT40+] vht_oper_chwidth=0 he_oper_chwidth=0" "country=DE
radio=5gh
channel=132
width=80
$N5" -c -S
check "q505 -S: warned, running at 40 MHz" "1" "$(grep -c 'warning: radio 5gh: channel 132 at 80 MHz needs .*: running at 40 MHz' "$T/err")"
rg "DE 5gh 136/80 (the same block): refused" "1 " "country=DE
radio=5gh
channel=136
width=80
$N5"
rg "DE 5gh 132/40 (132-136): accepted" "0 channel=132 ht_capab=[HT40+] vht_oper_chwidth=0 he_oper_chwidth=0" "country=DE
radio=5gh
channel=132
width=40
$N5"
rg "DE 5gh 140/40 (the pair 140-144): refused" "1 " "country=DE
radio=5gh
channel=140
width=40
$N5"
rg "DE 5gh 144/20: refused" "1 " "country=DE
radio=5gh
channel=144
width=20
$N5"
check "DE 5gh 144: the refusal says it is not a channel of DE" "yes" "$(grep -q 'radio 5gh: channel 144 is not allowed: it is not a channel of country DE' "$T/err" && echo yes || echo no)"
rg "DE 5gh 144/20 -S: the default channel 100" "0 channel=100 vht_oper_chwidth=0 he_oper_chwidth=0" "country=DE
radio=5gh
channel=144
width=20
$N5" -S
rg "FR (the default country) 5gh 149/20: refused" "1 " "radio=5gh
channel=149
width=20
$N5"
rg "DE 5gh 100/160 (100-128): accepted" "0 channel=100 ht_capab=[HT40+] vht_oper_chwidth=2 he_oper_chwidth=2" "country=DE
radio=5gh
channel=100
width=160
$N5"
rg "DE 5gh 100/80: accepted (control)" "0 channel=100 ht_capab=[HT40+] vht_oper_chwidth=1 he_oper_chwidth=1" "country=DE
radio=5gh
channel=100
width=80
$N5"
rg "US 5gh 132/80: accepted" "0 channel=132 ht_capab=[HT40+] vht_oper_chwidth=1 he_oper_chwidth=1" "country=US
radio=5gh
channel=132
width=80
$N5"
rg "US 5gh 161/80 (149-161): accepted" "0 channel=161 ht_capab=[HT40-] vht_oper_chwidth=1 he_oper_chwidth=1" "country=US
radio=5gh
channel=161
width=80
$N5"
rg "US 5gh 165/20: accepted" "0 channel=165 vht_oper_chwidth=0 he_oper_chwidth=0" "country=US
radio=5gh
channel=165
width=20
$N5"
rg "US 5gh 169/20: refused" "1 " "country=US
radio=5gh
channel=169
width=20
$N5"
rg "JP 5gh 144/20: accepted" "0 channel=144 vht_oper_chwidth=0 he_oper_chwidth=0" "country=JP
radio=5gh
channel=144
width=20
$N5"
rg "JP 5gh 149/20: refused" "1 " "country=JP
radio=5gh
channel=149
width=20
$N5"
rg "DE 5gh 132/80 on a disabled radio: accepted (warned)" "0 " "country=DE
radio=5gh
enabled=0
channel=132
width=80
$N5"
check "disabled radio: the warning says it is refused once enabled" "1" "$(grep -c 'warning: radio 5gh: channel 132 at 80 MHz .*(the radio is disabled: refused when it is enabled)' "$T/err")"
rg "DE 5gh monitor 132/80: refused" "1 " "country=DE
radio=5gh
monitor=1
channel=132
width=80
$(net 1 a sae password1 2g 1)
"
check "the monitor refusal names the monitor radio" "1" "$(grep -c 'monitor radio 5gh: channel 132 at 80 MHz' "$T/err")"
rg "DE 5gh channel=auto at 80: accepted (ACS takes a block that fits)" "0 channel=acs_survey ht_capab=[HT40+] vht_oper_chwidth=1 he_oper_chwidth=1" "country=DE
radio=5gh
channel=auto
width=80
$N5" -c
N2="$(net 1 a sae password1 2g 1)
"
rg "US 2g 12: refused" "1 " "country=US
radio=2g
channel=12
$N2"
rg "US 2g 11: accepted" "0 channel=11" "country=US
radio=2g
channel=11
$N2"
rg "DE 2g 13: accepted" "0 channel=13" "country=DE
radio=2g
channel=13
$N2"
check "2g 40 (HT40_2G=1), US 9/40 (5-9): accepted; US 11/40 (7-11) accepted" "0|0" \
	"$(printf 'country=US\nradio=2g\nchannel=9\nwidth=40\n%s' "$N2" > "$T/rg"; rm -f "$T/slots"; GT_BE98_HT40_2G=1 gen "$T/rg"; echo $?)|$(printf 'country=US\nradio=2g\nchannel=11\nwidth=40\n%s' "$N2" > "$T/rg"; rm -f "$T/slots"; GT_BE98_HT40_2G=1 gen "$T/rg"; echo $?)"
check "2g 40 (HT40_2G=1), -A without 11: 7/40 (7-11) refused, the widest width 20, naming the radio list" "1 yes" \
	"$(printf 'country=DE\nradio=2g\nchannel=7\nwidth=40\n%s' "$N2" > "$T/rg"; rm -f "$T/slots"; GT_BE98_HT40_2G=1 gen "$T/rg" -A "2g=1,2,3,4,5,6,7,8,9,10"; echo $?) $(grep -q 'radio 2g: channel 7 at 40 MHz needs channels 7 11, and 11 is not allowed (the Wi-Fi radio does not offer it now (its channel list: 1,2,3,4,5,6,7,8,9,10)): the widest width on channel 7 is 20 MHz' "$T/err" && echo yes || echo no)"
N6="$(net 1 a sae password1 6g 1)
"
rg "DE 6g 97/20: refused (DE: channels up to 93)" "1 " "country=DE
radio=6g
channel=97
width=20
$N6"
rg "DE 6g 93/40 (the pair 89-93): accepted" "0 op_class=132 channel=93 he_oper_chwidth=0" "country=DE
radio=6g
channel=93
width=40
$N6"
rg "DE 6g 89/40 (89-93): accepted" "0 op_class=132 channel=89 he_oper_chwidth=0" "country=DE
radio=6g
channel=89
width=40
$N6"
rg "DE 6g 97/20 with -6 233: accepted" "0 op_class=131 channel=97" "country=DE
radio=6g
channel=97
width=20
$N6" -6 233
rg "US 6g 233/20: accepted" "0 op_class=131 channel=233" "country=US
radio=6g
channel=233
width=20
$N6"
# -A: the radio list on top of the country
L5="5gh=100,104,108,112,116,120,124,128,132,136,140"
rg "-A without 144, US 5gh 144/20: refused" "1 " "country=US
radio=5gh
channel=144
width=20
$N5" -A "$L5"
check "-A: the refusal names the radio list" "yes" "$(grep -q 'radio 5gh: channel 144 is not allowed: the Wi-Fi radio does not offer it now (its channel list: 100,104,108,112,116,120,124,128,132,136,140)' "$T/err" && echo yes || echo no)"
rg "-A without 144, US 5gh 132/80: refused" "1 " "country=US
radio=5gh
channel=132
width=80
$N5" -A "$L5"
rg "-A without 132, US 5gh 136/40 (the pair 132-136): refused" "1 " "country=US
radio=5gh
channel=136
width=40
$N5" -A "5gh=100,104,108,112,116,120,124,128,136,140,144"
check "-A without 132: 136/40 needs 132 (the lower channel of its pair)" "yes" "$(grep -q 'channel 136 at 40 MHz needs channels 132 136, and 132 is not allowed' "$T/err" && echo yes || echo no)"
rg "-A without 132, US 5gh 140/40 (the pair 140-144): accepted" "0 channel=140 ht_capab=[HT40+] vht_oper_chwidth=0 he_oper_chwidth=0" "country=US
radio=5gh
channel=140
width=40
$N5" -A "5gh=100,104,108,112,116,120,124,128,136,140,144"
rg "-A for 5gh only: 6g 37 judged by the country alone" "0 op_class=137 channel=37 he_oper_chwidth=2" "country=DE
radio=6g
channel=37
$N6" -A "$L5"
rg "-A -: none read (US 5gh 144/20 accepted)" "0 channel=144 vht_oper_chwidth=0 he_oper_chwidth=0" "country=US
radio=5gh
channel=144
width=20
$N5" -A -
rg "-A malformed: refused" "1 " "$N5" -A "5gh=1x0"
# -A default: read from the radio's wiphy (/sys + iw), a fake one here
mkdir -p "$T/fsys/bcawl1/phy80211" "$T/fbin"; echo phy7 > "$T/fsys/bcawl1/phy80211/name"
cat > "$T/fbin/iw" <<'EOF'
#!/bin/sh
[ "$1 $2 $3" = "phy phy7 info" ] || exit 1
cat <<'EOT'
Wiphy phy7
	Band 2:
		Frequencies:
			* 5500 MHz [100] (24.0 dBm) (radar detection)
			* 5660 MHz [132] (24.0 dBm) (radar detection)
			* 5680 MHz [136] (24.0 dBm) (radar detection)
			* 5700 MHz [140] (24.0 dBm) (radar detection)
			* 5720 MHz [144] (disabled)
			* 5745 MHz [149] (disabled)
	Band 4:
		Frequencies:
			* 6135 MHz [37] (24.0 dBm)
			* 6695 MHz [149] (24.0 dBm)
EOT
EOF
chmod +x "$T/fbin/iw"
printf 'country=US\nradio=5gh\nchannel=132\nwidth=80\n%s' "$N5" > "$T/rg"; rm -f "$T/slots"
check "-A default reads the radio wiphy: US 5gh 132/80 refused naming its list (100,132,136,140)" "1 yes" \
	"$(PATH="$T/fbin:$PATH" GT_BE98_SYSNET="$T/fsys" gen "$T/rg"; echo $?) $(grep -q 'its channel list: 100,132,136,140)' "$T/err" && echo yes || echo no)"
check "-A default reads the radio wiphy: US 5gh 132/40 accepted" "0" \
	"$(sed 's/^width=80$/width=40/' "$T/rg" > "$T/rg2"; rm -f "$T/slots"; PATH="$T/fbin:$PATH" GT_BE98_SYSNET="$T/fsys" gen "$T/rg2"; echo $?)"
check "-A - with the fake wiphy: not read, US 5gh 132/80 accepted" "0" \
	"$(rm -f "$T/slots"; PATH="$T/fbin:$PATH" GT_BE98_SYSNET="$T/fsys" gen "$T/rg" -A -; echo $?)"
check "-A default, the 6g radio (bcawl2) has no wiphy: 6g judged by the country alone (DE 37/320 accepted)" "0" \
	"$(printf 'country=DE\nradio=6g\nchannel=37\n%s' "$N6" > "$T/rg3"; rm -f "$T/slots"; PATH="$T/fbin:$PATH" GT_BE98_SYSNET="$T/fsys" gen "$T/rg3"; echo $?)"
# the 5gh wiphy also carries 6 GHz (the MLO build): only the band's own frequencies count
mkdir -p "$T/fsys/bcawl2/phy80211"; echo phy7 > "$T/fsys/bcawl2/phy80211/name"
check "-A default, one wiphy for 5gh and 6g: 6g 41/20 refused (the wiphy lists 37 only), 6g 37/20 accepted" "1|0" \
	"$(printf 'country=US\nradio=6g\nchannel=41\nwidth=20\n%s' "$N6" > "$T/rg4"; rm -f "$T/slots"; PATH="$T/fbin:$PATH" GT_BE98_SYSNET="$T/fsys" gen "$T/rg4"; echo $?)|$(sed 's/^channel=41$/channel=37/' "$T/rg4" > "$T/rg5"; rm -f "$T/slots"; PATH="$T/fbin:$PATH" GT_BE98_SYSNET="$T/fsys" gen "$T/rg5"; echo $?)"
check "-A default, one wiphy: US 5gh 149/20 refused (5745 MHz disabled; 6695 MHz, the 6 GHz channel 149, is not a 5gh channel)" "1" \
	"$(printf 'country=US\nradio=5gh\nchannel=149\nwidth=20\n%s' "$N5" > "$T/rg6"; rm -f "$T/slots"; PATH="$T/fbin:$PATH" GT_BE98_SYSNET="$T/fsys" gen "$T/rg6"; echo $?)"
rm -rf "$T/fsys" "$T/fbin"

# ---- 11c. 5 GHz 160 MHz (open-wifi INV-160-5G, owner OD2): the blocks
# 36-64 (centre 50) and 100-128 (centre 114) only; VHT/HE/EHT width 2 and
# the centre, [VHT160] (the set run on the box, perf-wide 1104-1551); every
# 160 MHz block holds DFS channels: the DFS warning without a country ----
check "-F: width 5gl and 5gh offer 160 MHz" "width 5gl 20 40 80 160|width 5gh 20 40 80 160" \
	"$(grep -E '^width 5g[lh] ' "$T/feat" | tr '\n' '|' | sed 's/|$//')"
w5() {	# band channel width [extra list lines] -> the 5 GHz width lines of the radio header
	{ printf 'radio=%s\nchannel=%s\nwidth=%s\n%s' "$1" "$2" "$3" "${4:-}"; net 1 a sae password1 "$1" 1; } > "$T/w5"
	rm -f "$T/slots"; gen "$T/w5" -c || { echo refused; return; }
	d=$( [ "$1" = 5gl ] && echo bcawl0 || echo bcawl1 )
	grep -E '^(channel|ht_capab|vht_oper|vht_capab|he_oper|eht_oper)' "$T/o/hdr-$d" | tr '\n' ' ' | sed 's/ $//'
}
V160='vht_capab=[SU-BEAMFORMER][SU-BEAMFORMEE][MU-BEAMFORMER][VHT160]'
for t in \
	"5gl 36|channel=36 ht_capab=[HT40+] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=50 $V160 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=50 eht_oper_chwidth=2 eht_oper_centr_freq_seg0_idx=50" \
	"5gl 64|channel=64 ht_capab=[HT40-] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=50 $V160 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=50 eht_oper_chwidth=2 eht_oper_centr_freq_seg0_idx=50" \
	"5gh 100|channel=100 ht_capab=[HT40+] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=114 $V160 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=114 eht_oper_chwidth=2 eht_oper_centr_freq_seg0_idx=114" \
	"5gh 128|channel=128 ht_capab=[HT40-] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=114 $V160 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=114 eht_oper_chwidth=2 eht_oper_centr_freq_seg0_idx=114"; do
	set -- ${t%%|*}
	check "5 GHz 160: $1 channel $2 (centre, HT40 side, [VHT160], HE/EHT width 2)" "${t#*|}" "$(w5 "$1" "$2" 160)"
done
conf_ok "5 GHz 160"
check "5 GHz 160: ieee80211h + country written (-c)" "yes yes" "$(hdr_has bcawl1 ieee80211h=1) $(hdr_has bcawl1 country_code=FR)"
check "5 GHz 160, ax=0: VHT 160 only (no he/eht lines)" \
	"channel=36 ht_capab=[HT40+] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=50 $V160" "$(w5 5gl 36 160 'ax=0
')"
check "5 GHz 160, be=0: HE 160, no eht lines" \
	"channel=36 ht_capab=[HT40+] vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=50 $V160 he_oper_chwidth=2 he_oper_centr_freq_seg0_idx=50" "$(w5 5gl 36 160 'be=0
')"
check "5 GHz 80 MHz control: width 1, no [VHT160]" \
	"channel=36 ht_capab=[HT40+] vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42 vht_capab=[SU-BEAMFORMER][SU-BEAMFORMEE][MU-BEAMFORMER] he_oper_chwidth=1 he_oper_centr_freq_seg0_idx=42 eht_oper_chwidth=1 eht_oper_centr_freq_seg0_idx=42" "$(w5 5gl 36 80)"
# every 5 GHz channel of each radio at 160: accepted iff 36-64 / 100-128
acc=''
for b in 5gl 5gh; do
	k=0
	for c in 36 40 44 48 52 56 60 64 100 104 108 112 116 120 124 128 132 136 140 144 149 153 157 161 165 169 173 177; do
		[ "$(w5 "$b" "$c" 160)" = refused ] || k=$((k + 1))
	done
	acc="$acc $b:$k"
done
check "5 GHz 160: channels accepted per radio (5gl 36-64, 5gh 100-128)" "5gl:8 5gh:8" "${acc# }"
w5 5gh 132 160 > /dev/null
check "5 GHz 160 refusal says why" "yes" "$(grep -q 'radio 5gh: channel 132 has no 160 MHz block (5 GHz 160 MHz: channels 36-64 and 100-128)' "$T/err" && echo yes || echo no)"
{ printf 'radio=5gl\nchannel=36\nwidth=160\n'; net 1 a sae password1 5gl 1; } > "$T/w5"
rm -f "$T/slots"; gen "$T/w5"
check "5gl ch36 at 160 without -c: accepted, the DFS warning (52-64 in the block), no 11h" "0 yes no" \
	"$? $(grep -q 'radio 5gl: the 160 MHz block of channel 36 (36-64) holds DFS (radar) channels and the regulatory database is not loaded' "$T/err" && echo yes || echo no) $(hdr_has bcawl0 ieee80211h=1)"
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; net 1 a sae password1 5gl 1; } > "$T/w5"
rm -f "$T/slots"; gen "$T/w5"
check "5gl ch36 at 80 without -c: no DFS warning (control)" "no" "$(grep -q 'DFS (radar)' "$T/err" && echo yes || echo no)"
# a station radio follows its uplink: 160 kept where the block holds the
# uplink's channel, lowered to 80 where it does not
{ printf 'radio=5gh\nchannel=100\nwidth=160\n'; stab5() { printf 'station=5gh\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; }; stab5; net 1 a sae password1 5gh 1; } > "$T/w5s"
rm -f "$T/slots"; gen "$T/w5s" -U "5gh=5600"
check "-U 5600 (ch 120) on a 5gh 160 station radio: 160 kept, centre 114" "channel=120 vht_oper_chwidth=2 vht_oper_centr_freq_seg0_idx=114" \
	"$(grep -E '^(channel|vht_oper_chwidth|vht_oper_centr_freq_seg0_idx)=' "$T/o/hostapd-bcawl1.conf" | tr '\n' ' ' | sed 's/ $//')"
gen "$T/w5s" -U "5gh=5660"
check "-U 5660 (ch 132), FR: lowered to 40 (the 80 MHz block 132-144 needs 144, not a channel of FR), warned" "channel=132 vht_oper_chwidth=0 yes" \
	"$(grep -E '^(channel|vht_oper_chwidth|vht_oper_centr_freq_seg0_idx)=' "$T/o/hostapd-bcawl1.conf" | tr '\n' ' ')$(grep -q '40 MHz instead of 160 (no 160 MHz block holds channel 132)' "$T/err" && echo yes || echo no)"
{ printf 'country=US\n'; cat "$T/w5s"; } > "$T/w5su"; rm -f "$T/slots"; gen "$T/w5su" -U "5gh=5660"
check "-U 5660 (ch 132), US: lowered to 80 (centre 138)" "channel=132 vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=138" \
	"$(grep -E '^(channel|vht_oper_chwidth|vht_oper_centr_freq_seg0_idx)=' "$T/o/hostapd-bcawl1.conf" | tr '\n' ' ' | sed 's/ $//')"
# a monitor at 160: the centre frequency of the block
{ printf 'radio=5gl\nmonitor=1\nchannel=36\nwidth=160\n'; net 1 a sae password1 2g 1; } > "$T/w5m"
rm -f "$T/slots"; gen "$T/w5m"
check "monitor 5gl 36 at 160: centre 5250 MHz" "monitor 5gl bcawl0 5180 160 5250" "$(grep '^monitor ' "$T/o/plan")"
if [ -n "$CONFCHECK" ]; then
	for c in 5gl:36 5gh:100; do w5 "${c%%:*}" "${c#*:}" 160 > /dev/null; cpconf "$T/o/hostapd-bcawl$( [ "${c%%:*}" = 5gl ] && echo 0 || echo 1).conf" "$T/w5-${c%%:*}.conf"; done
	"$CONFCHECK" "$T/w5-5gl.conf" "$T/w5-5gh.conf" > "$T/cc5" 2>&1
	check "hostapd reads 5 GHz 160 (EHT width 2, centre 50 / 114)" "be=1/2/50 be=1/2/114" \
		"$(grep -o 'be=1/2/[0-9]*' "$T/cc5" | tr '\n' ' ' | sed 's/ $//')"
fi
cp "$T/slots.f" "$T/slots"
# net 1 always on (2g); net 2 weekdays 08-18 (2g 5gl); net 3 on 5gh, whose
# radio runs 22:00-06:00 every day
{
	printf 'radio=5gh\nschedule=daily@22:00-06:00\n'
	net 1 always sae password1 2g 1
	net 2 office sae password2 "2g 5gl" 2; printf 'schedule=weekdays@08:00-18:00\n'
	net 3 night sae password3 5gh 3
} > "$T/s1"
q() { $SH "$G" -n "$T/s1" -Q "$@" 2> "$T/err" | tr '\n' ' ' | sed 's/ $//'; }
check "-Q without -T: every schedule on" "net 2 on radio 5gh on" "$(q)"
check "-Q Mon 09:00" "net 2 on radio 5gh off" "$(q -T '1 09:00')"
check "-Q Mon 07:59 (before the window)" "net 2 off radio 5gh off" "$(q -T '1 07:59')"
check "-Q Mon 08:00 (start inclusive)" "net 2 on" "$(q -T '1 08:00' | cut -d' ' -f1-3)"
check "-Q Mon 18:00 (end exclusive)" "net 2 off" "$(q -T '1 18:00' | cut -d' ' -f1-3)"
check "-Q Sat 09:00 (weekdays only)" "net 2 off" "$(q -T '6 09:00' | cut -d' ' -f1-3)"
check "-Q past midnight: Tue 23:00 on, Wed 05:59 on, Wed 06:00 off, Mon 05:00 on (from Sunday)" "on on off on" \
	"$(for t in '2 23:00' '3 05:59' '3 06:00' '1 05:00'; do q -T "$t" | awk '{ print $NF }'; done | tr '\n' ' ' | sed 's/ $//')"
{ net 1 a sae password1 2g 1; printf 'schedule=fri-mon@10:00-11:00, wed@22:00-02:00\n'; } > "$T/s2"
check "-Q day range wraps (fri-mon), a day's window runs into the next day only" "on on off on on off off" \
	"$(for t in '7 10:30' '1 10:59' '2 10:30' '3 23:00' '4 01:59' '4 02:00' '3 01:00'; do $SH "$G" -n "$T/s2" -Q -T "$t" | awk '{ print $NF }'; done | tr '\n' ' ' | sed 's/ $//')"
rm -rf "$T/qo"; cp "$T/slots" "$T/slots.q" 2>/dev/null || : > "$T/slots.q"; cp "$T/slots.q" "$T/slots.q0"
$SH "$G" -n "$T/s1" -Q -T '1 09:00' -o "$T/qo" -s "$T/slots.q" -m "$M" > /dev/null 2>&1
check "-Q writes nothing (no OUTDIR, slot file untouched)" "no same" "$([ -e "$T/qo" ] && echo yes || echo no) $(cmp -s "$T/slots.q" "$T/slots.q0" && echo same || echo changed)"
for v in 'mon@25:00-26:00' 'xyz@08:00-09:00' 'mon@08:00-08:00' 'mon-mon@08:00-09:00' 'mon@8:00-09:00' \
	'mon@24:00-02:00' 'Mon@08:00-09:00' 'mon08:00-09:00' 'mon@08:00' 'mon@08:00-09:00-10:00' 'tue-wed-thu@08:00-09:00'; do
	{ net 1 a sae password1 2g 1; printf 'schedule=%s\n' "$v"; } > "$T/r"; refuse "schedule=$v" "$T/r"
done
{ printf 'radio=2g\nschedule=daily\n'; net 1 a sae password1 2g 1; } > "$T/r"; refuse "radio schedule=daily (no time)" "$T/r"
check "a refused schedule is named" "yes" "$(grep -q 'schedule=daily refused' "$T/err" && echo yes || echo no)"
$SH "$G" -n "$T/s1" -Q -T '8 09:00' > /dev/null 2>&1; check "-T weekday 8 refused" 1 $?
$SH "$G" -n "$T/s1" -Q -T '1 24:00' > /dev/null 2>&1; check "-T 24:00 refused" 1 $?
{ net 1 a sae password1 2g 1; printf 'schedule=\n'; } > "$T/r"
rm -f "$T/slots"; gen "$T/r" -T '1 03:00'; check "schedule= (empty): always on, no sched line" "0 bcawl3 " "$? $(plan_bss | cut -d' ' -f1) $(cat "$T/o/sched")"

# render: all on first (sticky slots), then office off on a Saturday
rm -f "$T/slots"; gen "$T/s1"; check "s1 without -T: accepted" 0 $?
check "s1 all on: office 2g slot 1, 5gl anchor; night on 5gh" "bcawl3 0 1 0 bcawl3-1 1 2 1 bcawl0 0 2 0 bcawl1 0 3 0" \
	"$(plan_bss | cut -d' ' -f1-4 | tr '\n' ' ' | sed 's/ $//')"
check "sched file = the -Q state" "net 2 on radio 5gh on" "$(tr '\n' ' ' < "$T/o/sched" | sed 's/ $//')"
b_office=$(bssid_of bcawl3-1)
gen "$T/s1" -T '6 12:00'; check "Sat 12:00: accepted" 0 $?
check "Sat 12:00: office and the 5gh radio not rendered, always kept" "bcawl3 0 1 0" "$(plan_bss | cut -d' ' -f1-4 | tr '\n' ' ' | sed 's/ $//')"
check "Sat 12:00: no config for the 5gl/5gh radios" "none" "$(ls "$T"/o/hostapd-bcawl0.conf "$T"/o/hostapd-bcawl1.conf 2>/dev/null || echo none)"
check "Sat 12:00: office's bridge not in the plan" "" "$(grep '^net 2 ' "$T/o/plan")"
check "Sat 12:00: sched file" "net 2 off radio 5gh off" "$(tr '\n' ' ' < "$T/o/sched" | sed 's/ $//')"
check "Sat 12:00: every slot remembered (office's 2g slot 1 and 5gl anchor, night's 5gh)" "2g 0 1 0|2g 1 2 1|5gl 0 2 0|5gh 0 3 0" \
	"$(grep -v '^#' "$T/slots" | tr '\n' '|' | sed 's/|$//')"
# a network added while office is off does not take office's slot or BSSID index
{ cat "$T/s1"; net 4 added sae password4 2g 4; } > "$T/s1b"
gen "$T/s1b" -T '6 12:00'
check "added while office is off: slot 2, index 2 (office's 1 kept)" "bcawl3-2 2 4 2" "$(plan_bss | grep ' 4 ' | cut -d' ' -f1-4)"
gen "$T/s1b" -T '1 12:00'
check "office back on Monday: same slot and BSSID" "bcawl3-1 1 2 1 $b_office" "$(plan_bss | grep '^bcawl3-1 ' | cut -d' ' -f1-4) $(bssid_of bcawl3-1)"
bssid_rules "schedules"
conf_ok "schedules"
# [wifisched] the anchor scheduled off while another network runs: PARKED
# (kept as slot 0, a park line: the service stops that BSS alone), never
# promoted (a promotion restarts the radio, twice)
{ net 1 a sae password1 2g 1; printf 'schedule=daily@08:00-20:00\n'; net 2 b sae password2 2g 2; } > "$T/s3"
rm -f "$T/slots"; gen "$T/s3"; gen "$T/s3" -T '3 21:00'
check "anchor off at night: parked as slot 0, b keeps slot 1" "bcawl3 0 1 0|bcawl3-1 1 2 1|park 2g bcawl3 bcawl3 1|net 1 off" \
	"$(plan_bss | cut -d' ' -f1-4 | tr '\n' '|')$(grep '^park ' "$T/o/plan")|$(cat "$T/o/sched")"
gen "$T/s3" -T '3 21:00'
check "anchor parked: the same configs as when on (no radio change)" "$(cat "$T/o/hostapd-bcawl3.conf" | sha256sum)" "$(gen "$T/s3" -T '3 12:00'; cat "$T/o/hostapd-bcawl3.conf" | sha256sum)"
# with a station on the radio, or alone: no park
{ net 1 a sae password1 2g 1; printf 'schedule=daily@08:00-20:00\n'; } > "$T/s3b"
rm -f "$T/slots"; gen "$T/s3b"; gen "$T/s3b" -T '3 21:00'
check "the radio's only network off: not parked, no BSS" "0|" "$(grep -c '^park ' "$T/o/plan")|$(plan_bss)"
# schedule_default: the state without a trusted time (no -T)
{ net 1 a sae password1 2g 1; printf 'schedule=daily@08:00-20:00\nschedule_default=off\n'; net 2 b sae password2 2g 2; } > "$T/s3c"
rm -f "$T/slots"; gen "$T/s3c" -T '3 12:00'; gen "$T/s3c"
check "schedule_default=off, no time: off (parked)" "net 1 off|park 2g bcawl3 bcawl3 1" "$(cat "$T/o/sched")|$(grep '^park ' "$T/o/plan")"
gen "$T/s3c" -T '3 12:00'
check "schedule_default=off, time known, in window: on" "net 1 on|" "$(cat "$T/o/sched")|$(grep '^park ' "$T/o/plan")"
{ net 1 a sae password1 2g 1; printf 'schedule=daily@08:00-20:00\nschedule_default=maybe\n'; } > "$T/s3d"
gen "$T/s3d"; check "schedule_default=maybe: refused" "yes" "$(grep -q 'schedule_default=maybe refused' "$T/err" && echo yes || echo no)"
# until=: a network that ends by itself
U=1767312000
{ net 1 a sae password1 2g 1; net 2 guest sae password2 "2g 5gl" 2; echo until=$U; } > "$T/u1"
us() { rm -f "$T/slots"; gen "$T/u1" -T '4 12:00 1'; gen "$T/u1" ${1:+-T "$1"}; echo "$? $(cat "$T/o/sched") $(awk '$1 == "bss" { print $3 }' "$T/o/plan" | tr '\n' ' ')"; }
check "until: before its time the network runs, a second later it is over, for good" "0 net 2 on bcawl3 bcawl3-1 bcawl0 |0 net 2 off bcawl3 |0 net 2 off bcawl3 " \
	"$(us "4 12:00 $((U - 1))")|$(us "4 12:00 $U")|$(us "5 12:00 $((U + 86400))")"
check "until: no trusted time, or one without the seconds: off (it may be over)" "0 net 2 off bcawl3 |0 net 2 off bcawl3 " "$(us)|$(us '4 12:00')"
echo schedule_default=on >> "$T/u1"; echo schedule=daily@08:00-20:00 >> "$T/u1"
check "until with a schedule: both must let it run; without the time it is off whatever schedule_default says" "0 net 2 on bcawl3 bcawl3-1 bcawl0 |0 net 2 off bcawl3 |0 net 2 off bcawl3 |0 net 2 off bcawl3 " \
	"$(us "4 12:00 $((U - 1))")|$(us "4 21:00 $((U - 1))")|$(us "4 12:00 $U")|$(us)"
{ net 2 guest sae password2 2g 2; echo until=$U; net 1 a sae password1 2g 1; } > "$T/u1"
check "until: the radio's first BSS: parked when it ends, the other one stays where it is" "0 net 2 off bcawl3 bcawl3-1 park 2g bcawl3 bcawl3 2" "$(us "4 12:00 $U")$(grep '^park ' "$T/o/plan")"
{ net 1 a owe-transition - "2g 5gl" 1; echo until=$U; net 2 b sae password2 2g 2; } | grep -v '^passphrase=-$' > "$T/u1"
ub() { us "4 12:00 $1" > /dev/null; echo "$(grep -c '^bss ' "$T/o/plan") $(grep -c '^park ' "$T/o/plan") $(cat "$T/o/sched")"; }
check "until: owe-transition: both halves on both bands end together (the first BSS of 2.4 GHz parked), one line for it" "5 0 net 1 on|2 1 net 1 off" "$(ub $((U - 1)))|$(ub $U)"
check "until: feature until 1" 1 "$($SH "$G" -F | grep -c '^feature until 1$')"
{ net 1 a sae password1 2g 1; echo until=soon; net 2 b sae password2 2g 2; } > "$T/r"; rm -f "$T/slots"; gen "$T/r" -S -T "4 12:00 $((U - 1))"
check "until: a value that cannot be read: the network is off with -S, the other runs" "0 1 1" "$? $(grep -c '^skipped 1$' "$T/o/plan") $(grep -c '^bss ' "$T/o/plan")"
rm -f "$T/slots"; gen "$T/a0"
for v in "" 0 soon 176731200 17673120000 -767312000 "$U x" 1767312000.5; do { net 1 a sae password1 2g 1; echo "until=$v"; } > "$T/r"; refuse "until=$v" "$T/r"; done
{ net 1 a sae password1 "5gh 6g" 1; printf 'mld_ap=1\nuntil=%s\n' $U; } > "$T/r"; rm -f "$T/slots"; gen "$T/r" -M 1
check "until on a multi-link network: refused, and why" "1 1" "$? $(grep -c 'mld_ap=1 refused with until=' "$T/err")"
for v in '4 12:00 x' '4 12:00 ' '4 12:00 1 2' '4 12:00 0'; do gen "$T/u1" -T "$v"; printf '%s ' $?; done > "$T/u1.rc"; check "-T: a third field that is no number of seconds: refused" "1 1 1 1 " "$(cat "$T/u1.rc")"
# the limit counts the networks that are off
for i in 1 2 3 4 5; do net $i n$i sae password$i 2g $i; [ $i = 5 ] && printf 'schedule=mon@08:00-09:00\n'; done > "$T/r"
gen "$T/r" -T '2 12:00'; check "5 networks on a 4-BSS radio, one scheduled off: still refused" "1 yes" "$? $(grep -q 'at most 4 per radio' "$T/err" && echo yes || echo no)"

# ---- 12. station (Wi-Fi uplink) and routed networks ----
sta_ok() {	# every station config parses with wpa_supplicant (when available)
	[ -n "$WPA_CONFCHECK" ] || { echo "skip $1 (no wpa_supplicant-confcheck)"; return 0; }
	if "$WPA_CONFCHECK" "$T"/o/sta-*.conf > "$T/wc" 2>&1; then
		check "$1: wpa_supplicant parses: $2" "$2" "$(sed 's#^OK [^ ]* ##' "$T/wc" | tr '\n' '|' | sed 's/|$//')"
	else
		check "$1: wpa_supplicant parses every config" ok "$(tr '\n' ' ' < "$T/wc")"
	fi
}
stab() { printf 'station=%s\n' "$1"; shift; for kv in "$@"; do printf '%s\n' "$kv"; done; }
rm -f "$T/slots"
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/st0"
gen "$T/st0"
check "station control: AP-only, network 1 is the 5gl anchor" "bcawl0 0 1 0" "$(plan_bss | grep '^bcawl0 ' | cut -d' ' -f1-4)"
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; stab 5gl ssid=up-link security=psk2 'passphrase=pass"word with space'
  net 1 a sae password1 "2g 5gl" 1
  printf 'network=50\nssid=rep\nsecurity=sae\npassphrase=password5\nbands=5gl\nrouted=192.168.50.1/24\n'; } > "$T/st1"
gen "$T/st1"; check "station + routed: accepted" 0 $?
check "station: network 1 leaves slot 0 (warned), slot 1, index 1" "bcawl0-1 1 1 1 yes" \
	"$(plan_bss | grep '^bcawl0-1 ' | cut -d' ' -f1-4) $(grep -q 'remembered slot 0 on 5gl not available' "$T/err" && echo yes || echo no)"
check "station: no BSS on the radio netdev, routed network on slot 2" "bcawl0-2 2 50 2|" \
	"$(plan_bss | grep '^bcawl0-2 ' | cut -d' ' -f1-4)|$(plan_bss | grep '^bcawl0 ')"
check "station: radio line names the first BSS, the config starts there" "bcawl0-1 interface=bcawl0-1 no" \
	"$(awk '$1 == "radio" && $3 == "bcawl0" { print $6 }' "$T/o/plan") $(grep '^interface=' "$T/o/hostapd-bcawl0.conf") $(grep -q '^bss=bcawl0-1$' "$T/o/hostapd-bcawl0.conf" && echo yes || echo no)"
check "station: plan line (band dev conf sum first)" "5gl bcawl0 $T/o/sta-bcawl0.conf 64 bcawl0-1" \
	"$(awk '$1 == "station" { print $2, $3, $4, length($5), $6 }' "$T/o/plan")"
check "routed: a routed line, no net line, the VLAN network unchanged" "routed 50 brwifi50 192.168.50.1/24 0|net 1 brwifi1 1 0" \
	"$(grep -E '^(routed|net) ' "$T/o/plan" | sort -r | tr '\n' '|' | sed 's/|$//')"
check "station config: 0600, hex ssid, the passphrase quoted, WPA2-PSK CCMP" \
	"-rw-------|	ssid=75702d6c696e6b|	psk=\"pass\"word with space\"|	key_mgmt=WPA-PSK|	pairwise=CCMP|	scan_ssid=1|ctrl_interface=/run/wpa_supplicant" \
	"$(ls -l "$T/o/sta-bcawl0.conf" | cut -c1-10)|$(grep '^	ssid=' "$T/o/sta-bcawl0.conf")|$(grep '^	psk=' "$T/o/sta-bcawl0.conf")|$(grep '^	key_mgmt=' "$T/o/sta-bcawl0.conf")|$(grep '^	pairwise=' "$T/o/sta-bcawl0.conf")|$(grep '^	scan_ssid=' "$T/o/sta-bcawl0.conf")|$(grep '^ctrl_interface=' "$T/o/sta-bcawl0.conf")"
bssid_rules "station"
conf_ok "station"
sta_ok "station psk2" "ctrl=/run/wpa_supplicant networks=1 up-link key_mgmt=0x2 pmf=0 sae_pwe=4 psk=20 sae_password=- bssid=- scan_ssid=1"
# -U: the radio follows the uplink, the width only as far as a block holds it
gen "$T/st1" -U "5gl=5260"
check "-U 5260: channel 52, 80 MHz kept (centre 58), warned" "channel=52 vht_oper_centr_freq_seg0_idx=58 yes" \
	"$(grep -E '^(channel|vht_oper_centr_freq_seg0_idx)=' "$T/o/hostapd-bcawl0.conf" | tr '\n' ' ')$(grep -q 'channel 52 (the station uplink, 5260 MHz) instead of 36' "$T/err" && echo yes || echo no)"
gen "$T/st1" -U "5gl=5500"
check "-U 5500 (not a 5gl channel): ignored, warned" "channel=36 yes" \
	"$(grep '^channel=' "$T/o/hostapd-bcawl0.conf") $(grep -q '5500 MHz, not a channel of this radio' "$T/err" && echo yes || echo no)"
gen "$T/st1" -U "2g=2437"
check "-U on a radio without a station: ignored" "channel=6" "$(grep '^channel=' "$T/o/hostapd-bcawl3.conf")"
gen "$T/st1" -U "5gl=5258"
check "-U 5258 (between channels): ignored" "channel=36" "$(grep '^channel=' "$T/o/hostapd-bcawl0.conf")"
{ printf 'radio=2g\nwidth=40\n'; stab 2g ssid=up security=sae passphrase=saepassword1 bssid=02:00:5E:00:53:01; net 1 a sae password1 2g 1; } > "$T/st2"
rm -f "$T/slots"; GT_BE98_HT40_2G=1 gen "$T/st2" -U "2g=2462"
check "2g station, -U 2462 (HT40_2G=1): channel 11, HT40-" "channel=11 ht_capab=[HT40-]" "$(grep -E '^(channel|ht_capab)=' "$T/o/hostapd-bcawl3.conf" | tr '\n' ' ' | sed 's/ $//')"
rm -f "$T/slots"; gen "$T/st2" -U "2g=2462"
check "2g station, -U 2462 (HT40_2G=0, the default): channel 11 at 20 MHz, no ht_capab" "channel=11" "$(grep -E '^(channel|ht_capab)=' "$T/o/hostapd-bcawl3.conf" | tr '\n' ' ' | sed 's/ $//')"
check "SAE station: SAE, PMF required, H2E/HnP, hex password, bssid lower-cased" \
	"	bssid=02:00:5e:00:53:01|	key_mgmt=SAE|	ieee80211w=2|	sae_pwe=2|	sae_password=73616570617373776f726431|no-psk" \
	"$(grep -E '^	(key_mgmt|ieee80211w|sae_pwe|sae_password|bssid)=' "$T/o/sta-bcawl3.conf" | tr '\n' '|')$(grep -q 'psk=' "$T/o/sta-bcawl3.conf" && echo psk || echo no-psk)"
sta_ok "station sae" "ctrl=/run/wpa_supplicant networks=1 up key_mgmt=0x400 pmf=2 sae_pwe=2 psk=- sae_password=12 bssid=set scan_ssid=1"
conf_ok "station 2g"
# an Enhanced Open uplink: OWE, PMF required, never the open BSS of a transition pair
{ stab 5gl ssid=cafe security=owe; net 1 a sae password1 2g 1; } > "$T/st3"
rm -f "$T/slots"; gen "$T/st3"; check "OWE station: accepted, OWE, PMF required, owe_only, no secret" \
	"0 	key_mgmt=OWE|	proto=RSN|	pairwise=CCMP|	ieee80211w=2|	owe_only=1|0" \
	"$? $(grep -E '^	(key_mgmt|proto|pairwise|ieee80211w|owe_only)=' "$T/o/sta-bcawl0.conf" | tr '\n' '|')$(grep -cE 'psk=|sae_' "$T/o/sta-bcawl0.conf")"
sta_ok "station owe" "ctrl=/run/wpa_supplicant networks=1 cafe key_mgmt=0x400000 pmf=2 sae_pwe=4 psk=- sae_password=- bssid=- scan_ssid=1"
# a station with no network: no network block (it only scans); no AP on its radio
{ stab 6g; net 1 a sae password1 2g 1; } > "$T/st3"
rm -f "$T/slots"; gen "$T/st3"; check "6g station, no ssid: accepted" 0 $?
check "6g station, no ssid: no network block, no AP on 6g, first = -" "0 - none" \
	"$(grep -c 'network=' "$T/o/sta-bcawl2.conf") $(awk '$1 == "station" { print $6 }' "$T/o/plan") $(ls "$T/o/hostapd-bcawl2.conf" 2>/dev/null || echo none)"
sta_ok "station scan-only" "ctrl=/run/wpa_supplicant networks=0"
# -X: the control directory
gen "$T/st3" -X /run/wpa-x
check "-X: ctrl_interface" "ctrl_interface=/run/wpa-x" "$(grep '^ctrl_interface=' "$T/o/sta-bcawl2.conf")"
gen "$T/st3" -X relative; check "-X relative: refused" 1 $?
# enabled=0: settings kept, the radio is AP-only again (network 1 back to the anchor)
rm -f "$T/slots"; gen "$T/st1"
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; stab 5gl enabled=0 ssid=up-link security=psk2 passphrase=password1
  net 1 a sae password1 "2g 5gl" 1
  printf 'network=50\nssid=rep\nsecurity=sae\npassphrase=password5\nbands=5gl\nrouted=192.168.50.1/24\n'; } > "$T/st4"
gen "$T/st4"
check "enabled=0: no station line, no config, network 1 promoted to the anchor" "0 none bcawl0 0 1 0" \
	"$(grep -c '^station ' "$T/o/plan") $(ls "$T/o/sta-bcawl0.conf" 2>/dev/null || echo none) $(plan_bss | grep '^bcawl0 ' | cut -d' ' -f1-4)"
# the limit: a station radio carries one network less
rm -f "$T/slots"
{ stab 2g; for i in 1 2 3 4; do net $i n$i sae password$i 2g $i; done; } > "$T/r"
gen "$T/r"; check "station radio, 4 networks, -C 4: refused (at most 3)" "1 yes" "$? $(grep -q 'at most 3 per radio (its station takes one of 4)' "$T/err" && echo yes || echo no)"
gen "$T/r" -C 5; check "station radio, 4 networks, -C 5: accepted, slots 1-4" "0 bcawl3-1 bcawl3-2 bcawl3-3 bcawl3-4" "$? $(plan_bss | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ $//')"
bssid_rules "station 4 networks"
{ stab 2g; net 1 a sae password1 2g 1; printf 'slot.2g=0\n'; } > "$T/r"
rm -f "$T/slots"; gen "$T/r"; check "slot.2g=0 on a station radio: refused" "1 yes" "$? $(grep -q 'slot.2g=0 is the station' "$T/err" && echo yes || echo no)"
# refusals (the slot file never rewritten); no secret in any message
gen "$T/st1"; cp "$T/slots" "$T/slots.st"
stref() {	# name expected-message list-lines...
	nm=$1; msg=$2; shift 2
	printf '%s\n' "$@" > "$T/r"
	gen "$T/r"
	check "refused: $nm" "1 yes no" "$? $(grep -qF "$msg" "$T/err" && echo yes || echo no) $(grep -qE 'SECRETpass|sec"r#et' "$T/err" && echo leak || echo no)"
}
N1='network=1|ssid=a|security=sae|passphrase=password1|bands=2g|vlan=1'
nl() { echo "$1" | tr '|' '\n'; }
stref "two station blocks" "one station= block only" station=2g station=5gl $(nl "$N1")
stref "psk2 with both a quote and #" 'both a double quote and #' station=2g ssid=x security=psk2 'passphrase=sec"r#et-1' $(nl "$N1")
stref "6g station psk2" "6 GHz needs WPA3 (security=sae or psk2sae)" station=6g ssid=x security=psk2 passphrase=SECRETpass $(nl "$N1")
stref "station security wep" "security must be psk2, psk2sae, sae or owe" station=2g ssid=x security=wep $(nl "$N1")
stref "station security owe on 6g" "security=owe is not offered on 6 GHz" station=6g ssid=x security=owe $(nl "$N1")
stref "station security owe, 6g a fallback" "6g is a fallback= band" station=5gl ssid=x security=owe fallback=6g $(nl "$N1")
stref "station security owe with a passphrase" "security owe takes no passphrase" station=2g ssid=x security=owe passphrase=SECRETpass $(nl "$N1")
stref "short station passphrase" "8-63 printable" station=2g ssid=x security=sae passphrase=short $(nl "$N1")
stref "passphrase without ssid" "without an ssid" station=2g passphrase=SECRETpass $(nl "$N1")
stref "multicast bssid" "a unicast MAC address" station=2g ssid=x security=sae passphrase=SECRETpass bssid=01:00:5e:00:00:01 $(nl "$N1")
stref "station unknown key (value not echoed)" "station 2g: unknown key psk" station=2g ssid=x psk=SECRETpass $(nl "$N1")
stref "routed without a station" "routed= needs a station= uplink" network=1 ssid=a security=sae passphrase=password1 bands=2g routed=192.168.50.1/24
stref "routed and vlan" "exclude each other" station=2g network=1 ssid=a security=sae passphrase=password1 bands=2g vlan=5 routed=192.168.50.1/24
stref "routed not the first host" "the first host of a private subnet" station=2g network=1 ssid=a security=sae passphrase=password1 bands=2g routed=192.168.50.254/24
stref "routed public" "the first host of a private subnet" station=2g network=1 ssid=a security=sae passphrase=password1 bands=2g routed=8.8.8.1/24
stref "routed /12 (prefix 16..30)" "the first host of a private subnet" station=2g network=1 ssid=a security=sae passphrase=password1 bands=2g routed=172.16.0.1/12
stref "routed /31" "the first host of a private subnet" station=2g network=1 ssid=a security=sae passphrase=password1 bands=2g routed=192.168.50.1/31
stref "routed overlap" "overlaps network 1" station=2g network=1 ssid=a security=sae passphrase=password1 bands=2g routed=10.1.0.1/16 \
	network=2 ssid=b security=sae passphrase=password2 bands=2g routed=10.1.4.1/24
stref "neither vlan nor routed" "vlan 1..4094 is required (or routed=)" station=2g network=1 ssid=a security=sae passphrase=password1 bands=2g
check "refusals: the slot file untouched" "" "$(cmp "$T/slots" "$T/slots.st" 2>&1)"
{ stab 2g; nl 'network=1|ssid=a|security=sae|passphrase=password1|bands=2g|routed=172.31.0.1/16'; } > "$T/r"
gen "$T/r"; check "routed 172.31.0.1/16: accepted" "0 routed 1 brwifi1 172.31.0.1/16 0" "$? $(grep '^routed ' "$T/o/plan")"
# ---- 13. repeater: a 4-address station bridged with the repeated network ----
check "-F: feature repeater 1" "feature repeater 1" "$(grep '^feature repeater ' "$T/feat")"
{ stab 5gh ssid=up-link security=sae passphrase=saepassword1 repeater=multiap
  net 1 a sae password1 "2g 5gl" 1
  nl 'network=60|ssid=rep|security=sae|passphrase=password6|bands=2g 5gh|repeated=1|isolate=1'; } > "$T/rp1"
rm -f "$T/slots"; gen "$T/rp1"; check "repeater multiap + repeated network: accepted" 0 $?
check "repeated: a repeated line (no VLAN, no address), the VLAN network unchanged" "repeated 60 brwifi60 1|net 1 brwifi1 1 0|" \
	"$(grep -E '^(repeated|net|routed) ' "$T/o/plan" | sort -r | tr '\n' '|')"
check "repeater: plan line (dev mode bridge)" "repeater bcawl1 multiap brwifi60" "$(grep '^repeater ' "$T/o/plan")"
check "repeated: its BSSes in its bridge (2g anchor, 5gh slot 1)" "bcawl3-1 brwifi60|bcawl1-1 brwifi60|" \
	"$(awk '$1 == "bss" && $5 == 60 { print $3, $8 }' "$T/o/plan" | tr '\n' '|')"
check "repeater multiap: multi_ap_backhaul_sta=1 and NO multi_ap_profile (STA-MAP-PROFILE 12-17: profile 1) in the network block" "	multi_ap_backhaul_sta=1" "$(grep 'multi_ap' "$T/o/sta-bcawl1.conf" | tr '\n' '|' | sed 's/|$//')"
conf_ok "repeater"
sta_ok "repeater multiap" "ctrl=/run/wpa_supplicant networks=1 up-link key_mgmt=0x400 pmf=2 sae_pwe=2 psk=- sae_password=12 bssid=- scan_ssid=1"
# control: 4addr mode = the same plan, no Multi-AP line (the driver's 4addr comes from the service)
sed 's/^repeater=multiap$/repeater=4addr/' "$T/rp1" > "$T/rp2"
gen "$T/rp2"; check "repeater 4addr: plan line, no multi_ap line" "0 repeater bcawl1 4addr brwifi60 0" \
	"$? $(grep '^repeater ' "$T/o/plan") $(grep -c 'multi_ap' "$T/o/sta-bcawl1.conf")"
# control: repeater=0 (default) prints no repeater line
{ stab 5gh ssid=up-link security=sae passphrase=saepassword1; net 1 a sae password1 "2g 5gl" 1; } > "$T/rp3"
gen "$T/rp3"; check "repeater absent: no repeater line, no multi_ap" "0 0 0" "$? $(grep -c '^repeater ' "$T/o/plan") $(grep -c 'multi_ap' "$T/o/sta-bcawl1.conf")"
# a repeater station with no repeated network rendered: bridge -
{ stab 5gh ssid=up-link security=sae passphrase=saepassword1 repeater=4addr; net 1 a sae password1 "2g 5gl" 1; } > "$T/rp4"
gen "$T/rp4"; check "repeater, no repeated network: bridge -" "0 repeater bcawl1 4addr -" "$? $(grep '^repeater ' "$T/o/plan")"
N6='network=6|ssid=r|security=sae|passphrase=password6|bands=2g|repeated=1'
stref "repeated without a station" "repeated=1 needs a station= uplink" $(nl "$N6")
stref "repeated, station repeater=0" "needs the station repeater=4addr or repeater=multiap" station=2g $(nl "$N6")
stref "repeated and vlan" "repeated=1 excludes vlan= and routed=" station=2g repeater=4addr $(nl "$N6") vlan=7
stref "repeated and routed" "repeated=1 excludes vlan= and routed=" station=2g repeater=4addr $(nl "$N6") routed=192.168.60.1/24
stref "two repeated networks" "network 6 is already repeated" station=2g repeater=4addr $(nl "$N6") network=7 ssid=s security=sae passphrase=password7 bands=2g repeated=1
stref "routed beside a repeater station" "routed= needs the station repeater=0" station=2g repeater=multiap network=1 ssid=a security=sae passphrase=password1 bands=2g routed=192.168.50.1/24
stref "repeater bad value" "repeater=yes refused (0, 4addr, multiap or ap)" station=2g repeater=yes $(nl "$N1")
stref "repeated=2" "network 1: repeated=2 refused" station=2g repeater=4addr $(nl "$N1") repeated=2

# ---- 14. mesh (design §3.4 C0-C2, §8.2): the root's backhaul= BSS and the leaf's station trunk=1 ----
check "-F: feature mesh 1, feature wds 1 (wds=: 4-address clients, owner 11-23)" "feature wds 1|feature mesh 1" "$(grep -E '^feature (wds|mesh) ' "$T/feat" | tr '\n' '|' | sed 's/|$//')"
BH='backhaul=5gl|ssid=mesh-bh|passphrase=SECRETpass1|leaf=02:00:00:00:00:0A'
rm -f "$T/slots"
{ net 1 a sae password1 "2g 5gl" 1; nl "$BH"; } > "$T/bh1"
gen "$T/bh1"; check "backhaul=5gl: accepted" 0 $?
check "backhaul: a BSS of 5gl at slot 1 (index 1), no bridge (-)" "bcawl0 bcawl0-1 1 100000 1 -" \
	"$(awk '$1 == "bss" && $5 == 100000 { print $2, $3, $4, $5, $6, $8 }' "$T/o/plan")"
check "backhaul: plan line <band> <dev> <ifname> <bssid> <carry>: no carry= = all" "backhaul 5gl bcawl0 bcawl0-1 $(bssid_of bcawl0-1) all" "$(grep '^backhaul ' "$T/o/plan")"
check "backhaul: no net line, no brwifi100000" "0 0" "$(grep -c '^net 100000' "$T/o/plan") $(grep -c brwifi100000 "$T/o/plan")"
check "backhaul: hidden, multi_ap=1 wds_sta=1 profile 2 vlanid 0, no bridge=, no rnr" "yes yes yes yes yes no no" \
	"$(has bcawl0-1 ignore_broadcast_ssid=1) $(has bcawl0-1 multi_ap=1) $(has bcawl0-1 wds_sta=1) $(has bcawl0-1 multi_ap_profile=2) $(has bcawl0-1 multi_ap_vlanid=0) $(grep -q '^bridge=' "$T/o/sec-bcawl0-1" && echo yes || echo no) $(has bcawl0-1 rnr=1)"
check "backhaul: ONE leaf: max_num_sta=1, macaddr_acl=1, the accept file holds the leaf (lower case)" "yes yes yes 02:00:00:00:00:0a" \
	"$(has bcawl0-1 max_num_sta=1) $(has bcawl0-1 macaddr_acl=1) $(has bcawl0-1 "accept_mac_file=$T/o/accept-bcawl0-1") $(cat "$T/o/accept-bcawl0-1")"
check "backhaul: no deny_mac_file (its accept list alone)" "0" "$(grep -c '^deny_mac_file' "$T/o/sec-bcawl0-1")"
check "backhaul: SAE only, PMF required (default security=sae)" "yes yes yes" \
	"$(has bcawl0-1 wpa_key_mgmt=SAE) $(has bcawl0-1 ieee80211w=2) $(has bcawl0-1 sae_require_mfp=1)"
check "control: the fronthaul BSS of 5gl keeps its bridge and rnr, no multi_ap, no ACL" "yes yes no no" \
	"$(has bcawl0 bridge=brwifi1) $(has bcawl0 rnr=1) $(has bcawl0 multi_ap=1) $(has bcawl0 macaddr_acl=1)"
bssid_rules "backhaul"
conf_ok "backhaul"
check "backhaul: its slot is sticky (slot file: 5gl 1 100000 1)" "5gl 1 100000 1" "$(grep '^5gl 1 100000 ' "$T/slots")"
# psk2sae: WPA2/WPA3; on 6 GHz it is written as SAE
{ net 1 a sae password1 "6g" 1; nl 'backhaul=6g|ssid=mesh6|security=psk2sae|passphrase=password66|leaf=02:00:00:00:00:0a'; } > "$T/bh2"
rm -f "$T/slots"; gen "$T/bh2"; check "backhaul=6g psk2sae: accepted, SAE on 6 GHz, no 6 GHz discovery frames" "0 yes no no" \
	"$? $(has bcawl2-1 wpa_key_mgmt=SAE) $(has bcawl2-1 fils_discovery_max_interval=20) $(has bcawl2-1 unsol_bcast_probe_resp_interval=20)"
{ net 1 a sae password1 "5gl" 1; nl 'backhaul=5gl|ssid=mesh5|security=psk2sae|passphrase=password55|leaf=02:00:00:00:00:0a'; } > "$T/bh3"
rm -f "$T/slots"; gen "$T/bh3"; check "backhaul=5gl psk2sae: WPA-PSK SAE, PMF optional" "0 yes yes" "$? $(has bcawl0-1 'wpa_key_mgmt=WPA-PSK SAE') $(has bcawl0-1 ieee80211w=1)"
check "backhaul=5gl psk2sae: sae_require_mfp=1 once, as on the sae network beside it" "1 1" "$(mfpl bcawl0-1 bcawl0)"
# the other end of that BSS is a leaf made by this generator: with an SAE AKM its station must offer PMF
for s in sae psk2sae psk2; do
	{ stab 5gl ssid=mesh5 security=$s passphrase=password55 repeater=multiap trunk=1; net 1 a sae password1 "2g" 10; } > "$T/bhl"
	rm -f "$T/slots"; gen "$T/bhl"
	case $s in sae) want="0 SAE 2" ;; psk2sae) want="0 WPA-PSK SAE 1" ;; *) want="0 WPA-PSK 0" ;; esac
	check "a leaf with security=$s: what its station asks the root for (key_mgmt, ieee80211w)" "$want" \
		"$? $(sed -n 's/^	key_mgmt=//p' "$T/o/sta-bcawl0.conf") $(sed -n 's/^	ieee80211w=//p' "$T/o/sta-bcawl0.conf")"
done
# alone on its radio, the backhaul is the anchor
{ net 1 a sae password1 "2g" 1; nl 'backhaul=5gl|ssid=mesh5|passphrase=password55|leaf=02:00:00:00:00:0a'; } > "$T/bh4"
rm -f "$T/slots"; gen "$T/bh4"; check "backhaul alone on 5gl: the anchor bcawl0" "0 backhaul 5gl bcawl0 bcawl0" "$? $(grep '^backhaul ' "$T/o/plan" | cut -d' ' -f1-4)"
# enabled=0: no BSS, no plan line, no accept file
{ net 1 a sae password1 "5gl" 1; nl 'backhaul=5gl|enabled=0|ssid=mesh5|passphrase=password55|leaf=02:00:00:00:00:0a'; } > "$T/bh5"
rm -f "$T/slots"; gen "$T/bh5"; check "backhaul enabled=0: no BSS, no backhaul line, no accept file" "0 0 0 no" \
	"$? $(grep -c '^backhaul ' "$T/o/plan") $(grep -c ' 100000 ' "$T/o/plan") $(ls "$T/o"/accept-* > /dev/null 2>&1 && echo yes || echo no)"
# it counts in the per-radio limit
{ net 1 a sae password1 "5gl" 1; net 2 b sae password2 "5gl" 2; nl "$BH"; } > "$T/bh6"
rm -f "$T/slots"; gen "$T/bh6" -C 2; check "backhaul counts in the per-radio limit (-C 2, 2 networks + backhaul): refused" "1 yes" "$? $(grep -qF 'radio 5gl: 3 networks, at most 2' "$T/err" && echo yes || echo no)"
gen "$T/bh6" -C 3; check "control: -C 3: accepted" 0 $?
stref "two backhaul blocks" "one backhaul= block only" backhaul=5gl ssid=x passphrase=SECRETpass1 leaf=02:00:00:00:00:01 backhaul=6g
stref "backhaul bad band" "backhaul 2g|5gl|6g" backhaul=5
stref "backhaul on 5gh (all DFS)" "backhaul 2g|5gl|6g (5gh: every channel is DFS)" backhaul=5gh ssid=x passphrase=SECRETpass1 leaf=02:00:00:00:00:01
stref "backhaul short passphrase" "backhaul 5gl: the backhaul passphrase must be 8-63" backhaul=5gl ssid=x passphrase=short leaf=02:00:00:00:00:01
stref "backhaul security psk2" "backhaul 5gl: security=psk2 refused (sae or psk2sae)" backhaul=5gl ssid=x security=psk2 passphrase=SECRETpass1 leaf=02:00:00:00:00:01
stref "backhaul no ssid" "backhaul 5gl: ssid must be 1-32 bytes" backhaul=5gl passphrase=SECRETpass1 leaf=02:00:00:00:00:01
stref "backhaul ssid of a network" "backhaul 5gl: ssid also used by network 1" $(nl "$N1") backhaul=5gl ssid=a passphrase=SECRETpass1 leaf=02:00:00:00:00:01
stref "backhaul without leaf=" "backhaul 5gl: leaf=<the leaf station address> is required" backhaul=5gl ssid=x passphrase=SECRETpass1
stref "backhaul with two leaf= (one leaf per backhaul BSS)" "one leaf= only" backhaul=5gl ssid=x passphrase=SECRETpass1 leaf=02:00:00:00:00:01 leaf=02:00:00:00:00:02
stref "backhaul bad leaf" "backhaul 5gl: leaf=01:00:00:00:00:01: a unicast MAC" backhaul=5gl ssid=x passphrase=SECRETpass1 leaf=01:00:00:00:00:01
# [BH-CARRY] carry=: the backhaul VIDs the leaf gets, the plan line's 6th field
rm -f "$T/slots"
{ net 1 a sae password1 "2g 5gl" 10; nl "$BH|carry=10,20,50"; } > "$T/bc1"
gen "$T/bc1"; check "backhaul carry=10,20,50: accepted, plan field 10,20,50" "0 10,20,50" "$? $(awk '$1 == "backhaul" { print $6 }' "$T/o/plan")"
stref "backhaul carry= malformed" "backhaul 5gl: carry=10,,20 refused (VLAN ids 1..4094" $(nl "$N1") $(nl "$BH") carry=10,,20
stref "backhaul carry= out of range" "backhaul 5gl: carry=10,4095 refused" $(nl "$N1") $(nl "$BH") carry=10,4095
stref "backhaul carry= leading zero" "backhaul 5gl: carry=010 refused" $(nl "$N1") $(nl "$BH") carry=010
stref "backhaul carry= twice" "backhaul 5gl: carry=10,10: VLAN 10 listed twice" $(nl "$N1") $(nl "$BH") carry=10,10
stref "backhaul unknown key (no value echoed)" "backhaul 5gl: unknown key vlan" backhaul=5gl ssid=x passphrase=SECRETpass1 leaf=02:00:00:00:00:01 vlan=SECRETpass1
stref "backhaul on the station radio" "the radio of the station=" station=5gl ssid=up security=sae passphrase=saepassword1 $(nl "$N1") backhaul=5gl ssid=x passphrase=SECRETpass1 leaf=02:00:00:00:00:01
# [BH-CARRY] carry=: the backhaul VIDs the leaf gets, the plan line's 6th field (RC17.2: br-bh-carry bf94d89, no primary_vid=)
rm -f "$T/slots"
{ net 1 a sae password1 "2g 5gl" 10; nl "$BH|carry=10,20,50"; } > "$T/bc1"
gen "$T/bc1"; check "backhaul carry=10,20,50: accepted, plan field 10,20,50" "0 10,20,50" "$? $(awk '$1 == "backhaul" { print $6 }' "$T/o/plan")"
rm -f "$T/slots"
{ net 1 a sae password1 "2g 5gl" 10; nl "$BH"; } > "$T/bc0"
gen "$T/bc0"; check "control: no carry= -> plan field all" "0 all" "$? $(awk '$1 == "backhaul" { print $6 }' "$T/o/plan")"
stref "backhaul carry= malformed" "backhaul 5gl: carry=10,,20 refused (VLAN ids 1..4094" $(nl "$N1") $(nl "$BH") carry=10,,20
stref "backhaul carry= out of range" "backhaul 5gl: carry=10,4095 refused" $(nl "$N1") $(nl "$BH") carry=10,4095
stref "backhaul carry= leading zero" "backhaul 5gl: carry=010 refused" $(nl "$N1") $(nl "$BH") carry=010
stref "backhaul carry= twice" "backhaul 5gl: carry=10,10: VLAN 10 listed twice" $(nl "$N1") $(nl "$BH") carry=10,10
check "-F: feature mesh_bh_carry 1" yes "$($SH "$G" -F 2>/dev/null | grep -qx 'feature mesh_bh_carry 1' && echo yes || echo no)"
{ stab 5gl ssid=up security=sae passphrase=saepassword1 enabled=0; nl 'network=1|ssid=a|security=sae|passphrase=password1|bands=2g|vlan=1'; nl "$BH"; } > "$T/bh8"
gen "$T/bh8"; check "control: the station of that radio disabled: the backhaul accepted" 0 $?
# [multiap 12-08] the profile-2 primary VLAN: primary_vid= -> multi_ap_vlanid, one of the bridged networks' vlan=
rm -f "$T/slots"
{ net 1 a sae password1 "2g 5gl" 10; nl "$BH|primary_vid=10"; } > "$T/mp1"
gen "$T/mp1"; check "primary_vid=10 (network 1's vlan=): accepted, multi_ap_vlanid=10, not 0" "0 yes no" \
	"$? $(has bcawl0-1 multi_ap_vlanid=10) $(has bcawl0-1 multi_ap_vlanid=0)"
conf_ok "primary_vid"
stref "primary_vid not a network VLAN" "backhaul 5gl: primary_vid=30 is not the vlan= of a network" $(nl "$N1") $(nl "$BH") primary_vid=30
stref "primary_vid out of range" "backhaul 5gl: primary_vid=4095 refused (a VLAN id 1..4094)" $(nl "$N1") $(nl "$BH") primary_vid=4095
# [BH-CARRY] carry=: the backhaul VIDs the leaf gets, the plan line's 6th field
rm -f "$T/slots"
{ net 1 a sae password1 "2g 5gl" 10; nl "$BH|carry=10,20,50|primary_vid=10"; } > "$T/bc1"
gen "$T/bc1"; check "backhaul carry=10,20,50: accepted, plan field 10,20,50" "0 10,20,50" "$? $(awk '$1 == "backhaul" { print $6 }' "$T/o/plan")"
stref "backhaul carry= malformed" "backhaul 5gl: carry=10,,20 refused (VLAN ids 1..4094" $(nl "$N1") $(nl "$BH") carry=10,,20
stref "backhaul carry= out of range" "backhaul 5gl: carry=10,4095 refused" $(nl "$N1") $(nl "$BH") carry=10,4095
stref "backhaul carry= leading zero" "backhaul 5gl: carry=010 refused" $(nl "$N1") $(nl "$BH") carry=010
stref "backhaul carry= twice" "backhaul 5gl: carry=10,10: VLAN 10 listed twice" $(nl "$N1") $(nl "$BH") carry=10,10
stref "backhaul primary_vid not carried" "backhaul 5gl: primary_vid=10 is not in carry=20" $(nl "$N1") $(nl "$BH") carry=20 primary_vid=10
# [multiap 12-08] onboarding: a wps=1 network hands a Multi-AP backhaul STA the backhaul credentials
BHP='backhaul=5gl|ssid=mesh-bh|security=psk2sae|passphrase=SECRETpass1|leaf=02:00:00:00:00:0A'
rm -f "$T/slots"
{ nl 'network=1|ssid=a|security=psk2sae|passphrase=password1|bands=2g 5gl|vlan=1|wps=1|onboard=1'; nl "$BHP"; } > "$T/ob1"
gen "$T/ob1"; check "onboard=1: accepted" 0 $?
check "onboard=1: the 2g and 5gl fronthaul BSSes: multi_ap=2, the backhaul SSID (hex) and passphrase" "yes yes yes yes yes yes" \
	"$(has bcawl3 multi_ap=2) $(has bcawl3 multi_ap_backhaul_ssid=6d6573682d6268) $(has bcawl3 multi_ap_backhaul_wpa_passphrase=SECRETpass1) $(has bcawl0 multi_ap=2) $(has bcawl0 multi_ap_backhaul_ssid=6d6573682d6268) $(has bcawl0 multi_ap_backhaul_wpa_passphrase=SECRETpass1)"
check "onboard=1: the backhaul BSS itself stays multi_ap=1, no backhaul credentials" "yes no" \
	"$(has bcawl0-1 multi_ap=1) $(grep -c multi_ap_backhaul "$T/o/sec-bcawl0-1" | sed 's/^0$/no/')"
conf_ok "onboard"
sed 's/^vlan=1$/vlan=1\nwds=1/' "$T/ob1" > "$T/ob2"
gen "$T/ob2"; check "onboard=1 + wds=1: multi_ap=3 once, no multi_ap=2" "0 1 no" \
	"$? $(grep -c '^multi_ap=' "$T/o/sec-bcawl3") $(has bcawl3 multi_ap=2)"
{ nl 'network=1|ssid=a|security=psk2sae|passphrase=password1|bands=2g 5gl|vlan=1|wps=1'; nl "$BHP"; } > "$T/ob3"
gen "$T/ob3"; check "control: wps=1 without onboard=: no multi_ap, no backhaul credentials" "0 0" "$? $(cat "$T"/o/sec-bcawl3 "$T"/o/sec-bcawl0 | grep -c multi_ap)"
stref "onboard without wps" "network 1: onboard=1 needs wps=1" network=1 ssid=a security=psk2sae passphrase=password1 bands=2g vlan=1 onboard=1 $(nl "$BHP")
stref "onboard without backhaul" "network 1: onboard=1 needs an enabled backhaul= block" network=1 ssid=a security=psk2sae passphrase=password1 bands=2g vlan=1 wps=1 onboard=1
stref "onboard with an SAE-only backhaul" "network 1: onboard=1 needs the backhaul= block on security=psk2sae" network=1 ssid=a security=psk2sae passphrase=password1 bands=2g vlan=1 wps=1 onboard=1 $(nl "$BH")
stref "onboard bad value" "network 1: onboard=2 refused" network=1 ssid=a security=psk2sae passphrase=password1 bands=2g vlan=1 onboard=2
# -S: a bad backhaul is skipped, the networks run
{ net 1 a sae password1 "5gl" 1; nl 'backhaul=5gl|ssid=x|passphrase=short|leaf=02:00:00:00:00:01'; } > "$T/bh7"
rm -f "$T/slots"; gen "$T/bh7" -S; check "-S: a bad backhaul is skipped (warned, plan 'skipped backhaul'), network 1 runs" "0 yes skipped backhaul 1" \
	"$? $(grep -qF 'backhaul 5gl skipped: the backhaul passphrase' "$T/err" && echo yes || echo no) $(grep '^skipped ' "$T/o/plan") $(grep -c '^net 1 ' "$T/o/plan")"
# the leaf: station trunk=1
{ stab 5gh ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1
  net 1 a sae password1 "2g 5gh" 10; net 2 b sae password2 "2g" 20; } > "$T/lf1"
rm -f "$T/slots"; gen "$T/lf1"; check "leaf: station trunk=1 accepted" 0 $?
check "leaf: plan lines repeater <dev> multiap - and bhtrunk <dev> <vids>" "repeater bcawl1 multiap -|bhtrunk bcawl1 10,20" \
	"$(grep -E '^(repeater|bhtrunk) ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "leaf: the networks stay VLAN networks (the trunk carries vlan=)" "net 1 brwifi1 10 0|net 2 brwifi2 20 0" \
	"$(grep '^net ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "leaf: multi_ap_backhaul_sta=1, scan_ssid=1 (the backhaul is hidden), no multi_ap_profile (STA-MAP-PROFILE)" "	multi_ap_backhaul_sta=1|	scan_ssid=1" "$(grep -E 'multi_ap|scan_ssid' "$T/o/sta-bcawl1.conf" | sort | tr '\n' '|' | sed 's/|$//')"
sta_ok "leaf trunk" "ctrl=/run/wpa_supplicant networks=1 mesh-bh key_mgmt=0x400 pmf=2 sae_pwe=2 psk=- sae_password=12 bssid=- scan_ssid=1"
# ⛔[STA-MAP-PROFILE 12-17] a station never says multi_ap_profile=2 (its firmware then sends a VLAN ID 0
#  subelement the root's hostapd refuses): every station file of this output, whatever its repeater mode
check "STA-MAP-PROFILE: no station conf carries multi_ap_profile=2" "0" "$(cat "$T"/o/sta-*.conf 2>/dev/null | grep -c 'multi_ap_profile=2')"
{ stab 5gh ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1; } > "$T/lf3"
gen "$T/lf3"; check "leaf with no network: bhtrunk <dev> -" "0 bhtrunk bcawl1 -" "$? $(grep '^bhtrunk ' "$T/o/plan")"
sed 's/^trunk=1$/trunk=0/' "$T/lf1" > "$T/lf2"
gen "$T/lf2"; check "control: trunk=0: no bhtrunk line, the repeater line stays" "0 0 1" "$? $(grep -c '^bhtrunk ' "$T/o/plan") $(grep -c '^repeater ' "$T/o/plan")"
gen "$T/lf1"; check "leaf: bhmgmt line, the default management VLAN = the first vlan= network's" "bhmgmt 10 brwifi1" "$(grep '^bhmgmt ' "$T/o/plan")"
{ stab 5gh ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1 mgmt_vid=20
  net 1 a sae password1 "2g 5gh" 10; net 2 b sae password2 "2g" 20; } > "$T/lf4"
gen "$T/lf4"; check "leaf: mgmt_vid=20: bhmgmt 20 brwifi2" "0 bhmgmt 20 brwifi2" "$? $(grep '^bhmgmt ' "$T/o/plan")"
check "control: leaf with no network: no bhmgmt line" 0 "$(gen "$T/lf3"; grep -c '^bhmgmt ' "$T/o/plan")"
stref "mgmt_vid not a network's VLAN" "mgmt_vid=30 is not the vlan= of a network of the list" station=5gh repeater=multiap trunk=1 mgmt_vid=30 $(nl "$N1")
stref "mgmt_vid without trunk" "mgmt_vid= needs trunk=1" station=5gh repeater=multiap mgmt_vid=1 $(nl "$N1")
stref "mgmt_vid bad value" "mgmt_vid=0 refused" station=5gh repeater=multiap trunk=1 mgmt_vid=0 $(nl "$N1")
stref "trunk without multiap" "trunk=1 needs repeater=multiap" station=5gh repeater=4addr trunk=1 $(nl "$N1")
stref "trunk on a disabled station" "trunk=1 needs enabled=1" station=5gh enabled=0 repeater=multiap trunk=1 $(nl "$N1")
stref "trunk and a repeated network" "repeated=1 excludes the station trunk=1" station=2g repeater=multiap trunk=1 $(nl "$N6")
stref "trunk and a backhaul" "a backhaul= block and a station trunk=1 exclude each other" station=5gh repeater=multiap trunk=1 $(nl "$N1") backhaul=5gl ssid=x passphrase=SECRETpass1 leaf=02:00:00:00:00:01
stref "trunk and routed" "routed= needs the station repeater=0" station=2g repeater=multiap trunk=1 network=1 ssid=a security=sae passphrase=password1 bands=2g routed=192.168.50.1/24
stref "trunk=2" "station 2g: unknown key trunk" station=2g repeater=multiap trunk=2 $(nl "$N1")
# [sta4addr G-B1] carry=: VLANs the leaf's trunk carries with NO SSID (a wired-only server LAN; a pure bridge leaf)
{ stab 5gh ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1 carry=20,30	# 20 is network 2's (no carry line), 30 has no SSID
  net 1 a sae password1 "2g 5gh" 10; net 2 b sae password2 "2g" 20; } > "$T/lc1"
gen "$T/lc1"; check "carry=20,30: accepted; bhtrunk carries 10,20 then 30; one carry line (30, its own bridge)" "0 bhtrunk bcawl1 10,20,30|carry 30 brwifi200030" \
	"$? $(grep -E '^(bhtrunk|carry) ' "$T/o/plan" | sort | tr '\n' '|' | sed 's/|$//')"
check "control: without carry= no carry line" 0 "$(gen "$T/lf1"; grep -c '^carry ' "$T/o/plan")"
printf 'network=4 name=server vlan=30\n' > "$T/objsc"
gen "$T/lc1" -L "$T/objsc"; check "carry=30 with a -L network object on VLAN 30: its bridge brwifi100004" "carry 30 brwifi100004" "$(grep '^carry ' "$T/o/plan")"
{ stab 5gh ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1 carry=10,20; } > "$T/lc2"
gen "$T/lc2"; check "pure bridge leaf (no network= block): every VLAN a carry line, bhtrunk 10,20, management on the first" \
	"0 bhmgmt 10 brwifi200010|bhtrunk bcawl1 10,20|carry 10 brwifi200010|carry 20 brwifi200020" \
	"$? $(grep -E '^(bhtrunk|carry|bhmgmt) ' "$T/o/plan" | sort | tr '\n' '|' | sed 's/|$//')"
check "pure bridge leaf: no BSS at all (no hostapd config, no bss line)" "0 0" "$(grep -c '^bss ' "$T/o/plan") $(ls "$T/o" | grep -c '^hostapd-')"
{ stab 5gh ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1 carry=10,20 mgmt_vid=20; } > "$T/lc3"
gen "$T/lc3"; check "pure bridge leaf mgmt_vid=20: bhmgmt 20 brwifi200020" "0 bhmgmt 20 brwifi200020" "$? $(grep '^bhmgmt ' "$T/o/plan")"
stref "carry without trunk" "carry= needs trunk=1" station=5gh repeater=multiap carry=20 $(nl "$N1")
stref "carry=1 (Default)" "carry=1 refused (VLAN ids 2..4094" station=5gh repeater=multiap trunk=1 carry=1 $(nl "$N1")
stref "carry not a number" "carry=20,x refused" station=5gh repeater=multiap trunk=1 carry=20,x $(nl "$N1")
stref "carry twice" "VLAN 20 listed twice" station=5gh repeater=multiap trunk=1 carry=20,20 $(nl "$N1")
stref "mgmt_vid neither a network nor carried" "nor a carry= VLAN" station=5gh repeater=multiap trunk=1 carry=20 mgmt_vid=30 $(nl "$N1")
check "-F: feature mesh_carry 1" yes "$($SH "$G" -F 2>/dev/null | grep -qx 'feature mesh_carry 1' && echo yes || echo no)"
check "-F: feature mesh_bh_carry 1" yes "$($SH "$G" -F 2>/dev/null | grep -qx 'feature mesh_bh_carry 1' && echo yes || echo no)"

# ---- WPS (network wps=1): off by default, push-button + enrollee PIN, never a
# static AP PIN, never on a WPA3-only BSS, one network per list ----
check "-F: feature wps 1" "feature wps 1" "$($SH "$G" -F | grep '^feature wps ')"
rm -f "$T/slots"
{ net 1 w psk2sae password1 "2g 5gl 6g" 10; printf 'wps=1\n'; net 2 x psk2 password2 "2g 5gl" 20; } > "$T/wps"
gen "$T/wps"; check "wps=1 on a psk2sae network: accepted" 0 $?
wpsl() { for x in $(awk '$1 == "bss" { print $5 "@" $3 }' "$T/o/plan"); do grep -qx 'wps_state=2' "$T/o/sec-${x#*@}" && printf '%s ' "$x"; done | sed 's/ $//'; }
check "wps=1: the 2.4/5 GHz BSSes of network 1 only (6 GHz is pure SAE: none; network 2 none)" "1@bcawl3 1@bcawl0" "$(wpsl)"
check "wps=1: the WPS lines of the 2.4 GHz BSS" "yes yes yes yes yes yes" \
	"$(has bcawl3 eap_server=1) $(has bcawl3 'config_methods=virtual_push_button keypad') $(has bcawl3 ap_setup_locked=1) $(has bcawl3 wps_rf_bands=ag) $(has bcawl3 send_probe_response=0) $(has bcawl3 device_type=6-0050F204-1)"
check "wps=1: no static AP PIN, no label/display method, anywhere" "" "$(cat "$T"/o/sec-* | grep -E '^ap_pin=|^config_methods=.*(label|display)')"
check "wps=1: one UUID on both WPS BSSes, RFC 4122 shape" "1 yes" \
	"$(cat "$T"/o/sec-* | grep '^uuid=' | sort -u | wc -l | tr -d ' ') $(grep -qE '^uuid=[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$' "$T/o/sec-bcawl3" && echo yes || echo no)"
check "wps=1: the single-BSS config carries it too" "1" "$(grep -c '^wps_state=2$' "$T/o/bss-bcawl0.conf")"
check "wps=1: sae_require_mfp=1 on the psk2sae BSSes, none on the WPA2 ones" "1 1 1 - -" "$(mfpl bcawl3 bcawl0 bcawl2 bcawl3-1 bcawl0-1)"
conf_ok "wps=1 psk2sae"
{ net 1 w psk2 password1 2g 10; printf 'wps=1\n'; } > "$T/wps2"
gen "$T/wps2"; check "wps=1 on psk2 2.4 GHz only: wps_rf_bands=g" "0 yes" "$? $(has bcawl3 wps_rf_bands=g)"
conf_ok "wps=1 psk2"
net 1 w psk2 password1 "2g 5gl" 10 > "$T/wps0"
gen "$T/wps0"; check "control: no wps= key = no WPS line on any BSS" "0 0" "$? $(cat "$T"/o/sec-* | grep -cE '^(wps_state|eap_server|ap_setup_locked|uuid|config_methods)=')"
wpsref() {	# name expected-message list-lines
	wn=$1 wm=$2; shift 2
	printf '%s\n' "$@" > "$T/wr"
	gen "$T/wr"
	check "wps refused: $wn" "1 yes" "$? $(grep -qF "$wm" "$T/err" && echo yes || echo no)"
}
wpsref "WPA3-only (sae)" "wps=1 refused with security sae" network=1 ssid=a security=sae passphrase=password1 bands=2g vlan=1 wps=1
wpsref "OWE" "wps=1 refused with security owe" network=1 ssid=a security=owe bands=2g vlan=1 wps=1
wpsref "open" "wps=1 refused with security open" network=1 ssid=a security=open bands=2g vlan=1 wps=1
wpsref "Enterprise" "wps=1 refused with security wpa2-eap" network=1 ssid=a security=wpa2-eap radius_server=192.0.2.1 radius_secret=s bands=2g vlan=1 wps=1
wpsref "6 GHz only" "the network is on 6 GHz only" network=1 ssid=a security=psk2sae passphrase=password1 bands=6g vlan=1 wps=1
wpsref "hidden" "wps=1 refused with hidden=1" network=1 ssid=a security=psk2 passphrase=password1 bands=2g vlan=1 hidden=1 wps=1
wpsref "two WPS networks" "network 1 already runs WPS" network=1 ssid=a security=psk2 passphrase=password1 bands=2g vlan=1 wps=1 network=2 ssid=b security=psk2 passphrase=password2 bands=5gl vlan=2 wps=1
wpsref "wps=2" "network 1: wps=2 refused" network=1 ssid=a security=psk2 passphrase=password1 bands=2g vlan=1 wps=2
# -S: a WPA3-only network asking for WPS is skipped, the others run (no WPS anywhere)
{ net 1 a sae password1 2g 1; printf 'wps=1\n'; net 2 b psk2 password2 5gl 2; } > "$T/wps3"
gen "$T/wps3" -S; check "-S: sae + wps=1 skipped, network 2 runs without WPS" "0 skipped 1 0" \
	"$? $(grep '^skipped ' "$T/o/plan") $(cat "$T"/o/sec-* | grep -c '^wps_state=')"

# ---- -S: a network that fails its own checks is skipped, not the list ----
# (the service passes -S: one bad network must not take every radio down;
# run 1105-0223/0227: a network with no VLAN beside valid ones)
rm -f "$T/slots"
{ net 1 good sae password1 "5gl 6g" 20
  printf 'network=2\nssid=novlan\nsecurity=psk2sae\npassphrase=password2\nbands=5gl\n'
  net 3 also sae password3 2g 30; } > "$T/sk1"
gen "$T/sk1"; check "no -S: a network without a VLAN refuses the list" "1 yes" "$? $(grep -qF 'network 2: vlan 1..4094 is required' "$T/err" && echo yes || echo no)"
gen "$T/sk1" -S
check "-S: accepted, network 2 skipped, 1 and 3 rendered" "0|skipped 2|bcawl3 3 bcawl0 1 bcawl2 1 " \
	"$?|$(grep '^skipped ' "$T/o/plan")|$(awk '$1 == "bss" { printf "%s %s ", $3, $5 }' "$T/o/plan")"
check "-S: net lines of the rendered networks only" "net 1 brwifi1 20 0|net 3 brwifi3 30 0" "$(grep '^net ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "-S: the skip is a warning naming the network and why" "yes no" \
	"$(grep -qF 'warning: network 2 skipped: vlan 1..4094 is required' "$T/err" && echo yes || echo no) $(grep -v ': warning: ' "$T/err" | grep -c . | sed 's/^0$/no/')"
check "-S: no slot kept for the skipped network" "" "$(awk '$3 == 2' "$T/o/slots.new")"
conf_ok "-S skip"
# a parse-time error of a network (unknown key) is skipped the same way
{ net 1 good sae password1 5gl 20; printf 'network=4\nssid=k\nsecurity=sae\npassphrase=password4\nbands=5gl\nvlan=40\nfoo=1\n'; } > "$T/sk2"
gen "$T/sk2" -S; check "-S: unknown key skips network 4 only" "0 skipped 4 bcawl0" "$? $(grep '^skipped ' "$T/o/plan") $(awk '$1 == "bss" { print $3 }' "$T/o/plan")"
# only an invalid network: an empty plan, the radios stay (led lines), exit 0
printf 'network=2\nssid=novlan\nsecurity=psk2sae\npassphrase=password2\nbands=5gl\n' > "$T/sk3"
gen "$T/sk3" -S; check "-S: only a bad network: accepted, no BSS, skipped + led lines" "0 0 1 4" \
	"$? $(grep -c '^bss ' "$T/o/plan") $(grep -c '^skipped 2$' "$T/o/plan") $(grep -c '^led ' "$T/o/plan")"
# control: a list-wide error still refuses the list with -S
{ printf 'radio=5gl\nchannel=999\n'; cat "$T/sk1"; } > "$T/sk4"
gen "$T/sk4" -S; check "-S control: a radio error still refuses the list" "1 yes" "$? $(grep -qF 'radio 5gl: channel 999' "$T/err" && echo yes || echo no)"
{ net 1 good sae password1 5gl 20; net 1 dup sae password1 5gl 21; } > "$T/sk5"
gen "$T/sk5" -S; check "-S control: a network id twice still refuses the list" "1" "$?"
# an option of a radio, or a value of one, that this version does not know (written by a later system)
{ printf 'radio=5gl\nchannel=44\nwidth=80\nbe=1\nlater_option=12\npunct=later\nradio=2g\nchannel=6\n'; net 1 good sae password1 "2g 5gl" 20; } > "$T/sk7"
gen "$T/sk7"; check "no -S: an unknown option of a radio refuses the list, by name" "1 1 1 0" \
	"$? $(grep -c 'wifi-gen: radio 5gl: later_option=12 refused' "$T/err") $(grep -c 'wifi-gen: radio 5gl: punct=later refused' "$T/err") $(grep -c warning "$T/err")"
gen "$T/sk7" -S; check "-S: left out with a warning, both radios run, the other options of the block stand" "0 bcawl3 bcawl0 1 1 yes 0" \
	"$? $(awk '$1 == "bss" { printf "%s ", $3 }' "$T/o/plan")$(grep -c 'warning: radio 5gl: later_option= ignored' "$T/err") $(grep -c 'warning: radio 5gl: punct= ignored' "$T/err") $(hdr_has bcawl0 channel=44) $(cat "$T"/o/hdr-* | grep -c 'later\|^punct_bitmap\|^#punct')"
conf_ok "-S unknown radio option"
# ... but never "on" for a time or a switch that it cannot read, and never full power for a limit that it cannot read
for a in 'schedule=sunset@22:00' 'schedule_default=later' 'enabled=later'; do
	{ printf 'radio=5gl\n%s\nenabled=1\nradio=2g\nchannel=6\n' "$a"; net 1 good sae password1 "2g 5gl" 20; } > "$T/sk8"
	gen "$T/sk8" -S; check "-S: ${a%%=*}= in a form of later: that radio is off, and said; the other runs" "0 bcawl3 1" "$? $(awk '$1 == "bss" { printf "%s ", $3 }' "$T/o/plan")$(grep -c "warning: radio 5gl: off: .*this ${a%%=*}=\$" "$T/err")"
done
{ printf 'radio=5gl\ntxpower=low\n'; net 1 good sae password1 "2g 5gl" 20; } > "$T/sk8"
gen "$T/sk8" -S; check "-S: a power limit in a form of later: refused, never full power" "1 1" "$? $(grep -c 'radio 5gl: txpower=low refused' "$T/err")"
# a passphrase that stands in a radio's block never reaches the log
{ printf 'radio=5gl\nchannel=44\npassphrase=Inthewrongplace1\nxpw=Inthewrongplace2\n'; net 1 good sae password1 "2g 5gl" 20; } > "$T/sk8"
gen "$T/sk8" -S; a=$?; cp "$T/err" "$T/err1"; gen "$T/sk8"; check "a passphrase in a radio's block: said without its value" "0 1 0 1" "$a $? $(cat "$T/err1" | grep -c Inthewrong) $(grep -c 'radio 5gl: passphrase= refused' "$T/err")"
check "-Q -S: the schedules are still answered" "0" "$($SH "$G" -n "$T/sk7" -Q -S -T "1 12:00" > /dev/null 2>&1; echo $?)"
# -Q -S: the skipped network has no schedule state
{ printf 'network=2\nssid=novlan\nsecurity=psk2sae\npassphrase=password2\nbands=5gl\nschedule=daily@00:00-00:01\n'
  net 5 sch sae password5 5gl 50; printf 'schedule=daily@00:00-00:01\n'; } > "$T/sk6"
check "-Q -S: schedule state of the valid network only" "net 5 off" "$($SH "$G" -n "$T/sk6" -Q -S -T "1 12:00" 2> "$T/err" | tr '\n' ' ' | sed 's/ $//')"
}

for a in "busybox awk" mawk gawk; do
	# shellcheck disable=SC2086 # "busybox awk": command + applet
	set -- $a
	command -v "$1" > /dev/null 2>&1 || { echo "skip awk=$a (absent)"; continue; }
	[ "$1" = busybox ] && ! busybox awk 'BEGIN{}' 2>/dev/null && { echo "skip busybox (no awk applet)"; continue; }
	mkdir -p "$T/bin"
	printf '#!/bin/sh\nexec %s "$@"\n' "$a" > "$T/bin/awk"; chmod +x "$T/bin/awk"
	echo "== awk: $a"
	PATH="$T/bin:$PATH" suite
done
[ $n -gt 0 ] || { echo "FAIL: no awk ran"; fail=1; }
# 6 GHz discovery on a non-PSC channel: FILS discovery (the firmware sends no probe responses there)
printf 'radio=6g\nchannel=1\nwidth=20\nnetwork=961\nssid=d6s\nsecurity=sae\npassphrase=password1\nbands=6g\nvlan=20\nnetwork=962\nssid=d6o\nsecurity=owe\nbands=6g\nvlan=30\n' > "$T/d6"
rm -f "$T/slots"; gen "$T/d6"; check "6 GHz ch 1 (non-PSC): accepted" 0 $?
check "6 GHz ch 1: FILS discovery on both BSSes, no probe responses" "yes yes no no" \
	"$(has bcawl2 fils_discovery_max_interval=20) $(has bcawl2-1 fils_discovery_max_interval=20) $(has bcawl2 unsol_bcast_probe_resp_interval=20) $(has bcawl2-1 unsol_bcast_probe_resp_interval=20)"
conf_ok "6 GHz ch 1 FILS discovery"

# ---- [MLO] Wi-Fi 7 multi-link (mld_ap=1; open-wifi docs/MLO-PROD2-2026-11-24.md 19; orchestrator 2026-11-26) ----
# mlo_net ID SSID SEC BANDS [extra lines]: an MLO network block
mlo_net() { printf 'network=%s\nssid=%s\nsecurity=%s\npassphrase=password1\nbands=%s\nvlan=921\nmld_ap=1\n' "$1" "$2" "$3" "$4"; [ -n "${5:-}" ] && printf '%s\n' "$5"; return 0; }
mlo_radios() { printf 'country=FR\nradio=6g\nchannel=37\nwidth=160\nradio=5gh\nchannel=%s\nwidth=%s\n' "${1:-100}" "${2:-80}"; }
mlo_refuse() {	# name list [-S...]: refused (rc 1) with an error that names $3
	l=$1; shift; want=$1; shift
	rm -f "$T/slots"; gen "$l" -c -M 1 "$@"; r=$?
	check "MLO refuse: $want" "1 yes" "$r $(grep -qF -- "$want" "$T/err" && echo yes || echo no)"
}
line_of() { grep -n -x -- "$2" "$1" | head -1 | cut -d: -f1; }
{ mlo_radios; mlo_net 1 Home sae "2g 5gl 5gh 6g"; } > "$T/m1"
rm -f "$T/slots"; gen "$T/m1" -c -M 1; check "MLO: one network on every band, mld_ap=1: accepted" 0 $?
A6=$(bssid_of bcawl2); A5=$(bssid_of bcawl1)
L6=$(awk '$1 == "bss" && $2 == "bcawl2" && $3 == "mld0" { print $7 }' "$T/o/plan")
L5=$(awk '$1 == "bss" && $2 == "bcawl1" && $3 == "mld0" { print $7 }' "$T/o/plan")
check "MLO: the plan names the MLD (mld0, its address = the 6 GHz link BSSID, the link radios, the network)" "mld mld0 $L6 bcawl2 bcawl1 1" "$(grep '^mld ' "$T/o/plan")"
check "MLO: the MLD link is a later BSS (slot > 0) on 6g and 5gh, nowhere else" "1 1 2" \
	"$(awk '$1 == "bss" && $2 == "bcawl2" && $3 == "mld0" { print $4 }' "$T/o/plan") $(awk '$1 == "bss" && $2 == "bcawl1" && $3 == "mld0" { print $4 }' "$T/o/plan") $(awk '$1 == "bss" && $3 == "mld0"' "$T/o/plan" | wc -l | tr -d ' ')"
check "MLO (c): a hidden placeholder primary first on 6g and 5gh (slot 0), the MLD link after it" "bcawl2 0 100002 bcawl1 0 100003 yes yes" \
	"$(awk '$1 == "bss" && $3 == "bcawl2" { printf "%s %s %s ", $3, $4, $5 }' "$T/o/plan")$(awk '$1 == "bss" && $3 == "bcawl1" { printf "%s %s %s", $3, $4, $5 }' "$T/o/plan") $(has bcawl2 ignore_broadcast_ssid=1) $(has bcawl1 ignore_broadcast_ssid=1)"
check "MLO (c): the MLO network has no plain BSS on 6g/5gh (q469 r44 SS: a same-SSID plain BSS drew Wi-Fi 7 clients off the MLD)" "0" \
	"$(awk '$1 == "bss" && ($2 == "bcawl2" || $2 == "bcawl1") && $3 != "mld0" && $5 == 1' "$T/o/plan" | wc -l | tr -d ' ')"
check "MLO (c): the placeholders carry the MLO network's security and bridge, their own SSIDs" "yes yes yes yes" \
	"$(has bcawl2 wpa_key_mgmt=SAE) $(has bcawl2 bridge=brwifi1) $(has bcawl2 ssid=gt-be98-mlo-6g) $(has bcawl1 ssid=gt-be98-mlo-5gh)"
check "MLO link loss: both mld0 sections carry broadcast_deauth=0, the plain primaries do not" "yes yes no no" \
	"$(has bcawl2-mld0 broadcast_deauth=0) $(has bcawl1-mld0 broadcast_deauth=0) $(has bcawl2 broadcast_deauth=0) $(has bcawl1 broadcast_deauth=0)"
check "MLO: both links carry mld_ap=1 and the same mld_addr (the 6 GHz link BSSID)" "yes yes yes yes" \
	"$(has bcawl2-mld0 mld_ap=1) $(has bcawl1-mld0 mld_ap=1) $(has bcawl2-mld0 mld_addr=$L6) $(has bcawl1-mld0 mld_addr=$L6)"
check "MLO: the links are SAE, PMF required, H2E (sae_pwe=1) on both radios" "yes yes yes yes yes yes" \
	"$(has bcawl2-mld0 wpa_key_mgmt=SAE) $(has bcawl2-mld0 ieee80211w=2) $(has bcawl2-mld0 sae_pwe=1) $(has bcawl1-mld0 wpa_key_mgmt=SAE) $(has bcawl1-mld0 ieee80211w=2) $(has bcawl1-mld0 sae_pwe=1)"
check "MLO: the 5 GHz-high link has no rnr= (q467), its plain primary keeps rnr=1" "no yes" "$(has bcawl1-mld0 rnr=1) $(has bcawl1 rnr=1)"
check "MLO: the link BSSIDs differ from the primaries and from each other" "yes" \
	"$([ "$L6" != "$A6" ] && [ "$L5" != "$A5" ] && [ "$L6" != "$L5" ] && echo yes || echo no)"
c6=$T/o/hostapd-bcawl2.conf; c5=$T/o/hostapd-bcawl1.conf
check "MLO: in each radio config the plain primary is first, bss=mld0 after it" "yes yes" \
	"$([ "$(line_of "$c6" interface=bcawl2)" -lt "$(line_of "$c6" bss=mld0)" ] && echo yes || echo no) $([ "$(line_of "$c5" interface=bcawl1)" -lt "$(line_of "$c5" bss=mld0)" ] && echo yes || echo no)"
check "MLO: no_pri_sec_switch=1 on both link radios" "yes yes" "$(grep -qx no_pri_sec_switch=1 "$c6" && echo yes || echo no) $(grep -qx no_pri_sec_switch=1 "$c5" && echo yes || echo no)"
check "MLO: 5gh chanlist leaves out the weather-radar block 116-128" "chanlist=100-112 132-144 149-177" "$(grep '^chanlist=' "$c5")"
check "MLO: no net line for the MLD link (one network, net 1)" "net 1 brwifi1 921 0" "$(grep '^net ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "MLO: 2g and 5gl carry the network as plain BSSes only" "no no" "$(grep -q mld_ap "$T/o/hostapd-bcawl3.conf" && echo yes || echo no) $(grep -q mld_ap "$T/o/hostapd-bcawl0.conf" && echo yes || echo no)"
conf_ok "MLO configs"
gen "$T/m1" -c -M 1; check "MLO: a second run keeps both link BSSIDs (sticky)" "$L6 $L5" \
	"$(awk '$1 == "bss" && $2 == "bcawl2" && $3 == "mld0" { print $7 }' "$T/o/plan") $(awk '$1 == "bss" && $2 == "bcawl1" && $3 == "mld0" { print $7 }' "$T/o/plan")"
# MLO-MAP-NO-UPR (open-wifi, MLO-PROD2 21/24): no unsolicited probe responses nor FILS discovery on the 6 GHz radio while the AP MLD has
# its link there; the 2.4/5 GHz plain BSSes keep rnr=1 (the 6 GHz BSSes stay discoverable). Without an MLO network both builds keep them
# (a 6 GHz-only network has no RNR sibling; after a deleted MLO network the driver backstop MLO-MAP-NO-UPR r2 refuses them, q500).
# disc6: the 6 GHz discovery lines in the BSS files of radio bcawl2 this plan lists (no stale file of an earlier run counted)
disc6() { awk '$1 == "bss" && $2 == "bcawl2" { print ($3 == "mld0" ? "bcawl2-mld0" : $3) }' "$T/o/plan" | while read -r x; do cat "$T/o/sec-$x"; done | grep -c -E '^(unsol_bcast_probe_resp_interval|fils_discovery_max_interval)='; }
check "MLO build, MLO network, 6g 37: no unsol_bcast_probe_resp_interval / fils_discovery_max_interval on the 6 GHz radio" "0" "$(disc6)"
check "MLO build, MLO network, 6g 37: rnr=1 kept on the 2.4/5 GHz plain BSSes (bcawl0, bcawl1, bcawl3)" "yes yes yes" "$(has bcawl0 rnr=1) $(has bcawl1 rnr=1) $(has bcawl3 rnr=1)"
# a link radio that is not there (its netdev did not come at the start), off, or a monitor: no MLD, the
# network plain on the others, the other radio's config without a trace of it; both there again: the same MLD
rm -f "$T/slots"; gen "$T/m1" -c -M 1; plan_bss > "$T/mfull"
for gone in 6g 5gh; do
	gen "$T/m1" -c -M 1 -m "$(echo "$M" | tr ' ' '\n' | grep -v "^$gone=" | tr '\n' ' ')"; r=$?
	o=bcawl1; [ $gone = 6g ] || o=bcawl2
	check "MLO, radio $gone absent: accepted, no mld line, no MLD section, no empty address, said" "0 0 0 0 1" \
		"$r $(grep -c '^mld ' "$T/o/plan") $(cat "$T/o"/hostapd-*.conf "$T/o"/bss-*.conf | grep -c 'mld_ap\|mld_addr\|=mld0') $(grep -c '=$' "$T/o/hostapd-$o.conf") $(grep -c "no multi-link (mld_ap=1) now: radio $gone is not there" "$T/err")"
	check "MLO, radio $gone absent: the network is plain on the other link radio, no placeholder" "yes no" \
		"$(grep -q "^ssid=$(sed -n 's/^ssid=//p' "$T/m1" | head -n1)$\|^ssid2=" "$T/o/hostapd-$o.conf" && echo yes || echo no) $(cat "$T/o"/sec-* | grep -q 'gt-be98-mlo-' && echo yes || echo no)"
	conf_ok "MLO, radio $gone absent"
	gen "$T/m1" -c -M 1; check "MLO, radio $gone back: the MLD again, the same plan" "1 $(sort "$T/mfull" | cksum)" "$(grep -c '^mld ' "$T/o/plan") $(plan_bss | sort | cksum)"
done
# every setting of a network that mld_ap=1 does not refuse is on its links too (2026-12-30: kv, dtim_period, qos_map, mscs, scs,
# transition_disable and the airtime keys were dropped there without a word). Compared with its own plain BSS on 5 GHz-low
mlset='^(rrm_neighbor_report|rrm_beacon_report|bss_transition|dtim_period|qos_map_set|ext_capa|transition_disable|beacon_prot|airtime_[a-z_]*|max_num_sta|ap_isolate)='
{ printf 'country=DE\nradio=5gl\nairtime=2\nradio=5gh\nchannel=100\nwidth=80\nairtime=2\nradio=6g\nairtime=2\n'; mlo_net 7 Home sae "5gl 5gh 6g"
	printf 'kv=1\nsteer=1\ndtim_period=3\ntransition_disable=1\nqos_map=rfc8325\nmscs=1\nscs=1\nmax_clients=20\nisolate=1\nairtime_weight=3\nairtime_limit=1\nairtime_sta_weight=00:00:5e:00:53:01 5\n'; } > "$T/mset"
rm -f "$T/slots"; gen "$T/mset" -c -M 1; check "MLO settings: accepted" 0 $?
mlp=$(grep -lx 'ssid=Home' "$T"/o/sec-bcawl0* | head -1); grep -E "$mlset" "$mlp" > "$T/mlref"
check "MLO settings: the plain BSS has all of them (12 lines)" 12 "$(grep -c . "$T/mlref")"
for x in bcawl2-mld0 bcawl1-mld0; do check "MLO settings: the link $x has the same" "$(cat "$T/mlref")" "$(grep -E "$mlset" "$T/o/sec-$x")"; done
check "MLO settings: one kv line in the plan, the network's own" "kv 7 1" "$(grep '^kv ' "$T/o/plan")"
sed 's/^mld_ap=1$/mld_ap=0/' "$T/m1" > "$T/m1n"; rm -f "$T/slots"; gen "$T/m1n" -c -M 1
check "MLO build, NO MLO network, 6g 37: accepted, unsol_bcast_probe_resp_interval=20 on 6 GHz" "0 yes" "$? $(has bcawl2 unsol_bcast_probe_resp_interval=20)"
check "MLO build, NO MLO network, 6g 37: rnr=1 on the 2.4/5 GHz BSSes (bcawl0, bcawl1, bcawl3)" "yes yes yes" "$(has bcawl0 rnr=1) $(has bcawl1 rnr=1) $(has bcawl3 rnr=1)"
rm -f "$T/slots"; gen "$T/m1n" -c -M 0
check "single-radio build (-M 0), 6g 37: unsol_bcast_probe_resp_interval=20 on 6 GHz (no regression)" "0 yes" "$? $(has bcawl2 unsol_bcast_probe_resp_interval=20)"
{ printf 'country=FR\nradio=6g\nchannel=1\nwidth=20\nradio=5gh\nchannel=100\nwidth=80\n'; mlo_net 1 Home sae "2g 5gl 5gh 6g"; } > "$T/m1f"; rm -f "$T/slots"; gen "$T/m1f" -c -M 1
check "MLO build, MLO network, 6g 1 (not PSC): accepted, no 6 GHz discovery line" "0 0" "$? $(disc6)"
sed 's/^mld_ap=1$/mld_ap=0/' "$T/m1f" > "$T/m1fn"; rm -f "$T/slots"; gen "$T/m1fn" -c -M 1
check "MLO build, NO MLO network, 6g 1: accepted, fils_discovery_max_interval=20 on 6 GHz" "0 yes" "$? $(has bcawl2 fils_discovery_max_interval=20)"
rm -f "$T/slots"; gen "$T/m1fn" -c -M 0
check "single-radio build (-M 0), 6g 1: fils_discovery_max_interval=20 on 6 GHz (no regression)" "0 yes" "$? $(has bcawl2 fils_discovery_max_interval=20)"
# the refusals (each names the setting)
{ mlo_radios; mlo_net 1 Home sae "2g 5gl 5gh 6g"; } > "$T/m2"; rm -f "$T/slots"; gen "$T/m2" -c
check "MLO refuse: the single-radio build (no -M, no shared wiphy)" "1 yes" "$? $(grep -qF 'needs the MLO build' "$T/err" && echo yes || echo no)"
# [MLO-SEC] WPA2-only, open and Enterprise are refused; sae, sae-ext, sae-ext-only, psk2sae and owe are not (below)
{ mlo_radios; mlo_net 1 Home psk2 "2g 5gl 5gh 6g"; } > "$T/m3"; mlo_refuse "$T/m3" "needs security=sae, sae-ext, sae-ext-only, psk2sae, owe or wpa3-eap-192"
{ mlo_radios; printf 'network=1\nssid=Home\nsecurity=open\nbands=2g 5gl 5gh\nvlan=921\nmld_ap=1\n'; } > "$T/m3o"; mlo_refuse "$T/m3o" "needs security=sae, sae-ext"
{ mlo_radios; mlo_net 1 Home sae "2g 5gl 6g"; } > "$T/m4"; mlo_refuse "$T/m4" "needs bands 6g and 5gh"
{ printf 'country=FR\nradio=6g\nchannel=37\nwidth=160\nradio=5gh\nchannel=auto\nwidth=80\n'; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m5"; mlo_refuse "$T/m5" "radio 5gh channel=auto"
{ printf 'country=US\nradio=6g\nchannel=37\nwidth=160\nradio=5gh\nchannel=100\nwidth=80\nzwdfs=1\n'; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m6"; mlo_refuse "$T/m6" "radio 5gh zwdfs=1"
# the firmware MLO group = 6g + 5gh (open-wifi MLO-TWO-MEMBERS, MLO-PROD2 23): 2.4 GHz is a plain radio
{ mlo_radios; printf 'radio=2g\nenabled=0\n'; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m7"; rm -f "$T/slots"; gen "$T/m7" -c -M 1
check "MLO, radio 2g enabled=0: accepted (2.4 GHz is no MLO group member), the MLD kept, no BSS on 2g" "0 1 0" \
	"$? $(grep -c '^mld mld0 ' "$T/o/plan") $(awk '$1 == "bss" && $2 == "bcawl3"' "$T/o/plan" | wc -l | tr -d ' ')"
{ printf 'country=FR\nradio=6g\nchannel=37\nwidth=160\n%s\nradio=5gh\nchannel=100\nwidth=80\n' 'enabled=0'; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m7b"; mlo_refuse "$T/m7b" "needs radio 6g enabled"
{ mlo_radios; printf 'enabled=0\n'; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m7c"; mlo_refuse "$T/m7c" "needs radio 5gh enabled"
{ mlo_radios; printf 'radio=2g\nschedule=daily@22:00-06:00\n'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m7d"; rm -f "$T/slots"; gen "$T/m7d" -c -M 1
check "MLO, a schedule on radio 2g: accepted (not a member), the MLD kept" "0 1" "$? $(grep -c '^mld mld0 ' "$T/o/plan")"
{ printf 'country=FR\nradio=6g\nchannel=37\nwidth=160\n%s\nradio=5gh\nchannel=100\nwidth=80\n' 'schedule=daily@22:00-06:00'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m7e"; mlo_refuse "$T/m7e" "refused with a schedule on radio 6g"
{ mlo_radios; printf 'schedule=daily@22:00-06:00\n'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m7f"; mlo_refuse "$T/m7f" "refused with a schedule on radio 5gh"
{ mlo_radios; printf 'station=2g\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m7g"; rm -f "$T/slots"; gen "$T/m7g" -c -M 1
check "MLO, the station (Wi-Fi uplink) on radio 2g: accepted (not a member), the MLD kept" "0 1" "$? $(grep -c '^mld mld0 ' "$T/o/plan")"
{ mlo_radios; printf 'station=5gh\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m7h"; mlo_refuse "$T/m7h" "station (Wi-Fi uplink) on radio 5gh"
{ mlo_radios; printf 'station=6g\nssid=up\nsecurity=sae\npassphrase=saepassword1\n'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m7i"; mlo_refuse "$T/m7i" "station (Wi-Fi uplink) on radio 6g"
# MLO-MEMBER-CORE-UP (header): a member radio may carry no network; 2.4 GHz, a plain radio, neither
{ mlo_radios; mlo_net 1 Home sae "5gh 6g"; } > "$T/m8"; rm -f "$T/slots"; gen "$T/m8" -c -M 1
check "MLO, no network on 2.4 GHz: accepted (a plain radio), no BSS on 2g" "0 0" \
	"$? $(awk '$1 == "bss" && $2 == "bcawl3"' "$T/o/plan" | wc -l | tr -d ' ')"
# an MLO network on 5gh + 6g only (no plain BSS): still its net line (its bridge; the service lists bridges from it)
check "MLO, bands 5gh 6g only: the network's net line (its bridge)" "net 1 brwifi1 921 0" "$(grep '^net ' "$T/o/plan")"
# ---- several AP MLDs (header mld_ap=: up to MLDMAX = 3, the firmware's MLD address table; mld<k> = the k-th
# MLO network in ascending network id order, link ids 100001 100004 100005; one placeholder per RADIO) ----
mlo_netv() { printf 'network=%s\nssid=%s\nsecurity=%s\npassphrase=password%s\nbands=%s\nvlan=%s\nmld_ap=1\n' "$1" "$2" "$3" "$1" "$4" "$5"; [ -n "${6:-}" ] && printf '%s\n' "$6"; return 0; }
check "-F: feature mld_max 3 (MLDMAX)" "feature mld_max 3" "$($SH "$G" -M 1 -F | grep '^feature mld_max')"
check "MLDMAX: one constant" "1" "$(grep -c '^MLDMAX=' "$G")"
# two MLDs, listed 2 then 1: mld0 = network 1 (id order), mld1 = network 2
{ mlo_radios; mlo_netv 2 Two sae "5gh 6g" 922; mlo_netv 1 Home sae "2g 5gh 6g" 921; } > "$T/mm2"; rm -f "$T/slots"; gen "$T/mm2" -c -M 1
check "2 MLDs: accepted" 0 $?
check "2 MLDs: golden mld lines (id order, each address = its 6 GHz link BSSID, the per-index 6 GHz rule)" \
	"mld mld0 00:00:5e:00:53:ad bcawl2 bcawl1 1|mld mld1 00:00:5e:00:53:ae bcawl2 bcawl1 2" "$(grep '^mld ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "2 MLDs: golden link-radio BSSes (one placeholder per radio, links slots 1 2, ids 100001 100004)" \
	"bcawl1 0 100003 0 00:00:5e:00:53:a8 brwifi1|mld0 1 100001 1 7a:00:5e:00:53:a9 brwifi1|mld1 2 100004 2 7a:00:5e:00:53:aa brwifi2|bcawl2 0 100002 0 00:00:5e:00:53:ac brwifi1|mld0 1 100001 1 00:00:5e:00:53:ad brwifi1|mld1 2 100004 2 00:00:5e:00:53:ae brwifi2" \
	"$(awk '$1 == "bss" && ($2 == "bcawl1" || $2 == "bcawl2") { print $3, $4, $5, $6, $7, $8 }' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "2 MLDs: each link its own mld_addr, SSID and bridge, SAE H2E" \
	"bridge=brwifi1 mld_addr=00:00:5e:00:53:ad mld_ap=1 sae_pwe=1 ssid=Home|bridge=brwifi2 mld_addr=00:00:5e:00:53:ae mld_ap=1 sae_pwe=1 ssid=Two|bridge=brwifi1 mld_addr=00:00:5e:00:53:ad mld_ap=1 sae_pwe=1 ssid=Home|bridge=brwifi2 mld_addr=00:00:5e:00:53:ae mld_ap=1 sae_pwe=1 ssid=Two" \
	"$(for x in bcawl2-mld0 bcawl2-mld1 bcawl1-mld0 bcawl1-mld1; do grep -E '^(mld_ap|mld_addr|ssid|bridge|sae_pwe)=' "$T/o/sec-$x" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; printf '|'; done | sed 's/|$//')"
check "2 MLDs: radio configs: the placeholder first, then bss=mld0, bss=mld1 (MAP config and AAP config)" \
	"interface=bcawl2 bss=mld0 bss=mld1|interface=bcawl1 bss=mld0 bss=mld1" \
	"$(grep -E '^(interface|bss)=' "$T/o/hostapd-bcawl2.conf" | tr '\n' ' ' | sed 's/ $//')|$(grep -E '^(interface|bss)=' "$T/o/hostapd-bcawl1.conf" | tr '\n' ' ' | sed 's/ $//')"
check "2 MLDs: no plain BSS of an MLO network on 6g/5gh; both net lines (network 2: 5gh 6g only)" "0|net 2 brwifi2 922 0|net 1 brwifi1 921 0" \
	"$(awk '$1 == "bss" && ($2 == "bcawl2" || $2 == "bcawl1") && ($5 == 1 || $5 == 2)' "$T/o/plan" | wc -l | tr -d ' ')|$(grep '^net ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
conf_ok "2 MLDs"
P1=$(plan_bss); gen "$T/mm2" -c -M 1
check "2 MLDs: a second run keeps every slot and BSSID (sticky)" "$P1" "$(plan_bss)"
# three MLDs, listed 7 3 1: golden plan of the link radios and the mld lines
{ mlo_radios; mlo_netv 7 Seven sae "5gh 6g" 927; mlo_netv 3 Three sae "5gh 6g 2g" 923; mlo_netv 1 Home sae "2g 5gl 5gh 6g" 921; } > "$T/mm3"; rm -f "$T/slots"; gen "$T/mm3" -c -M 1
check "3 MLDs: accepted" 0 $?
check "3 MLDs: golden mld lines (mld0 = network 1, mld1 = 3, mld2 = 7)" \
	"mld mld0 00:00:5e:00:53:ad bcawl2 bcawl1 1|mld mld1 00:00:5e:00:53:ae bcawl2 bcawl1 3|mld mld2 00:00:5e:00:53:af bcawl2 bcawl1 7" "$(grep '^mld ' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "3 MLDs: golden 6 GHz BSSes (anchor + index: ad ae af)" \
	"bcawl2 0 100002 0 00:00:5e:00:53:ac brwifi1|mld0 1 100001 1 00:00:5e:00:53:ad brwifi1|mld1 2 100004 2 00:00:5e:00:53:ae brwifi3|mld2 3 100005 3 00:00:5e:00:53:af brwifi7" \
	"$(awk '$1 == "bss" && $2 == "bcawl2" { print $3, $4, $5, $6, $7, $8 }' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "3 MLDs: golden 5 GHz-high BSSes" \
	"bcawl1 0 100003 0 00:00:5e:00:53:a8 brwifi1|mld0 1 100001 1 7a:00:5e:00:53:a9 brwifi1|mld1 2 100004 2 7a:00:5e:00:53:aa brwifi3|mld2 3 100005 3 7a:00:5e:00:53:ab brwifi7" \
	"$(awk '$1 == "bss" && $2 == "bcawl1" { print $3, $4, $5, $6, $7, $8 }' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
check "3 MLDs: the mld2 link sections (mld_addr = its 6 GHz link BSSID)" "yes yes yes yes" \
	"$(has bcawl2-mld2 mld_addr=00:00:5e:00:53:af) $(has bcawl1-mld2 mld_addr=00:00:5e:00:53:af) $(has bcawl2-mld2 ssid=Seven) $(has bcawl1-mld2 bridge=brwifi7)"
check "3 MLDs: the plain BSSes (2g: networks 3 and 1, list order; 5gl: network 1)" "bcawl3 0 3|bcawl3-1 1 1|bcawl0 0 1" \
	"$(awk '$1 == "bss" && ($2 == "bcawl3" || $2 == "bcawl0") { print $3, $4, $5 }' "$T/o/plan" | tr '\n' '|' | sed 's/|$//')"
conf_ok "3 MLDs"
# beyond MLDMAX: refused, the error names the limit and the networks that are the MLDs; -S does not skip it
{ mlo_radios; mlo_netv 9 Nine sae "5gh 6g" 929; mlo_netv 7 Seven sae "5gh 6g" 927; mlo_netv 3 Three sae "5gh 6g" 923; mlo_netv 1 Home sae "5gh 6g" 921; } > "$T/mm4"
mlo_refuse "$T/mm4" "network 9: mld_ap=1: at most 3 MLO networks per list (multi-link devices mld0..mld2: the MLD address table of the firmware holds 3), networks 1, 3, 7 already are"
rm -f "$T/slots"; gen "$T/mm4" -c -M 1 -S
check "4 MLO networks with -S: still refused (a list error), only network 9 named" "1 1 0" \
	"$? $(grep -c 'at most 3 MLO networks' "$T/err") $(grep -c 'network [137]: mld_ap=1: at most' "$T/err")"
# the per-radio BSS limit counts each MLD link (one BSS on 6g and one on 5gh each)
{ mlo_radios; mlo_netv 1 Home sae "5gh 6g" 921; mlo_netv 2 Two sae "5gh 6g" 922; mlo_netv 3 Three sae "5gh 6g" 923; net 4 Plain sae password4 "6g" 924; net 5 Plain2 sae password5 "6g" 925; } > "$T/mm5"
mlo_refuse "$T/mm5" "radio 6g: 5 networks, at most 4 per radio"
rm -f "$T/slots"; gen "$T/mm5" -c -M 1 -C 8
check "3 MLDs + 2 plain 6 GHz networks, -C 8: accepted, 5 BSSes on 6g (no placeholder), 4 on 5gh (one placeholder)" "0 5 0 4 1" \
	"$? $(awk '$1 == "bss" && $2 == "bcawl2"' "$T/o/plan" | wc -l | tr -d ' ') $(grep -c ' 100002 ' "$T/o/plan") $(awk '$1 == "bss" && $2 == "bcawl1"' "$T/o/plan" | wc -l | tr -d ' ') $(grep -c ' 100003 ' "$T/o/plan")"
# the per-network rules hold for EACH MLO network (the second one named). [dev-int 12-08] psk2
# (WPA2 only): MLO-SEC accepts psk2sae on an MLD; wds=1 is accepted (mlo-4addr), checked below
{ mlo_radios; mlo_netv 1 Home sae "5gh 6g" 921; mlo_netv 2 Two psk2 "5gh 6g" 922; } > "$T/mm6"; mlo_refuse "$T/mm6" "network 2: mld_ap=1 needs security=sae"
{ mlo_radios; mlo_netv 1 Home sae "5gh 6g" 921; mlo_netv 2 Two sae "5gh 6g" 922 "hidden=1"; } > "$T/mm7"; mlo_refuse "$T/mm7" "network 2: mld_ap=1 refused with hidden=1"
{ mlo_radios; mlo_netv 1 Home sae "5gh 6g" 921; mlo_netv 2 Two sae "5gh 6g" 922 "wds=1"; } > "$T/mm8"
rm -f "$T/slots"; gen "$T/mm8" -c -M 1
check "[dev-int] 2 MLDs, wds=1 on the second: accepted, 4-address on mld1 only (mlo-4addr x multi-MLD)" "0 1 0" \
	"$? $(grep -c '^wds_sta=1$' "$T/o/sec-bcawl2-mld1") $(grep -c '^wds_sta=1$' "$T/o/sec-bcawl2-mld0")"
# [dev-int 12-08] MLO-SEC x multi-MLD: each MLD its own network's security
{ mlo_radios; mlo_netv 1 Home sae "5gh 6g" 921; mlo_netv 2 Two psk2sae "5gh 6g" 922; } > "$T/mm6s"
rm -f "$T/slots"; gen "$T/mm6s" -c -M 1
check "[dev-int] 2 MLDs, sae + psk2sae: each link its own network's AKMs" "0 SAE yes" \
	"$? $(sed -n 's/^wpa_key_mgmt=//p' "$T/o/sec-bcawl2-mld0") $(grep -q '^wpa_key_mgmt=.*WPA-PSK' "$T/o/sec-bcawl1-mld1" && echo yes || echo no)"
{ mlo_radios; mlo_netv 1 Home sae "5gh 6g" 921; mlo_netv 2 Two sae "5gh 6g" 922 "schedule=daily@08:00-20:00"; } > "$T/mm9"; mlo_refuse "$T/mm9" "network 2: mld_ap=1 refused with a schedule"
rm -f "$T/slots"; gen "$T/mm6" -c -M 1 -S
check "2 MLO networks, the second refused, -S: it is skipped, one MLD (mld0 = network 1)" "0 1 mld0 1" \
	"$? $(grep -c '^skipped 2$' "$T/o/plan") $(awk '$1 == "mld" { print $2, $6 }' "$T/o/plan")"
# -Z with several MLD addresses: each MLD keeps its own; a plain BSS takes none of them
rm -f "$T/slots"; gen "$T/mm2" -c -M 1
Z0=$(awk '$1 == "mld" && $2 == "mld0" { print $3 }' "$T/o/plan"); Z1=$(awk '$1 == "mld" && $2 == "mld1" { print $3 }' "$T/o/plan")
gen "$T/mm2" -c -M 1 -Z "$Z0 $Z1"; cp "$T/slots" "$T/slots.mm2"
check "-Z, 2 MLDs, their own addresses: kept, no warning" "0 $Z0 $Z1 0" "$? $(awk '$1 == "mld" { print $3 }' "$T/o/plan" | tr '\n' ' ')$(grep -c 'MLO-STALE-MLD-DELETE-TRAP' "$T/err")"
{ mlo_radios; mlo_netv 1 Home sae "5gh 6g" 921; net 5 Five sae password5 "6g" 925; net 6 Six sae password6 "6g" 926; } > "$T/mm10"; gen "$T/mm10" -c -M 1 -Z "$Z0 $Z1"
check "-Z, mld1 deleted: mld0 keeps its address, no plain BSS takes the old mld1 address" "0 $Z0 no" \
	"$? $(awk '$1 == "mld" { print $3 }' "$T/o/plan") $(awk -v a="$Z1" '$1 == "bss" && $7 == a' "$T/o/plan" | grep -q . && echo yes || echo no)"
cp "$T/slots.mm2" "$T/slots"; gen "$T/mm10" -c -M 1
check "-Z control: without -Z a plain 6 GHz BSS takes the old mld1 address" "yes" "$(awk -v a="$Z1" '$1 == "bss" && $7 == a' "$T/o/plan" | grep -q . && echo yes || echo no)"
{ mlo_radios 120 20; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m10"; mlo_refuse "$T/m10" "weather-radar"
{ mlo_radios 100 160; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m11"; mlo_refuse "$T/m11" "weather-radar"
{ mlo_radios 132 40; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m12"; rm -f "$T/slots"; gen "$T/m12" -c -M 1
check "MLO: 5gh 132/40 (outside the weather block) accepted" 0 $?
{ mlo_radios 132 80; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/m12b"; mlo_refuse "$T/m12b" "channel 132 at 80 MHz needs channels 132 136 140 144, and 144 is not allowed"
# [mlo-4addr] wds=1 on the MLO network: accepted; each link's bss=mld0 section carries the 4-address keys
{ mlo_radios; mlo_net 1 Home sae "2g 5gh 6g" "wds=1"; } > "$T/m13"; rm -f "$T/slots"; gen "$T/m13" -c -M 1
check "MLO + wds=1: accepted, the MLD kept" "0 1" "$? $(grep -c '^mld mld0 ' "$T/o/plan")"
for d in bcawl2 bcawl1; do
	check "MLO + wds=1: $d's mld0 section has multi_ap=3 wds_sta=1 wds_bridge=<the network bridge>" "1 1 1" \
		"$(grep -c '^multi_ap=3$' "$T/o/sec-$d-mld0") $(grep -c '^wds_sta=1$' "$T/o/sec-$d-mld0") $(grep -c '^wds_bridge=brwifi' "$T/o/sec-$d-mld0")"
done
{ mlo_radios; mlo_net 1 Home sae "2g 5gh 6g" "hidden=1"; } > "$T/m14"; mlo_refuse "$T/m14" "refused with hidden=1"
{ mlo_radios; mlo_net 1 Home sae "2g 5gh 6g" "schedule=daily@08:00-20:00"; } > "$T/m15"; mlo_refuse "$T/m15" "refused with a schedule"
{ mlo_radios; printf 'radio=2g\nmonitor=1\n'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m16"; rm -f "$T/slots"; gen "$T/m16" -c -M 1
check "MLO, monitor=1 on 2g: accepted (2.4 GHz is no MLO group member), the MLD kept" "0 1" "$? $(grep -c '^mld mld0 ' "$T/o/plan")"
{ mlo_radios; printf 'monitor=1\n'; mlo_net 1 Home sae "5gh 6g"; } > "$T/m16b"; mlo_refuse "$T/m16b" "radio 5gh: monitor=1 refused on the MLO build"
# the MLO build without an MLO network (header): every radio free, but a member never a monitor
{ printf 'country=FR\nradio=2g\nenabled=0\n'; net 1 a sae password1 "5gl 5gh 6g" 1; } > "$T/k1"; rm -f "$T/slots"; gen "$T/k1" -c -M 1
check "MLO build, no MLO network: 2g enabled=0 accepted, no BSS on 2g" "0 0" "$? $(awk '$1 == "bss" && $2 == "bcawl3"' "$T/o/plan" | wc -l | tr -d ' ')"
{ printf 'country=FR\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/k2"; rm -f "$T/slots"; gen "$T/k2" -c -M 1
check "MLO build, no MLO network: 6g and 5gh without a network accepted, no BSS there" "0 0" "$? $(awk '$1 == "bss" && ($2 == "bcawl2" || $2 == "bcawl1")' "$T/o/plan" | wc -l | tr -d ' ')"
{ printf 'country=FR\nradio=6g\nmonitor=1\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/k3"; mlo_refuse "$T/k3" "radio 6g: monitor=1 refused on the MLO build"
{ printf 'country=FR\nradio=5gl\nmonitor=1\n'; net 1 a sae password1 "2g 5gh" 1; } > "$T/k4"; rm -f "$T/slots"; gen "$T/k4" -c -M 1
check "MLO build: monitor=1 on 5gl (not a member) accepted" 0 $?
{ printf 'country=FR\nradio=2g\nmonitor=1\n'; net 1 a sae password1 "5gl 5gh" 1; } > "$T/k4b"; rm -f "$T/slots"; gen "$T/k4b" -c -M 1
check "MLO build: monitor=1 on 2g (not a member, MLO-TWO-MEMBERS) accepted" 0 $?
{ printf 'country=FR\nradio=6g\nmonitor=1\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/k5"; rm -f "$T/slots"; gen "$T/k5" -c -M 0
check "single-radio build (-M 0): monitor=1 on 6g accepted" 0 $?
# -S (the service): a refused MLO network is skipped, every other network and radio still rendered
{ mlo_radios; mlo_net 1 Home psk2 "2g 5gh 6g"; printf 'network=2\nssid=Guest\nsecurity=sae\npassphrase=password2\nbands=2g 5gh 6g\nvlan=922\n'; } > "$T/m17"
rm -f "$T/slots"; gen "$T/m17" -c -M 1 -S
check "MLO -S: the refused MLO network skipped, the others rendered, no MLD" "0 yes 1 0" \
	"$? $(grep -q 'network 1 skipped' "$T/err" && echo yes || echo no) $(grep -c '^skipped 1$' "$T/o/plan") $(grep -c 'mld' "$T/o/plan")"
# [MLO-SEC] the security modes of an MLO network: every MLD link (and placeholder) carries the network's
{ mlo_radios; mlo_net 1 Home sae-ext "2g 5gl 5gh 6g"; } > "$T/ms1"; rm -f "$T/slots"; gen "$T/ms1" -c -M 1
check "MLO-SEC sae-ext: accepted, an MLD" "0 1" "$? $(grep -c '^mld mld0 ' "$T/o/plan")"
check "MLO-SEC sae-ext: both links SAE + SAE-EXT-KEY, CCMP + GCMP-256, PMF required, H2E, groups 19 20" "yes yes yes yes yes yes yes yes yes yes" \
	"$(has bcawl2-mld0 'wpa_key_mgmt=SAE SAE-EXT-KEY') $(has bcawl1-mld0 'wpa_key_mgmt=SAE SAE-EXT-KEY') $(has bcawl2-mld0 'rsn_pairwise=CCMP GCMP-256') $(has bcawl1-mld0 'rsn_pairwise=CCMP GCMP-256') $(has bcawl2-mld0 ieee80211w=2) $(has bcawl1-mld0 ieee80211w=2) $(has bcawl2-mld0 sae_pwe=1) $(has bcawl1-mld0 sae_pwe=1) $(has bcawl2-mld0 'sae_groups=19 20') $(has bcawl1-mld0 'sae_groups=19 20')"
check "MLO-SEC sae-ext: the plain 2.4/5 GHz-low BSSes carry the same mode" "yes yes" "$(has bcawl3 'wpa_key_mgmt=SAE SAE-EXT-KEY') $(has bcawl0 'wpa_key_mgmt=SAE SAE-EXT-KEY')"
conf_ok "MLO-SEC sae-ext configs"
{ mlo_radios; mlo_net 1 Home sae-ext-only "5gh 6g"; } > "$T/ms2"; rm -f "$T/slots"; gen "$T/ms2" -c -M 1
check "MLO-SEC sae-ext-only: accepted; links SAE-EXT-KEY alone, GCMP-256, BIP-GMAC-256" "0 yes yes yes yes yes yes" \
	"$? $(has bcawl2-mld0 wpa_key_mgmt=SAE-EXT-KEY) $(has bcawl1-mld0 wpa_key_mgmt=SAE-EXT-KEY) $(has bcawl2-mld0 rsn_pairwise=GCMP-256) $(has bcawl1-mld0 rsn_pairwise=GCMP-256) $(has bcawl2-mld0 group_mgmt_cipher=BIP-GMAC-256) $(has bcawl1-mld0 group_mgmt_cipher=BIP-GMAC-256)"
conf_ok "MLO-SEC sae-ext-only configs"
{ mlo_radios; mlo_net 1 Home psk2sae "2g 5gh 6g"; } > "$T/ms3"; rm -f "$T/slots"; gen "$T/ms3" -c -M 1
check "MLO-SEC psk2sae: accepted, an MLD" "0 1" "$? $(grep -c '^mld mld0 ' "$T/o/plan")"
check "MLO-SEC psk2sae: the 6 GHz link SAE, PMF required; the 5 GHz-high link WPA-PSK SAE, PMF optional, H2E" "yes yes yes yes yes" \
	"$(has bcawl2-mld0 wpa_key_mgmt=SAE) $(has bcawl2-mld0 ieee80211w=2) $(has bcawl1-mld0 'wpa_key_mgmt=WPA-PSK SAE') $(has bcawl1-mld0 ieee80211w=1) $(has bcawl1-mld0 sae_pwe=1)"
check "MLO-SEC psk2sae: sae_require_mfp=1 on both links and on the plain 2.4 GHz BSS" "1 1 1" "$(mfpl bcawl2-mld0 bcawl1-mld0 bcawl3)"
check "MLO-SEC psk2sae: the plain 2.4 GHz BSS keeps sae_pwe=2" "yes" "$(has bcawl3 sae_pwe=2)"
conf_ok "MLO-SEC psk2sae configs"
{ mlo_radios; printf 'network=1\nssid=Home\nsecurity=owe\nbands=2g 5gh 6g\nvlan=921\nmld_ap=1\n'; } > "$T/ms4"; rm -f "$T/slots"; gen "$T/ms4" -c -M 1
check "MLO-SEC owe: accepted, an MLD; links OWE, PMF required, no PMKSA caching, no passphrase" "0 1 yes yes yes yes yes yes 0" \
	"$? $(grep -c '^mld mld0 ' "$T/o/plan") $(has bcawl2-mld0 wpa_key_mgmt=OWE) $(has bcawl1-mld0 wpa_key_mgmt=OWE) $(has bcawl2-mld0 ieee80211w=2) $(has bcawl1-mld0 ieee80211w=2) $(has bcawl2-mld0 disable_pmksa_caching=1) $(has bcawl1-mld0 disable_pmksa_caching=1) $(cat "$T/o/sec-bcawl2-mld0" "$T/o/sec-bcawl1-mld0" | grep -c -E '^wpa_(passphrase|psk)=')"
check "MLO-SEC owe: the hidden placeholders are OWE" "yes yes" "$(has bcawl2 wpa_key_mgmt=OWE) $(has bcawl1 wpa_key_mgmt=OWE)"
conf_ok "MLO-SEC owe configs"
{ mlo_radios; printf 'network=1\nssid=Home\nsecurity=sae-ext\npassphrase=short\nbands=5gh 6g\nvlan=921\nmld_ap=1\n'; } > "$T/ms5"; mlo_refuse "$T/ms5" "passphrase must be 8-63"
# [MLO-SEC Enterprise] wpa3-eap-192 (AKM 12, inside the firmware AP MLD gate) is an MLD; wpa3-eap
# (802.1X-SHA256, bit 12, outside it) and the WPA2 Enterprise modes are refused
mlo_eap() { printf 'network=%s\nssid=Corp\nsecurity=%s\nbands=%s\nvlan=921\nmld_ap=1\nradius_server=192.0.2.10\nradius_secret=rad-secret-ml\n' "$1" "$2" "$3"; }
{ mlo_radios; mlo_eap 1 wpa3-eap-192 "2g 5gh 6g"; } > "$T/ms6"; rm -f "$T/slots"; gen "$T/ms6" -c -M 1
check "MLO-SEC wpa3-eap-192: accepted, an MLD; both links Suite-B-192, GCMP-256, BIP-GMAC-256, PMF required, the RADIUS server" "0 1 yes yes yes yes yes yes yes yes yes yes" \
	"$? $(grep -c '^mld mld0 ' "$T/o/plan") $(has bcawl2-mld0 wpa_key_mgmt=WPA-EAP-SUITE-B-192) $(has bcawl1-mld0 wpa_key_mgmt=WPA-EAP-SUITE-B-192) $(has bcawl2-mld0 rsn_pairwise=GCMP-256) $(has bcawl1-mld0 rsn_pairwise=GCMP-256) $(has bcawl2-mld0 group_mgmt_cipher=BIP-GMAC-256) $(has bcawl1-mld0 ieee80211w=2) $(has bcawl2-mld0 ieee8021x=1) $(has bcawl1-mld0 auth_server_addr=192.0.2.10) $(has bcawl2-mld0 auth_server_shared_secret=rad-secret-ml) $(has bcawl3 wpa_key_mgmt=WPA-EAP-SUITE-B-192)"
check "MLO-SEC wpa3-eap-192: the hidden placeholders carry the same mode and RADIUS server" "yes yes yes yes" \
	"$(has bcawl2 wpa_key_mgmt=WPA-EAP-SUITE-B-192) $(has bcawl1 wpa_key_mgmt=WPA-EAP-SUITE-B-192) $(has bcawl2 auth_server_addr=192.0.2.10) $(has bcawl1 auth_server_shared_secret=rad-secret-ml)"
check "MLO-SEC wpa3-eap-192: RADIUS secrets only in 0600 files" "" \
	"$(for f in "$T"/o/*; do grep -q rad-secret-ml "$f" && [ "$(stat -c %a "$f")" != 600 ] && echo "${f##*/}"; done)"
conf_ok "MLO-SEC wpa3-eap-192 configs"
{ mlo_radios; mlo_eap 1 wpa3-eap "5gh 6g"; } > "$T/ms7"; mlo_refuse "$T/ms7" "security=wpa3-eap is not"
{ mlo_radios; mlo_eap 1 wpa2-wpa3-eap "5gh 6g"; } > "$T/ms8"; mlo_refuse "$T/ms8" "security=wpa2-wpa3-eap is not"
check "MLO-SEC -F: the MLO security list" "mlo_security sae sae-ext sae-ext-only psk2sae owe wpa3-eap-192" "$($SH "$G" -F | grep '^mlo_security ')"
# -F: the feature follows the driver build
check "MLO -F: feature mlo 0 without the MLO build, 1 with -M 1" "feature mlo 0|feature mlo 1" \
	"$($SH "$G" -F | grep '^feature mlo ')|$($SH "$G" -M 1 -F | grep '^feature mlo ')"
check "MLO -F: feature mlo_2g 0 without the MLO build, 1 with -M 1 (MLO-3LINK-2G4)" "feature mlo_2g 0|feature mlo_2g 1" \
	"$($SH "$G" -F | grep '^feature mlo_2g')|$($SH "$G" -M 1 -F | grep '^feature mlo_2g')"
# another network of the list on the link radios: it is their primary, no placeholder
{ mlo_radios; printf 'network=2\nssid=Guest\nsecurity=sae\npassphrase=password2\nbands=2g 5gh 6g\nvlan=922\n'; mlo_net 1 Home sae "2g 5gl 5gh 6g"; } > "$T/m18"
rm -f "$T/slots"; gen "$T/m18" -c -M 1
check "MLO (c): another network on 6g/5gh is their primary (slot 0), no placeholder" "0 bcawl2 0 2 bcawl1 0 2 0" \
	"$? $(awk '$1 == "bss" && $3 == "bcawl2" { printf "%s %s %s", $3, $4, $5 }' "$T/o/plan") $(awk '$1 == "bss" && $3 == "bcawl1" { printf "%s %s %s", $3, $4, $5 }' "$T/o/plan") $(grep -c ' 10000[23] ' "$T/o/plan")"
conf_ok "MLO (c) with another primary"
# the (b) alternative (mldprimary "own": one line of the generator; bench q469 r44 SS FAIL): the MLO network itself
# is the plain primary of the link radios
sed 's/^function mldprimary() { return "hidden" }$/function mldprimary() { return "own" }/' "$G" > "$T/genb"
check "MLO (b): the switch is one line" 1 "$(diff "$G" "$T/genb" | grep -c '^>')"
rm -f "$T/slots"; $SH "$T/genb" -n "$T/m1" -o "$T/o" -s "$T/slots" -m "$M" -c -M 1 2> "$T/err"
check "MLO (b): accepted; the MLO network itself the primary of 6g and 5gh, the MLD link after it, no placeholder" "0 bcawl2 0 1 bcawl1 0 1 0" \
	"$? $(awk '$1 == "bss" && $3 == "bcawl2" { printf "%s %s %s", $3, $4, $5 }' "$T/o/plan") $(awk '$1 == "bss" && $3 == "bcawl1" { printf "%s %s %s", $3, $4, $5 }' "$T/o/plan") $(grep -c ' 10000[23] ' "$T/o/plan")"
conf_ok "MLO (b) configs"

# ---- MLO-STALE-MLD-DELETE-TRAP (-Z): an address an AP MLD has had since
# the module loaded is given to no BSS but the MLO link on 6 GHz ----
{ mlo_radios; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/z1"; rm -f "$T/slots"; gen "$T/z1" -c -M 1
ZM=$(awk '$1 == "mld" { print $3 }' "$T/o/plan")
check "-Z control: the MLD address is the 6 GHz link BSSID" "$ZM" "$(awk '$1 == "bss" && $2 == "bcawl2" && $3 == "mld0" { print $7 }' "$T/o/plan")"
gen "$T/z1" -c -M 1 -Z "$ZM"
check "-Z with its own MLD address: the MLD keeps it, no warning" "0 $ZM 0" "$? $(awk '$1 == "mld" { print $3 }' "$T/o/plan") $(grep -c 'MLO-STALE-MLD-DELETE-TRAP' "$T/err")"
# the MLO network deleted: a plain 6 GHz network, fresh (no slot state)
{ mlo_radios; printf 'network=2
ssid=Plain
security=sae
passphrase=password2
bands=6g
vlan=922
'; printf 'network=3
ssid=Next
security=sae
passphrase=password3
bands=6g
vlan=923
'; } > "$T/z2"
rm -f "$T/slots"; gen "$T/z2" -c -M 1
check "-Z control: without -Z a plain 6 GHz BSS takes the old MLD address" "yes" "$(awk -v a="$ZM" '$1 == "bss" && $2 == "bcawl2" && $7 == a' "$T/o/plan" | grep -q . && echo yes || echo no)"
cp "$T/slots" "$T/slots.z"
rm -f "$T/slots"; gen "$T/z2" -c -M 1 -Z "$ZM"
check "-Z: no plain BSS takes the old MLD address (fresh slots), accepted" "0 no" "$? $(awk -v a="$ZM" '$7 == a' "$T/o/plan" | grep -q . && echo yes || echo no)"
cp "$T/slots.z" "$T/slots"; gen "$T/z2" -c -M 1 -Z "$ZM"
check "-Z: a sticky index on the old MLD address reallocated, warned" "0 no 1" \
	"$? $(awk -v a="$ZM" '$7 == a' "$T/o/plan" | grep -q . && echo yes || echo no) $(grep -c 'warning: network .*an AP MLD address since the Wi-Fi module loaded (MLO-STALE-MLD-DELETE-TRAP): reallocated' "$T/err")"
check "-Z: the other BSSIDs unique" "" "$(awk '$1 == "bss" { print $7 }' "$T/o/plan" | sort | uniq -d)"
rm -f "$T/slots"; gen "$T/z2" -c -M 1 -Z "nonsense"; check "-Z malformed: refused" 1 $?

# [RT-BE86U] a board with one radio: -d names only it (5gl=bcawl1); the others are not on the board
{ stab 5gl ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1 carry=20,30 mgmt_vid=20; } > "$T/b86a"
rm -f "$T/slots"; gen "$T/b86a" -d "5gl=bcawl1"
check "one-radio board (-d 5gl only): the pure bridge leaf on bcawl1" "0 bhmgmt 20 brwifi200020|bhtrunk bcawl1 20,30|station 5gl bcawl1" \
	"$? $(awk '$1 == "bhtrunk" || $1 == "bhmgmt" || $1 == "station" { print $1, $2, $3 }' "$T/o/plan" | sort | tr '\n' '|' | sed 's/|$//')"
rm -f "$T/slots"; gen "$T/b86a"; check "control: the same list with the default -d (four radios): accepted, the station on bcawl0" "0 station 5gl bcawl0" \
	"$? $(awk '$1 == "station" { print $1, $2, $3 }' "$T/o/plan")"
{ stab 2g ssid=mesh-bh security=sae passphrase=saepassword1; } > "$T/b86b"
rm -f "$T/slots"; gen "$T/b86b" -d "5gl=bcawl1"; check "one-radio board: a station on a radio not on the board is refused" "1 yes" \
	"$? $(grep -q 'radio 2g: not on this board' "$T/err" && echo yes)"
{ net 1 a sae password1 "2g 5gl" 10; } > "$T/b86c"
rm -f "$T/slots"; gen "$T/b86c" -d "5gl=bcawl1"; check "one-radio board: a network on 2g+5gl renders on 5gl only, warned" "0 yes bcawl1" \
	"$? $(grep -q 'radio 2g: not on this board (-d): its networks are not rendered there' "$T/err" && echo yes) $(awk '$1 == "bss" { print $2 }' "$T/o/plan" | sort -u | tr '\n' ' ' | sed 's/ $//')"
# ---- [MLO-3LINK-2G4] mld_2g=1: the 2.4 GHz BSS as the MLD's third link (-G 3 = a 3-member module load) ----
r2g() { printf 'radio=2g\nchannel=6\n%s' "${1:-be=1
}"; }
{ mlo_radios; r2g; mlo_net 1 Home sae "2g 5gh 6g" "mld_2g=1"; } > "$T/l3"
rm -f "$T/slots"; gen "$T/l3" -c -M 1 -G 3
check "3-link: accepted, plan mld line names the 2.4 GHz link dev (7th field)" "0 bcawl3" "$? $(awk '$1 == "mld" { print $7 }' "$T/o/plan")"
check "3-link: the MLD link on bcawl3 (ifname mld0), never slot 0" "yes" "$(awk '$1 == "bss" && $2 == "bcawl3" && $3 == "mld0" && $4 != 0' "$T/o/plan" | grep -q . && echo yes || echo no)"
check "3-link: the 2.4 GHz link carries mld_ap=1 and the 6 GHz link's address as mld_addr" "1 $(awk '$1 == "mld" { print $3 }' "$T/o/plan")" \
	"$(grep -c '^mld_ap=1$' "$T/o/sec-bcawl3-mld0") $(sed -n 's/^mld_addr=//p' "$T/o/sec-bcawl3-mld0")"
check "3-link: no plain Home BSS on 2.4 GHz, a hidden placeholder primary instead" "0 1" \
	"$(cat "$T"/o/sec-bcawl3 2>/dev/null | grep -c '^ssid=Home$') $(grep -c 'gt-be98-mlo-2g' "$T/o/sec-bcawl3")"
check "3-link: radio 2g EHT on" "1" "$(grep -c '^ieee80211be=1$' "$T/o/hdr-bcawl3")"
# [dev-int 12-08] MLO-3LINK-2G4 x multi-MLD: the 2.4 GHz link on the MLD whose network has mld_2g=1 only
{ mlo_radios; r2g; mlo_netv 1 Home sae "5gh 6g" 921; mlo_netv 2 Two sae "2g 5gh 6g" 922 "mld_2g=1"; } > "$T/l3m"
rm -f "$T/slots"; gen "$T/l3m" -c -M 1 -G 3
check "[dev-int] 2 MLDs, mld_2g=1 on the second: mld0 2 links, mld1 3 (7th field bcawl3), mld1 on bcawl3" "0 mld0: mld1:bcawl3 yes" \
	"$? $(awk '$1 == "mld" { printf "%s:%s ", $2, $7 }' "$T/o/plan" | sed 's/ $//') $(awk '$1 == "bss" && $2 == "bcawl3" && $3 == "mld1"' "$T/o/plan" | grep -q . && echo yes || echo no)"
rm -f "$T/slots"; gen "$T/l3" -c -M 1 -G 2
check "3-link on a 2-member load (-G 2): accepted, warned, no 2.4 GHz link, Home plain on 2.4" "0 1 0 1" \
	"$? $(grep -c 'mld_2g=1: the loaded Wi-Fi module runs a 2-member MLO group' "$T/err") $(awk '$1 == "mld" { print NF - 6 }' "$T/o/plan") $(grep -c '^ssid=Home$' "$T/o/sec-bcawl3")"
rm -f "$T/slots"; gen "$T/l3" -c -M 1 -G 4; check "-G 4: refused" 1 $?
{ mlo_radios; r2g ' '; mlo_net 1 Home sae "2g 5gh 6g" "mld_2g=1"; } > "$T/l3a"
mlo_refuse "$T/l3a" "mld_2g=1 needs radio 2g be=1" -G 3
{ mlo_radios; r2g; mlo_net 1 Home sae "5gh 6g" "mld_2g=1"; } > "$T/l3b"
mlo_refuse "$T/l3b" "mld_2g=1 needs band 2g" -G 3
{ mlo_radios; r2g; printf 'network=1\nssid=Home\nsecurity=sae\npassphrase=password1\nbands=2g 5gh 6g\nvlan=921\nmld_2g=1\n'; } > "$T/l3c"
mlo_refuse "$T/l3c" "mld_2g=1 needs mld_ap=1" -G 3
{ mlo_radios; r2g; mlo_net 1 Home sae "2g 5gh 6g" "mld_2g=1"; printf 'station=2g\nssid=Up\nsecurity=sae\npassphrase=password9\n'; } > "$T/l3d"
mlo_refuse "$T/l3d" "mld_ap=1 refused with the station (Wi-Fi uplink) on radio 2g" -G 3
{ mlo_radios; r2g "be=1
monitor=1
"; mlo_net 1 Home sae "2g 5gh 6g" "mld_2g=1"; } > "$T/l3e"
mlo_refuse "$T/l3e" "radio 2g: monitor=1 refused with an mld_2g=1 MLO network" -G 3
{ mlo_radios; r2g "be=1
enabled=0
"; mlo_net 1 Home sae "2g 5gh 6g" "mld_2g=1"; } > "$T/l3f"
mlo_refuse "$T/l3f" "mld_ap=1 needs radio 2g enabled" -G 3
{ r2g; mlo_net 1 Home sae "2g 5gh 6g" "mld_2g=1"; } > "$T/l3g"
rm -f "$T/slots"; gen "$T/l3g" -c -M 0 -G 3
check "3-link without the MLO build: refused" "1" "$?"
# control: mld_2g absent = the 2-link MLD as before (no 7th field, Home plain on 2.4)
{ mlo_radios; r2g; mlo_net 1 Home sae "2g 5gh 6g"; } > "$T/l3h"
rm -f "$T/slots"; gen "$T/l3h" -c -M 1 -G 3
check "control: mld_2g absent on a 3-member load = 2 links, Home plain on 2.4" "0 0 1" \
	"$? $(awk '$1 == "mld" { print NF - 6 }' "$T/o/plan") $(grep -c '^ssid=Home$' "$T/o/sec-bcawl3")"

# ---- [WIFI7-TTLM] mld_off=<band>: the link advertised disabled (hostapd mld_indicate_disabled, patch 0014) ----
{ mlo_radios; mlo_net 1 Home sae "5gh 6g" "mld_off=5gh"; } > "$T/tt1"
rm -f "$T/slots"; gen "$T/tt1" -c -M 1
check "mld_off=5gh: accepted, mld_indicate_disabled=1 on the 5 GHz-high link only" "0 1 0" \
	"$? $(grep -c '^mld_indicate_disabled=1$' "$T/o/sec-bcawl1-mld0") $(cat "$T/o/sec-bcawl2-mld0" "$T"/o/sec-bcawl1 "$T"/o/sec-bcawl2 2>/dev/null | grep -c '^mld_indicate_disabled')"
{ mlo_radios; mlo_net 1 Home sae "5gh 6g" "mld_off=6g"; } > "$T/tt2"
rm -f "$T/slots"; gen "$T/tt2" -c -M 1
check "mld_off=6g: on the 6 GHz link only" "0 1 0" \
	"$? $(grep -c '^mld_indicate_disabled=1$' "$T/o/sec-bcawl2-mld0") $(grep -c '^mld_indicate_disabled' "$T/o/sec-bcawl1-mld0")"
{ mlo_radios; r2g; mlo_net 1 Home sae "2g 5gh 6g" "mld_2g=1
mld_off=2g"; } > "$T/tt3"
rm -f "$T/slots"; gen "$T/tt3" -c -M 1 -G 3
check "mld_off=2g with mld_2g=1: on the 2.4 GHz link only" "0 1 0 0" \
	"$? $(grep -c '^mld_indicate_disabled=1$' "$T/o/sec-bcawl3-mld0") $(grep -c '^mld_indicate_disabled' "$T/o/sec-bcawl2-mld0") $(grep -c '^mld_indicate_disabled' "$T/o/sec-bcawl1-mld0")"
{ mlo_radios; mlo_net 1 Home sae "5gh 6g" "mld_off=2g"; } > "$T/tt4"
mlo_refuse "$T/tt4" "mld_off=2g needs mld_2g=1"
{ mlo_radios; printf 'network=1\nssid=Home\nsecurity=sae\npassphrase=password1\nbands=5gh 6g\nvlan=921\nmld_off=5gh\n'; } > "$T/tt5"
mlo_refuse "$T/tt5" "mld_off=5gh needs mld_ap=1"
{ mlo_radios; mlo_net 1 Home sae "5gh 6g" "mld_off=5gl"; } > "$T/tt6"
mlo_refuse "$T/tt6" "mld_off=5gl refused"
# control: no mld_off = no line anywhere (the default beacon carries no TID-to-link mapping)
{ mlo_radios; mlo_net 1 Home sae "5gh 6g"; } > "$T/tt7"
rm -f "$T/slots"; gen "$T/tt7" -c -M 1
check "control: no mld_off, no mld_indicate_disabled line" "0 0" "$? $(cat "$T"/o/sec-* | grep -c '^mld_indicate_disabled')"

# [WIFI7-PUNCT] punct=0xHHHH -> punct_bitmap on an EHT radio at >= 80 MHz;
# dropped with a warning on the primary 20, the primary 80 of 320, 2.4 GHz,
# a too-narrow width or bits above the width
{ printf 'country=US\nradio=6g\nchannel=37\nwidth=320\npunct=0x0003\nradio=5gl\nchannel=36\nwidth=160\npunct=0x0080\n'; net 1 a sae password1 "5gl 6g" 1; } > "$T/p1"
rm -f "$T/slots"; gen "$T/p1" -c
check "punct: 6g 320 ch37 0x0003 and 5gl 160 ch36 0x0080 written, no warning" "0 yes yes 0" \
	"$? $(hdr_has bcawl2 punct_bitmap=0x0003) $(hdr_has bcawl0 punct_bitmap=0x0080) $(grep -c 'punct' "$T/err")"
conf_ok "punct"
for pv in "6g 37 320 0x0400 primary 80" "6g 37 320 0x0100 bits above" "5gl 36 160 0x0001 primary 20" "5gl 36 40 0x0002 80 MHz or wider" "5gl 36 80 0x0010 bits above"; do
	set -- $pv
	w=$3; [ "$5 $6" = "bits above" ] && [ "$1" = 6g ] && w=160
	{ printf 'country=US\nradio=%s\nchannel=%s\nwidth=%s\npunct=%s\n' "$1" "$2" "$w" "$4"; net 1 a sae password1 "$1" 1; } > "$T/p2"
	rm -f "$T/slots"; gen "$T/p2" -c
	check "punct: $1 ch$2 ${w} MHz $4 dropped ($5 $6), radio still renders" "0 0 1" \
		"$? $(cat "$T"/o/hdr-* | grep -c '^punct_bitmap') $(grep -c "radio $1: punct=$4 ignored: .*$5 $6" "$T/err")"
done
{ printf 'radio=2g\npunct=0x0002\n'; net 1 a sae password1 "2g" 1; } > "$T/p3"
rm -f "$T/slots"; gen "$T/p3"; check "punct: 2g dropped" "0 1" "$? $(grep -c 'radio 2g: punct=0x0002 ignored: no puncturing on 2.4 GHz' "$T/err")"
{ printf 'radio=6g\npunct=zz\n'; net 1 a sae password1 "6g" 1; } > "$T/p4"
rm -f "$T/slots"; gen "$T/p4"; check "punct: malformed refused" 1 $?
# [WIFI7-MBSSID] mbssid=1 on 6g with 2+ BSSs, indices = ranks -> mbssid=1
{ printf 'country=US\nradio=6g\nmbssid=1\n'; net 1 a sae password1 "6g" 1; net 2 b sae password2 "6g" 2; net 3 c sae password3 "6g" 3; } > "$T/m1"
rm -f "$T/slots"; gen "$T/m1" -c
check "mbssid: 6g 3 BSSs -> mbssid=1, no warning" "0 yes 0" "$? $(hdr_has bcawl2 mbssid=1) $(grep -c mbssid "$T/err")"
conf_ok "mbssid"
{ printf 'radio=6g\nmbssid=1\n'; net 1 a sae password1 "6g" 1; } > "$T/m2"
rm -f "$T/slots"; gen "$T/m2"; check "mbssid: one BSS -> nothing written, no warning" "0 no 0" "$? $(hdr_has bcawl2 mbssid=1) $(grep -c mbssid "$T/err")"
{ printf 'radio=6g\nmbssid=0\n'; net 1 a sae password1 "6g" 1; net 2 b sae password2 "6g" 2; } > "$T/m3"
rm -f "$T/slots"; gen "$T/m3"; check "mbssid=0 (and the default): not written" "0 no" "$? $(hdr_has bcawl2 mbssid=1)"
{ printf 'radio=5gl\nmbssid=1\n'; net 1 a sae password1 "5gl" 1; net 2 b sae password2 "5gl" 2; } > "$T/m4"
rm -f "$T/slots"; gen "$T/m4"; check "mbssid: 5gl dropped (6 GHz only)" "0 no 1" "$? $(hdr_has bcawl0 mbssid=1) $(grep -c 'radio 5gl: mbssid=1 ignored: 6 GHz only' "$T/err")"
{ printf 'radio=6g\nmbssid=1\n'; net 1 a sae password1 "6g" 1; net 2 b sae password2 "6g" 2; printf 'mac.6g=3\n'; } > "$T/m5"
rm -f "$T/slots"; gen "$T/m5"; check "mbssid: a BSSID index that is not the rank -> dropped" "0 no 1" "$? $(hdr_has bcawl2 mbssid=1) $(grep -c 'radio 6g: mbssid=1 ignored: network 2 has BSSID index 3, not its rank 1' "$T/err")"
# punct=auto (gt-be98-rfscan decides at run time): a comment for hostapd, only where a radio can do it
{ printf 'country=US\nradio=6g\nchannel=37\nwidth=320\npunct=auto\nradio=5gl\nchannel=auto\nwidth=80\nbe=1\npunct=auto\nradio=5gh\nchannel=149\nwidth=80\nbe=1\n'; net 1 a sae password1 "5gl 5gh 6g" 1; } > "$T/pa"
rm -f "$T/slots"; gen "$T/pa" -c
check "punct=auto: 6g 320 and 5gl 80 (also with channel=auto) get the comment, 5gh without it none, no bitmap, no warning" "0 1 1 0 0 0" \
	"$? $(grep -c '^#punct=auto$' "$T/o/hdr-bcawl2") $(grep -c '^#punct=auto$' "$T/o/hdr-bcawl0") $(grep -c 'punct' "$T/o/hdr-bcawl1") $(cat "$T"/o/hdr-* | grep -c '^punct_bitmap') $(grep -c punct "$T/err")"
conf_ok "punct=auto"
pauto() { { printf 'country=US\nradio=%s\nchannel=%s\n%bpunct=auto\n' "$1" "$2" "$3"; net 1 a sae password1 "$1" 1; } > "$T/pa2"; rm -f "$T/slots"; gen "$T/pa2"; echo "$? $(cat "$T"/o/hdr-* | grep -c 'punct') $(grep -c "radio $1: punct=auto ignored: $4" "$T/err")"; }
check "punct=auto on 2g: dropped" "0 0 1" "$(pauto 2g 1 '' 'no puncturing on 2.4 GHz')"
check "punct=auto at 40 MHz: dropped" "0 0 1" "$(pauto 5gl 36 'width=40\nbe=1\n' 'puncturing needs 80 MHz')"
check "punct=auto without Wi-Fi 7: dropped" "0 0 1" "$(pauto 5gl 36 'width=80\nbe=0\n' 'puncturing is EHT')"
check "features: punct_auto offered" "1" "$($SH "$G" -F | grep -c '^feature punct_auto 1$')"
check "features: punct and mbssid offered" "2" "$($SH "$G" -F | grep -c '^feature \(punct\|mbssid\) 1$')"

# ---- [STA-BRIDGE] the CLIENT Wi-Fi bridge (owner plan client bridge): psk2sae, roaming, the band order ----
check "-F: station_fallback 1, station_roam 1" "feature station_fallback 1|feature station_roam 1" \
	"$($SH "$G" -F | grep -E '^feature station_(fallback|roam) ' | tr '\n' '|' | sed 's/|$//')"
stc() { grep -E "^	($2)=" "$T/o/sta-$1.conf" | tr '\n' '|' | sed 's/|$//'; }
{ stab 5gl ssid=up security=psk2sae 'passphrase=pass word1'; net 1 a sae password1 2g 1; } > "$T/sb1"
rm -f "$T/slots"; gen "$T/sb1"; check "station psk2sae: accepted" 0 $?
check "station psk2sae: WPA-PSK + SAE, PMF optional, H2E or HnP, quoted psk, hex SAE password, bgscan" \
	"	bgscan=\"simple:30:-70:3600\"|	key_mgmt=WPA-PSK SAE|	ieee80211w=1|	sae_pwe=2|	psk=\"pass word1\"|	sae_password=7061737320776f726431" \
	"$(stc bcawl0 'bgscan|key_mgmt|ieee80211w|sae_pwe|psk|sae_password')"
sta_ok "station psk2sae" "ctrl=/run/wpa_supplicant networks=1 up key_mgmt=0x402 pmf=1 sae_pwe=2 psk=10 sae_password=10 bssid=- scan_ssid=1"
{ stab 6g ssid=up security=psk2sae passphrase=password9; net 1 a sae password1 2g 1; } > "$T/sb2"
rm -f "$T/slots"; gen "$T/sb2"; check "6g station psk2sae: accepted, written as SAE (PMF required), no psk" "0 	key_mgmt=SAE|	ieee80211w=2 0" \
	"$? $(stc bcawl2 'key_mgmt|ieee80211w') $(grep -c 'psk=' "$T/o/sta-bcawl2.conf")"
{ stab 2g ssid=up security=sae passphrase=password9 bssid=02:00:5e:00:53:01; net 1 a sae password1 5gl 1; } > "$T/sb3"
rm -f "$T/slots"; gen "$T/sb3"; check "bssid= pinned: no bgscan (no roaming)" "0 0" "$? $(grep -c bgscan "$T/o/sta-bcawl3.conf")"
stref "psk2sae with a 64-hex PSK" "8-63 printable ASCII" station=2g ssid=x security=psk2sae passphrase=$(printf '%064d' 0) $(nl "$N1")
stref "psk2sae with both a quote and #" "both a double quote and #" station=2g ssid=x security=psk2sae 'passphrase=sec"r#et-1' $(nl "$N1")
# the band order: station=6g, fallback 5gh then 5gl, a 4-address bridge into the LAN network object (vlan=5, -L)
SB='station=6g|ssid=up|security=sae|passphrase=password9|repeater=4addr|vlan=5|fallback=5gh 5gl'
{ nl "$SB"; net 1 a sae password1 "2g 5gl 5gh 6g" 5; } > "$T/sb4"
rm -f "$T/slots"; gen "$T/sb4" -L "$T/objs"; check "band order: accepted" 0 $?
check "band order, no -Y: the station= band, plan staband (now, order), the repeater into the LAN bridge" \
	"station 6g bcawl2|staband 6g 6g,5gh,5gl|repeater bcawl2 4addr brwifi100007" \
	"$(awk '$1 == "station" { print $1, $2, $3 }' "$T/o/plan")|$(grep '^staband ' "$T/o/plan")|$(grep '^repeater ' "$T/o/plan")"
check "band order: the SSID roams (bgscan)" "1" "$(grep -c '^	bgscan=' "$T/o/sta-bcawl2.conf")"
gen "$T/sb4" -L "$T/objs" -Y 5gh
check "-Y 5gh: the station on 5gh (bcawl1), network 1 moves to slot 1 there, 6g has its anchor back" \
	"0 station 5gh bcawl1|staband 5gh 6g,5gh,5gl|repeater bcawl1 4addr brwifi100007|bcawl1-1 1|bcawl2 0" \
	"$? $(awk '$1 == "station" { print $1, $2, $3 }' "$T/o/plan")|$(grep '^staband ' "$T/o/plan")|$(grep '^repeater ' "$T/o/plan")|$(plan_bss | awk '$1 == "bcawl1-1" { print $1, $2 }')|$(plan_bss | awk '$1 == "bcawl2" { print $1, $2 }')"
gen "$T/sb4" -L "$T/objs" -Y 2g
check "-Y 2g (not in the order): the station= band, warned" "0 station 6g yes" \
	"$? $(awk '$1 == "station" { print $1, $2 }' "$T/o/plan") $(grep -q 'warning: -Y 2g: not a band of the station (6g,5gh,5gl): the station runs on 6g' "$T/err" && echo yes || echo no)"
gen "$T/sb4" -L "$T/objs" -Y 7g; check "-Y 7g: refused" 1 $?
{ stab 5gl ssid=up security=sae passphrase=password9; net 1 a sae password1 2g 1; } > "$T/sb5"
rm -f "$T/slots"; gen "$T/sb5"; check "no fallback=: no staband line" "0 0" "$? $(grep -c '^staband ' "$T/o/plan")"
stref "fallback=7g" "fallback=7g refused" station=2g ssid=x security=sae passphrase=SECRETpass 'fallback=5gl 7g' $(nl "$N1")
stref "fallback= band twice" "listed twice (or the station= band)" station=2g ssid=x security=sae passphrase=SECRETpass 'fallback=5gl,5gl' $(nl "$N1")
stref "fallback= the station= band" "listed twice (or the station= band)" station=2g ssid=x security=sae passphrase=SECRETpass fallback=2g $(nl "$N1")
stref "fallback= with bssid=" "bssid= and fallback= exclude each other" station=2g ssid=x security=sae passphrase=SECRETpass bssid=02:00:5e:00:53:01 fallback=5gl $(nl "$N1")
stref "fallback=6g with psk2" "6 GHz needs WPA3 (security=sae or psk2sae) (6g is a fallback= band)" station=2g ssid=x security=psk2 passphrase=SECRETpass fallback=6g $(nl "$N1")
# [APSTA] repeater=ap: the station's radio also serves an AP, in the station's client bridge, on the band it runs on
RA='station=5gl|ssid=up|security=sae|passphrase=password9|repeater=ap|vlan=5'
{ nl "$RA"; net 1 a sae password1 2g 5; } > "$T/ra1"
rm -f "$T/slots"; gen "$T/ra1" -L "$T/objs"
check "repeater=ap: accepted, the uplink 4addr, the AP (network 100001) on bcawl0 in the station's bridge, said" "0 4addr yes yes" \
	"$? $(awk '$1 == "repeater" { print $3 }' "$T/o/plan") $(awk '$1 == "repeater" { r = $4 } $1 == "bss" && $3 ~ /^bcawl0/ && $5 == 100001 { b = $8 } END { print (r != "" && r == b) ? "yes" : "no" }' "$T/o/plan") $(grep -q 'repeater=ap: the AP "up" on radio 5gl (network 100001)' "$T/err" && echo yes || echo no)"
{ nl "$RA|ap_ssid=extender|ap_security=psk2sae|ap_passphrase=password7"; net 1 a sae password1 2g 5; } > "$T/ra2"
rm -f "$T/slots"; gen "$T/ra2" -L "$T/objs"
check "repeater=ap: ap_ssid/ap_security/ap_passphrase name the AP" "0 yes" "$? $(grep -q 'repeater=ap: the AP "extender" on radio 5gl' "$T/err" && echo yes || echo no)"
check "repeater=ap ap_security=psk2sae: sae_require_mfp=1 on that AP" "1" "$(mfpl "$(awk '$1 == "bss" && $5 == 100001 { print $3 }' "$T/o/plan")")"
{ nl 'station=5gl|ssid=up|security=sae|passphrase=password9|repeater=ap'; net 1 a sae password1 2g 5; } > "$T/ra3"
rm -f "$T/slots"; gen "$T/ra3" -L "$T/objs"
check "repeater=ap without vlan=: refused, named" "1 yes" "$? $(grep -q 'repeater=ap needs vlan= (the client bridge the AP extends)' "$T/err" && echo yes || echo no)"
{ nl 'station=5gl|ssid=up|security=sae|passphrase=password9|repeater=4addr|vlan=5|ap_ssid=x'; net 1 a sae password1 2g 5; } > "$T/ra4"
rm -f "$T/slots"; gen "$T/ra4" -L "$T/objs"
check "ap_ssid= without repeater=ap: refused" "1 yes" "$? $(grep -q 'ap_ssid=/ap_security=/ap_passphrase= need repeater=ap' "$T/err" && echo yes || echo no)"
{ nl "$RA|fallback=2g"; net 1 a sae password1 5gh 5; } > "$T/ra5"
rm -f "$T/slots"; gen "$T/ra5" -L "$T/objs" -Y 2g
check "repeater=ap, -Y 2g: the station and its AP on 2g (bcawl3)" "0 station 2g bcawl3 yes" \
	"$? $(awk '$1 == "station" { print $1, $2, $3 }' "$T/o/plan") $(awk '$1 == "bss" && $3 ~ /^bcawl3/ && $5 == 100001 { f = 1 } END { print f ? "yes" : "no" }' "$T/o/plan")"
{ nl 'station=6g|ssid=up|security=sae|passphrase=password9|repeater=ap|vlan=5|ap_security=psk2'; net 1 a sae password1 2g 5; } > "$T/ra6"
rm -f "$T/slots"; gen "$T/ra6" -L "$T/objs"; check "repeater=ap on 6g with ap_security=psk2: refused (6 GHz needs WPA3)" 1 $?
# ---- [WIDE5] the RT-BE86U's one 5 GHz radio (-d 5gl only) covers the whole band ----
w5() { printf 'station=5gl\nssid=up\nsecurity=sae\npassphrase=password9\nrepeater=ap\nvlan=5\n'; net 1 a sae password1 5gl 5; }
W5H="$T/o/hostapd-bcawl1.conf"
w5c() { grep -E "^($1)=" "$W5H" | tr '\n' ' ' | sed 's/ $//'; }
w5 > "$T/w5a"
rm -f "$T/slots"; gen "$T/w5a" -c -L "$T/objs" -d "5gl=bcawl1" -U "5gl=5500"
check "WIDE5: the uplink on 5500: the repeater AP follows to channel 100" "0 channel=100" "$? $(w5c channel)"
check "WIDE5: nothing ignored" 0 "$(grep -c 'not a channel of this radio' "$T/err")"
gen "$T/w5a" -c -L "$T/objs" -d "5gl=bcawl1" -U "5gl=5660"
check "WIDE5: the uplink on 5660, FR: channel 132 at 40 MHz (144 is no channel of FR)" "channel=132 vht_oper_chwidth=0" "$(w5c 'channel|vht_oper_chwidth')"
gen "$T/w5a" -c -L "$T/objs" -d "5gl=bcawl1" -U "5gl=5180"
check "WIDE5: the uplink on 5180: channel 36" "channel=36" "$(w5c channel)"
gen "$T/w5a" -c -L "$T/objs" -d "5gl=bcawl1" -U "5gl=5745"
check "WIDE5: 5745 (149), FR: a radio channel, followed (the firmware is already on it)" "channel=149" "$(w5c channel)"
gen "$T/w5a" -c -L "$T/objs" -d "5gl=bcawl1" -U "5gl=5502"
check "WIDE5: 5502 (between channels): still ignored" "1 channel=36" "$(grep -c 'not a channel of this radio' "$T/err") $(w5c channel)"
rm -f "$T/slots"; gen "$T/w5a" -c -L "$T/objs" -U "5gl=5500"
check "WIDE5 control: a board with 5gh too (default -d): 5500 is not a 5gl channel" "1" "$(grep -c 'radio 5gl: the station is on 5500 MHz, not a channel' "$T/err")"
W5GT="$T/rel-gt"; echo release=test > "$W5GT"
rm -f "$T/slots"; GT_BE98_RELEASE_FILE="$W5GT" gen "$T/w5a" -c -L "$T/objs" -U "5gl=5500"
check "WIDE5 control: a GT-BE98 release file: not followed" "1" "$(grep -c 'radio 5gl: the station is on 5500 MHz, not a channel' "$T/err")"
w5r() { printf 'radio=5gl\n%b' "$1"; net 1 a sae password1 5gl 5; }
w5r 'channel=100\nwidth=80\n' > "$T/w5b"; rm -f "$T/slots"; gen "$T/w5b" -c -d "5gl=bcawl1"
check "WIDE5: an AP on channel 100/80 accepted, both halves in the chanlist, no weather channel" "0 channel=100 chanlist=36-64 100-112 132-144 149-177" "$? $(w5c 'channel|chanlist')"
w5r 'channel=100\n' > "$T/w5c"; rm -f "$T/slots"; gen "$T/w5c" -c -d "5gl=bcawl1"
check "WIDE5: channel 100 without width=: 80, never 160 (weather radar)" "0 channel=100 vht_oper_chwidth=1" "$? $(w5c 'channel|vht_oper_chwidth')"
w5r 'channel=132\n' > "$T/w5d"; rm -f "$T/slots"; gen "$T/w5d" -c -d "5gl=bcawl1"
check "WIDE5: channel 132 without width=, FR: 40, accepted" "0 channel=132 vht_oper_chwidth=0" "$? $(w5c 'channel|vht_oper_chwidth')"
w5r 'channel=36\n' > "$T/w5e"; rm -f "$T/slots"; gen "$T/w5e" -c -d "5gl=bcawl1"
check "WIDE5: channel 36 keeps the 160 MHz default" "0 channel=36 vht_oper_chwidth=2" "$? $(w5c 'channel|vht_oper_chwidth')"
w5r 'channel=149\nwidth=80\n' > "$T/w5f"; rm -f "$T/slots"; gen "$T/w5f" -c -d "5gl=bcawl1"
check "WIDE5: channel 149 in FR: refused (the 5gh country table)" "1 yes" "$? $(grep -q 'it is not a channel of country FR' "$T/err" && echo yes)"
w5r 'channel=auto\nwidth=80\n' > "$T/w5g"; rm -f "$T/slots"; gen "$T/w5g" -c -d "5gl=bcawl1"
check "WIDE5: ACS at 80: both halves, no block with 120-128" "0 freqlist=5180-5320,5500-5560,5660-5720,5745-5885" "$? $(w5c freqlist)"
w5r 'channel=auto\nwidth=160\n' > "$T/w5h"; rm -f "$T/slots"; gen "$T/w5h" -c -d "5gl=bcawl1"
check "WIDE5: ACS at 160: 36-64 only" "0 freqlist=5180-5320" "$? $(w5c freqlist)"
rm -f "$T/slots"; gen "$T/w5b" -c; check "WIDE5 control: channel 100 on 5gl of a four-radio board: refused" 1 $?
# a mesh leaf (trunk) with a fronthaul SSID on its one radio: AP + backhaul station, the uplink's channel
{ stab 5gl ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1 carry=10,50 mgmt_vid=10; net 7 Home psk2sae password1 5gl 20; } > "$T/w5l"
rm -f "$T/slots"; gen "$T/w5l" -c -d "5gl=bcawl1" -U "5gl=5500"
check "leaf AP: the trunk leaf also serves SSID 7 on its radio, on the uplink's channel; its VLAN joins the trunk" \
	"0 channel=100 bcawl1 20,10,50" "$? $(w5c channel) $(awk '$1 == "bss" && $5 == 7 { print $2 }' "$T/o/plan") $(awk '$1 == "bhtrunk" { print $3 }' "$T/o/plan")"
check "leaf AP: never on the station's own netdev" "yes" "$(awk '$1 == "bss" && $5 == 7 { print ($3 != "bcawl1") ? "yes" : "no" }' "$T/o/plan")"
# the 2.4 GHz hook: naming a 2g netdev in -d (WIFI_RADIO_DEVS) is all the generator needs; without it, 2g is refused
{ stab 5gl ssid=mesh-bh security=sae passphrase=saepassword1 repeater=multiap trunk=1 carry=10 mgmt_vid=10; net 8 Home psk2 password1 "2g 5gl" 20; } > "$T/w5m"
rm -f "$T/slots"; gen "$T/w5m" -c -d "5gl=bcawl1 2g=bcawl0" -m "5gl=00:00:5e:00:53:a4 2g=00:00:5e:00:53:a0"
check "2g hook: a second radio named in -d: the SSID on both, 2.4 GHz on channel 6" "0 bcawl0 bcawl1 channel=6" \
	"$? $(awk '$1 == "bss" { print $2 }' "$T/o/plan" | sort -u | tr '\n' ' ')$(grep '^channel=' "$T/o/hostapd-bcawl0.conf")"
rm -f "$T/slots"; gen "$T/w5m" -c -d "5gl=bcawl1"
check "2g hook, off by default: the board default -d renders 5 GHz only, said" "0 bcawl1 1" \
	"$? $(awk '$1 == "bss" { print $2 }' "$T/o/plan" | sort -u) $(grep -c 'radio 2g: not on this board' "$T/err")"
# [BENCH STA-MLO] -W (conf.d WIFI_BENCH_STA_MLO, bench only): the station on an MLO member, no BSS on 5gh/6g
{ stab 6g ssid=up security=sae passphrase=password9; net 1 a sae password1 "2g 5gl" 1; } > "$T/sm1"
rm -f "$T/slots"; gen "$T/sm1" -W
check "-W: 6g station, networks on 2g/5gl only: accepted, station 6g, said" "0 station 6g bcawl2 yes" \
	"$? $(awk '$1 == "station" { print $1, $2, $3 }' "$T/o/plan") $(grep -q 'BENCH station MLO (-W): the station on 6g joins as a Wi-Fi 7 MLD' "$T/err" && echo yes || echo no)"
{ stab 6g ssid=up security=sae passphrase=password9; net 1 a sae password1 "2g 5gh" 1; } > "$T/sm2"
rm -f "$T/slots"; gen "$T/sm2" -W
check "-W: a network with a 5gh BSS: refused, named" "1 yes" "$? $(grep -q 'network 1: -W (bench station MLO) refuses a BSS on radio 5gh or 6g' "$T/err" && echo yes || echo no)"
rm -f "$T/slots"; gen "$T/sm2"; check "no -W: the same list is accepted" 0 $?
{ stab 5gl ssid=up security=sae passphrase=password9; net 1 a sae password1 2g 1; } > "$T/sm3"
rm -f "$T/slots"; gen "$T/sm3" -W
check "-W: a 5gl station (no MLO member): refused" "1 yes" "$? $(grep -q 'the station must run on 6g or 5gh (an MLO group member), not 5gl' "$T/err" && echo yes || echo no)"
{ net 1 a sae password1 2g 1; } > "$T/sm4"
rm -f "$T/slots"; gen "$T/sm4" -W; check "-W without a station: refused" "1 yes" "$? $(grep -q 'it needs an enabled station= block' "$T/err" && echo yes || echo no)"
# a fallback= radio carries one network less (the station may take its slot 0)
{ stab 2g fallback=5gl; for i in 1 2 3 4; do net $i n$i sae password$i 5gl $i; done; } > "$T/r"
rm -f "$T/slots"; gen "$T/r"; check "fallback=5gl, 4 networks on 5gl, -C 4: refused (at most 3)" "1 yes" "$? $(grep -q 'radio 5gl: 4 networks, at most 3 per radio (its station takes one of 4)' "$T/err" && echo yes || echo no)"
# not the backhaul= radio, not an MLO link radio
{ stab 2g fallback=5gl; net 1 a sae password1 "2g 5gl" 1; nl "$BH"; } > "$T/r"
rm -f "$T/slots"; gen "$T/r"; check "fallback= the backhaul= radio: refused" "1 yes" "$? $(grep -q 'the radio of the station= fallback= band' "$T/err" && echo yes || echo no)"
{ mlo_radios; stab 2g fallback=5gh; mlo_net 1 Home sae "5gh 6g"; } > "$T/r"
mlo_refuse "$T/r" "refused with the station (Wi-Fi uplink) on radio 5gh (a fallback= band)"

# [ROAM-FT] ft=1: the FT key management beside the security (initial mobility-domain associations)
{ stab 5gl ssid=up security=psk2 passphrase=password9 ft=1; net 1 a sae password1 2g 5; } > "$T/ft1"
rm -f "$T/slots"; gen "$T/ft1"
check "ft=1 psk2: key_mgmt WPA-PSK FT-PSK, bgscan kept" "0 yes yes" \
	"$? $(grep -q 'key_mgmt=WPA-PSK FT-PSK$' "$T"/o/sta-*.conf && echo yes || echo no) $(grep -q 'bgscan=' "$T"/o/sta-*.conf && echo yes || echo no)"
{ stab 5gl ssid=up security=psk2sae passphrase=password9 ft=1; net 1 a sae password1 2g 5; } > "$T/ft2"
rm -f "$T/slots"; gen "$T/ft2"
check "ft=1 psk2sae: key_mgmt WPA-PSK SAE FT-PSK FT-SAE" "0 yes" "$? $(grep -q 'key_mgmt=WPA-PSK SAE FT-PSK FT-SAE$' "$T"/o/sta-*.conf && echo yes || echo no)"
{ stab 6g ssid=up security=sae passphrase=password9 ft=1; net 1 a sae password1 2g 5; } > "$T/ft3"
rm -f "$T/slots"; gen "$T/ft3"
check "ft=1 sae (6g): key_mgmt SAE FT-SAE" "0 yes" "$? $(grep -q 'key_mgmt=SAE FT-SAE$' "$T"/o/sta-*.conf && echo yes || echo no)"
{ stab 5gl ssid=up security=psk2 passphrase=password9; net 1 a sae password1 2g 5; } > "$T/ft4"
rm -f "$T/slots"; gen "$T/ft4"
check "ft absent: no FT key management" "0 no" "$? $(grep -q 'FT-' "$T"/o/sta-*.conf && echo yes || echo no)"
{ stab 5gl ssid=up security=psk2 passphrase=password9 ft=2; net 1 a sae password1 2g 5; } > "$T/ft5"
rm -f "$T/slots"; gen "$T/ft5"
check "ft=2: refused, named" "1 yes" "$? $(grep -q 'ft=2 refused (0 or 1)' "$T/err" && echo yes || echo no)"

# ---- [open-wifi MC2UC] multicast_to_unicast, proxy ARP / ND, dtim_period (network keys, hostapd names) ----
check "-F: multicast_to_unicast, proxy_arp, dtim_period offered" "1 1 1" \
	"$($SH "$G" -F | awk '$1 == "feature" && ($2 == "multicast_to_unicast" || $2 == "proxy_arp" || $2 == "dtim_period") { printf "%s%s", s, $3; s = " " }')"
{ net 1 a psk2 password1 "2g 5gl" 921; printf 'multicast_to_unicast=1\nproxy_arp=1\nna_mcast_to_ucast=1\ndtim_period=3\n'; } > "$T/mc1"
rm -f "$T/slots"; gen "$T/mc1" -c; rc=$?
check "MC2UC: all four keys: accepted, written on every BSS of the network" "0 yes yes yes yes yes yes yes yes" \
	"$rc $(has bcawl3 multicast_to_unicast=1) $(has bcawl0 multicast_to_unicast=1) $(has bcawl3 proxy_arp=1) $(has bcawl0 proxy_arp=1) $(has bcawl3 na_mcast_to_ucast=1) $(has bcawl3 dtim_period=3) $(has bcawl0 dtim_period=3) $(has bcawl3 bridge_hairpin=1)"
check "MC2UC: proxy_arp=1 writes ap_isolate=1 (hostapd needs it) but the network is NOT isolated in the plan" "yes 0" \
	"$(has bcawl3 ap_isolate=1) $(awk '$1 == "net" && $2 == 1 { print $5 }' "$T/o/plan")"
conf_ok "MC2UC keys"
{ net 1 a psk2 password1 "2g" 921; printf 'proxy_arp=1\nisolate=1\n'; } > "$T/mc2"
rm -f "$T/slots"; gen "$T/mc2" -c
check "MC2UC: proxy_arp=1 + isolate=1: one ap_isolate line, the plan isolates" "0 1 1" "$? $(grep -c '^ap_isolate=1$' "$T/o/sec-bcawl3") $(awk '$1 == "net" && $2 == 1 { print $5 }' "$T/o/plan")"
{ net 1 a psk2 password1 "2g" 921; } > "$T/mc3"
rm -f "$T/slots"; gen "$T/mc3" -c
check "MC2UC: no key: none of the lines (no regression)" "0 0" "$? $(grep -c -E '^(multicast_to_unicast|proxy_arp|na_mcast_to_ucast|dtim_period|bridge_hairpin|ap_isolate)=' "$T/o/sec-bcawl3")"
for bad in 'na_mcast_to_ucast=1' 'dtim_period=0' 'dtim_period=256' 'proxy_arp=2' 'multicast_to_unicast=yes'; do
	{ net 1 a psk2 password1 "2g" 921; printf '%s\n' "$bad"; } > "$T/mc4"
	rm -f "$T/slots"; gen "$T/mc4" -c; check "MC2UC: $bad refused (alone)" 1 $?
done
{ net 1 a psk2 password1 "2g" 921; printf 'wds=1\nproxy_arp=1\n'; } > "$T/mc5"
rm -f "$T/slots"; gen "$T/mc5" -c; check "MC2UC: proxy_arp=1 with wds=1 refused" "1 1" "$? $(grep -c 'proxy_arp=1 refused with wds=1' "$T/err")"
for k in multicast_to_unicast proxy_arp; do
	{ mlo_radios; mlo_net 1 m sae "6g 5gh" "$k=1"; } > "$T/mc6"
	rm -f "$T/slots"; gen "$T/mc6" -c -M 1; check "MC2UC: $k=1 on the MLO network refused" "1 1" "$? $(grep -c "$k=1 refused on the MLO network" "$T/err")"
done

# ---- WPA3 release 3 (open-wifi docs/WPA3R3-2026-12-08.md): ocv, sae_pk,
# sae_h2e_only, transition_disable, beacon_prot on Enterprise ----
for x in ocv sae_pk sae_h2e_only transition_disable; do
	check "-F: feature $x 1" "feature $x 1" "$($SH "$G" -F | grep "^feature $x ")"
done
# a throwaway SAE-PK test vector (hostapd sae_pk_gen, Sec=3, SSID pkssid)
PKPASS=yxm7-xmw2-zyui
PKM=06c0f799f82b73def9c22025ac19e915:MHcCAQEEIHnuEwR/NPJMuLXEqNy38CFUWhtICeS0FlgyH0itOhK3oAoGCCqGSM49AwEHoUQDQgAEYpqQjC9ao/egyNzoLcG6exP7fYZe+r9+aocvJc4LQl5QX4tTmZDhYgUkiHIFPcsSwIMunribkyAmM0eZoooa0w==
{ net 1 pkssid sae "$PKPASS" 5gl 1; printf 'sae_pk=%s\ntransition_disable=1\n' "$PKM"; } > "$T/pk"
rm -f "$T/slots"; gen "$T/pk"; check "sae_pk= on a sae network: accepted" 0 $?
check "sae_pk=: sae_password with pk=, sae_pwe=1, no wpa_passphrase, transition_disable 0x03" "yes yes no yes" \
	"$(has bcawl0 "sae_password=$PKPASS|pk=$PKM") $(has bcawl0 sae_pwe=1) $(grep -q '^wpa_passphrase=' "$T/o/sec-bcawl0" && echo yes || echo no) $(has bcawl0 transition_disable=0x03)"
check "sae_pk=: the key is never echoed on stderr" "" "$(grep -F 'MHcCAQ' "$T/err")"
conf_ok "sae_pk"
w3ref() {	# name want-substring list
	rm -f "$T/slots"; gen "$2"; r=$?
	check "WPA3R3 refuse: $1" "1 yes" "$r $(grep -qF -- "$1" "$T/err" && echo yes || echo no)"
}
{ net 1 pkssid psk2sae "$PKPASS" 5gl 1; printf 'sae_pk=%s\n' "$PKM"; } > "$T/r"
w3ref "sae_pk= refused with security psk2sae" "$T/r"
{ net 1 pkssid sae "$PKPASS" 5gl 1; printf 'sae_pk=xyz\n'; } > "$T/r"
w3ref "sae_pk= must be M:KEY" "$T/r"
{ net 1 pkssid sae password1 5gl 1; printf 'sae_pk=%s\n' "$PKM"; } > "$T/r"
w3ref "sae_pk= needs passphrase= to be the SAE-PK password" "$T/r"
check "sae_pk= refusals never echo the key" "" "$(grep -F 'MHcCAQ' "$T/err")"
{ mlo_radios; mlo_net 1 Home sae "5gh 6g" "sae_pk=$PKM"; } > "$T/r"
mlo_refuse "$T/r" "sae_pk= refused with mld_ap=1"
# ocv=1: PMF BSSes only; open-owe: its OWE BSS (6 GHz), not its open one; warned (unmeasured on this firmware)
{ net 1 a sae password1 "2g 5gl" 1; printf 'ocv=1\n'; printf 'network=2\nssid=o\nsecurity=open-owe\nbands=5gl 6g\nvlan=2\nocv=1\n'; } > "$T/ocv"
rm -f "$T/slots"; gen "$T/ocv"; check "ocv=1 on sae and open-owe: accepted, warned" "0 yes" "$? $(grep -q 'ocv=1: the firmware composes the beacon RSN element' "$T/err" && echo yes || echo no)"
ocvl() { for x in $(awk '$1 == "bss" { print $5 "@" $3 }' "$T/o/plan"); do grep -qx 'ocv=1' "$T/o/sec-${x#*@}" && printf '%s ' "$x"; done | sed 's/ $//'; }
check "ocv=1: every PMF BSS of both networks, not the open BSS of open-owe" "$(for x in $(awk '$1 == "bss" { print $5 "@" $3 }' "$T/o/plan"); do grep -qE '^ieee80211w=[12]$' "$T/o/sec-${x#*@}" && printf '%s ' "$x"; done | sed 's/ $//')" "$(ocvl)"
check "ocv=1: 3 BSSes carry it" 3 "$(cat "$T"/o/sec-* | grep -c '^ocv=1$')"
conf_ok "ocv"
{ net 1 a psk2 password1 5gl 1; printf 'ocv=1\n'; } > "$T/r"
w3ref "ocv=1 refused with security psk2" "$T/r"
{ mlo_radios; mlo_net 1 Home sae "5gh 6g" "ocv=1"; } > "$T/r"
mlo_refuse "$T/r" "ocv=1 refused with mld_ap=1"
# sae_h2e_only=1: sae_pwe=1 on the SAE BSSes of a psk2sae network (2.4/5 GHz; 6 GHz is 1 anyway)
{ net 1 a psk2sae password1 "2g 5gl 6g" 1; printf 'sae_h2e_only=1\n'; net 2 b psk2sae password2 "2g" 2; } > "$T/h2e"
rm -f "$T/slots"; gen "$T/h2e"; check "sae_h2e_only=1: accepted" 0 $?
check "sae_h2e_only=1: sae_require_mfp=1 on every BSS of both networks" "1 1 1 1" "$(mfpl bcawl3 bcawl0 bcawl2 bcawl3-1)"
check "sae_h2e_only=1: network 1 sae_pwe=1 on 2g/5gl/6g, network 2 keeps 2" "yes yes yes yes" \
	"$(has bcawl3 sae_pwe=1) $(has bcawl0 sae_pwe=1) $(has bcawl2 sae_pwe=1) $(has bcawl3-1 sae_pwe=2)"
conf_ok "sae_h2e_only"
{ net 1 a psk2 password1 5gl 1; printf 'sae_h2e_only=1\n'; } > "$T/r"
w3ref "sae_h2e_only=1 refused with security psk2" "$T/r"
# transition_disable=1: the bitmap follows each BSS's security
{ net 1 a psk2sae password1 "2g 6g" 1; printf 'transition_disable=1\n'
  printf 'network=2\nssid=o\nsecurity=owe\nbands=5gl\nvlan=2\ntransition_disable=1\n'
  printf 'network=3\nssid=x\nsecurity=wpa3-eap\nbands=5gl\nvlan=3\nradius_server=192.0.2.10\nradius_secret=s3cret\ntransition_disable=1\n'; } > "$T/td"
rm -f "$T/slots"; gen "$T/td"; check "transition_disable=1: accepted" 0 $?
check "transition_disable=1: psk2sae 0x01 (2g, 6g), owe 0x08, wpa3-eap 0x04" "yes yes yes yes" \
	"$(has bcawl3 transition_disable=0x01) $(has bcawl2 transition_disable=0x01) $(has bcawl0 transition_disable=0x08) $(has bcawl0-1 transition_disable=0x04)"
conf_ok "transition_disable"
{ net 1 a psk2 password1 5gl 1; printf 'transition_disable=1\n'; } > "$T/r"
w3ref "transition_disable=1 refused with security psk2" "$T/r"
# beacon_prot=1: also the Enterprise PMF BSSes of the -B radios
{ printf 'network=1\nssid=x\nsecurity=wpa3-eap\nbands=2g 5gl\nvlan=1\nradius_server=192.0.2.10\nradius_secret=s3cret\nbeacon_prot=1\n'
  printf 'network=2\nssid=y\nsecurity=wpa3-eap\nbands=2g\nvlan=2\nradius_server=192.0.2.10\nradius_secret=s3cret\n'; } > "$T/bpe"
rm -f "$T/slots"; gen "$T/bpe" -B "2g"
check "beacon_prot=1 on wpa3-eap, -B 2g: the 2g BSS of network 1 only" "0 yes no no" \
	"$? $(has bcawl3 beacon_prot=1) $(has bcawl0 beacon_prot=1) $(has bcawl3-1 beacon_prot=1)"
conf_ok "beacon_prot Enterprise"
{ net 1 a psk2 password1 5gl 1; printf 'beacon_prot=1\n'; } > "$T/r"
w3ref "beacon_prot=1 refused with security psk2" "$T/r"

# ---- [QOS] qos_map= (hostapd qos_map_set, per network) and the EDCA keys wmm_<ac>= / txq_<ac>= (per radio) ----
Q8325='10,0,12,0,14,0,16,0,18,3,20,3,22,3,24,4,26,4,28,4,30,4,44,6,46,6,48,7,0,7,8,15,16,23,24,31,32,39,40,47,48,55,56,63'
{ net 1 a sae password1 "2g 5gl" 1; printf 'qos_map=rfc8325\n'; net 2 b sae password2 "2g" 2; } > "$T/q1"
rm -f "$T/slots"; gen "$T/q1"; check "qos_map=rfc8325: accepted" 0 $?
check "qos_map=rfc8325 -> qos_map_set on both BSSes of the network, none on the other" "yes yes no" \
	"$(has bcawl3 "qos_map_set=$Q8325") $(has bcawl0 "qos_map_set=$Q8325") $(grep -l '^qos_map_set=' "$T"/o/sec-bcawl3-* 2>/dev/null | wc -l | sed 's/^0$/no/;s/^[1-9].*/yes/')"
check "qos_map in the single-BSS config (ADD bss_config)" "1" "$(grep -c "^qos_map_set=$Q8325\$" "$T/o/bss-bcawl0.conf")"
conf_ok "qos_map=rfc8325"
# RFC 8325 as a map: the table it encodes, DSCP 0..63 by exceptions-then-ranges (= bca_dscp_up_rfc8325)
check "the rfc8325 map is RFC 8325 (64 DSCPs)" \
	"0000000011010101023232324343434344444444555565657666666677777777" \
	"$(echo "$Q8325" | awk -F, '{ e = NF - 16; s = ""; for (d = 0; d < 64; d++) { u = -1
		for (j = 1; j < e; j += 2) if ($j == d) { u = $(j + 1); break }
		if (u < 0) for (k = 0; k < 8; k++) if (d >= $(e + 1 + 2 * k) && d <= $(e + 2 + 2 * k)) { u = k; break }
		s = s u } print s }')"
{ net 1 a sae password1 5gl 1; printf 'qos_map=46,6,0,7,8,15,16,23,24,31,32,39,40,47,48,55,255,255\n'; } > "$T/q2"
rm -f "$T/slots"; gen "$T/q2"; check "qos_map=LIST (1 exception, UP 7 unused): accepted, written as given" "0 yes" \
	"$? $(has bcawl0 'qos_map_set=46,6,0,7,8,15,16,23,24,31,32,39,40,47,48,55,255,255')"
{ net 1 a sae password1 5gl 1; printf 'qos_map=rfc8325\nqos_map=off\n'; } > "$T/q3"
rm -f "$T/slots"; gen "$T/q3"; check "qos_map=off after rfc8325: no line (the last one wins)" "0 no" "$? $(grep -q '^qos_map_set=' "$T/o/sec-bcawl0" && echo yes || echo no)"
for bad in 'qos_map=1,2,3' 'qos_map=64,0,0,7,8,15,16,23,24,31,32,39,40,47,48,55,56,63' 'qos_map=46,8,0,7,8,15,16,23,24,31,32,39,40,47,48,55,56,63' \
	'qos_map=0,7,15,8,16,23,24,31,32,39,40,47,48,55,56,63' 'qos_map=0,7,8,15,16,23,24,31,32,39,40,47,48,55,56,64' 'qos_map=0,7,8,15,16,23,24,31,32,39,40,47,48,55,56,63,1' 'qos_map=fast'; do
	{ net 1 a sae password1 5gl 1; printf '%s\n' "$bad"; } > "$T/r"; rm -f "$T/slots"; gen "$T/r"
	check "refused: $bad (named)" "1 yes" "$? $(grep -q 'network 1: qos_map=' "$T/err" && echo yes || echo no)"
done
# 22 exceptions: one more than 802.11 allows (60 values)
{ net 1 a sae password1 5gl 1; printf 'qos_map=%s0,7,8,15,16,23,24,31,32,39,40,47,48,55,56,63\n' "$(for d in $(seq 0 21); do printf '%s,0,' $d; done)"; } > "$T/r"
rm -f "$T/slots"; gen "$T/r"; check "refused: qos_map= with 22 exceptions" 1 $?
{ printf 'radio=5gl\nwmm_vo=2,2,3,47\nwmm_be=3,4,6,0\ntxq_vi=1,7,15,3.0\ntxq_bk=7,15,1023,0\n'; net 1 a sae password1 5gl 1; } > "$T/q4"
rm -f "$T/slots"; gen "$T/q4"; check "wmm_<ac>= / txq_<ac>=: accepted" 0 $?
check "wmm_be -> wmm_ac_be_* (aifs cwmin cwmax txop_limit)" "yes yes yes yes" \
	"$(hdr_has bcawl0 wmm_ac_be_aifs=3) $(hdr_has bcawl0 wmm_ac_be_cwmin=4) $(hdr_has bcawl0 wmm_ac_be_cwmax=6) $(hdr_has bcawl0 wmm_ac_be_txop_limit=0)"
check "wmm_vo -> wmm_ac_vo_*; no wmm_ac_vi/bk lines" "yes 0" "$(hdr_has bcawl0 wmm_ac_vo_txop_limit=47) $(grep -c '^wmm_ac_\(vi\|bk\)_' "$T/o/hdr-bcawl0")"
check "txq_vi -> tx_queue_data1_*, txq_bk -> tx_queue_data3_*" "yes yes yes yes" \
	"$(hdr_has bcawl0 tx_queue_data1_burst=3.0) $(hdr_has bcawl0 tx_queue_data1_cwmin=7) $(hdr_has bcawl0 tx_queue_data3_aifs=7) $(hdr_has bcawl0 tx_queue_data3_cwmax=1023)"
check "EDCA lines are radio-wide: none in a BSS section, none on another radio" "0 0" \
	"$(cat "$T"/o/sec-bcawl0* | grep -c '^\(wmm_ac\|tx_queue\)_') $(cat "$T"/o/hdr-bcawl3 2>/dev/null | grep -c '^\(wmm_ac\|tx_queue\)_')"
conf_ok "wmm_<ac> / txq_<ac>"
for bad in wmm_be=1,4,10,0 wmm_be=3,11,10,0 wmm_be=3,4,16,0 wmm_be=3,4,10,65536 wmm_be=3,4,10 wmm_xx=3,4,10,0 \
	txq_be=0,15,63,0 txq_be=3,16,63,0 txq_be=3,63,15,0 txq_be=3,15,63,10.5 txq_be=3,15,63,1.25 txq_be=16,15,63,0; do
	{ printf 'radio=5gl\n%s\n' "$bad"; net 1 a sae password1 5gl 1; } > "$T/r"; rm -f "$T/slots"; gen "$T/r"
	check "refused: radio $bad (named)" "1 yes" "$? $(grep -q "radio 5gl: $bad refused" "$T/err" && echo yes || echo no)"
done
check "-F: feature qos_map 1, feature wmm 1" "1 1" "$($SH "$G" -F | awk '$2 == "qos_map" { print $3 }') $($SH "$G" -F | awk '$2 == "wmm" { print $3 }')"

# ---- [open-wifi AFC] 6 GHz power type (he_6ghz_reg_pwr_type), TPE values, AFC client ----
check "-F: feature reg_pwr_type 1, feature afc 0 (GT_BE98_AFC=0) / 1 (GT_BE98_AFC=1)" "1 0 1" \
	"$($SH "$G" -F | awk '$2 == "reg_pwr_type" { print $3 }') $(GT_BE98_AFC=0 $SH "$G" -F | awk '$2 == "afc" { print $3 }') $(GT_BE98_AFC=1 $SH "$G" -F | awk '$2 == "afc" { print $3 }')"
net 1 a sae password1 "6g 5gh" 1 > "$T/af0"
rm -f "$T/slots"; GT_BE98_AFC=0 gen "$T/af0" -c
check "AFC: no key: 6g writes he_6ghz_reg_pwr_type=0 (LPI, not the hostapd VLP default), 5gh none" "0 yes no" \
	"$? $(hdr_has bcawl2 he_6ghz_reg_pwr_type=0) $(grep -q '^he_6ghz_reg_pwr_type' "$T/o/hdr-bcawl1" && echo yes || echo no)"
check "AFC: the single-BSS 6 GHz config carries it" 1 "$(grep -c '^he_6ghz_reg_pwr_type=0$' "$T/o/bss-bcawl2.conf")"
{ printf 'radio=6g\nhe_6ghz_reg_pwr_type=2\nreg_def_cli_eirp_psd=-2\nreg_def_cli_eirp=36\nafcd_sock=/run/afcd.sock\n'; net 1 a sae password1 6g 1; } > "$T/af1"
rm -f "$T/slots"; GT_BE98_AFC=0 gen "$T/af1" -c; rc=$?
check "AFC: VLP + TPE values written, afc* ignored with a warning, never written (non-SP)" "0 yes yes yes 1 no" \
	"$rc $(hdr_has bcawl2 he_6ghz_reg_pwr_type=2) $(hdr_has bcawl2 reg_def_cli_eirp_psd=-2) $(hdr_has bcawl2 reg_def_cli_eirp=36) $(grep -c 'warning: radio 6g: afcd_sock ignored: AFC is used only with he_6ghz_reg_pwr_type=1 or 4' "$T/err") $(grep -q '^afc' "$T/o/hdr-bcawl2" && echo yes || echo no)"
conf_ok "AFC VLP"
{ printf 'radio=6g\nhe_6ghz_reg_pwr_type=1\n'; net 1 a sae password1 6g 1; } > "$T/af2"
rm -f "$T/slots"; GT_BE98_AFC=0 gen "$T/af2" -c; rc=$?
check "AFC: SP without a hostapd AFC client: refused, named" "1 1" "$rc $(grep -c 'he_6ghz_reg_pwr_type=1 (standard power) refused: the OS hostapd has no AFC client' "$T/err")"
rm -f "$T/slots"; GT_BE98_AFC=1 gen "$T/af2" -c; rc=$?
check "AFC: SP with the client but no AFC config: refused, the missing keys named" "1 1" \
	"$rc $(grep -c 'AFC needs afcd_sock afc_serial_number afc_cert_ids afc_linear_polygon|afc_radial_polygon' "$T/err")"
{ printf 'radio=6g\nhe_6ghz_reg_pwr_type=4\nafcd_sock=/run/afcd.sock\nafc_serial_number=SN0001\nafc_cert_ids=US_47_CFR_PART_15_SUBPART_E:CID000\nafc_location_type=0\nafc_linear_polygon=-122.984157:37.425056\nafc_major_axis=100\nafc_minor_axis=50\nafc_orientation=70\nafc_height=3.0\nafc_height_type=AGL\nafc_freq_range=5925-6425,6525-6875\nafc_op_class=131,132,133,134,136,137\n'; net 1 a sae password1 6g 1; } > "$T/af3"
rm -f "$T/slots"; GT_BE98_AFC=1 gen "$T/af3" -c; rc=$?
check "AFC: Indoor SP with the client and a full AFC config: accepted, every key written as given" "0 yes yes yes yes yes yes" \
	"$rc $(hdr_has bcawl2 he_6ghz_reg_pwr_type=4) $(hdr_has bcawl2 afcd_sock=/run/afcd.sock) $(hdr_has bcawl2 afc_cert_ids=US_47_CFR_PART_15_SUBPART_E:CID000) $(hdr_has bcawl2 afc_linear_polygon=-122.984157:37.425056) $(hdr_has bcawl2 afc_height=3.0) $(hdr_has bcawl2 afc_op_class=131,132,133,134,136,137)"
for bad in 'he_6ghz_reg_pwr_type=5' 'reg_def_cli_eirp_psd=128' 'afc_location_type=3' 'afcd_sock=run/afcd' 'afc_height=3m' 'afc_serial_number=a b' 'afc_bogus=1'; do
	{ printf 'radio=6g\n%s\n' "$bad"; net 1 a sae password1 6g 1; } > "$T/af4"
	rm -f "$T/slots"; GT_BE98_AFC=1 gen "$T/af4" -c; check "AFC: $bad refused" 1 $?
done
{ printf 'radio=5gh\nhe_6ghz_reg_pwr_type=0\n'; net 1 a sae password1 5gh 1; } > "$T/af5"
rm -f "$T/slots"; gen "$T/af5" -c; check "AFC: he_6ghz_reg_pwr_type on 5gh refused (6 GHz only)" "1 1" "$? $(grep -c 'radio 5gh: he_6ghz_reg_pwr_type / reg_\*_cli_\* / afc\* refused (6 GHz only)' "$T/err")"

# ---- [MSCS] mscs= (per network): hostapd ext_capa with Extended Capabilities bit 85 ----
{ net 1 a sae password1 "2g 5gl" 1; printf 'mscs=1\n'; net 2 b sae password2 "2g" 2; } > "$T/m1"
rm -f "$T/slots"; gen "$T/m1"; check "mscs=1: accepted" 0 $?
check "mscs=1 -> ext_capa bit 85 on both BSSes of the network, none on the other" "yes yes no" \
	"$(has bcawl3 'ext_capa=0000000000000000000020') $(has bcawl0 'ext_capa=0000000000000000000020') $(grep -l '^ext_capa=' "$T"/o/sec-bcawl3-* 2>/dev/null | wc -l | sed 's/^0$/no/;s/^[1-9].*/yes/')"
check "ext_capa in the single-BSS config (ADD bss_config)" "1" "$(grep -c '^ext_capa=0000000000000000000020$' "$T/o/bss-bcawl0.conf")"
conf_ok "mscs=1"
{ net 1 a sae password1 5gl 1; printf 'mscs=1\nmscs=0\n'; } > "$T/m2"
rm -f "$T/slots"; gen "$T/m2"; check "mscs=0 after mscs=1: no ext_capa line (the last one wins)" "0 no" "$? $(grep -q '^ext_capa=' "$T/o/sec-bcawl0" && echo yes || echo no)"
{ net 1 a sae password1 5gl 1; } > "$T/m3"
rm -f "$T/slots"; gen "$T/m3"; check "default: no ext_capa line" "0 no" "$? $(grep -q '^ext_capa=' "$T/o/sec-bcawl0" && echo yes || echo no)"
for bad in mscs=2 mscs=yes mscs=; do
	{ net 1 a sae password1 5gl 1; printf '%s\n' "$bad"; } > "$T/r"; rm -f "$T/slots"; gen "$T/r"
	check "refused: $bad (named)" "1 yes" "$? $(grep -q "network 1: $bad refused" "$T/err" && echo yes || echo no)"
done
check "-F: feature mscs 1" "1" "$($SH "$G" -F | awk '$2 == "mscs" { print $3 }')"

# ---- [SCS] scs= (per network): hostapd ext_capa with Extended Capabilities bit 54, alone and with mscs=1 ----
{ net 1 a sae password1 "2g 5gl" 1; printf 'scs=1\n'; net 2 b sae password2 "2g" 2; } > "$T/sc1"
rm -f "$T/slots"; gen "$T/sc1"; check "scs=1: accepted" 0 $?
check "scs=1 -> ext_capa bit 54 on both BSSes of the network, none on the other" "yes yes no" \
	"$(has bcawl3 'ext_capa=00000000000040') $(has bcawl0 'ext_capa=00000000000040') $(grep -l '^ext_capa=' "$T"/o/sec-bcawl3-* 2>/dev/null | wc -l | sed 's/^0$/no/;s/^[1-9].*/yes/')"
conf_ok "scs=1"
{ net 1 a sae password1 5gl 1; printf 'scs=1\nmscs=1\n'; } > "$T/sc2"
rm -f "$T/slots"; gen "$T/sc2"; check "scs=1 + mscs=1: ONE ext_capa line with both bits (hostapd keeps only the last line)" "0 1 yes" \
	"$? $(grep -c '^ext_capa=' "$T/o/sec-bcawl0") $(has bcawl0 'ext_capa=0000000000004000000020')"
conf_ok "scs=1 mscs=1"
{ net 1 a sae password1 5gl 1; printf 'scs=1\nscs=0\n'; } > "$T/sc3"
rm -f "$T/slots"; gen "$T/sc3"; check "scs=0 after scs=1: no ext_capa line (the last one wins)" "0 no" "$? $(grep -q '^ext_capa=' "$T/o/sec-bcawl0" && echo yes || echo no)"
for bad in scs=2 scs=on scs=; do
	{ net 1 a sae password1 5gl 1; printf '%s\n' "$bad"; } > "$T/r"; rm -f "$T/slots"; gen "$T/r"
	check "refused: $bad (named)" "1 yes" "$? $(grep -q "network 1: $bad refused" "$T/err" && echo yes || echo no)"
done
check "-F: feature scs 1" "1" "$($SH "$G" -F | awk '$2 == "scs" { print $3 }')"

# ---- [MU-EDCA] muedca_<ac>= (per radio): hostapd he_mu_edca_ac_<ac>_* ----
MUE='muedca_be=0,15,15,255\nmuedca_bk=7,4,10,8\nmuedca_vi=2,3,4,1\nmuedca_vo=2,2,3,1\n'
{ printf "radio=5gl\n$MUE"; net 1 a sae password1 "2g 5gl" 1; } > "$T/mu1"
rm -f "$T/slots"; gen "$T/mu1"; check "muedca_<ac>=: accepted" 0 $?
check "muedca_bk -> he_mu_edca_ac_bk_* with its ACI" "yes yes yes yes yes" \
	"$(hdr_has bcawl0 he_mu_edca_ac_bk_aifsn=7) $(hdr_has bcawl0 he_mu_edca_ac_bk_aci=1) $(hdr_has bcawl0 he_mu_edca_ac_bk_ecwmin=4) $(hdr_has bcawl0 he_mu_edca_ac_bk_ecwmax=10) $(hdr_has bcawl0 he_mu_edca_ac_bk_timer=8)"
check "muedca: five lines per AC on its radio, none on the other" "20 0" \
	"$(grep -c '^he_mu_edca_ac_' "$T/o/hdr-bcawl0") $(grep -c '^he_mu_edca_ac_' "$T/o/hdr-bcawl3")"
conf_ok "muedca_<ac>"
{ printf 'radio=5gl\nmuedca_be=0,15,15,255\nmuedca_vo=2,2,3,1\n'; net 1 a sae password1 5gl 1; } > "$T/mu2"
rm -f "$T/slots"; gen "$T/mu2"; check "muedca: two of the four refused, named" "1 1" "$? $(grep -c 'radio 5gl: muedca_be, .* all four needed (2 given)' "$T/err")"
{ printf "radio=5gl\nax=0\n$MUE"; net 1 a psk2 password1 5gl 1; } > "$T/mu3"
rm -f "$T/slots"; gen "$T/mu3"; check "muedca with ax=0: ignored with a warning, not written" "0 1 0" \
	"$? $(grep -c 'warning: radio 5gl: muedca_\*= ignored with ax=0' "$T/err") $(grep -c '^he_mu_edca' "$T/o/hdr-bcawl0")"
for bad in muedca_be=1,15,15,255 muedca_be=0,15,14,255 muedca_be=0,15,16,255 muedca_be=0,15,15,0 muedca_be=0,15,15,256 muedca_be=0,15,15 muedca_xx=0,15,15,255; do
	{ printf 'radio=5gl\n%s\n' "$bad"; net 1 a sae password1 5gl 1; } > "$T/r"; rm -f "$T/slots"; gen "$T/r"
	check "refused: radio $bad (named)" "1 yes" "$? $(grep -q "radio 5gl: $bad refused" "$T/err" && echo yes || echo no)"
done
check "-F: feature muedca 1" "1" "$($SH "$G" -F | awk '$2 == "muedca" { print $3 }')"

# ---- [DPP] Wi-Fi Easy Connect (network dpp=, dpp_akm=, dpp_pkex=): hostapd the
# configurator; plan dpp lines (gt-be98-wifi dpp_apply), DPP in wpa_key_mgmt ----
check "-F: feature dpp 1" "1" "$($SH "$G" -F | awk '$2 == "dpp" { print $3 }')"
rm -f "$T/slots"
{ net 1 w psk2sae password1 "2g 6g" 10; printf 'dpp=1\ndpp_akm=1\n'; } > "$T/dppn"
gen "$T/dppn"; check "dpp_akm=1: left out with a warning, the network runs and gives its password, no DPP login and no Connector" "0 1 0 psk-sae:0 psk-sae:0 " \
	"$? $(grep -c 'warning: network 1: dpp_akm=1 ignored' "$T/err") $(cat "$T"/o/sec-* | grep -c '^wpa_key_mgmt=.*DPP') $(awk '$1 == "dpp" { printf "%s:%s ", $4, $7 }' "$T/o/plan")"
export GT_BE98_GEN_DPP_AKM=1	# below: the option as it will be, for the tests only
rm -f "$T/slots"
{ net 1 w psk2sae 'pass word1' "2g 5gl 6g" 10; printf 'dpp=1\ndpp_akm=1\ndpp_pkex=Code1234\n'; net 2 x psk2 password2 5gl 20; printf 'dpp=1\n'; } > "$T/dpp"
gen "$T/dpp"; check "dpp=1 dpp_akm=1 on psk2sae, dpp=1 on psk2: accepted" 0 $?
dppl() { awk '$1 == "dpp" { printf "%s|", $0 }' "$T/o/plan"; }
check "dpp: one plan line per BSS, the 2.4 GHz BSS the bootstrap (anchor) of network 1, network 2's 5 GHz its own" \
	"dpp bcawl3 1 psk-sae-dpp 77 pass=7061737320776f726431 1 1 Code1234|dpp bcawl0 1 psk-sae-dpp 77 pass=7061737320776f726431 1 0 Code1234|dpp bcawl0-1 2 psk 78 pass=70617373776f726432 0 1 -|dpp bcawl2 1 psk-sae-dpp 77 pass=7061737320776f726431 1 0 Code1234|" "$(dppl)"
check "dpp_akm=1: DPP in wpa_key_mgmt (psk2sae 2.4 GHz, its pure-SAE 6 GHz BSS)" "yes yes" \
	"$(has bcawl3 'wpa_key_mgmt=WPA-PSK SAE DPP') $(has bcawl2 'wpa_key_mgmt=SAE DPP')"
check "dpp=1 without dpp_akm: no DPP AKM (network 2)" "yes" "$(has bcawl0-1 'wpa_key_mgmt=WPA-PSK')"
conf_ok "dpp=1 dpp_akm=1"
{ net 1 w sae password1 5gl 10; printf 'dpp=1\ndpp_akm=1\n'; } > "$T/dpp2"
rm -f "$T/slots"; gen "$T/dpp2"; check "dpp_akm=1 on sae: sae-dpp, SAE DPP" "0 dpp bcawl0 1 sae-dpp 77 pass=70617373776f726431 1 1 - yes" \
	"$? $(grep '^dpp ' "$T/o/plan") $(has bcawl0 'wpa_key_mgmt=SAE DPP')"
{ net 1 w psk2 0123456789abcdef0123456789abcdef0123456789abcdef0123456789ABCDEF 2g 10; printf 'dpp=1\n'; } > "$T/dpp3"
rm -f "$T/slots"; gen "$T/dpp3"; check "dpp=1 on psk2 with a raw 64-hex key: psk= (lower case)" "0 psk=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" \
	"$? $(awk '$1 == "dpp" { print $6 }' "$T/o/plan")"
net 1 w psk2sae password1 "2g 5gl" 10 > "$T/dpp0"
rm -f "$T/slots"; gen "$T/dpp0"; check "control: no dpp= key = no dpp line, no DPP AKM" "0 0 0" "$? $(grep -c '^dpp ' "$T/o/plan") $(cat "$T"/o/sec-* | grep -c 'DPP')"
dppref() {	# name expected-message list-lines
	dn=$1 dm=$2; shift 2
	printf '%s\n' "$@" > "$T/dr"
	rm -f "$T/slots"; gen "$T/dr"
	check "dpp refused: $dn" "1 yes" "$? $(grep -qF "$dm" "$T/err" && echo yes || echo no)"
}
dppref "owe" "dpp=1 refused with security owe" network=1 ssid=a security=owe bands=2g vlan=1 dpp=1
dppref "open" "dpp=1 refused with security open" network=1 ssid=a security=open bands=2g vlan=1 dpp=1
dppref "Enterprise" "dpp=1 refused with security wpa2-eap" network=1 ssid=a security=wpa2-eap radius_server=192.0.2.1 radius_secret=s bands=2g vlan=1 dpp=1
dppref "sae-ext" "dpp=1 refused with security sae-ext" network=1 ssid=a security=sae-ext passphrase=password1 bands=5gl vlan=1 dpp=1
dppref "dpp_akm on psk2" "dpp_akm=1 refused with security psk2" network=1 ssid=a security=psk2 passphrase=password1 bands=2g vlan=1 dpp=1 dpp_akm=1
dppref "dpp_akm without dpp" "dpp_akm=1 needs dpp=1" network=1 ssid=a security=sae passphrase=password1 bands=2g vlan=1 dpp_akm=1
unset GT_BE98_GEN_DPP_AKM
dppref "pkex without dpp" "dpp_pkex= needs dpp=1" network=1 ssid=a security=sae passphrase=password1 bands=2g vlan=1 dpp_pkex=Code1234
{ net 1 a sae password1 2g 1; printf 'dpp=1\ndpp_pkex=Code1234\n'; net 2 b sae password2 2g 2; printf 'dpp=1\ndpp_pkex=Code1234\n'; } > "$T/dppw"
dppref "one word on two networks" "is the code word of network 1 too" "$(cat "$T/dppw")"
rm -f "$T/slots"; gen "$T/dppw" -S; check "one word on two networks with -S: both run, the word stays with the first" "0 Code1234 - 0" "$? $(awk '$1 == "dpp" { printf "%s ", $9 }' "$T/o/plan")$(grep -c '^skipped' "$T/o/plan")"
dppref "pkex too short" "dpp_pkex= must be 8 to 64 letters and digits" network=1 ssid=a security=sae passphrase=password1 bands=2g vlan=1 dpp=1 dpp_pkex=short1
dppref "pkex with a space-free symbol" "dpp_pkex= must be 8 to 64 letters and digits" network=1 ssid=a security=sae passphrase=password1 bands=2g vlan=1 dpp=1 'dpp_pkex=Code;1234'
check "dpp refused: the PKEX code is never echoed" "0" "$(grep -c 'Code;1234' "$T/err")"
dppref "dpp=2" "network 1: dpp=2 refused" network=1 ssid=a security=sae passphrase=password1 bands=2g vlan=1 dpp=2
dppref "raw key on psk2sae" "dpp=1 with a raw 64-hex key needs security=psk2" network=1 ssid=a security=psk2sae passphrase=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef bands=2g vlan=1 dpp=1

if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED"; fi
exit $fail
