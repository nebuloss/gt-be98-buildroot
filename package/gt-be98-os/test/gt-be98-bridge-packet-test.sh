#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# A network's bridge is no way into the box: the real gt-be98-l2 and
# gt-be98-addr on real bridges, no device and no root, in a network namespace
# of its own ("the box", an access point: its address on rnr0, a guest VLAN's
# bridge without one). The upstream router (its own namespace) has both
# networks and lets nothing new from the guest VLAN into the LAN. TCP
# connections are tried from a device of the guest VLAN that sends straight to
# the box's MAC, IPv4 and IPv6; and the same bridge again with an address of
# the box, and as a gateway.
#   sh test/gt-be98-bridge-packet-test.sh        (NFT=<path>: another nft binary)
# SKIP (rc 0) without nft, python3 or user namespaces.
set -u
here=$(cd "$(dirname "$0")" && pwd)
S=${SBIN:-"$here/../src/sbin"}
NFT=${NFT:-$(command -v nft || echo /usr/sbin/nft)}
if [ "${1:-}" != inner ]; then
	[ -x "$NFT" ] && command -v python3 >/dev/null && unshare -rn true 2>/dev/null ||
		{ echo "SKIP: needs nft, python3 and user namespaces"; exit 0; }
	export NFT SBIN="$S"
	exec unshare -rn --mount --pid --fork --mount-proc "${SH:-sh}" "$0" inner
fi
mount -t sysfs sysfs /sys || { echo "SKIP: no sysfs of the namespace"; exit 0; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export GT_BE98_RUN="$T/run" GT_BE98_NETWORKS="$T/networks.conf" GT_BE98_ADDRESSES="$T/addresses.conf" GT_BE98_SERVICES="$T/none"
export GT_BE98_NET="$T/bin/net" GT_BE98_GW="$T/none" GT_BE98_VLANCFG="$T/vlancfg"
mkdir -p "$T/bin" "$T/run"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$NFT" > "$T/bin/nft"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/logger"
# gt-be98-net: the bridge of network 3
printf '#!/bin/sh\ncase "$1" in bridge) echo brwifi3 ;; list) echo "net 3 brwifi3 30 up" ;; esac\nexit 0\n' > "$T/bin/net"
# ip: 802.1Q devices as veth ends the test made before (no 8021q module here)
cat > "$T/bin/ip" <<X
#!/bin/sh
case "\$*" in *"type vlan"*) exit 0 ;; esac
exec $(command -v ip) "\$@"
X
chmod +x "$T/bin/"*
PATH="$T/bin:$PATH"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: want [$2] got [$3]"; fi; }
unshare -n sleep 1000 & G=$!
unshare -n sleep 1000 & R=$!
for p in $G $R; do while [ "$(readlink /proc/$p/ns/net)" = "$(readlink /proc/self/ns/net)" ]; do sleep 0.1; done; done
g() { nsenter -t $G -n "$@"; }
r() { nsenter -t $R -n "$@"; }
# the kernel's own defaults, as on the box (a namespace starts with its host's)
for d in all default; do echo 0 > /proc/sys/net/ipv4/conf/$d/rp_filter; done
for d in all default; do echo 0 > /proc/sys/net/ipv6/conf/$d/accept_dad; r sh -c "echo 0 > /proc/sys/net/ipv6/conf/$d/accept_dad"; g sh -c "echo 0 > /proc/sys/net/ipv6/conf/$d/accept_dad"; done
ip link set lo up
# the box: rnr0 (management), the trunk's VLAN 30, a guest's radio
ip link add rnr0 type veth peer name l0 netns $R
ip link add rnr0.30 type veth peer name v30 netns $R
ip link add w0 type veth peer name e0 netns $G
printf 'VLAN Dev name | VLAN ID\nName-Type: VLAN_NAME_TYPE_RAW_PLUS_VID_NO_PAD\nrnr0.30 | 30 | rnr0\n' > "$T/vlancfg"
ip addr add 192.0.2.95/24 dev rnr0; ip link set rnr0 up; ip link set w0 up
ip -6 addr add 2001:db8:a::95/64 dev rnr0 nodad; ip -6 addr add fd00:a::95/64 dev rnr0 nodad
ip route add default via 192.0.2.1; ip -6 route add default via 2001:db8:a::1
# the upstream router: the LAN (192.0.2.0/24, 2001:db8:a::/64) with a device on it, VLAN 30
r sh -c 'ip link set lo up; ip addr add 192.0.2.1/24 dev l0; ip addr add 192.0.2.20/24 dev l0; ip link set l0 up
	ip -6 addr add 2001:db8:a::1/64 dev l0 nodad; ip -6 addr add 2001:db8:a::20/64 dev l0 nodad
	ip addr add 192.168.30.1/24 dev v30; ip -6 addr add 2001:db8:30::1/64 dev v30 nodad; ip link set v30 up
	echo 1 > /proc/sys/net/ipv4/ip_forward; echo 1 > /proc/sys/net/ipv6/conf/all/forwarding'
cat > "$T/up.nft" <<'X'
table inet f {
	chain fw {
		type filter hook forward priority 0; policy accept;
		iifname "v30" oifname "l0" ct state new counter drop
	}
	chain in {
		type filter hook input priority 0; policy accept;
		iifname "v30" ip daddr 192.0.2.0/24 ct state new counter drop
		iifname "v30" ip6 daddr 2001:db8:a::/64 ct state new counter drop
	}
}
X
r "$NFT" -f "$T/up.nft"
g sh -c 'ip link set lo up; ip addr add 192.168.30.100/24 dev e0; ip -6 addr add 2001:db8:30::100/64 dev e0 nodad; ip link set e0 up
	ip route add default via 192.168.30.1; ip -6 route add default via 2001:db8:30::1'
