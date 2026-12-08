#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-wifi-steer (no device, no root):
#   sh test/gt-be98-wifi-steer-test.sh
# The plan is the real generator's (KV=1); hostapd_cli, iw, logger, sleep
# and the uptime clock are fakes:
#   hostapd_cli -p DIR -i IF raw CMD ...  per BSS: SHOW_NEIGHBOR prints its
#       own entry ($T/hap/IF.own) then the entries set on it ($T/hap/IF.db);
#       SET_NEIGHBOR / REMOVE_NEIGHBOR edit IF.db; STA <mac> prints
#       flags=$T/hap/sta.<mac>.flags (default [AUTH][ASSOC][AUTHORIZED]),
#       ext_capab=$T/hap/sta.<mac> and the lines of $T/hap/sta.<mac>.x
#       (AKMSuiteSelector=, supp_op_classes=: hostapd's own keys); GET_CONFIG
#       prints bssid= and the key_mgmt= of the generator's own bss-IF.conf
#       (hostapd's format: each name followed by a space); BSS_TM_REQ
#       answers OK; TRACK_STA_LIST prints $T/hap/IF.track; DENY_ACL
#       ADD_MAC/DEL_MAC/SHOW/CLEAR edit $T/hap/IF.deny. Every command is
#       logged to $T/cmds as "IF CMD ...". A BSS with $T/hap/IF.down does
#       not answer (not running)
#   iw dev IF station dump               prints $T/iw/IF
#   iw dev IF survey dump                prints $T/iw/IF.survey
# Each check is two-way: what must happen, and what must not.
set -u
here=$(cd "$(dirname "$0")" && pwd)
S="$here/../src/sbin/gt-be98-wifi-steer"
G="$here/../src/sbin/gt-be98-wifi-gen"
SH=${SH:-sh}
T=$(mktemp -d)
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
fail=0 n=0
check() {
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
mkdir -p "$T/bin" "$T/hap" "$T/iw" "$T/run/gt-be98-wifi/gen" "$T/confd"
export FAKE="$T" GT_BE98_RUN="$T/run" GT_BE98_CONFD="$T/confd" GT_BE98_UPTIME="$T/uptime" \
	GT_BE98_HOSTAPD_CLI="$T/bin/hostapd_cli" GT_BE98_IW="$T/bin/iw" GT_BE98_LOGGER="$T/bin/logger" \
	GT_BE98_SLEEP=true
cat > "$T/bin/hostapd_cli" <<'X'
#!/bin/sh
ifn=
while [ $# -gt 0 ]; do case $1 in -i) ifn=$2; shift 2 ;; -p) shift 2 ;; raw) shift; break ;; *) break ;; esac; done
[ -f "$FAKE/hap/$ifn.down" ] && { echo "Failed to connect to hostapd - wpa_ctrl_open: No such file or directory"; exit 255; }
echo "$ifn $*" >> "$FAKE/cmds"
db=$FAKE/hap/$ifn.db
touch "$db"
case "$1" in
SHOW_NEIGHBOR) cat "$FAKE/hap/$ifn.own" "$db" ;;
SET_NEIGHBOR) grep -v "^$2 " "$db" > "$db.n"; shift; echo "$*" >> "$db.n"; mv "$db.n" "$db"; echo OK ;;
REMOVE_NEIGHBOR) if grep -q "^$2 " "$db"; then grep -v "^$2 " "$db" > "$db.n"; mv "$db.n" "$db"; echo OK; else echo FAIL; fi ;;
STA) if [ -f "$FAKE/hap/sta.$2" ]; then echo "$2"; echo "flags=$(cat "$FAKE/hap/sta.$2.flags" 2>/dev/null || echo '[AUTH][ASSOC][AUTHORIZED]')"
	echo "ext_capab=$(cat "$FAKE/hap/sta.$2")"; cat "$FAKE/hap/sta.$2.x" 2>/dev/null; else echo FAIL; fi ;;
STA) ;;
GET_CONFIG) echo "bssid=$(awk -v i="$ifn" '$1 == "bss" && $3 == i { print $7 }' "$FAKE/run/gt-be98-wifi/gen/plan")"
	km=$(sed -n 's/^wpa_key_mgmt=//p' "$FAKE/run/gt-be98-wifi/gen/bss-$ifn.conf" 2>/dev/null)
	if [ -n "$km" ]; then echo wpa=2; printf 'key_mgmt='; for k in $km; do printf '%s ' "$k"; done; echo; else echo wpa=0; fi ;;
BSS_TM_REQ) echo OK ;;
TRACK_STA_LIST) cat "$FAKE/hap/$ifn.track" 2>/dev/null ;;
DENY_ACL) dl=$FAKE/hap/$ifn.deny; touch "$dl"
	case $2 in
	ADD_MAC) grep -qx "$3" "$dl" || echo "$3" >> "$dl"; echo OK ;;
	DEL_MAC) grep -vx "$3" "$dl" > "$dl.n"; mv "$dl.n" "$dl"; echo OK ;;
	SHOW) sed 's/$/ VLAN_ID=0/' "$dl" ;;
	CLEAR) : > "$dl"; echo OK ;;
	*) echo FAIL ;;
	esac ;;
