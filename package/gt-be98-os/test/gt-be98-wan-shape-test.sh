#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Test of the upload limit of gt-be98-wan (WAN_SHAPE_UP). No device, no root:
#   sh test/gt-be98-wan-shape-test.sh        (W=<another gt-be98-wan> for the mutants)
# 1. offline: every tool is a fake that logs its command line, tc keeps which
#    netdev has a root qdisc
# 2. on this host's kernel, in network namespaces of its own (skipped without
#    tc, python3 or user namespaces): the real tc and ip put the limit on a
#    veth named rnr0; measured at its other end: the rate, the delay of a small
#    flow beside a flood, the bundles taken apart, a tagged network not limited
set -u
SH=${SH:-sh}
here=$(cd "$(dirname "$0")" && pwd)
SRC="$here/../src"
W=${W:-$SRC/sbin/gt-be98-wan}
TC=${TC_REAL:-$(PATH=$PATH:/usr/sbin:/sbin command -v tc)}; IP=${IP_REAL:-$(PATH=$PATH:/usr/sbin:/sbin command -v ip)}
T=$(mktemp -d) || exit 1
trap 'for f in $(find "${T:?}" -name "*.pid"); do kill "$(head -n1 "$f")" 2>/dev/null; done; rm -rf "${T:?}"' EXIT
FAKE=$T/fake; export FAKE
mkdir -p "$FAKE" "$T/bin" "$T/net/rnr0" "$T/etc" "$T/resolv" "$T/mod/6.6.6/kernel/net/sched" "$T/count"
echo 1500 > "$T/net/rnr0/mtu"; echo up > "$T/net/rnr0/operstate"; echo 6.6.6 > "$T/osrelease"; : > "$T/mod/6.6.6/kernel/net/sched/sch_cake.ko"
fail=0 n=0
check() {
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=$((fail + 1)); fi
}
for t in nft sysctl logger rc-service modprobe start-stop-daemon gt-be98-fwd dhcpcd; do
	printf '#!/bin/sh\necho "%s $*" >> "$FAKE/log"\nexit 0\n' "$t" > "$T/bin/$t"
done
cat > "$T/bin/ip" <<'X'
#!/bin/sh
echo "ip $*" >> "$FAKE/log"
case "$*" in
"link add link "*) mkdir -p "$GT_BE98_SYSNET/$6"; echo 1500 > "$GT_BE98_SYSNET/$6/mtu" ;;
"link del "*) rm -f "$FAKE/q-$3"; rm -r "${GT_BE98_SYSNET:?}/${3:?}" ;;
esac
exit 0
X
cat > "$T/bin/tc" <<'X'
#!/bin/sh
echo "tc $*" >> "$FAKE/log"
[ -f "$FAKE/tcfail" ] && case "$*" in *"$(cat "$FAKE/tcfail")"*) echo "Error: Specified qdisc kind is unknown." >&2; exit 2 ;; esac
case "$*" in
"qdisc add dev "*" root "*) [ ! -f "$FAKE/q-$4" ] || { echo "Error: Exclusivity flag on, cannot modify." >&2; exit 2; }; echo "qdisc htb 1: root refcnt 2" > "$FAKE/q-$4" ;;
"qdisc del dev "*" root") rm "$FAKE/q-$4" 2>/dev/null || exit 2 ;;
"qdisc show dev "*) cat "$FAKE/q-$4" 2>/dev/null || echo "qdisc mq 0: root" ;;
esac
exit 0
X
cat > "$T/bin/pppd" <<'X'
#!/bin/sh
echo "pppd $*" >> "$FAKE/log"
sleep 1000 & echo $! > "$PPP_RUNDIR/ppp-wan.pid"
exit 0
X
chmod +x "$T/bin/"*
PATH="$T/bin:$PATH"
export GT_BE98_WAN_CONF="$T/etc/wan.conf" GT_BE98_WAN_RUN="$T/run" GT_BE98_SYSNET="$T/net" \
	DHCPCD_BASE="$SRC/etc/dhcpcd.conf" DHCPCD_PID="$T/none" DHCPCD_RESOLV_DIR="$T/resolv" RESOLV_CONF="$T/resolv.conf" \
	GT_BE98_WIFI_L2="$T/none" GT_BE98_WIFI_AP="$T/none" GT_BE98_LAN_CONF="$T/none" GT_BE98_WAN_SELF="$SH $W" PPP_RUNDIR="$T/run" \
	IFACE_WAIT=1 ROUTER_APPLIED="$T/none" DHCPCD_DB="$T/db" GT_BE98_FWD="$T/bin/gt-be98-fwd" GW_APPLIED="$T/none" GT_BE98_LEDS_TOOL="$T/none" \
	GT_BE98_SYSMODULE="$T/sysmod" GT_BE98_OSRELEASE="$T/osrelease" GT_BE98_MODULES="$T/mod"
