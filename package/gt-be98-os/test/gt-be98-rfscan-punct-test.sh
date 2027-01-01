#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of the puncturing rule of sbin/gt-be98-rfscan (header there, PUNCTURING). No device, no root:
#   sh test/gt-be98-rfscan-punct-test.sh
# The radio is a fake that keeps state: hostapd_cli's chan_switch changes what `iw dev IF info` says afterwards, unless
# $T/deaf (OK and nothing happens) or $T/hapfail (FAIL) is there.
set -u
here=$(cd "$(dirname "$0")" && pwd)
S="$here/../src/sbin/gt-be98-rfscan"
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; [ -z "${STOP:-}" ] || exit 1; fi; }	# STOP=1 (the mutants): the first failure ends it
mkdir -p "$T/bin" "$T/run/gt-be98-wifi/gen" "$T/sys/bcawl2/phy80211" "$T/sys/bcawl2/statistics" "$T/dbg/bca/dom1" "$T/pci/0001:01:00.0"
export FAKE="$T" GT_BE98_RUN="$T/run" GT_BE98_IW="$T/bin/iw" GT_BE98_LOGGER="$T/bin/logger" GT_BE98_SLEEP=true GT_BE98_TICKS=1 \
	GT_BE98_UPTIME="$T/uptime" GT_BE98_SYSNET="$T/sys" GT_BE98_DEBUGFS="$T/dbg" GT_BE98_TIMEOUT="$T/bin/timeout" GT_BE98_HOSTAPD_CLI="$T/bin/hostapd_cli"
cat > "$T/bin/iw" <<'X'
#!/bin/sh
case "$1 $3" in
"dev info") read -r f w c p < "$FAKE/op"; printf 'Interface %s\n\ttype AP\n\tchannel 1 (%s MHz), width: %s MHz, center1: %s MHz' "$2" "$f" "$w" "$c"; [ "$p" = 0 ] || printf ', punctured: 0x%x' "$p"; echo ;;
"dev survey") cat "$FAKE/survey" ;;
"dev scan") echo "$*" >> "$FAKE/scans"; cat "$FAKE/scan" ;;
"phy channels") cat "$FAKE/channels" ;;
esac
X
cat > "$T/bin/hostapd_cli" <<'X'
#!/bin/sh
case " $* " in
*" status "*) echo "state=$(cat "$FAKE/hapstate")"; read -r f x < "$FAKE/op"; echo "freq=$(cat "$FAKE/hapfreq" 2>/dev/null || echo "$f")" ;;
*" chan_switch "*) echo "$*" >> "$FAKE/hap"; [ -f "$FAKE/hapfail" ] && { echo FAIL; exit; }; echo OK; [ -f "$FAKE/deaf" ] && exit
	read -r f w c p < "$FAKE/op"; echo "$f $w $c ${*##*punct_bitmap=}" > "$FAKE/op" ;;