*) echo "UNKNOWN COMMAND" ;;
esac
X
printf '#!/bin/sh\n[ "$1 $3 $4" = "dev station dump" ] && cat "$FAKE/iw/$2" 2>/dev/null\n[ "$1 $3 $4" = "dev survey dump" ] && cat "$FAKE/iw/$2.survey" 2>/dev/null\nexit 0\n' > "$T/bin/iw"
# logger -t TAG -- MSG
printf '#!/bin/sh\nshift 3\necho "$*" >> "$FAKE/log"\n' > "$T/bin/logger"
chmod +x "$T/bin/"*

# ---- the plan: network 1 kv steer on 2g 5gl 6g (psk2sae: WPA2+WPA3 on
# 2g/5gl, SAE only on 6g), network 2 kv (no steer) on 2g 5gl, network 3 no
# kv on 2g ----
M="2g=00:00:5e:00:53:a0 5gl=00:00:5e:00:53:a4 5gh=00:00:5e:00:53:a8 6g=00:00:5e:00:53:ac"
net() { printf 'network=%s\nssid=%s\nsecurity=%s\npassphrase=%s\nbands=%s\nvlan=%s\n' "$1" "$2" "${SEC:-sae}" "$3" "$4" "$5"; }
mkplan() {	# mkplan BANDS_OF_NETWORK_1
	{ SEC=psk2sae net 1 one password1 "$1" 1; printf 'kv=1\nsteer=1\n'; net 2 two password2 "2g 5gl" 2; printf 'kv=1\n'
	  net 3 three password3 2g 3; } > "$T/nets"
	GT_BE98_KV=1 $SH "$G" -n "$T/nets" -o "$T/run/gt-be98-wifi/gen" -s "$T/slots" -m "$M" 2> "$T/generr"
}
mkplan "2g 5gl 6g"; check "the generator's plan: kv 1 1 and kv 2 0" "0 kv 1 1|kv 2 0" \
	"$? $(grep '^kv ' "$T/run/gt-be98-wifi/gen/plan" | tr '\n' '|' | sed 's/|$//')"
P=$T/run/gt-be98-wifi/gen/plan
bss() { awk -v n="$1" -v d="$2" '$1 == "bss" && $5 == n && $2 == d { print $3 }' "$P"; }	# ifname of net $1 on radio $2
bid() { awk -v i="$1" '$1 == "bss" && $3 == i { print $7 }' "$P"; }
A2=$(bss 1 bcawl3) A5=$(bss 1 bcawl0) A6=$(bss 1 bcawl2) B2=$(bss 2 bcawl3) B5=$(bss 2 bcawl0) C2=$(bss 3 bcawl3)
check "the BSSes: net 1 on 3 radios, net 2 on 2, net 3 on 1" "bcawl3 bcawl0 bcawl2 bcawl3-1 bcawl0-1 bcawl3-2" "$A2 $A5 $A6 $B2 $B5 $C2"
# each BSS's own entry, as hostapd prints it (bssid_info 0x0000008f;
# 2g op 81 ch 1 phy 7, 5gl op 128 ch 36 phy 9 + a wide-bandwidth subelement,
# 6g op 131 ch 37 phy 14)
hx() { echo "$1" | tr -d ':'; }
ssidhex() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
own() {	# own IF SSID OPCHPHY [SUB]
	echo "$(bid "$1") ssid=$(ssidhex "$2") nr=$(hx "$(bid "$1")")8f000000$3${4:-}" > "$T/hap/$1.own"
}
own "$A2" one 510107; own "$A5" one 802409 0603002a00; own "$A6" one 83250e
own "$B2" two 510107; own "$B5" two 802409; own "$C2" three 510107
I6=$(bid "$A6")	# kept: the 6g BSS leaves the plan in 3.

