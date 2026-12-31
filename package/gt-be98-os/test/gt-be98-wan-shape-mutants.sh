#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Does gt-be98-wan-shape-test.sh find a fault? Each rule of the upload limit is
# broken in a copy of sbin/gt-be98-wan, and the test has to end RED on it.
#   sh test/gt-be98-wan-shape-mutants.sh       (KERNEL=1: with the kernel's part each time, 10 s a fault)
set -u
here=$(cd "$(dirname "$0")" && pwd); src=$here/../src/sbin/gt-be98-wan
T=$(mktemp -d) || exit 1; trap 'rm -rf "${T:?}"' EXIT
n=0 miss=0; [ -n "${KERNEL:-}" ] && NK= || NK=1
mut() {	# mut NAME OLD NEW: OLD has to be there exactly once
	n=$((n + 1))
	python3 -I -c 'import sys
p, o, a, b = sys.argv[1:]; s = open(p).read()
sys.exit("the text is there %d times" % s.count(a)) if s.count(a) != 1 else open(o, "w").write(s.replace(a, b))' "$src" "$T/m" "$2" "$3" ||
		{ echo "NOT APPLIED $1"; miss=$((miss + 1)); return; }
	if W="$T/m" NO_KERNEL=$NK sh "$here/gt-be98-wan-shape-test.sh" > "$T/out" 2>&1; then miss=$((miss + 1)); echo "NOT FOUND $1"
	else echo "found $1: $(grep -c ^FAIL "$T/out") red, $(grep -m1 ^FAIL "$T/out" | cut -c1-90)"; fi
}
mut min 'num_in "$W_SHAPE_UP" "$SHAPE_MIN"' 'num_in "$W_SHAPE_UP" 1'
mut max 'SHAPE_MAX=2500000' 'SHAPE_MAX=9999999'
mut not-in-check '	echo "WAN_SHAPE_UP=$W_SHAPE_UP"
' ''
mut always-can '	[ -n "$k" ] && [ -e "${GT_BE98_MODULES:-/lib/modules}/$k/kernel/net/sched/sch_cake.ko" ]' '	true'
mut loaded-not-seen '	[ -d "${GT_BE98_SYSMODULE:-/sys/module}/sch_cake" ] && return 0
' ''
mut not-asked-can '	if ! shape_can; then
		echo' '	if false; then
		echo'
mut burst-small '[ $b -ge 1600 ] || b=1600' ':'
mut split-always '	[ "$r" -lt 1000000 ] || g=no-split-gso
' ''
mut no-overhead "|| o='overhead 26'" "|| o="
mut tagged-too '{ [ "$d" != "$W_PORT" ] ||' '{ true ||'
mut filter-everywhere '{ [ "$d" != "$W_PORT" ] ||' '{ false ||'
mut half-left '	tc qdisc del dev "$d" root 2>/dev/null
	echo "${e:-tc failed}"' '	echo "${e:-tc failed}"'
mut no-reason '| head -n1 | cut -c1-160 > "$SHAPE.err"' '> /dev/null'
mut not-replaced '	shape_off
	[ "$r" != 0 ]' '	[ "$r" != 0 ]'
mut stop-forgets '	shape_off
	# our pppd' '	# our pppd'
mut default-forgets '			shape_on
		fi' '		fi'
mut start-forgets '[ "$W_PROTO" = pppoe ] || shape_on' ':'
mut hook-forgets ' && shape_on	# a new netdev each session' ''
mut down-keeps '		rm -f "$SHAPE" "$SHAPE.err"	# it went with the netdev
' ''
mut new-session '	if [ -n "$chg" ] && [ -f "$APPLIED" ] && [ "$(conf_sum)"' '	if false && [ "$(conf_sum)"'
mut password-lost '[ "$(conf_sum)" = "$(cat "$RUN/conf.sum" 2>/dev/null)" ]' 'true'
mut reapply-lost '	if [ -n "$chg" ] && [ -f "$APPLIED" ]' '	if [ -f "$APPLIED" ]'
mut check-stale '		wan_check_text > "$RUN/conf.check" 2>/dev/null
		shape_on	#' '		shape_on	#'
mut blind-status '*"qdisc htb 1: root"*) ;;' '*) ;;'
mut ppp-silent '		e="$W_IF is not up"' '		e='
echo "$((n - miss)) of $n faults found"; [ $miss = 0 ] && echo GREEN || { echo RED; exit 1; }