esac
X
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$T/bin/timeout"
printf '#!/bin/sh\nshift 3\necho "$*" >> "$FAKE/log"\n' > "$T/bin/logger"
chmod +x "$T/bin/"*
echo phy1 > "$T/sys/bcawl2/phy80211/name"; ln -s "$T/pci/0001:01:00.0" "$T/sys/bcawl2/device"; echo 0 > "$T/sys/bcawl2/statistics/rx_bytes"; echo 0 > "$T/sys/bcawl2/statistics/tx_bytes"
NODE=$T/dbg/bca/dom1/fscan CONF=$T/hostapd.conf ST=$T/run/gt-be98-rfscan
plan() { printf 'radio %s bcawl2 %s bcawl2\nbss bcawl2 bcawl2 0 1 0 02:00:00:00:53:ac\n' "$1" "$CONF" > "$T/run/gt-be98-wifi/gen/plan"; BAND=$1; }
six() { echo "Band 4:"; for c in 1 5 9 13 17 21 25 29 33 37 41 45 49 53 57 61; do printf '\t* %d MHz [%d]\n' $((5950 + 5 * c)) $c; done; }
five() { echo "Band 2:"; for c in 36 40 44 48; do printf '\t* %d MHz [%d]\n' $((5000 + 5 * c)) $c; done; for c in 52 56 60 64; do printf '\t* %d MHz [%d]\n\t  Radar detection\n\t  DFS state: available (for 9 sec)\n' $((5000 + 5 * c)) $c; done; }
conf() { printf 'interface=bcawl2\nchannel=%s\nieee80211ax=1\nieee80211be=%s\nctrl_interface=/run/hostapd\n%s' "${2:-37}" "${3:-1}" "$1" > "$CONF"; }
# one neighbour: nb <channel's MHz> <width> <centre channel number> <signal>; more with "add"
nb() { [ "${5:-}" = add ] || : > "$T/scan"; m=$(printf '%02x' $(($1 / 5 % 256)))
	{ printf 'BSS 0a:11:22:33:44:%s(on bcawl2)\n\tfreq: %s\n\tsignal: %s.00 dBm\n\tlast seen: 0 ms ago\n\tSSID: n%s\n' "$m" "$1" "$4" "$1"; [ "$2" = 20 ] || printf '\tHE Operation:\n\t\t\tChannel Width: %s MHz\n\t\t\tCenter Frequency Segment 0: %s\n' "$2" "$3"; } >> "$T/scan"; }
# the survey: dwell <MHz> <percent> = one more second there, filled so by other networks
air() { { echo "Survey data from bcawl2"; echo "surv channels=9"; } > "$NODE"; : > "$T/survey"
	while read -r f t o; do x=0; [ "$f" != 6135 ] || x=$OWN
		echo "surv freq=$f noise=-95 time_ms=$t busy_ms=$((o + x)) rx_ms=$o tx_ms=$x bss_rx_ms=0 obss_ms=$o nonwifi_ms=0" >> "$NODE"
		printf '\tfrequency:\t\t\t%s MHz\n\tnoise:\t\t\t\t-95 dBm\n\tchannel active time:\t\t%s ms\n\tchannel busy time:\t\t%s ms\n\tchannel receive time:\t\t%s ms\n\tchannel transmit time:\t\t%s ms\n' "$f" "$t" "$((o + x))" "$o" "$x" >> "$T/survey"; done < "$T/air"; [ ! -f "$T/nosplit" ] || rm -f "$NODE"; }