tick() { t=$(( $(cat "$T/uptime" 2>/dev/null | cut -d. -f1) + 5 )); echo "$t.00 1.00" > "$T/uptime"; : > "$T/cmds"; $SH "$S" once; }
echo "100.00 1.00" > "$T/uptime"
db() { cut -d' ' -f1 "$T/hap/$1.db" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
srt() { for x in "$@"; do echo "$x"; done | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }

# ---- 1. neighbour sync ----
tick
check "sync: 8 SET_NEIGHBOR (net 1: 3 x 2 siblings, net 2: 2 x 1), all OK, none on net 3" "8 8 0" \
	"$(grep -c ' SET_NEIGHBOR ' "$T/cmds") $(grep -c '^NBR set .* rc=OK$' "$T/log") $(grep -c "^$C2 SET_NEIGHBOR" "$T/cmds")"
check "sync: $A2 holds exactly its siblings $A5 $A6" "$(srt "$(bid "$A5")" "$(bid "$A6")")" "$(db "$A2")"
check "sync: $A6 holds exactly $A2 $A5" "$(srt "$(bid "$A2")" "$(bid "$A5")")" "$(db "$A6")"
check "sync: $B2 holds exactly $B5 (never network 1's)" "$(bid "$B5")" "$(db "$B2")"
check "sync: $C2 (kv=0) holds nothing" "" "$(db "$C2")"
check "sync: the entry is the sibling's own, verbatim (ssid + nr)" \
	"$(cut -d' ' -f1-3 "$T/hap/$A5.own")" "$(grep "^$(bid "$A5") " "$T/hap/$A2.db")"
tick
check "sync again: nothing written (the entries are there)" "0 0" "$(grep -c '_NEIGHBOR [0-9a-f]' "$T/cmds") $(grep -c ' REMOVE_NEIGHBOR' "$T/cmds")"
# a changed nr (a channel change of 6g): written again to its 2 siblings only
own "$A6" one 83450e
tick
check "sync: a sibling's changed nr is written again, to its two siblings only" \
	"$(srt "$A2 SET_NEIGHBOR $(bid "$A6")" "$A5 SET_NEIGHBOR $(bid "$A6")")" \
	"$(grep ' SET_NEIGHBOR ' "$T/cmds" | cut -d' ' -f1-3 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
# a BSS not running: skipped (no entry from it, none to it), no error
touch "$T/hap/$B5.down"; tick
check "sync: a BSS not answering: nothing written, nothing removed" "0" "$(grep -c '_NEIGHBOR [0-9a-f]' "$T/cmds")"
rm -f "$T/hap/$B5.down"
: > "$T/log"

# ---- 2. steering ----
# stations: RFC 7042 documentation MACs
SA=00:00:5e:00:53:1a SB=00:00:5e:00:53:1b SC=00:00:5e:00:53:1c SD=00:00:5e:00:53:1d SE=00:00:5e:00:53:1e SF=00:00:5e:00:53:1f
SG=00:00:5e:00:53:2a SX=00:00:5e:00:53:2b SI=00:00:5e:00:53:2c SJ=00:00:5e:00:53:2d SK=00:00:5e:00:53:2e
sta() {	# sta MAC SIGNAL RXBYTES TXBYTES
	printf 'Station %s (on x)\n\tinactive time:\t10 ms\n\trx bytes:\t%s\n\trx packets:\t10\n\ttx bytes:\t%s\n\ttx packets:\t10\n\tsignal:  \t%s [%s, %s] dBm\n\tsignal avg:\t%s [%s, %s] dBm\n' \
		"$1" "$3" "$4" "$(($2 + 1))" "$(($2 + 1))" "$(($2 + 1))" "$2" "$2" "$2"
}
# BSS transition: octet 2 bit 3; B: every bit of octet 2 but bit 3
for m in $SA $SC $SD $SE $SF $SG $SX $SI $SJ $SK; do echo 000008 > "$T/hap/sta.$m"; done
echo 0000f7 > "$T/hap/sta.$SB"
# what each one associated with (hostapd STA's own keys). SA SE SJ SK: SAE +
# PMF, no Supported Operating Classes (unknown band: allowed). SG: WPA2-PSK
# (with PMF) on a 2.4/5/6 GHz client. SX: SAE, 2.4 GHz only (81..84 and the
# 130 delimiter). SI: SAE, 2.4 + 5 GHz (115, 116), no 6 GHz class
for m in $SA $SE $SG $SX $SI $SJ $SK; do echo '[AUTH][ASSOC][AUTHORIZED][MFP]' > "$T/hap/sta.$m.flags"; done
for m in $SA $SE $SJ $SK; do echo 'AKMSuiteSelector=00-0f-ac-8' > "$T/hap/sta.$m.x"; done
printf 'AKMSuiteSelector=00-0f-ac-2\nsupp_op_classes=51517375808183\n' > "$T/hap/sta.$SG.x"
printf 'AKMSuiteSelector=00-0f-ac-8\nsupp_op_classes=515152535482\n' > "$T/hap/sta.$SX.x"
printf 'AKMSuiteSelector=00-0f-ac-8\nsupp_op_classes=51517374\n' > "$T/hap/sta.$SI.x"
RXF=1000 FN=0 GON=$A2 ION=$A2
fill() {	# the station dumps of one sample; F's traffic grows 100 kB per sample
	RXF=$((RXF + 100000)) FN=$((FN + 1))
	# J: -59 -66 -64 then -64 (within the hysteresis once counting, below -62 to start one); K: -59 -68 alternating
	case $FN in 1) sj=-59 ;; 2) sj=-66 ;; *) sj=${SJV:--64} ;; esac
	sk=-59; [ $((FN % 2)) = 0 ] && sk=-68
	{ sta $SA -50 1000 1000; sta $SB -50 1000 1000; sta $SC -68 1000 1000; sta $SX -50 1000 1000
	  sta $SJ "$sj" 1000 1000; sta $SK "$sk" 1000 1000
	  [ "$GON" = "$A2" ] && sta $SG -50 1000 1000; [ "$ION" = "$A2" ] && sta $SI -50 1000 1000; } > "$T/iw/$A2"
	sta $SD -40 1000 1000 > "$T/iw/$B2"
	{ sta $SE -75 5000 5000; sta $SF -75 "$RXF" 1000
	  [ "$GON" = "$A5" ] && sta $SG -50 1000 1000; [ "$ION" = "$A5" ] && sta $SI -50 1000 1000; } > "$T/iw/$A5"
}
reqs() { grep -c " BSS_TM_REQ $1" "$T/cmds"; }
fill; tick; s1="$(reqs $SA)"; fill; tick; s2="$(reqs $SA)"
check "upgrade: strong 2.4 GHz BTM station: no request after 1 and 2 samples" "0 0" "$s1 $s2"
fill; tick
check "upgrade: exactly one request at the 3rd sample" "1" "$(reqs $SA)"
want="$A2 BSS_TM_REQ $SA pref=1 abridged=1 valid_int=255 neighbor=$(bid "$A5"),0x0000008f,128,36,9,0301ff0603002a00 neighbor=$(bid "$A6"),0x0000008f,131,69,14,0301fe"
check "upgrade: the request (5gl then 6g, hostapd's own bssid_info/op class/channel/PHY, preference 255/254)" "$want" "$(grep " BSS_TM_REQ $SA" "$T/cmds")"
check "upgrade: one STEER line, stable format" "STEER kind=upgrade if=$A2 sta=$SA rssi=-50 n=3 target=$(bid "$A5") excl=- rc=OK" "$(grep "^STEER .*sta=$SA" "$T/log")"
check "upgrade: the non-BTM station B: no request, one STEER-SKIP no-btm" "0 STEER-SKIP reason=no-btm kind=upgrade if=$A2 sta=$SB rssi=-50 n=3" \
	"$(reqs $SB) $(grep "sta=$SB" "$T/log")"
