#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# The rule set of sbin/gt-be98-gw against real packets, no device and no root:
# the tool renders its rules from a networks file (faked l2 / wan tools), the
# kernel loads them in a network namespace of its own ("the box"), and TCP
# connections are tried from three more: a guest (isolated network), a device
# of an ordinary gateway network, and the WAN side. The WAN side has two
# addresses: a device of the private network the box's WAN port is plugged
# into, and a host on the internet behind it.
#   sh test/gt-be98-gw-packet-test.sh        (NFT=<path>: another nft binary)
# SKIP (rc 0) without nft, python3 or user namespaces.
set -u
here=$(cd "$(dirname "$0")" && pwd)
GWT=${GWT:-"$here/../src/sbin/gt-be98-gw"}
NFT=${NFT:-$(command -v nft || echo /usr/sbin/nft)}
if [ "${1:-}" != inner ]; then
	[ -x "$NFT" ] && command -v python3 >/dev/null && unshare -rn true 2>/dev/null ||
		{ echo "SKIP: needs nft, python3 and user namespaces"; exit 0; }
	export NFT GWT
	exec unshare -rn --mount --pid --fork --mount-proc "${SH:-sh}" "$0" inner
fi
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export FAKE="$T" GT_BE98_RUN="$T/run" GT_BE98_NETWORKS="$T/networks.conf" GT_BE98_L2="$T/bin/l2" GT_BE98_WAN="$T/bin/wan"
export GT_BE98_FWD="$here/../src/sbin/gt-be98-fwd" GT_BE98_FWD_SYSCTL="$T/ip_forward" GT_BE98_FWD_SYSCTL6="$T/ip6_forward"
export GT_BE98_LAN_CONF="$T/lan.conf" GT_BE98_LAN_APPLIED="$T/none" GT_BE98_STA_ROUTED="$T/none" GT_BE98_ROUTER_APPLIED="$T/none"
export GT_BE98_GW_RESOLV="$T/resolv.conf" GT_BE98_DHCP_HOSTS="$T/none" GT_BE98_PROCNET="$T/procnet" GT_BE98_SYSNET="$T/sys"
mkdir -p "$T/bin" "$T/run" "$T/sys"
: > "$T/resolv.conf"; echo 0 > "$T/ip_forward"; echo 0 > "$T/ip6_forward"
printf '#!/bin/sh\n[ "$1" = list ] && printf "brwifi100004 - 40 lan\\nbrwifi7 - 41 wifi\\n"\nexit 0\n' > "$T/bin/l2"
printf '#!/bin/sh\ncase "$1" in ifname) echo rnr0 ;; pd6) echo "2001:db8:aa00::/56 1800 3600" ;; check) echo WAN_IPV6=1 ;; esac\nexit 0\n' > "$T/bin/wan"
for c in dnsmasq start-stop-daemon logger conntrack; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$c"; done
printf '#!/bin/sh\nexec "%s" "$@"\n' "$NFT" > "$T/bin/nft"
chmod +x "$T/bin/"*
PATH="$T/bin:$PATH"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: want [$2] got [$3]"; fi; }