cat > "$T/srv.py" <<'P'
import socket
s = socket.socket(socket.AF_INET6); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0); s.bind(("::", 80)); s.listen(16)
while 1: s.accept()[0].close()
P
cat > "$T/try.py" <<'P'
import socket, sys
try: s = socket.create_connection((sys.argv[1], 80), 1.2); print("open")
except Exception: print("closed")
P
python3 "$T/srv.py" & r python3 "$T/srv.py" & sleep 0.6
try() { g python3 "$T/try.py" "$1"; }
MAC=
# straight: the guest sends to address $1 at the box's own MAC on the bridge
straight() {
	MAC=$(cat /sys/class/net/brwifi3/address)
	case "$1" in *:*) g ip -6 route replace "$1" dev e0 ;; *) g ip route replace "$1" dev e0 ;; esac
	g ip neigh replace "$1" lladdr "$MAC" dev e0
}
rp() { cat /proc/sys/net/ipv4/conf/brwifi3/rp_filter; }

: > "$T/networks.conf"
sh "$S/gt-be98-l2" up wifi brwifi3 rnr0 30 > "$T/out" 2>&1 || { cat "$T/out"; echo "gt-be98-l2 up failed"; exit 1; }
ip link set w0 master brwifi3
check "the guest's network works: its router through the bridge" "open open" "$(try 192.168.30.1) $(try 2001:db8:30::1)"
check "the upstream router's own rule holds: guest to the box, to the LAN" "closed closed" "$(try 192.0.2.95) $(try 192.0.2.20)"
LL=$(ip -6 -o addr show dev brwifi3 | sed -n 's/.*inet6 \(fe80[^/]*\).*/\1/p')
check "no address of the box on the bridge, no link-local one either" "0 " "$(ip -4 -o addr show dev brwifi3 | wc -l) $LL"
for a in 192.0.2.95 2001:db8:a::95 fd00:a::95; do straight $a; done
check "guest straight to the box: IPv4, global IPv6, ULA" "closed closed closed" "$(try 192.0.2.95) $(try 2001:db8:a::95) $(try fd00:a::95)"
echo 0 > /proc/sys/net/ipv4/conf/brwifi3/rp_filter; echo 0 > /proc/sys/net/ipv6/conf/brwifi3/disable_ipv6; sleep 0.2
check "control: the same tries without the two settings of gt-be98-l2" "open open open" "$(try 192.0.2.95) $(try 2001:db8:a::95) $(try fd00:a::95)"
sh "$S/gt-be98-l2" up wifi brwifi3 rnr0 30 > /dev/null 2>&1
g ip neigh flush dev e0; g ip neigh del 192.0.2.95 dev e0 2>/dev/null; try 192.0.2.95 > /dev/null
check "the box does not answer ARP for its other addresses there" 0 "$(g ip neigh show 192.0.2.95 | grep -c lladdr)"
echo 1 > /proc/sys/net/ipv4/ip_forward; echo 1 > /proc/sys/net/ipv6/conf/all/forwarding
sh "$S/gt-be98-l2" up wifi brwifi3 rnr0 30 > /dev/null 2>&1
for a in 192.0.2.20 2001:db8:a::20; do straight $a; done
check "forwarding on (another network is a gateway): guest through the box to the LAN" "closed closed" "$(try 192.0.2.20) $(try 2001:db8:a::20)"

# the network gets an address of the box (gt-be98-addr), without a restart
echo "network=3 name=G vlan=30" > "$T/networks.conf"
echo "address=1 network=3 mode=static cidr=192.168.30.2/24" > "$T/addresses.conf"
sh "$S/gt-be98-addr" apply > "$T/out" 2>&1
check "an address of the box on it: up" "192.168.30.2/24 2" \
	"$(ip -4 -o addr show dev brwifi3 | sed -n 's/.*inet \([0-9./]*\).*/\1/p') $(rp)"
check "... reached from the network" open "$(try 192.168.30.2)"
# from the LAN through the upstream router (a source the box reaches over rnr0)
r ip route add 192.168.30.2/32 dev v30 src 192.0.2.20
check "... and from behind its router" open "$(r python3 "$T/try.py" 192.168.30.2)"
sh "$S/gt-be98-l2" up wifi brwifi3 rnr0 30 > /dev/null 2>&1
check "... also after the next Wi-Fi reload (gt-be98-l2 up)" "2 open" "$(rp) $(r python3 "$T/try.py" 192.168.30.2)"
: > "$T/addresses.conf"; sh "$S/gt-be98-addr" apply > /dev/null 2>&1
straight 192.0.2.95
check "the address gone: closed again, at once" "0 2 closed" "$(ip -4 -o addr show dev brwifi3 | wc -l) $(rp) $(try 192.0.2.95)"

# the network becomes a gateway network (gt-be98-gw's step: its address), and back
ip addr replace 192.168.30.254/24 dev brwifi3
check "gateway switched on: the box answers its devices at once, its other addresses too (gt-be98-gw's rules decide)" "2 open open" \
	"$(rp) $(try 192.168.30.254) $(try 192.0.2.95)"
ip addr del 192.168.30.254/24 dev brwifi3
check "gateway switched off: closed again, at once" "closed" "$(try 192.0.2.95)"
echo "passed $pass, failed $fail"
[ $fail = 0 ]