check "upgrade: station C at -68 dBm (below -62): never counted" "0 0" "$(reqs $SC) $(grep -c "sta=$SC" "$T/log")"
check "steer=0 network 2: its strong BTM station D is never asked" "0 0" "$(grep -c "BSS_TM_REQ $SD" "$T/cmds") $(grep -c "sta=$SD" "$T/log")"
# capability: the station's band (Supported Operating Classes) and security (AKM)
want="$A2 BSS_TM_REQ $SG pref=1 abridged=1 valid_int=255 neighbor=$(bid "$A5"),0x0000008f,128,36,9,0301ff0603002a00"
check "6 GHz WPA3-only: a WPA2-PSK station (PMF on, 6 GHz capable) is offered 5 GHz only" "$want" "$(grep " BSS_TM_REQ $SG" "$T/cmds")"
check "6 GHz WPA3-only: its STEER line names the 6 GHz BSS excluded (6g-wpa3)" \
	"STEER kind=upgrade if=$A2 sta=$SG rssi=-50 n=3 target=$(bid "$A5") excl=$I6:6g-wpa3 rc=OK" "$(grep "^STEER .*sta=$SG" "$T/log")"
check "single-band: a 2.4 GHz-only station (classes 81..84, the 130 delimiter skipped): no request, one STEER-SKIP" \
	"0 STEER-SKIP reason=single-band kind=upgrade if=$A2 sta=$SX rssi=-50 n=3 excl=$(bid "$A5"):band,$I6:band" "$(reqs $SX) $(grep "sta=$SX" "$T/log")"
want="$A2 BSS_TM_REQ $SI pref=1 abridged=1 valid_int=255 neighbor=$(bid "$A5"),0x0000008f,128,36,9,0301ff0603002a00"
check "band: a 2.4 + 5 GHz station (no 6 GHz class) is offered 5 GHz only, 6g excluded as band" \
	"$want|excl=$I6:band" "$(grep " BSS_TM_REQ $SI" "$T/cmds")|$(grep "^STEER .*sta=$SI" "$T/log" | grep -o 'excl=[^ ]*')"
check "hysteresis: J at -59 -66 -64 (the count goes on within 5 dB of -62) is asked at the 3rd sample" "1" "$(reqs $SJ)"
check "hysteresis control: K at -59 -68 -59 (below -67 resets it) is not" "0 0" "$(reqs $SK) $(grep -c "sta=$SK" "$T/log")"
check "assist: weak idle E (5gl): not yet at the 3rd sample (the 1st set its byte baseline)" "0" "$(reqs $SE)"
GON=$A5	# G follows its request; A, I and J stay where they are
fill; tick
check "assist: weak idle E: one request at the 4th sample (3 idle intervals)" "1" "$(reqs $SE)"
want="$A5 BSS_TM_REQ $SE pref=1 valid_int=255 neighbor=$(bid "$A2"),0x0000008f,81,1,7,0301ff neighbor=$(bid "$A6"),0x0000008f,131,69,14,0301fe"
check "assist: the request lists the siblings, 2.4 GHz preferred, not abridged" "$want" "$(grep " BSS_TM_REQ $SE" "$T/cmds")"
check "assist: the STEER line" "STEER kind=assist if=$A5 sta=$SE rssi=-75 n=3 target=$(bid "$A2") excl=- rc=OK" "$(grep "^STEER .*sta=$SE" "$T/log")"
check "assist: weak but busy F (160 kbit/s > 20): never asked" "0 0" "$(reqs $SF) $(grep -c "sta=$SF" "$T/log")"
check "outcome: nothing said before VERIFY (10 s)" "0" "$(grep -c '^STEER-RESULT' "$T/log")"
# cooldown: A keeps its strong signal: samples 5..7 meet the policy again
fill; tick
check "outcome at +10 s: G moved to 5 GHz; A, I, J stayed (refused, 1st)" \
	"STEER-RESULT result=moved kind=upgrade if=$A2 sta=$SG to=$A5 refusals=0|1 1 1" \
	"$(grep "^STEER-RESULT .*sta=$SG" "$T/log")|$(grep -c "^STEER-RESULT result=refused kind=upgrade if=$A2 sta=$SA to=- refusals=1$" "$T/log") $(grep -c "result=refused.*sta=$SI .*refusals=1$" "$T/log") $(grep -c "result=refused.*sta=$SJ .*refusals=1$" "$T/log")"