wan() { $SH "$W" "$@"; }
conf() { printf '%s\n' "$@" > "$T/etc/wan.conf"; }
fresh() {
	[ -f "$T/run/ppp-wan.pid" ] && kill "$(cat "$T/run/ppp-wan.pid")" 2>/dev/null
	rm -rf "${T:?}/run" "${T:?}/net/pppoe-wan" "${T:?}/net/rnr0".*
	rm -f "${T:?}/etc/wan.conf" "${FAKE:?}"/q-* "${FAKE:?}/tcfail"
	mkdir -p "$T/run"; : > "$FAKE/log"
}
ck() { printf '%s\n' "$@" > "$T/c.conf"; wan check "$T/c.conf" 2>/dev/null | grep '^WAN_SHAPE_UP=' || echo refused; }
tcs() { grep '^tc ' "$FAKE/log" | grep -v ' show '; }
did() { tcs; : > "$FAKE/log"; }	# the tc commands so far, and a new start
there() { if [ -e "$1" ]; then echo yes; else echo no; fi; }
st() { wan status 2>/dev/null | grep '^shape' | paste -sd' ' -; }
put_on() {	# put_on NETDEV KBIT BURST SPLIT [OVERHEAD]: the commands that set a limit
	echo "tc qdisc add dev $1 root handle 1: htb default 10"
	echo "tc class add dev $1 parent 1: classid 1:10 htb rate ${2}kbit ceil ${2}kbit burst ${3}b cburst ${3}b quantum 1514${5:+ $5}"
	echo "tc qdisc add dev $1 parent 1:10 handle 10: cake unlimited besteffort dual-srchost nat $4"
	[ "$1" != rnr0 ] || echo "tc filter add dev rnr0 parent 1: protocol 802.1Q prio 1 u32 match u32 0 0 flowid 1:0"
}
ppp() { conf WAN_PROTO=pppoe PPPOE_USER=u@isp "PPPOE_PASS=$1" ${2:+"WAN_SHAPE_UP=$2"}; }
session() { mkdir -p "$T/net/pppoe-wan"; : > "$FAKE/log"; wan hook ip-up pppoe-wan /dev/null 0 192.0.2.7 192.0.2.1 2>/dev/null; }

# ---- 1. offline ------------------------------------------------------------------------
check "check: absent is 0" WAN_SHAPE_UP=0 "$(ck WAN_PROTO=dhcp)"
for v in 0 500 20000 2500000; do check "check: $v accepted" "WAN_SHAPE_UP=$v" "$(ck WAN_SHAPE_UP=$v)"; done
for v in 499 2500001 020000 20m -1; do check "check: $v refused" refused "$(ck "WAN_SHAPE_UP=$v")"; done

fresh; wan start 2>/dev/null
check "no limit: not one tc command" "" "$(grep '^tc ' "$FAKE/log")"
check "  status: the OS can, none in force" "shape=1 shape_up=0 shape_max=2390000 shape_err=" "$(st)"
check "  and it asks no tc" "" "$(grep '^tc ' "$FAKE/log")"
mv "$T/mod" "$T/mod.no"; check "  a kernel without CAKE: shape=0" "shape=0 shape_up=0 shape_max=2390000 shape_err=" "$(st)"
mkdir -p "$T/sysmod/sch_cake"; check "  built in or loaded: shape=1" "shape=1 shape_up=0 shape_max=2390000 shape_err=" "$(st)"
rmdir "$T/sysmod/sch_cake"; mv "$T/mod.no" "$T/mod"