# three namespaces, each on a veth whose box end has the real device's name
ip link set lo up
echo 1 > /proc/sys/net/ipv4/ip_forward
echo 1 > /proc/sys/net/ipv6/conf/all/forwarding
echo 0 > /proc/sys/net/ipv6/conf/default/accept_dad
ns() {	# <name> <box device> <box cidr> <its cidr> <its gateway> [<its IPv6 cidr> <its IPv6 gateway>]
	unshare -n sleep 1000 & eval "P_$1=$!"; eval "p=\$P_$1"
	while [ "$(readlink /proc/$p/ns/net)" = "$(readlink /proc/self/ns/net)" ]; do sleep 0.1; done
	ip link add "$2" type veth peer name e0 netns "$p"
	ip addr add "$3" dev "$2"; ip link set "$2" up
	nsenter -t "$p" -n sh -c "ip link set lo up; ip link set e0 up; ip addr add $4 dev e0; ip route add default via $5
		echo 0 > /proc/sys/net/ipv6/conf/e0/accept_dad; ${6:+ip -6 addr add $6 dev e0 nodad; ip -6 route add default via $7}"
}
ns guest brwifi7 10.41.0.1/16 10.41.0.100/16 10.41.0.1 2001:db8:aa00:6::100/64 2001:db8:aa00:6::1
ns lab brwifi100004 192.168.40.1/24 192.168.40.100/24 192.168.40.1
ns up rnr0 10.9.0.50/24 10.9.0.20/24 10.9.0.50 2001:db8:bb::20/64 2001:db8:bb::50
ip -6 addr add 2001:db8:bb::50/64 dev rnr0 nodad
nsenter -t "$P_up" -n sh -c 'for a in 203.0.113.9/32 100.64.0.9/32 172.20.0.9/32; do ip addr add $a dev lo; done
	ip -6 addr add 2001:db8:ffff::9/128 dev lo; ip -6 addr add fd00:9::9/128 dev lo; ip -6 addr add 2001:db8:bb::1/64 dev e0 nodad'
nsenter -t "$P_up" -n ip addr add 10.9.0.1/24 dev e0
ip route add default via 10.9.0.1 dev rnr0
ip -6 route add default via 2001:db8:bb::1 dev rnr0
cat > "$T/srv.py" <<'P'
import socket, sys, threading
for p in map(int, sys.argv[1:]):
    s = socket.socket(socket.AF_INET6); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0); s.bind(("::", p)); s.listen(16)
    threading.Thread(target=lambda s=s: [s.accept()[0].close() for _ in iter(int, 1)]).start()
P
cat > "$T/try.py" <<'P'
import socket, sys
s = socket.socket(socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET); s.settimeout(1.2)
if len(sys.argv) > 3: s.bind((sys.argv[3], 0))
try: s.connect((sys.argv[1], int(sys.argv[2]))); print("open")
except Exception: print("closed")
P
python3 "$T/srv.py" 22 53 80 & python3 -c 'import time; time.sleep(0.5)'
for n in guest lab up; do eval "p=\$P_$n"; nsenter -t "$p" -n python3 "$T/srv.py" 53 80 & done
sleep 1
from() { eval "p=\$P_$1"; shift; nsenter -t "$p" -n python3 "$T/try.py" "$@"; }

# control: without any rule set everything is open (the tries can fail only by the rules)
check "control, no rules: guest to the upstream device, the box, the other network" "open open open" \
	"$(from guest 10.9.0.20 80) $(from guest 10.41.0.1 80) $(from guest 192.168.40.100 80)"

rules() {	# render the tool's rule set from the networks file and load it
	sh "$GWT" apply > "$T/out" 2>&1
	[ -s "$T/run/gt-be98-gw/gw.nft" ] || { cat "$T/out"; echo "no rule set"; exit 1; }
}
printf '%s\n' "network=4 name=Lab vlan=40 subnet=192.168.40.1/24 mode=gateway isolate=0 mgmt=1" \
	"network=6 name=Guest vlan=41 subnet=10.41.0.1/16 mode=gateway isolate=1 ipv6=slaac ipv6_prefix_id=6" > "$T/networks.conf"
# the tool sets the addresses and policy routes itself (real ip in this namespace)
ip addr flush dev brwifi7; ip addr flush dev brwifi100004
rules
check "both networks run" "routed routed" "$(sed -n 's/^state //p' "$T/run/gt-be98-gw/net/4") $(sed -n 's/^state //p' "$T/run/gt-be98-gw/net/6")"
check "ordinary network: internet, the upstream device, the box's web UI" "open open open" \
	"$(from lab 203.0.113.9 80) $(from lab 10.9.0.20 80) $(from lab 192.168.40.1 80)"
check "guest: the internet stays" open "$(from guest 203.0.113.9 80)"
check "guest: the box itself on all its addresses (web UI, SSH)" "closed closed closed closed" \
	"$(from guest 10.41.0.1 80) $(from guest 10.41.0.1 22) $(from guest 10.9.0.50 80) $(from guest 192.168.40.1 80)"