fill; tick; c1=$(reqs $SA); fill; tick; c2=$(reqs $SA)
check "cooldown: no second request to A within 300 s" "0 0" "$c1 $c2"
check "cooldown: said once (STEER-SKIP reason=cooldown), the no-btm skip of B not repeated" "1 1" \
	"$(grep -c "^STEER-SKIP reason=cooldown kind=upgrade if=$A2 sta=$SA " "$T/log") $(grep -c "reason=no-btm.*sta=$SB" "$T/log")"
check "outcome: E stayed on its BSS after the assist: refused once; G (on 5 GHz, -50) never asked again" "1 1" \
	"$(grep -c "result=refused kind=assist if=$A5 sta=$SE .*refusals=1$" "$T/log") $(grep -c "^STEER .*sta=$SG" "$T/log")"
for i in 1 2 3 4 5 6 7 8 9 10; do fill; tick; done
check "cooldown: still nothing for A at +80 s" "1" "$(grep -c "^STEER .*sta=$SA" "$T/log")"
# control: once the 300 s passed, A is asked again (its 2nd chance); I too, and
# I follows this time (it moves at the sample its request goes out)
echo "$(( $(cut -d. -f1 "$T/uptime") + 300 )).00 1.00" > "$T/uptime"
for i in 1 2 3; do fill; tick; [ "$(reqs $SI)" = 1 ] && ION=$A5; done
check "cooldown control: after 300 s A is asked again (2 STEER lines)" "2" "$(grep -c "^STEER .*sta=$SA" "$T/log")"
fill; tick; fill; tick
check "refusals: A stayed again (2nd consecutive refusal); I moved this time (its count starts again)" "1 1 no" \
	"$(grep -c "result=refused.*sta=$SA .*refusals=2$" "$T/log") $(grep -c "result=moved.*sta=$SI .*refusals=0$" "$T/log") $([ -f "$T/run/gt-be98-wifi-steer/r.$SI" ] && echo yes || echo no)"
echo "$(( $(cut -d. -f1 "$T/uptime") + 300 )).00 1.00" > "$T/uptime"
SJV=-50	# J (refused once) turns strong
: > "$T/cmds.a"; l0=$(grep -c . "$T/log"); for i in 1 2 3 4 5 6; do fill; tick; cat "$T/cmds" >> "$T/cmds.a"; done
check "refused twice: A is never asked again (no request in 6 samples past the cooldown), said once" "0 2 1" \
	"$(grep -c " BSS_TM_REQ $SA" "$T/cmds.a") $(grep -c "^STEER .*sta=$SA" "$T/log") $(tail -n +$((l0 + 1)) "$T/log" | grep -c "^STEER-SKIP reason=refused kind=upgrade if=$A2 sta=$SA ")"
check "refused twice control: J, refused once, is asked again once strong (the rule bites at 2, per station)" "1" "$(grep -c " BSS_TM_REQ $SJ" "$T/cmds.a")"
check "never a disconnect: no DEAUTHENTICATE/DISASSOCIATE/disassoc_imminent anywhere" "0" \
	"$(cat "$T/cmds" "$T/cmds.a" "$T/log" | grep -ciE 'deauth|disassoc')"

