#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of the board descriptors (src/board/*/board.conf), the
# gt-be98-board tool and board-apply.sh (no root):
#   sh test/gt-be98-board-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
S=$here/../src
B=$S/sbin/gt-be98-board
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() {	# name expected actual
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
bd() { $SH "$B" -f "$@"; }

# 1. every board's descriptor passes the check
for d in "$S"/board/*/board.conf; do
	b=${d%/board.conf}; b=${b##*/}
	bd "$d" check 2> "$T/err"; check "check: $b" "0 " "$? $(cat "$T/err")"
done
G=$S/board/gt-be98/board.conf R=$S/board/rt-be86u/board.conf
check "get: GT-BE98 radios" "2g=bcawl3 5gl=bcawl0 5gh=bcawl1 6g=bcawl2" "$(bd "$G" get WIFI_RADIOS)"
check "get: RT-BE86U radios" "5gl=bcawl1" "$(bd "$R" get WIFI_RADIOS)"
check "get: a key set empty: rc 0, empty" "0 " "$(v=$(bd "$R" get LED_WAN); echo "$? $v")"
check "get: a key absent: rc 1" "1" "$(bd "$R" get NO_SUCH > /dev/null; echo $?)"
check "show: GT-BE98, every key once" "$(grep -c '^[A-Z]' "$G")" "$(bd "$G" show | wc -l | tr -d ' ')"

# 2. the GT-BE98's descriptor states exactly the tools' built-in defaults
#    (a tool with no descriptor = a tool with this one)
check "GT-BE98 = wifi-gen default DEVS" "$(sed -n 's/^DEVS=\${DEVS:-"\(.*\)"}$/\1/p' "$S/sbin/gt-be98-wifi-gen")" "$(bd "$G" get WIFI_RADIOS)"
check "GT-BE98 = leds default WIFI_LEDS" "yes" "$(grep -q "board_val LED_WIFI '$(bd "$G" get LED_WIFI)'" "$S/sbin/gt-be98-leds" && echo yes)"
check "GT-BE98 = leds default WAN_LEDS" "yes" "$(grep -q "board_val LED_WAN '$(bd "$G" get LED_WAN)'" "$S/sbin/gt-be98-leds" && echo yes)"
check "GT-BE98 = buttons default input" "yes" "$(grep -q "board_val BUTTONS_INPUT $(bd "$G" get BUTTONS_INPUT)" "$S/sbin/gt-be98-buttons" && echo yes)"
check "GT-BE98 = wifi service MLO default" "yes" "$(grep -q "board_val WIFI_MLO_MEMBERS '$(bd "$G" get WIFI_MLO_MEMBERS)'" "$S/init.d/gt-be98-wifi" && echo yes)"

# 3. mutants: each refused with its reason
mut() {	# name sed-expression expected-message
	sed "$2" "$G" > "$T/m.conf"
	bd "$T/m.conf" check 2> "$T/err"
	check "refused: $1" "1 yes" "$? $(grep -q "$3" "$T/err" && echo yes || echo no)"
}
mut "an unknown key" '$a FOO="1"' 'unknown line: FOO'
mut "a key left out" '/^LED_WAN=/d' 'LED_WAN: missing'
mut "a bad band" 's/^WIFI_RADIOS=.*/WIFI_RADIOS="7g=bcawl3"/' "band '7g'"
mut "a netdev twice" 's/^WIFI_RADIOS=.*/WIFI_RADIOS="2g=bcawl3 5gl=bcawl3"/' 'bcawl3 twice'
mut "an MLO member not a radio" 's/^WIFI_MLO_MEMBERS=.*/WIFI_MLO_MEMBERS="bcawl2 bcawl7"/' 'bcawl7: not a radio'
mut "a trunk port not a port" 's/^ETH_TRUNK_PORTS=.*/ETH_TRUNK_PORTS="rnr0 rnr5"/' 'rnr5 not in ETH_PORTS'
mut "the switch port as a bare port" 's/^ETH_BARE_PORTS=.*/ETH_BARE_PORTS="rnr1 rnr2"/' 'rnr1 is the switch port'
mut "switch jacks without a switch" 's/^ETH_SWITCH_PORT=.*/ETH_SWITCH_PORT=""/' 'ETH_SWITCH_JACKS without'
mut "a label on a port that is not bare" 's/^ETH_LABELS=.*/ETH_LABELS="rnr1=X"/' 'ETH_LABELS: rnr1 not in ETH_BARE_PORTS'
mut "an unknown button" 's/^BUTTONS=.*/BUTTONS="wps fan"/' "BUTTONS: 'fan'"
mut "BOOT_NAND_RW not 0/1" 's/^BOOT_NAND_RW=.*/BOOT_NAND_RW="yes"/' 'BOOT_NAND_RW: 0 or 1'
mut "a shell character" 's/^BOARD_NAME=.*/BOARD_NAME="a$(b)"/' 'unexpected characters'
mut "BOARD empty" 's/^BOARD=.*/BOARD=""/' 'BOARD: required'

