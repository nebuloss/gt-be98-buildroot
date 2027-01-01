#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# The speed limits of init.d/gt-be98-wifi (rate_set) on a real kernel: two
# clients behind one netdev, like the stations of a BSS, and TCP from iperf3.
# bash test/gt-be98-wifi-rate-netns-test.sh   (no root: a user namespace; 20 s)
# The other tests only compare the tc commands. SKIP without tc, iperf3 or
# user namespaces.
here=$(cd "$(dirname "$0")" && pwd); PATH=$PATH:/usr/sbin:/sbin; export PATH
if [ "${1:-}" != in ]; then
	# one by one: with several names bash's command -v succeeds when it finds any
	command -v tc > /dev/null && command -v iperf3 > /dev/null && command -v python3 > /dev/null && unshare -rn true 2> /dev/null || { echo "SKIP: needs tc, iperf3, python3 and user namespaces"; exit 0; }
	exec unshare -rn --kill-child bash "$0" in
fi
T=$(mktemp -d); TC=tc; P=
trap 'kill $P 2> /dev/null; rm -rf "$T"' EXIT
sed -n '/^rate_burst()/p; /^rate_set() {/,/^}/p' "${SERVICE:-$here/../src/init.d/gt-be98-wifi}" > "$T/f"; . "$T/f"
ns() { unshare -n sleep 60 & eval "$1=$!"; P="$P $!"; }
in_() { local p=$1; shift; nsenter -t "$p" -n "$@"; }
ns c1; ns c2; ns srv; ns air; sleep 0.3
ip link add br0 type bridge; ip link set br0 up
ip link add ap0 type veth peer name u0 netns $air; ip link set ap0 master br0 up
in_ $air ip link add br1 type bridge; in_ $air ip link set br1 up; in_ $air ip link set u0 master br1 up
client() { in_ $air ip link add v$2 type veth peer name e0 netns $1; in_ $air ip link set v$2 master br1 up; in_ $1 ip link set e0 address 02:00:5e:00:53:0$2; in_ $1 ip addr add 10.9.0.$2/24 dev e0; in_ $1 ip link set e0 up; }
client $c1 1; client $c2 2
ip link add s0 type veth peer name e0 netns $srv; ip link set s0 master br0 up; in_ $srv ip addr add 10.9.0.9/24 dev e0; in_ $srv ip link set e0 up
for p in 1 2; do in_ $srv iperf3 -s -p 520$p > /dev/null 2>&1 & P="$P $!"; done; sleep 1
printf 'rate ap0 12000 8000\nratesta ap0 02:00:5e:00:53:01 4000 3000\n' > "$T/lines"
rate_set ap0 "$T/lines" || { echo "FAIL tc refused a command"; exit 1; }
run() { in_ $2 iperf3 -c 10.9.0.9 -p 520$1 -t 4 -O 1 $3 -J > "$T/$4" 2> /dev/null; }
both() { run 1 $c1 "$1" "$2-1" & local a=$!; run 2 $c2 "$1" "$2-2"; wait $a; }
run 2 $c2 "" up; run 1 $c1 "" sta-up; both -R down; both "" ups
python3 -I - "$T" <<'PY'
import json, sys
r = lambda f: json.load(open(sys.argv[1] + '/' + f))['end']['sum_received']['bits_per_second'] / 1e6
bad = 0
def ck(what, v, lo, hi):
    global bad; ok = lo <= v <= hi; bad += not ok; print('%s %s: %.2f Mbit/s (%.1f to %.1f)' % ('ok  ' if ok else 'FAIL', what, v, lo, hi))
ck("upload of a client, the network's limit 8", r('up'), 7, 9); ck('upload of the limited client, 3', r('sta-up'), 2.5, 3.5)
ck('download of both at once, limit 12', r('down-1') + r('down-2'), 10.5, 13); ck('the other client beside the limited one, 12 - 4', r('down-2'), 7, 9)
ck('upload of both at once, limit 8', r('ups-1') + r('ups-2'), 7, 9)
sys.exit(1 if bad else 0)
PY
