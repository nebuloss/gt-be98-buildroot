#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# init.d/gt-be98-telnet: the passwordless lifeline answers on the USB NIC only.
# The service's own start and stop in a network namespace ("the box", with a
# USB NIC and rnr0), telnetd faked by a TCP server on the address it is given,
# real connections from both sides. No device, no root.
#   sh test/gt-be98-telnet-test.sh        (NFT=<path>: another nft binary)
# SKIP (rc 0) without nft, python3 or user namespaces.
set -u
here=$(cd "$(dirname "$0")" && pwd)
SVC=${SVC:-"$here/../src/init.d/gt-be98-telnet"}
NFT=${NFT:-$(command -v nft || echo /usr/sbin/nft)}
if [ "${1:-}" != inner ]; then
	[ -x "$NFT" ] && command -v python3 >/dev/null && unshare -rn true 2>/dev/null ||
		{ echo "SKIP: needs nft, python3 and user namespaces"; exit 0; }
	export NFT SVC
	exec unshare -rn --mount --pid --fork --mount-proc "${SH:-sh}" "$0" inner
fi
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: want [$2] got [$3]"; fi; }
for d in all default; do echo 0 > /proc/sys/net/ipv4/conf/$d/rp_filter; done
ip link set lo up
unshare -n sleep 1000 & U=$!
unshare -n sleep 1000 & L=$!
for p in $U $L; do while [ "$(readlink /proc/$p/ns/net)" = "$(readlink /proc/self/ns/net)" ]; do sleep 0.1; done; done
ip link add eth0 type veth peer name e0 netns $U
ip link add rnr0 type veth peer name e0 netns $L
ip addr add 172.31.0.5/24 dev eth0; ip link set eth0 up
ip addr add 192.0.2.95/24 dev rnr0; ip link set rnr0 up
nsenter -t $U -n sh -c 'ip addr add 172.31.0.1/24 dev e0; ip link set e0 up'
nsenter -t $L -n sh -c 'ip addr add 192.0.2.20/24 dev e0; ip link set e0 up; ip route add 172.31.0.0/24 via 192.0.2.95'
cat > "$T/srv.py" <<'P'
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind((sys.argv[1], 23)); s.listen(16)
while 1: s.accept()[0].close()
P
cat > "$T/try.py" <<'P'
import socket
try: s = socket.create_connection(("172.31.0.5", 23), 1.2); print("open")
except Exception: print("closed")
P
from() { nsenter -t "$1" -n python3 "$T/try.py"; }
# OpenRC's helpers; start-stop-daemon runs the fake telnetd on the address of -b
ebegin() { :; }; eend() { return "${1:-0}"; }; eerror() { echo "$*" >> "$T/err"; }
nft() { [ ! -e "$T/no-nft" ] && "$NFT" "$@"; }
start_stop_daemon() {
	case "$1" in
	--start) while [ "$1" != -b ]; do shift; done; python3 "$T/srv.py" "$2" & echo $! > "$T/pid"; sleep 0.5 ;;
	--stop) kill "$(cat "$T/pid")"; rm -f "$T/pid" ;;
	esac
}
sed 's/start-stop-daemon/start_stop_daemon/g' "$SVC" > "$T/svc"
. "$T/svc"
usb_nic() { echo "eth0 172.31.0.5"; }
usb_addr() { echo 172.31.0.5; }

start; check "start: rc 0" 0 $?
check "from the USB NIC's side: open" open "$(from $U)"
check "from the LAN side, the same address: closed" closed "$(from $L)"
stop; check "stop: closed, no rule left" "closed 0" "$(from $U) $("$NFT" list tables | grep -c telnet)"
: > "$T/no-nft"
start; check "no rule possible: not started, said" "1 closed 1" "$? $(from $U) $(grep -c 'not started' "$T/err")"
echo "passed $pass, failed $fail"
[ $fail = 0 ]