# 4. board-apply.sh into a fake target
target() {
	rm -rf "$T/t"; mkdir -p "$T/t/etc/conf.d" "$T/t/etc/init.d" "$T/t/etc/runlevels/default"
	cp "$S/conf.d/gt-be98-wifi" "$S/conf.d/gt-be98-lan" "$S/conf.d/gt-be98-leds" "$T/t/etc/conf.d/"
	: > "$T/t/etc/init.d/gt-be98-wifi"
}
tree() { (cd "$T/t" && find . -type f -o -type l | sort | while read -r f; do echo "$f $(stat -c %a "$f") $(cat "$f" | cksum)"; done); }
target; tree > "$T/before"
sh "$here/../board-apply.sh" "$S/board/gt-be98" "$T/t"; rc=$?
tree > "$T/after"
check "GT-BE98: rc 0, only /etc/gt-be98-board.conf added (0644, the descriptor)" "0 ./etc/gt-be98-board.conf 644 $(cksum < "$G")" \
	"$rc $(diff "$T/before" "$T/after" | sed -n 's/^> //p')"
target
sh "$here/../board-apply.sh" "$S/board/rt-be86u" "$T/t"; rc=$?
check "RT-BE86U: rc 0" 0 "$rc"
check "RT-BE86U: the LED map installed as is" "$(cksum < "$S/board/rt-be86u/rootfs/etc/conf.d/gt-be98-leds")" "$(cksum < "$T/t/etc/conf.d/gt-be98-leds")"
check "RT-BE86U: the network list 0600, the network objects 0644" "600 644" \
	"$(stat -c %a "$T/t/etc/hostapd/networks.conf") $(stat -c %a "$T/t/etc/gt-be98-networks.conf")"
check "RT-BE86U: WIFI_NETWORKS replaced in place (once)" "1 1" \
	"$(grep -c '^WIFI_NETWORKS=' "$T/t/etc/conf.d/gt-be98-wifi") $(grep -cx 'WIFI_NETWORKS=/etc/hostapd/networks.conf' "$T/t/etc/conf.d/gt-be98-wifi")"
check "RT-BE86U: LAN_PORT_rnr3 replaced in place, rnr4..rnr6 added, one line each" "1 1 1 1" \
	"$(for p in rnr3 rnr4 rnr5 rnr6; do grep -cx "LAN_PORT_$p=\"native=10 tagged=none enabled=1\"" "$T/t/etc/conf.d/gt-be98-lan"; done | tr '\n' ' ' | sed 's/ $//')"
check "RT-BE86U: rnr3's line where the image had it" \
	"$(grep -n '^LAN_PORT_rnr3=' "$S/conf.d/gt-be98-lan" | cut -d: -f1)" "$(grep -n '^LAN_PORT_rnr3=' "$T/t/etc/conf.d/gt-be98-lan" | cut -d: -f1)"
check "RT-BE86U: gt-be98-wifi in the default runlevel" "/etc/init.d/gt-be98-wifi" "$(readlink "$T/t/etc/runlevels/default/gt-be98-wifi")"
check "RT-BE86U: no board comment copied into conf.d" 0 "$(grep -c 'merged into' "$T/t/etc/conf.d/gt-be98-lan")"
# refusals: a conf.d file the image lacks, a service the image lacks, a bad descriptor
mkdir -p "$T/b/conf.d"; cp "$G" "$T/b/board.conf"; echo 'X=1' > "$T/b/conf.d/no-such"
target; sh "$here/../board-apply.sh" "$T/b" "$T/t" 2> "$T/err"; check "refused: conf.d file not in the image" "1 yes" "$? $(grep -q 'no /etc/conf.d/no-such' "$T/err" && echo yes)"
rm -rf "$T/b/conf.d"; sed -i 's/^OS_SERVICES=.*/OS_SERVICES="gt-be98-nope"/' "$T/b/board.conf"
target; sh "$here/../board-apply.sh" "$T/b" "$T/t" 2> "$T/err"; check "refused: OS_SERVICES not in the image" "1 yes" "$? $(grep -q 'no /etc/init.d/gt-be98-nope' "$T/err" && echo yes)"
sed -i 's/^WIFI_RADIOS=.*/WIFI_RADIOS="9g=bcawl0"/' "$T/b/board.conf"
mkdir -p "$T/b2"; cp "$T/b/board.conf" "$T/b2/board.conf"
target; sh "$here/../board-apply.sh" "$T/b2" "$T/t" 2> /dev/null; check "refused: a descriptor the check refuses" 1 $?
[ "$fail" = 0 ] && echo "ALL OK ($n checks)" || { echo "FAILED"; exit 1; }