fresh; conf WAN_SHAPE_UP=20000; wan start 2>/dev/null
check "DHCP on the untagged port: the limit, tagged frames past it" "$(put_on rnr0 20000 2500 split-gso)" "$(tcs)"
check "  nothing else is touched" "" "$(grep -E '^(ip|nft|sysctl|pppd|dhcpcd) ' "$FAKE/log")"
check "  dhcpcd keeps the image's own config" yes "$(cmp -s "$(wan dhcpcd-conf)" "$SRC/etc/dhcpcd.conf" && echo yes)"
: > "$FAKE/log"; check "  status: in force" "shape=1 shape_up=20000 shape_max=2390000 shape_err=" "$(st)"
check "  with one tc" 1 "$(grep -c '^tc ' "$FAKE/log")"
rm "$FAKE/q-rnr0"; check "  status: somebody took it away" "shape=1 shape_up=0 shape_max=2390000 shape_err=the limit is no longer on rnr0" "$(st)"
echo "qdisc htb 1: root" > "$FAKE/q-rnr0"; : > "$FAKE/log"; wan stop 2>/dev/null
check "stop: taken off" "tc qdisc del dev rnr0 root|no" "$(did)|$(there "$T/run/shape")"
wan stop 2>/dev/null; check "  a second stop leaves the port alone" "" "$(did)"

fresh; conf WAN_SHAPE_UP=500; wan start 2>/dev/null; check "500 kbit/s: a burst of one frame" "$(put_on rnr0 500 1600 split-gso)" "$(tcs)"
fresh; conf WAN_SHAPE_UP=999999; wan start 2>/dev/null; check "below 1 Gbit/s: bundles taken apart" "$(put_on rnr0 999999 124999 split-gso)" "$(tcs)"
fresh; conf WAN_SHAPE_UP=1000000; wan start 2>/dev/null; check "from 1 Gbit/s: bundles whole" "$(put_on rnr0 1000000 125000 no-split-gso)" "$(tcs)"
fresh; conf WAN_VLAN=835 WAN_SHAPE_UP=20000; wan start 2>/dev/null; check "a WAN on a VLAN: on that netdev, no exception" "$(put_on rnr0.835 20000 2500 split-gso)" "$(tcs)"

fresh; ppp pw1 20000; wan start 2>/dev/null
check "PPPoE: nothing before the session" "" "$(did)"
check "  status says why" "shape=1 shape_up=0 shape_max=2390000 shape_err=pppoe-wan is not up" "$(st)"
session
check "  the session is up: the limit, with what goes around a packet" "$(put_on pppoe-wan 20000 2500 split-gso 'overhead 26')" "$(did)"
rmdir "$T/net/pppoe-wan"; rm "$FAKE/q-pppoe-wan"; wan hook ip-down pppoe-wan 2>/dev/null
check "  the session is down: no limit in force" "shape=1 shape_up=0 shape_max=2390000 shape_err=pppoe-wan is not up" "$(st)"
session
check "  the next session has it again" "$(put_on pppoe-wan 20000 2500 split-gso 'overhead 26')" "$(did)"
ppp pw1 30000; wan apply 2>/dev/null
check "only the limit changed: replaced" "tc qdisc del dev pppoe-wan root
$(put_on pppoe-wan 30000 3750 split-gso 'overhead 26')" "$(tcs)"
check "  the session stays" "" "$(grep -E '^(ip|nft|pppd|dhcpcd) ' "$FAKE/log")"
check "  status: the new one" "shape=1 shape_up=30000 shape_max=2390000 shape_err=" "$(st)"
: > "$FAKE/log"; ppp pw1; wan apply 2>/dev/null
check "  the limit taken away: off, the session stays" "tc qdisc del dev pppoe-wan root|" "$(tcs)|$(grep -E '^(ip|nft|pppd) ' "$FAKE/log")"
: > "$FAKE/log"; wan apply 2>/dev/null; check "  control: apply without a change starts the session again" 1 "$(grep -c '^pppd ' "$FAKE/log")"
: > "$FAKE/log"; ppp pw2 30000; wan apply 2>/dev/null
check "the limit AND the password changed: a new session" 1 "$(grep -c '^pppd ' "$FAKE/log")"
wan stop 2>/dev/null