dwell() { awk -v f="$1" -v p="$2" '$1 == f { $2 += 1000; $3 += 10 * p; h = 1 } { print } END { if (!h) print f, 1000, 10 * p }' "$T/air" > "$T/air.n"; mv "$T/air.n" "$T/air"; }
own() { dwell 6135 0; OWN=$((OWN + 10 * $1)); go 30; }	# a tick whose window on our primary (6135) is filled so by our own frames
scans() { sed -n 's/^dev bcawl2 scan ap-force freq //p' "$T/scans" | tr '\n' '|' | sed 's/|$//'; }
NOW=5000 OWN=0
go() { NOW=$((NOW + $1)); echo "$NOW.00 0.00" > "$T/uptime"; air; $SH "$S" run > /dev/null 2>&1; }	# one tick, $1 s later
meta() { sed -n "s/^$1=//p" "$ST/$BAND/meta" | tail -n1; }
asked() { sed -n 's/.* chan_switch 5 .*punct_bitmap=//p' "$T/hap" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
op() { cat "$T/op"; }
new() {	# new <op words> : a fresh daemon on that channel, one quiet tick
	rm -rf "$ST" "$T/hap" "$T/hapfail" "$T/deaf" "$T/hapfreq" "$T/nosplit"; : > "$T/air"; : > "$T/log"; : > "$T/scans"; OWN=0; echo ENABLED > "$T/hapstate"; echo "$1" > "$T/op"; dwell "${1%% *}" 0; go 30; }
hot() { dwell "$1" "$2"; go 30; dwell "$1" "$2"; go 30; go 900; }	# two windows, then the dwell is over
json() { $SH "$S" show "$BAND" > "$T/o.json"; python3 -I -c 'import json,sys; j=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$T/o.json" "$1" 2>&1 | tail -n1; }
AUTO='#punct=auto
'
W160="6135 160 6185 0" W320="6135 320 6105 0"	# channel 37: piece 1 of the 160, piece 9 of the 320

plan 6g; six > "$T/channels"; conf "$AUTO"
# ---- P1 the whole way: a busy 20 MHz network on 53 (piece 5) ----
nb 6215 20 0 -60; new "$W160"
check "P1a no window of its piece yet: nothing asked" "[] watching: no narrow network in our channel" "[$(asked)] $(meta punct)"
dwell 6215 30; go 30
check "P1b one busy window: counted, nothing asked" "[] 1 20 MHz on 53: busy 30 %" "[$(asked)] $(meta punct_n) $(meta punct)"
go 30; go 30
check "P1c the same window is not counted twice" "[] 1" "[$(asked)] $(meta punct_n)"
dwell 6215 30; go 30
check "P1d two busy windows, on this channel for 120 s: waits" "[] 20 MHz on 53: busy 30 %, waits 120/900 s" "[$(asked)] $(meta punct)"
go 779; check "P1e 899 s: still waits" "[]" "[$(asked)]"
go 1; check "P1f 900 s: the exact words, our own channel and width, piece 5" "-p /run/hostapd -i bcawl2 chan_switch 5 6135 center_freq1=6185 bandwidth=160 sec_channel_offset=-1 he eht punct_bitmap=32" "$(cat "$T/hap")"
check "P1g asked is not done: no change counted yet" "changing to 0x0020 []" "$(meta punct) [$(meta punct_changes)]"
go 30; check "P1h the radio has it: one change, said in the log" "1 [] 0x0020 left out 1" "$(meta punct_changes) [$(meta punct_failed)] $(meta punct) $(grep -c 'PUNCT band=6g.*leaves out 0x0020' "$T/log")"
check "P1i the page's object" "True 0x0020 left out 32 1 0" "$(json "'%s %s %d %d %d' % tuple(j['puncture'][k] for k in ('on', 'state', 'bitmap', 'changes', 'not_made'))")"
check "P1j a network inside the hole no longer counts against our channel" "0.0" "$(json "[c['nbr'] for c in j['candidates'] if c['ours']][0]")"
# ---- P2 the piece comes back ----
dwell 6215 7; go 900; dwell 6215 7; go 30
check "P2a 7 %: below the limit to leave it out, above the one to take it back" "[32] 0" "[$(asked)] $(meta punct_n)"
dwell 6215 3; go 30; check "P2b one free window is not enough" "[32]" "[$(asked)]"
dwell 6215 12; go 30; dwell 6215 3; go 30; check "P2c a busy window between them: the count starts again" "[32]" "[$(asked)]"
dwell 6215 3; go 30; check "P2d two free windows in a row: taken back" "[32 0]" "[$(asked)]"
go 30; check "P2e both changes counted, no puncturing" "2 6135 160 6185 0" "$(meta punct_changes) $(op)"
dwell 6215 40; go 30; dwell 6215 40; go 30; check "P2f busy again at once: not before 900 s" "[32 0]" "[$(asked)]"
go 900; check "P2g ... then left out again" "[32 0 32]" "[$(asked)]"
go 30; : > "$T/scan"; go 899; check "P2h not in the last scan, heard less than an hour ago: kept" "[32 0 32]" "[$(asked)]"
go 3600; check "P2i not heard for an hour: taken back" "[32 0 32 0]" "[$(asked)]"
# ---- P3 what is no reason ----
nb 6215 20 0 -60; new "$W160"; hot 6215 9; check "P3a 9 % of the time busy" "[]" "[$(asked)]"
new "$W160"; hot 6215 10; check "P3b (control) 10 %" "[32]" "[$(asked)]"
nb 6215 20 0 -76; new "$W160"; hot 6215 50; check "P3c heard at -76 dBm" "[]" "[$(asked)]"
nb 6215 20 0 -75; new "$W160"; hot 6215 50; check "P3d (control) at -75 dBm" "[32]" "[$(asked)]"
nb 6135 20 0 -60; new "$W160"; hot 6135 50; check "P3e on our primary 20 MHz" "[]" "[$(asked)]"
nb 6135 40 35 -60; new "$W160"; hot 6135 50; check "P3f 40 MHz over our primary" "[]" "[$(asked)]"
nb 6215 80 55 -60; new "$W160"; dwell 6195 50; go 30; dwell 6195 50; hot 6215 50; check "P3g an 80 MHz network, all of its pieces busy" "[]" "[$(asked)]"
nb 6055 20 0 -60; new "$W160"; hot 6055 50; check "P3h outside our channel" "[]" "[$(asked)]"
nb 6215 20 0 -60; new "$W160"; touch "$T/nosplit"; hot 6215 50; check "P3i the driver does not say whose airtime it was" "[]" "[$(asked)]"
new "$W160"; dwell 6215 50; go 30; dwell 6215 2; go 30; dwell 6215 50; go 900; check "P3j busy, free, busy: never two in a row" "[]" "[$(asked)]"
# ---- P4 the shape of the hole ----
nb 6215 40 51 -60; new "$W160"; hot 6215 50; check "P4a a 40 MHz network in 160: both its pieces, 4 and 5" "[48]" "[$(asked)]"
nb 6215 20 0 -60; new "$W320"; hot 6215 50; check "P4b a 20 MHz network in 320: 40 MHz, pieces 12 and 13" "[12288]" "[$(asked)]"
check "P4b ... with the offset hostapd wants at 320" "6135 center_freq1=6105 bandwidth=320 sec_channel_offset=-1 he eht punct_bitmap=12288" "$(sed 's/.*chan_switch 5 //' "$T/hap")"
nb 6175 20 0 -60; new "$W320"; hot 6175 50; check "P4c in the primary 80 of 320: the firmware refuses it, not asked" "[]" "[$(asked)]"
nb 6175 20 0 -60; new "$W160"; hot 6175 50; check "P4d in the primary 80 of 160: allowed, piece 3" "[8]" "[$(asked)]"
nb 5975 20 0 -60; new "$W320"; hot 5975 50; check "P4e the lower half of 320: pieces 0 and 1" "[3]" "[$(asked)]"
nb 6175 20 0 -60; new "6135 80 6145 0"; hot 6175 50; check "P4f 80 MHz: one piece" "[8]" "[$(asked)]"
nb 6175 40 43 -60; new "6135 80 6145 0"; hot 6175 50; check "P4g 80 MHz cannot leave out 40" "[]" "[$(asked)]"
nb 6175 20 0 -60; new "6135 40 6145 0"; hot 6175 50; check "P4h a 40 MHz channel" "[] not here: narrower than 80 MHz" "[$(asked)] $(meta punct)"
nb 6215 20 0 -60; nb 6255 20 0 -60 add; new "$W160"; dwell 6215 20; dwell 6255 60; go 30; dwell 6215 20; dwell 6255 60; go 30; go 900; check "P4i two of them: one hole, the busier" "[128]" "[$(asked)]"
new "$W160"; dwell 6215 50; go 30; dwell 6255 70; go 30; go 900; check "P4j one window each: not two of one piece" "[] 1" "[$(asked)] $(meta punct_n)"
# ---- P5 who may ask, and when ----
nb 6215 20 0 -60; conf ''; new "$W160"; hot 6215 50; check "P5a off by default" "[] off" "[$(asked)] $(meta punct)"
check "P5b the page's object: off" "False 0" "$(json "'%s %d' % (j['puncture']['on'], j['puncture']['bitmap'])")"
conf "$AUTO" 37 0; new "$W160"; hot 6215 50; check "P5c no Wi-Fi 7 on the radio" "[] not here: no Wi-Fi 7 on this radio" "[$(asked)] $(meta punct)"
conf "$AUTO"; new "$W160"; echo DFS > "$T/hapstate"; hot 6215 50; check "P5d hostapd is not serving" "[] 20 MHz on 53: busy 50 %, hostapd is busy" "[$(asked)] $(meta punct)"
echo ENABLED > "$T/hapstate"; go 30; check "P5e ... it serves again: asked at once" "[32]" "[$(asked)]"
new "$W160"; echo 5180 > "$T/hapfreq"; hot 6215 50; check "P5f hostapd answers for another radio" "[]" "[$(asked)]"
new "$W160"; echo "reacs_want=6295 160 6345" >> "$ST/6g/meta"; hot 6215 50; check "P5g a move to another channel is under way" "[] waits: the radio is changing its channel" "[$(asked)] $(meta punct)"
new "$W160"; dwell 6215 50; go 30; dwell 6215 50; go 30; echo "6215 160 6185 0" > "$T/op"; go 840; echo "$W160" > "$T/op"; go 30; dwell 6215 50; go 30; dwell 6215 50; go 30
check "P5h another channel meanwhile: the 900 s start again" "[] 20 MHz on 53: busy 50 %, waits 60/900 s" "[$(asked)] $(meta punct)"
# ---- P6 a change that does not come ----
new "$W160"; touch "$T/deaf"; hot 6215 50; go 30; check "P6a hostapd said OK, the radio has not got it: counted as not made" "[32] 1 []" "[$(asked)] $(meta punct_failed) [$(meta punct_changes)]"
dwell 6215 50; go 900; dwell 6215 50; go 900; dwell 6215 50; go 900; check "P6b not asked again" "[32] 20 MHz on 53: busy 50 %, the radio did not take the change" "[$(asked)] $(meta punct)"
go 2300; go 2200; check "P6c two hours later: once more" "[32 32]" "[$(asked)]"
new "$W160"; touch "$T/hapfail"; hot 6215 50; check "P6d refused by hostapd: counted" "[32] 1 refused by hostapd" "[$(asked)] $(meta punct_failed) $(meta punct)"
hot 6215 50; check "P6e ... and not asked again" "[32]" "[$(asked)]"
# ---- P7 5 GHz: only without a radar channel in the block ----
plan 5gl; five > "$T/channels"; conf "$AUTO" 36
nb 5240 20 0 -60; new "5180 80 5210 0"; hot 5240 50; check "P7a 36-48 at 80 MHz: piece 3" "[8]" "[$(asked)]"
new "5180 160 5250 0"; hot 5240 50; check "P7b 36-64 at 160 MHz holds radar channels: never" "[] not here: a radar channel in our block" "[$(asked)] $(meta punct)"
new "5260 80 5290 0"; nb 5320 20 0 -60; hot 5320 50; check "P7c 52-64: never" "[]" "[$(asked)]"
# ---- P8 what it looks at ----
plan 6g; six > "$T/channels"; conf "$AUTO"; nb 6215 20 0 -60
new "$W160"; go 30; go 30; go 30; go 30; go 30; go 30; go 30
check "P8a every piece of our channel but the primary, one a tick, 40 TU, over and over" \
	"6115 duration 40|6155 duration 40|6175 duration 40|6195 duration 40|6215 duration 40|6235 duration 40|6255 duration 40|6115 duration 40" "$(scans)"
new "$W160"; : > "$T/scans"; for i in 1 2 3 4 5 6 7 8 9 10; do own 15; done
check "P8b our own frames fill 15 % of the air: stays, ten ticks" "" "$(scans)"
own 15; check "P8c ... then one step" "6155 duration 40" "$(scans)"
own 15; check "P8d ... and stays again" "6155 duration 40" "$(scans)"
own 14; check "P8e 14 %: no traffic" "6155 duration 40|6175 duration 40" "$(scans)"
new "$W160"; hot 6215 50; n8=$(wc -l < "$T/scans"); check "P8f a change was just asked for: no step in that tick" "[32] 3" "[$(asked)] $((n8))"
conf "$AUTO" 37 0; new "$W160"; go 30; check "P8g no hole possible here: no step" "" "$(scans)"
conf ''; new "$W160"; go 30; check "P8h puncturing off: no step" "" "$(scans)"
echo "$n checks"
if [ $fail = 0 ]; then echo PASS; else echo FAIL; fi
exit $fail