# ---- 2b. load (bsd's bandwidth-utilisation rule): a busy 5gl channel moves
# the station taking the largest share of the air to a quieter sibling ----
: > "$T/log"; : > "$T/cmds.a"
SL1=00:00:5e:00:53:3a SL2=00:00:5e:00:53:3b
for m in $SL1 $SL2; do echo 000008 > "$T/hap/sta.$m"; echo '[AUTH][ASSOC][AUTHORIZED][MFP]' > "$T/hap/sta.$m.flags"; echo 'AKMSuiteSelector=00-0f-ac-8' > "$T/hap/sta.$m.x"; done
stl() { sta "$1" "$2" "$3" "$4"; printf '\ttx bitrate:\t%s MBit/s VHT-MCS 9\n' "$5"; }
SV=0 L1=0 L2=0 BU5=90
surv() {	# one pass of cumulative channel counters: 5gl busy BU5 %, 2.4 50 %, 6g 10 %
	SV=$((SV + 5000))
	for x in "$A2:50" "$A5:$BU5" "$A6:10"; do
		eval "c=\${CB_${x%%:*}:-0}"; c=$((c + ${x#*:} * 50)); eval "CB_${x%%:*}=$c"
		printf 'Survey data from %s\n\tfrequency:\t\t\t5180 MHz [in use]\n\tnoise:\t\t\t\t-92 dBm\n\tchannel active time:\t\t%s ms\n\tchannel busy time:\t\t%s ms\n\tchannel receive time:\t\t1 ms\nSurvey data from %s\n\tfrequency:\t\t\t5200 MHz\n\tchannel active time:\t\t77 ms\n\tchannel busy time:\t\t77 ms\n' \
			"${x%%:*}" "$SV" "$c" "${x%%:*}" > "$T/iw/${x%%:*}.survey"
	done
}
lfill() {	# SL1: 8 Mbit/s at 50 Mbit/s (16 % of the air), SL2: 2 Mbit/s (4 %)
	fill; surv; L1=$((L1 + 5000000)) L2=$((L2 + 1250000))
	{ stl $SL1 -55 "$L1" 1000 50.0; stl $SL2 -55 "$L2" 1000 50.0; } >> "$T/iw/$A5"
}
for i in 1 2 3; do lfill; tick; cat "$T/cmds" >> "$T/cmds.a"; done
check "load: no request in the 3 samples that make 2 busy intervals" "0" "$(grep -c " BSS_TM_REQ $SL1" "$T/cmds.a")"
lfill; tick
want="$A5 BSS_TM_REQ $SL1 pref=1 abridged=1 valid_int=255 neighbor=$I6,0x0000008f,131,69,14,0301ff neighbor=$(bid "$A2"),0x0000008f,81,1,7,0301fe"
check "load: the 3rd busy interval (90 %): one request for SL1, 6g (10 %) then 2.4 (50 %)" "$want" "$(grep " BSS_TM_REQ $SL1" "$T/cmds")"
check "load: the STEER line (util, share of the air)" "STEER kind=load if=$A5 sta=$SL1 rssi=-55 n=3 util=90 air=16 target=$I6 excl=- rc=OK" "$(grep "^STEER kind=load" "$T/log")"
check "load control: SL2 (4 % of the air) never asked; 2.4 (50 %) and 6g never load-steer" "0 0" \
	"$(grep -c "BSS_TM_REQ $SL2" "$T/cmds") $(grep -c "kind=load if=$A2\|kind=load if=$A6" "$T/log")"
: > "$T/cmds.a"; for i in 1 2 3; do lfill; tick; cat "$T/cmds" >> "$T/cmds.a"; done
check "load: 3 more busy samples: SL1 in its cooldown, said once, no other request" "0 1 0" \
	"$(grep -c " BSS_TM_REQ $SL1" "$T/cmds.a") $(grep -c "^STEER-SKIP reason=cooldown kind=load if=$A5 sta=$SL1 " "$T/log") $(grep -c "BSS_TM_REQ $SL2" "$T/cmds.a")"
BU5=60; : > "$T/cmds.a"; l0=$(grep -c . "$T/log")
for i in 1 2 3 4; do lfill; tick; cat "$T/cmds" >> "$T/cmds.a"; done
check "load control: 5gl at 60 % (< 80): no load decision" "0" "$(tail -n +$((l0 + 1)) "$T/log" | grep -c 'kind=load')"
rm -f "$T"/iw/*.survey

# ---- 2c. band steering by silence: 2.4 GHz stays silent to a station heard
# on 5/6 GHz (DENY_ACL), bounded, with bsd's bounce detection ----
: > "$T/log"
HA=00:00:5e:00:53:4a HB=00:00:5e:00:53:4b HC=00:00:5e:00:53:4c HD=00:00:5e:00:53:4d
hfill() { fill; sta $HC -70 1000 1000 >> "$T/iw/$A2"; [ "${HAON:-}" = 1 ] && sta $HA -50 1000 1000 >> "$T/iw/$A5"; return 0; }
# A heard on 5gl at -60, 2 s ago; B at -90 (too weak); C heard but associated
# on 2.4; D heard on 6g with no signal (0: unknown, taken)
printf '%s 2 -60\n%s 1 -90\n%s 3 -55\n' $HA $HB $HC > "$T/hap/$A5.track"
printf '%s 4 0\n' $HD > "$T/hap/$A6.track"
hfill; tick
check "hold: A and D put on the 2.4 GHz deny list, B (-90) and C (associated) not" "$(srt $HA $HD)" "$(srt $(cat "$T/hap/$A2.deny"))"
check "hold: the STEER-HOLD lines (signal, where it was heard)" \
	"STEER-HOLD hold if=$A2 sta=$HA rssi=-60 on=$A5 rc=OK|STEER-HOLD hold if=$A2 sta=$HD rssi=- on=$A6 rc=OK" \
	"$(grep "^STEER-HOLD hold" "$T/log" | LC_ALL=C sort | tr '\n' '|' | sed 's/|$//')"
check "hold control: nothing on the 5/6 GHz BSSes' lists, nothing on network 2's 2.4 GHz" "0 0 0" \
	"$(cat "$T/hap/$A5.deny" "$T/hap/$A6.deny" 2>/dev/null | wc -l | tr -d ' ') $(grep -c "^$B2 DENY_ACL ADD" "$T/cmds") $(grep -c "DENY_ACL ADD_MAC $HC" "$T/cmds")"
hfill; tick
check "hold: held stations are not added again" "0" "$(grep -c 'DENY_ACL ADD_MAC' "$T/cmds")"
HAON=1; hfill; tick
check "release: A joins 5gl: released (joined), off the list" "1 no" \
	"$(grep -c "^STEER-HOLD release reason=joined if=$A2 sta=$HA held=10 rc=OK" "$T/log") $(grep -qx $HA "$T/hap/$A2.deny" && echo yes || echo no)"
check "release control: A associated is never held again" "0" "$(grep -c "DENY_ACL ADD_MAC $HA" "$T/cmds")"
# hostapd restarted (its list empty): the record goes, D is held again
: > "$T/hap/$A2.deny"; hfill; tick
check "hostapd lost the list: D held again (one ADD)" "1 yes" "$(grep -c "DENY_ACL ADD_MAC $HD" "$T/cmds") $(grep -qx $HD "$T/hap/$A2.deny" && echo yes || echo no)"
# D, still heard, never joins: released after 30 s, held again, released
# again within 60 s: a bounce, left alone for 180 s
for i in 1 2 3 4 5 6; do hfill; tick; done
check "timeout: D released after 30 s (one timeout), held again at once" "1 1" \
	"$(grep -c "^STEER-HOLD release reason=timeout if=$A2 sta=$HD held=30 " "$T/log") $(grep -qx $HD "$T/hap/$A2.deny" && echo 1 || echo 0)"
for i in 1 2 3 4 5 6; do hfill; tick; done
check "bounce: 2nd timeout within 60 s: dwell 180 s, off the list" "2 1 no" \
	"$(grep -c "release reason=timeout if=$A2 sta=$HD" "$T/log") $(grep -c "^STEER-HOLD dwell if=$A2 sta=$HD bounces=2 " "$T/log") $(grep -qx $HD "$T/hap/$A2.deny" && echo yes || echo no)"
: > "$T/cmds.a"; for i in 1 2 3 4 5 6; do hfill; tick; cat "$T/cmds" >> "$T/cmds.a"; done
check "bounce: not held during the dwell" "0" "$(grep -c "DENY_ACL ADD_MAC $HD" "$T/cmds.a")"
echo "$(( $(cut -d. -f1 "$T/uptime") + 180 )).00 1.00" > "$T/uptime"; hfill; tick
check "bounce control: held again after the dwell" "1" "$(grep -c "DENY_ACL ADD_MAC $HD" "$T/cmds")"
: > "$T/hap/$A6.track"; hfill; tick
check "release: D no longer heard on 5/6 GHz (unseen)" "1 no" \
	"$(grep -c "^STEER-HOLD release reason=unseen if=$A2 sta=$HD " "$T/log") $(grep -qx $HD "$T/hap/$A2.deny" && echo yes || echo no)"
check "never a disconnect of an associated station: no DENY_ACL ADD of C; no deauth/disassoc" "0 0" \
	"$(grep -c "ADD_MAC $HC" "$T/cmds.a" "$T/cmds" | awk -F: '{ s += $2 } END { print s }') $(cat "$T/cmds" "$T/cmds.a" | grep -ciE 'deauth|disassoc')"
# run: a list left by an instance that died is cleared when run starts
printf '%s 2 -60\n' $HB > "$T/hap/$A5.track"; echo $HB > "$T/hap/$A2.deny"; echo 1 > "$T/run/gt-be98-wifi-steer.pid"; : > "$T/log"
timeout 10 $SH "$S" run; r=$?
check "run: a leftover 2.4 GHz deny list is cleared at start (and the run exits: pid file)" "0 1 0" \
	"$r $(grep -c "^STEER-HOLD clear if=$A2 sta=$HB rc=OK" "$T/log") $(wc -l < "$T/hap/$A2.deny" | tr -d ' ')"
rm -f "$T/hap/$A5.track" "$T/hap/$A6.track" "$T/run/gt-be98-wifi-steer.pid"

# ---- 2d. blocked clients (block= of the list: the generator's deny-<if>,
# lane clients) share the deny list: never cleared, held nor released ----
BK=00:00:5e:00:53:5b
grep -c . "$T/run/gt-be98-wifi/gen/deny-$A2" > "$T/x" 2>&1; check "blocked: the generator wrote an empty deny-$A2" "0" "$(cat "$T/x")"
echo $BK > "$T/run/gt-be98-wifi/gen/deny-$A2"
printf '%s\n%s\n' $BK $HB > "$T/hap/$A2.deny"; echo 1 > "$T/run/gt-be98-wifi-steer.pid"; : > "$T/log"
timeout 10 $SH "$S" run
check "blocked: run clears the leftover hold, keeps the blocked client" "$BK 1 0" \
	"$(cat "$T/hap/$A2.deny") $(grep -c "^STEER-HOLD clear if=$A2 sta=$HB " "$T/log") $(grep -c "sta=$BK" "$T/log")"
rm -f "$T/run/gt-be98-wifi-steer.pid"
printf '%s 2 -60\n' $BK > "$T/hap/$A5.track"; : > "$T/log"; fill; tick
check "blocked: heard on 5 GHz: never held (no ADD, no STEER-HOLD), still denied" "0 0 $BK" \
	"$(grep -c "DENY_ACL ADD_MAC $BK" "$T/cmds") $(grep -c "sta=$BK" "$T/log") $(cat "$T/hap/$A2.deny")"
# a station held, then blocked: its release leaves it on the list
rm -f "$T/run/gt-be98-wifi/gen/deny-$A2"; : > "$T/hap/$A2.deny"; fill; tick
echo $BK > "$T/run/gt-be98-wifi/gen/deny-$A2"; : > "$T/hap/$A5.track"; : > "$T/log"; fill; tick
check "blocked: a hold released (unseen) after the block: rc=blocked, no DEL, still denied" "1 0 $BK" \
	"$(grep -c "^STEER-HOLD release reason=unseen if=$A2 sta=$BK .* rc=blocked" "$T/log") $(grep -c "DEL_MAC $BK" "$T/cmds") $(cat "$T/hap/$A2.deny")"
: > "$T/run/gt-be98-wifi/gen/deny-$A2"; : > "$T/hap/$A2.deny"; rm -f "$T/hap/$A5.track"

# ---- 2e. move MAC BAND (the web UI's Clients page): one BTM request ----
MV=00:00:5e:00:53:6a MP=00:00:5e:00:53:6b MN=00:00:5e:00:53:6c
echo 000008 > "$T/hap/sta.$MV"; echo '[AUTH][ASSOC][AUTHORIZED][MFP]' > "$T/hap/sta.$MV.flags"; echo 'AKMSuiteSelector=00-0f-ac-8' > "$T/hap/sta.$MV.x"
echo 000008 > "$T/hap/sta.$MP"; echo 'AKMSuiteSelector=00-0f-ac-2' > "$T/hap/sta.$MP.x"
echo 000000 > "$T/hap/sta.$MN"; echo 'AKMSuiteSelector=00-0f-ac-8' > "$T/hap/sta.$MN.x"
: > "$T/cmds"; : > "$T/log"
r=$($SH "$S" move $(echo $MV | tr a-f A-F) 6g); c=$?
check "move: SAE + PMF station to 6g: OK, one request from its BSS to the 6g BSS alone" \
	"0 OK $I6|$A2 BSS_TM_REQ $MV pref=1 abridged=1 valid_int=255 neighbor=$I6,0x0000008f,131,69,14,0301ff" \
	"$c $r|$(grep "BSS_TM_REQ" "$T/cmds")"
check "move: the STEER kind=manual line" "STEER kind=manual if=$A2 sta=$MV band=6g target=$I6 rc=OK" "$(grep "kind=manual" "$T/log")"
: > "$T/cmds"
mv_rc() { local o; o=$($SH "$S" move "$@"); echo "$o $?"; }
check "move: WPA2-PSK station to 6g refused (6g-wpa3), no request" "ERR 6g-wpa3 1 0" "$(mv_rc $MP 6g) $(grep -c BSS_TM_REQ "$T/cmds")"
check "move: no BSS Transition capability" "ERR no-btm 1" "$(mv_rc $MN 5gl)"
check "move: already on that band" "ERR same-band 1" "$(mv_rc $MV 2g)"
check "move: the network has no 5gh BSS" "ERR no-target 1" "$(mv_rc $MV 5gh)"
check "move: a station not associated" "ERR not-associated 1" "$(mv_rc 00:00:5e:00:53:6f 5gl)"
check "move: bad arguments: exit 2" "ERR usage 2|ERR usage 2" "$(mv_rc $MV 7g)|$(mv_rc nomac 5gl)"
check "move control: no request for the refused moves" "0" "$(grep -c BSS_TM_REQ "$T/cmds")"
rm -f "$T"/hap/sta.$MV* "$T"/hap/sta.$MP* "$T"/hap/sta.$MN*

# ---- 3. a BSS leaves the network: its entries are removed from the siblings ----
: > "$T/log"
mkplan "2g 5gl"
tick
check "remove: network 1 leaves 6g: its entry removed from $A2 and $A5 (2 REMOVE, OK)" \
	"$(srt "$A2 REMOVE_NEIGHBOR $I6" "$A5 REMOVE_NEIGHBOR $I6") 2" \
	"$(grep ' REMOVE_NEIGHBOR ' "$T/cmds" | cut -d' ' -f1-3 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//') $(grep -c '^NBR remove .* rc=OK$' "$T/log")"
check "remove: $A2 holds exactly $A5 now; network 2 untouched" "$(bid "$A5")|$(bid "$B5")" "$(db "$A2")|$(db "$B2")"
# an entry this daemon did not write is never removed
echo "00:00:5e:00:53:99 ssid=78 nr=00005e00539900000000510107" >> "$T/hap/$A2.db"
tick
check "remove: an entry set by someone else stays" "0 yes" "$(grep -c ' REMOVE_NEIGHBOR ' "$T/cmds") $(grep -q '^00:00:5e:00:53:99 ' "$T/hap/$A2.db" && echo yes || echo no)"
# no kv network: the daemon does nothing
{ net 1 one password1 "2g 5gl" 1; } > "$T/nets"; GT_BE98_KV=1 $SH "$G" -n "$T/nets" -o "$T/run/gt-be98-wifi/gen" -s "$T/slots" -m "$M" 2> /dev/null
tick
check "no kv line in the plan: no hostapd command at all" "0" "$(wc -l < "$T/cmds" | tr -d ' ')"
check "usage: exit 2" 2 "$($SH "$S" bogus > /dev/null 2>&1; echo $?)"
# run: exits once its pid file does not name it
echo 1 > "$T/run/gt-be98-wifi-steer.pid"; : > "$T/log"
timeout 10 $SH "$S" run; r=$?
check "run: a pid file naming another pid: exits 0 at once, said" "0 1" "$r $(grep -c 'pid file names 1: exiting' "$T/log")"

if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED"; fi
exit $fail