fresh; conf WAN_SHAPE_UP=20000; echo cake > "$FAKE/tcfail"; wan start 2>/dev/null; r=$?
check "tc refuses: the WAN starts all the same, the port is as before" "0|no" "$r|$(there "$FAKE/q-rnr0")"
check "  status says why" "shape=1 shape_up=0 shape_max=2390000 shape_err=Error: Specified qdisc kind is unknown." "$(st)"
rm "$FAKE/tcfail"; : > "$FAKE/log"; conf WAN_SHAPE_UP=21000; wan apply 2>/dev/null; check "  a later one that works clears it" "shape=1 shape_up=21000 shape_max=2390000 shape_err=" "$(st)"
fresh; conf WAN_SHAPE_UP=20000; mv "$T/mod" "$T/mod.no"; wan start 2>/dev/null
check "a limit on a kernel without CAKE: no tc, and said" "|shape=0 shape_up=0 shape_max=2390000 shape_err=this system's kernel has no CAKE queue" "$(tcs)|$(st)"; mv "$T/mod.no" "$T/mod"

fresh; wan start 2>/dev/null; echo WAN_SHAPE_UP=20000 > "$T/c.conf"; wan try 60 "$T/c.conf" 2>/dev/null
check "a trial has it" "shape=1 shape_up=20000 shape_max=2390000 shape_err=" "$(st)"
wan revert 2>/dev/null; check "  the way back takes it off" "shape=1 shape_up=0 shape_max=2390000 shape_err=|no" "$(st)|$(there "$FAKE/q-rnr0")"
fresh; conf WAN_SHAPE_UP=20000; wan start 2>/dev/null
for t in sed awk grep tail head cut tr sort; do printf '#!/bin/sh\necho %s >> "$FAKE/procs"\nexec %s "$@"\n' "$t" "$(command -v "$t")" > "$T/count/$t"; done; chmod +x "$T/count/"*
PATH="$T/count:$PATH" $SH "$W" status > /dev/null 2>&1; check "status with a limit: no sed, awk, head or tail" "" "$(sort -u "$FAKE/procs" 2>/dev/null | paste -sd' ' -)"
fresh

# ---- 2. on a kernel --------------------------------------------------------------------
if [ -n "${NO_KERNEL:-}" ] || [ -z "$TC" ] || [ -z "$IP" ] || ! command -v python3 > /dev/null || ! unshare -rnm true 2>/dev/null; then
	echo "skip the kernel's part (tc $TC, ip $IP)"
else
	cat > "$T/m.py" <<'PY'
# m.py SECS: floods rnr0 with UDP bundles, a small packet every 20 ms beside it, and floods rnr0.30; measured on the other end
import socket, struct, sys, threading, time
S = float(sys.argv[1]); end = time.monotonic() + S; seen = dict(a=0, v=0, big=0); delay = []; t1 = time.monotonic() + S / 3
def rx():
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); s.bind(('far', 0)); s.settimeout(0.2)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20); s.setsockopt(263, 8, 1)	# PACKET_AUXDATA: the tag
    while time.monotonic() < end:
        try: b, anc, fl, ad = s.recvmsg(70000, 256)
        except TimeoutError: continue
        if ad[2] == 4: continue
        now = time.monotonic(); tag = b[12:14] == b'\x81\x00' or any(l == 263 and t == 8 and struct.unpack('IIIHHHH', d[:20])[5] & 0xfff for l, t, d in anc)
        if tag:
            seen['v'] += len(b) if now > t1 else 0
            continue
        if b[12:14] != b'\x08\x00' or b[23] != 17: continue
        if b[36:38] == struct.pack('!H', 7002): delay.append(now - struct.unpack('!d', b[42:50])[0]); continue
        seen['big'] = max(seen['big'], len(b)); seen['a'] += len(b) if now > t1 else 0