check "guest: the box's DNS" open "$(from guest 10.41.0.1 53)"
check "guest: a device of another gateway network" closed "$(from guest 192.168.40.100 80)"
check "guest: the private network on the WAN port: a device, its router, its DNS port" "closed closed closed" \
	"$(from guest 10.9.0.20 80) $(from guest 10.9.0.1 80) $(from guest 10.9.0.20 53)"
check "guest: other private and shared ranges behind it" "closed closed" "$(from guest 172.20.0.9 80) $(from guest 100.64.0.9 80)"
check "guest, IPv6: runs, the internet stays" "active open" "$(sed -n 's/^v6 //p' "$T/run/gt-be98-gw/net/6") $(from guest 2001:db8:ffff::9 80)"
check "guest, IPv6: a device on the WAN port's link, a ULA one, the box" "closed closed closed" \
	"$(from guest 2001:db8:bb::20 80) $(from guest fd00:9::9 80) $(from guest 2001:db8:bb::50 80)"
check "from the WAN side into the networks" "closed closed" "$(from up 10.41.0.100 80) $(from up 192.168.40.100 80)"
# the WAN link's IPv6 prefix changes: near-changed says so, the next apply follows
near() { sh "$GWT" near-changed && echo changed || echo same; }
a=$(near)
nsenter -t "$P_up" -n ip -6 addr add 2001:db8:cc::20/64 dev e0 nodad; ip -6 addr add 2001:db8:cc::50/64 dev rnr0 nodad
b="$(near) $(from guest 2001:db8:cc::20 80)"; rules
check "a new IPv6 prefix on the WAN's link: seen, closed after the reroute" "same changed open same closed" "$a $b $(near) $(from guest 2001:db8:cc::20 80)"
# a port of the box forwarded to a guest's device (another table's DNAT): the
# connection comes from the private network, the guest's replies go back
printf 'table ip fwdtest { chain pre { type nat hook prerouting priority dstnat; iifname "rnr0" tcp dport 8080 dnat to 10.41.0.100:80; }; }\n' > "$T/fwd.nft"
nft -f "$T/fwd.nft"
check "a port forwarded to a guest's device, from the private network" open "$(from up 10.9.0.50 8080)"
# the guest network's own dns= names a server of the private network: DNS to it only
sed -i '/^network=6 /s/$/ dns=10.9.0.20/' "$T/networks.conf"
rules
check "guest network with dns= of the private network: its DNS port, nothing else" "open closed closed" \
	"$(from guest 10.9.0.20 53) $(from guest 10.9.0.20 80) $(from guest 10.9.0.1 53)"
# the box's own web UI (80) and SSH (22) from the bare WAN port
check "the box from the private network on the WAN port: web UI, SSH" "open open" "$(from up 10.9.0.50 80) $(from up 10.9.0.50 22)"
check "the box from the internet: web UI, SSH, DNS" "closed closed closed" \
	"$(from up 10.9.0.50 80 203.0.113.9) $(from up 10.9.0.50 22 203.0.113.9) $(from up 10.9.0.50 53 203.0.113.9)"
check "the box from a provider's shared range" closed "$(from up 10.9.0.50 80 100.64.0.9)"
check "the box, IPv6: from the WAN's link, from the internet" "open closed" \
	"$(from up 2001:db8:bb::50 80 2001:db8:bb::20) $(from up 2001:db8:bb::50 80 2001:db8:ffff::9)"
check "the box's own connections out of the WAN" "open open" "$(python3 "$T/try.py" 203.0.113.9 80) $(python3 "$T/try.py" 2001:db8:ffff::9 80)"
check "a gateway network with management: the web UI stays" open "$(from lab 192.168.40.1 80)"
# no gateway network left: no filter of this tool
sed -i 's/mode=gateway/mode=vlan/' "$T/networks.conf"; sh "$GWT" apply > /dev/null 2>&1
check "no gateway network: no filter on the WAN port" open "$(from up 10.9.0.50 22 203.0.113.9)"
echo "passed $pass, failed $fail"
[ $fail = 0 ]
