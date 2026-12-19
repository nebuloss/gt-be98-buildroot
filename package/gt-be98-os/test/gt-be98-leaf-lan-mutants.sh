#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the mesh leaf's LAN port rnr0 (owner 2026-12-07, the RT-BE86U
# bridge box: a leaf's rnr0 carries its bridged networks, tagged to a managed
# switch, one optionally untagged). Each mutant removes or bends one rule of
# sbin/gt-be98-l2, init.d/gt-be98-lan, sbin/gt-be98-lan (rnr0-role) or
# sbin/gt-be98-netguard; the named test must go RED (a surviving mutant is a
# rule no test holds). No device, no root.
#   sh test/gt-be98-leaf-lan-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
src=$here/..
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
killed=0 survived=0
mutant() {	# name <file under src/> <test script> sed-expression
	rm -rf "$T/p"; mkdir -p "$T/p"
	cp -R "$src/src" "$src/test" "$T/p/"
	sed "$4" "$src/src/$2" > "$T/p/src/$2"
	if cmp -s "$src/src/$2" "$T/p/src/$2"; then
		echo "BAD  $1: the expression changed nothing"; survived=$((survived + 1)); return
	fi
	if sh "$T/p/test/$3" > "$T/log" 2>&1; then
		echo "SURVIVED $1"; survived=$((survived + 1))
	else
		echo "killed   $1 ($(grep -c '^FAIL' "$T/log") FAIL, $3)"; killed=$((killed + 1))
	fi
}
L2=sbin/gt-be98-l2 LAN=init.d/gt-be98-lan TOOL=sbin/gt-be98-lan NG=sbin/gt-be98-netguard
# gt-be98-l2: rnr0 a wired member only on a leaf's bridge (trunk bhs)
mutant "l2: rnr0 a wired member on any trunk" $L2 gt-be98-l2-test.sh 's/rnr0) board_rtbe86u \&\& \[ "${2:-}" = bhs \] ;;/rnr0) return 0 ;;/'
mutant "l2: one wired member per user (the others pruned)" $L2 gt-be98-l2-test.sh 's/for w in $wl; do wired_add "$b" "$u" "$w" "$v" || return 1; done/for w in $wl; do wired_add "$b" "$u" "$w" "$v" || return 1; break; done/'
mutant "l2: a wired port named twice accepted" $L2 gt-be98-l2-test.sh 's/case " $wl " in \*" $w "\*) err "wired port $w named twice"; return 1 ;; esac/:/'
# the role: both the profile and a station trunk=1
mutant "role: trunk=1 not required" $TOOL gt-be98-lan-test.sh 's/st \&\& \/^trunk=1\[ \\t\]\*$\/ { leaf = 1 }/st { leaf = 1 }/'
mutant "role: a disabled profile still makes rnr0 a LAN port" $TOOL gt-be98-lan-test.sh 's/case " $v " in "  "|\*" enabled=0 "\*) echo uplink; return 0 ;; esac/case " $v " in "  ") echo uplink; return 0 ;; esac/'
# gt-be98-lan: the profile, the role, the leaf uplink, the apply
mutant "lan: LAN_PORT_rnr0 accepted on a box that is no leaf" $LAN gt-be98-lan-test.sh 's/if \[ "$P" = rnr0 \] \&\& \[ "$("$LANTOOL" rnr0-role 2>\/dev\/null)" != lan \]; then/if false; then/'
mutant "lan: applied before the leaf uplink runs" $LAN gt-be98-lan-test.sh 's/	if \[ "$t" != bhs \]; then$/	if false; then/'
mutant "lan: native=none tagged=none accepted" $LAN gt-be98-lan-test.sh 's/\[ -n "$native$tagged" \] || { eerror "LAN_PORT_$P: native=none and tagged=none/true || { eerror "LAN_PORT_$P: native=none and tagged=none/'
mutant "lan: a tagged VID equal to the native accepted" $LAN gt-be98-lan-test.sh 's/if ! valid_vid "$w" || \[ "$w" = 1 \] || \[ "$w" = "$native" \]; then/if ! valid_vid "$w" || [ "$w" = 1 ]; then/'
mutant "lan: a trunk port not the wired member of its tagged bridges" $LAN gt-be98-lan-test.sh 's/case " $want " in \*" t$p:$b:$v "\*) wired="${wired:+$wired }$p" ;; esac/:/'
mutant "lan: dhcpcd keeps rnr0" $LAN gt-be98-lan-test.sh 's/		dhcpcd -x rnr0 > \/dev\/null 2>&1/		:/'
mutant "lan: the BPDU guard misses rnr0.<vid>" $LAN gt-be98-lan-test.sh 's/case "$p ${TPORTS:-}" in rnr0\\ \*|/case "$p ${TPORTS:-}" in /'
mutant "lan: the BPDU guard misses a trunk jack's <jack>.<vid>" $LAN gt-be98-lan-test.sh 's/in rnr0\\ \*|\*" $p"|\*" $p "\*) i=/in rnr0\\ *) i=/'
mutant "lan: a latched trunk port still bridged tagged" $LAN gt-be98-lan-test.sh 's/		if grep -qx "$p" "$TRIPPED" 2>\/dev\/null; then/		if false; then/'
mutant "lan: stop forgets the tagged bridges" $LAN gt-be98-lan-test.sh 's/; s\/^porttag rnr\[0-6\] \\(\[a-z0-9\]\*\\) \[0-9\]\*$\/\\1\/p//'
# gt-be98-netguard: the third exception
mutant "netguard: rnr0.<vid> admitted without the applied role" $NG gt-be98-lan-test.sh 's/rnr0.\*) \[ -n "${R0LAN:-}" \] \&\& \[ "$TRUNK" = bhs \] || return 1 ;;/rnr0.*) ;;/'
mutant "netguard: bare rnr0 admitted without the applied role" $NG gt-be98-lan-test.sh 's/rnr0) \[ -n "${R0LAN:-}" \] || return 1 ;; \*) return 1 ;; esac	# bare rnr1/rnr0) ;; *) return 1 ;; esac	# bare rnr1/'
mutant "netguard: a latched trunk port keeps its <port>.<vid>" $NG gt-be98-lan-test.sh 's/			if tripped "${1%%.\*}"; then/			if false; then/'
mutant "netguard: a latched trunk jack keeps its <jack>.<vid>" $NG gt-be98-lan-test.sh 's/case "${1%%.\*}" in rnr0|rnr\[2-6\])$/case "${1%%.*}" in rnr0)/'
mutant "netguard: the role read without a leaf uplink" $NG gt-be98-lan-test.sh 's/	if \[ "$TRUNK" = bhs \] \&\& \[ -r "$LAN_APPLIED" \]; then/	if [ -r "$LAN_APPLIED" ]; then/'
mutant "netguard: the backhaul loop guard does not latch rnr0" $NG gt-be98-lan-test.sh 's/	rnr0|rnr\[2-6\])$/	rnr[2-6])/'
# the RT-BE86U's jacks 3..1 (rnr4..rnr6), bare ports like rnr3 (2026-12-08)
mutant "lan: rnr4..rnr6 no profile ports" $LAN gt-be98-lan-test.sh 's/^board_rtbe86u \&\& BARE_PORTS="rnr2 rnr3 rnr4 rnr5 rnr6"$/:/'
mutant "netguard: rnr4..rnr6 never VLAN jacks" $NG gt-be98-lan-test.sh 's/case "$1" in rnr\[2-6\]) ;; rnr0)/case "$1" in rnr[23]) ;; rnr0)/'
mutant "netguard: rnr4..rnr6 profiles not read" $NG gt-be98-lan-test.sh 's/	for p in rnr2 rnr3 rnr4 rnr5 rnr6; do$/	for p in rnr2 rnr3; do/'
mutant "l2: rnr4..rnr6 refused as wired members" $L2 gt-be98-l2-test.sh 's/rnr\[4-6\]) board_rtbe86u ;; rnr0)/rnr[4-6]) return 1 ;; rnr0)/'
# [2026-12-11] a leaf's bare jacks rnr2..rnr6 as LAN trunk ports
mutant "tool: leaf asks for an rnr0 profile" $TOOL gt-be98-lan-test.sh 's/^leaf) if is_leaf; then echo yes; else echo no; fi ;;/leaf) rnr0_role | sed "s\/lan\/yes\/; s\/uplink\/no\/" ;;/'
mutant "lan: a tagged bare jack accepted on a box that is no leaf" $LAN gt-be98-lan-test.sh 's/if \[ "$P" != rnr0 \] \&\& \[ "$("$LANTOOL" leaf 2>\/dev\/null)" != yes \]; then/if false; then/'
mutant "lan: a bare jack's tagged profile not a trunk's" $LAN gt-be98-lan-test.sh 's/case "$w" in tagged=none) ;; tagged=\*|native=none) return 0 ;; esac/:/'
mutant "lan: a trunk jack may be the Wi-Fi trunk port" $LAN gt-be98-lan-test.sh 's/\[ "$p" = rnr0 \] || \[ "$p" != "$t" \] || { eerror "$p is the Wi-Fi trunk port (WIFI_TRUNK): refused as a LAN trunk"; return 1; }/:/'
mutant "lan: a trunk jack in LAN_PORTS too" $LAN gt-be98-lan-test.sh 's/case " $VPORTS ${TPORTS:-} " in/case " $VPORTS " in/'
mutant "lan: a trunk jack's tagged VLANs not recorded" $LAN gt-be98-lan-test.sh 's/TPORTS="${TPORTS:+$TPORTS }$p"; eval "TTAG_$p=\\$TP_TAGGED"/:/'
mutant "lan: the old records forget a trunk jack" $LAN gt-be98-lan-test.sh 's/s\/^porttag \\(rnr\[0-6\]\\)/s\/^porttag \\(rnr0\\)/'
mutant "lan: the guard skips the trunk jacks" $LAN gt-be98-lan-test.sh 's/		case " $ports " in \*" $p "\*) ;; \*) ports="$ports $p" ;; esac/		:/'
mutant "netguard: a trunk jack's <jack>.<vid> never a member" $NG gt-be98-lan-test.sh 's/	rnr\[2-6\].\*) \[ "$TRUNK" = bhs \] || return 1$/	rnr[2-6].*) return 1/'
mutant "netguard: a trunk jack's <jack>.<vid> without its porttag" $NG gt-be98-lan-test.sh 's/		case " ${TPORTS_APPLIED:-} " in \*" $w "\*) ;; \*) return 1 ;; esac ;;/		;;/'
mutant "netguard: a trunk jack's <jack>.<vid> off the leaf uplink" $NG gt-be98-lan-test.sh 's/	rnr\[2-6\].\*) \[ "$TRUNK" = bhs \] || return 1$/	rnr[2-6].*) true/'
mutant "netguard: porttag lines not read" $NG gt-be98-lan-test.sh 's/			porttag) case "$p" in rnr\[2-6\])/			porttag) case "$p" in rnrX)/'
mutant "netguard: the loop guard misses rnr3.<vid>" $NG gt-be98-lan-test.sh 's/iifname "rnr3\*" counter name loop_rnr3/iifname "rnr3" counter name loop_rnr3/'
mutant "netguard: an old loop guard table adopted" $NG gt-be98-lan-test.sh 's/	grep -q -F "ether saddr $1 iifname \\"rnr2\*\\""/	grep -q -F "ether saddr $1"/'
mutant "lan: features never says leaf" $LAN gt-be98-lan-test.sh 's/	\[ "$("$LANTOOL" leaf 2>\/dev\/null)" = yes \] \&\& l=" leaf"/	:/'
mutant "lan: features always says leaf" $LAN gt-be98-lan-test.sh 's/	\[ "$("$LANTOOL" leaf 2>\/dev\/null)" = yes \] \&\& l=" leaf"/	l=" leaf"/'
echo "leaf LAN (rnr0) mutants: $killed killed, $survived survived"
[ $survived = 0 ]
