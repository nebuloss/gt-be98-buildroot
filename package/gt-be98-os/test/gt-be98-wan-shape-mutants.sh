#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Does gt-be98-wan-shape-test.sh find a fault? Each rule of the upload limit is
# broken in a copy of sbin/gt-be98-wan, and the test has to end RED on it.
#   sh test/gt-be98-wan-shape-mutants.sh       (KERNEL=1: with the kernel's part each time, 10 s a fault)
set -u
here=$(cd "$(dirname "$0")" && pwd); src=$here/../src/sbin/gt-be98-wan
T=$(mktemp -d) || exit 1; trap 'rm -rf "${T:?}"' EXIT
# side by side, JOBS at a time (each has its own copy and its own output)
JOBS=${JOBS:-8} n=0 miss=0; [ -n "${KERNEL:-}" ] && NK= || NK=1
mut() {	# mut NAME OLD NEW: OLD has to be there exactly once
	n=$((n + 1)); echo "NOT APPLIED $1" > "$T/r$n"
	python3 -I -c 'import sys
p, o, a, b = sys.argv[1:]; s = open(p).read()
sys.exit("the text is there %d times" % s.count(a)) if s.count(a) != 1 else open(o, "w").write(s.replace(a, b))' "$src" "$T/m$n" "$2" "$3" || return
	one "$n" "$1" & [ $((n % JOBS)) != 0 ] || wait
}
one() {	# one NUMBER NAME
	if W="$T/m$1" NO_KERNEL=$NK sh "$here/gt-be98-wan-shape-test.sh" > "$T/out$1" 2>&1; then echo "NOT FOUND $2"
	else echo "found $2: $(grep -c ^FAIL "$T/out$1") red, $(grep -m1 ^FAIL "$T/out$1" | cut -c1-90)"; fi > "$T/r$1.n"
	mv "$T/r$1.n" "$T/r$1"
}
mut new-session '	if [ -n "$chg" ] && [ -f "$APPLIED" ] && [ "$(conf_sum)"' '	if false && [ "$(conf_sum)"'
mut password-lost '[ "$(conf_sum)" = "$(cat "$RUN/conf.sum" 2>/dev/null)" ]' 'true'
mut reapply-lost '	if [ -n "$chg" ] && [ -f "$APPLIED" ]' '	if [ -f "$APPLIED" ]'
mut check-stale '		wan_check_text > "$RUN/conf.check" 2>/dev/null
		shape_on	#' '		shape_on	#'
mut blind-status '*"qdisc htb 1: root"*) ;;' '*) ;;'
mut ppp-silent '		e="$W_IF is not up"' '		e='
wait; for i in $(seq 1 $n); do cat "$T/r$i"; grep -q '^found' "$T/r$i" || miss=$((miss + 1)); done
echo "$((n - miss)) of $n faults found"; [ $miss = 0 ] && echo GREEN || { echo RED; exit 1; }