def udp(dev, dst):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET, 25, dev.encode() + b'\0'); s.connect(dst); return s
def flood(dev, dst, gso, wait):
    s = udp(dev, dst); s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4 << 20); d = b'x' * (1400 * 40 if gso else 1400)
    if gso: s.setsockopt(17, 103, 1400)	# UDP_SEGMENT
    while time.monotonic() < end:
        try: s.send(d)
        except OSError: time.sleep(0.001)
        time.sleep(wait)
# 45 Mbit/s into the limit, 56 Mbit/s beside it: more than it lets through, little enough for the counter
th = [threading.Thread(target=rx), threading.Thread(target=flood, args=('rnr0', ('10.1.0.2', 7001), True, 0.01)), threading.Thread(target=flood, args=('rnr0.30', ('10.3.0.2', 7001), False, 0.0002))]
for t in th: t.start()
s = udp('rnr0', ('10.1.0.2', 7002))
while time.monotonic() < end - 0.3: s.send(struct.pack('!d', time.monotonic()) + b'\0' * 60); time.sleep(0.02)
for t in th: t.join()
delay.sort(); w = S * 2 / 3
print('kbit=%d tagged=%d big=%d n=%d p95ms=%.1f' % (seen['a'] * 8 / w / 1000, seen['v'] * 8 / w / 1000, seen['big'], len(delay), delay[int(len(delay) * .95)] * 1000 if delay else 9999))
PY
	cat > "$T/k.sh" <<K
mount -t sysfs s /sys; ln -sf $TC $T/bin/tc; ln -sf $IP $T/bin/ip
ip link add rnr0 numtxqueues 4 type veth peer name far; ip link set rnr0 up; ip link set far up; ip addr add 10.1.0.1/24 dev rnr0; ip neigh add 10.1.0.2 lladdr 02:00:00:00:00:02 dev rnr0
ip link add link rnr0 name rnr0.30 type vlan id 30; ip link set rnr0.30 up; ip addr add 10.3.0.1/24 dev rnr0.30; ip neigh add 10.3.0.2 lladdr 02:00:00:00:00:03 dev rnr0.30
export GT_BE98_SYSNET=/sys/class/net
echo WAN_SHAPE_UP=20000 > $T/etc/wan.conf; $SH $W start 2>/dev/null; $SH $W status | grep ^shape | paste -sd' ' -; python3 -I $T/m.py 4.5
$SH $W stop 2>/dev/null; tc qdisc show dev rnr0 | grep -c 'htb\|cake'
echo WAN_SHAPE_UP=2500000 > $T/etc/wan.conf; $SH $W start 2>/dev/null; $SH $W status | grep ^shape | paste -sd' ' -; $SH $W stop
K
	unshare -rnm "$SH" "$T/k.sh" > "$T/k.out" 2> "$T/k.err"
	m=$(sed -n 2p "$T/k.out")
	v() { echo "$m" | tr ' ' '\n' | sed -n "s/^$1=//p" | cut -d. -f1; }
	in_() { if [ -n "$1" ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; then echo yes; else echo "no: $m $(head -n3 "$T/k.err")"; fi; }
	check "kernel: in force" "shape=1 shape_up=20000 shape_max=2390000 shape_err=" "$(sed -n 1p "$T/k.out")"
	check "kernel: a flood of 45 Mbit/s leaves with 19 to 21" yes "$(in_ "$(v kbit)" 19000 21000)"
	check "kernel: a small packet beside it waits under 10 ms (95 of 100)" yes "$(in_ "$(v p95ms)" 0 9)"
	check "kernel: every bundle was taken apart" yes "$(in_ "$(v big)" 60 1514)"
	check "kernel: a tagged network on the port is not limited" yes "$(in_ "$(v tagged)" 30000 99999999)"
	check "kernel: stop leaves the port as it was" 0 "$(sed -n 3p "$T/k.out")"
	check "kernel: 2.5 Gbit/s is taken too" "shape_up=2500000" "$(sed -n 4p "$T/k.out" | grep -o 'shape_up=[0-9]*')"
fi
echo "$((n - fail)) of $n"
[ $fail = 0 ] && echo GREEN || { echo RED; exit 1; }
