#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# The names of the gateway networks against a real dnsmasq, no device and no
# root: sbin/gt-be98-gw starts its dnsmasq processes in a network namespace
# ("the box"); a device of an ordinary gateway network and one of an isolated
# network ask for addresses and names with real packets.
#   sh test/gt-be98-gw-dns-packet-test.sh     (NFT=, DNSMASQ=<path>)
# SKIP (rc 0) without nft, dnsmasq, python3 or user namespaces.
set -u
here=$(cd "$(dirname "$0")" && pwd)
GWT=${GWT:-"$here/../src/sbin/gt-be98-gw"}
NFT=${NFT:-$(command -v nft || echo /usr/sbin/nft)}
DNSMASQ=${DNSMASQ:-$(command -v dnsmasq || echo /usr/sbin/dnsmasq)}
if [ "${1:-}" != inner ]; then
	[ -x "$NFT" ] && [ -x "$DNSMASQ" ] && command -v python3 >/dev/null && unshare -rn true 2>/dev/null ||
		{ echo "SKIP: needs nft, dnsmasq, python3 and user namespaces"; exit 0; }
	export NFT DNSMASQ GWT
	exec unshare -rn --mount --pid --fork --mount-proc "${SH:-sh}" "$0" inner
fi
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
G=$T/run/gt-be98-gw
export FAKE="$T" GT_BE98_RUN="$T/run" GT_BE98_NETWORKS="$T/networks.conf" GT_BE98_L2="$T/bin/l2" GT_BE98_WAN="$T/bin/wan"
export GT_BE98_FWD="$here/../src/sbin/gt-be98-fwd" GT_BE98_FWD_SYSCTL="$T/ip_forward" GT_BE98_FWD_SYSCTL6="$T/ip6_forward"
export GT_BE98_HOSTNAME=myrouter
export GT_BE98_LAN_CONF="$T/lan.conf" GT_BE98_LAN_APPLIED="$T/none" GT_BE98_STA_ROUTED="$T/none" GT_BE98_ROUTER_APPLIED="$T/none"
export GT_BE98_GW_RESOLV="$T/resolv.conf" GT_BE98_DHCP_HOSTS="$T/hosts"
mkdir -p "$T/bin" "$T/run"
: > "$T/resolv.conf"; : > "$T/hosts"; echo 0 > "$T/ip_forward"; echo 0 > "$T/ip6_forward"
printf '#!/bin/sh\n[ "$1" = list ] && printf "brwifi100004 - 40 lan\\nbrwifi100005 - 50 lan\\nbrwifi7 - 41 wifi\\n"\nexit 0\n' > "$T/bin/l2"
printf '#!/bin/sh\ncase "$1" in ifname) echo rnr0 ;; pd6) echo "2001:db8:aa00::/56 1800 3600" ;; check) echo WAN_IPV6=1 ;; esac\nexit 0\n' > "$T/bin/wan"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/logger"; cp "$T/bin/logger" "$T/bin/conntrack"
printf '#!/bin/sh\n[ "$1 $2" = "--stop --pidfile" ] || exit 0\np=$(cat "$3"); kill "$p"; n=0; while [ -d "/proc/$p" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n + 1)); done\nexit 0\n' > "$T/bin/start-stop-daemon"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$NFT" > "$T/bin/nft"
# in the foreground (-d: no other user to change to in the namespace)
cat > "$T/bin/dnsmasq" <<'E'
#!/bin/sh
c=${1#--conf-file=}
"$DNSMASQ" -d --conf-file="$c" > "$c.log" 2>&1 < /dev/null &
echo $! > "$(sed -n 's/^pid-file=//p' "$c")"
E
chmod +x "$T/bin/"*
PATH="$T/bin:$PATH"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: want [$2] got [$3]"; fi; }

ip link set lo up
echo 1 > /proc/sys/net/ipv4/ip_forward; echo 1 > /proc/sys/net/ipv6/conf/all/forwarding
ns() {	# <name> <box device>: a namespace on the other end of a veth
	unshare -n sleep 1000 & eval "P_$1=$!"; eval "p=\$P_$1"
	while [ "$(readlink "/proc/$p/ns/net")" = "$(readlink /proc/self/ns/net)" ]; do sleep 0.1; done
	echo 0 > "/proc/sys/net/ipv6/conf/default/accept_dad"
	ip link add "$2" type veth peer name e0 netns "$p"; ip link set "$2" up
	nsenter -t "$p" -n sh -c 'ip link set lo up; ip link set e0 up'
}
ns lab brwifi100004; ns two brwifi100005; ns guest brwifi7; ns up rnr0
ip addr add 10.9.0.50/24 dev rnr0; ip route add default via 10.9.0.20 dev rnr0
IN() { eval "p=\$P_$1"; shift; nsenter -t "$p" -n "$@"; }

cat > "$T/dhcp.py" <<'P'
# dhcp.py NAME MAC [renew]: address got, "none" without an answer; renew: asks the server by unicast, as a client at half its lease
import os, socket, struct, subprocess, sys, time
# (with e0's own MAC: the server writes the client's MAC and address into its neighbour table)
name, mac = sys.argv[1], sys.argv[2]
if mac == "e0": mac = subprocess.run(["ip", "-o", "link", "show", "e0"], capture_output=True, text=True).stdout.split("link/ether ")[1][:17].replace(":", "")
mac = bytes.fromhex(mac)
xid = os.urandom(4)
def pkt(t, extra=b"", ci=b"\0" * 4):
    return struct.pack("!BBBB4sHH4s4s4s4s", 1, 1, 6, 0, xid, 0, 0 if ci != b"\0" * 4 else 0x8000, ci, b"\0" * 4, b"\0" * 4, b"\0" * 4) + mac + b"\0" * 202 + \
        b"\x63\x82\x53\x63" + bytes([53, 1, t]) + extra + bytes([12, len(name)]) + name.encode() + b"\xff"
def sock():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.setsockopt(1, 2, 1); s.setsockopt(1, 6, 1); s.setsockopt(1, 25, b"e0")
    s.bind(("", 68)); s.settimeout(5); return s
s = sock()
def rx():
    while True:
        d = s.recv(2000)
        if d[4:8] != xid: continue
        o, i = {}, 240
        while d[i] != 255: o[d[i]] = d[i + 2:i + 2 + d[i + 1]]; i += 2 + d[i + 1]
        return socket.inet_ntoa(d[16:20]), o
try:
    s.sendto(pkt(1), ("255.255.255.255", 67)); ip, o = rx(); srv = socket.inet_ntoa(o[54])
    s.sendto(pkt(3, bytes([50, 4]) + socket.inet_aton(ip) + bytes([54, 4]) + o[54]), ("255.255.255.255", 67)); ip, o = rx()
    if len(sys.argv) > 3:
        subprocess.run(["ip", "addr", "replace", ip + "/16", "dev", "e0"], check=True)
        # the server's ping before its offer leaves a failing neighbour entry for a moment: an answer in it is lost
        time.sleep(1.2)
        s.sendto(pkt(3, ci=socket.inet_aton(ip)), (srv, 67)); ip, o = rx()
    print(ip if o[53] == b"\x05" else "nak")
except socket.timeout: print("none")
P
cat > "$T/q.py" <<'P'
# q.py SERVER NAME|IP [LOCAL ADDRESS]: the A answer of a name, the name of an address, "-" when there is none
import ipaddress, socket, struct, sys
srv, name, typ = sys.argv[1], sys.argv[2], 1
try: name = ipaddress.ip_address(name).reverse_pointer; typ = 12
except ValueError: pass
q = b"\x12\x34\x01\x00\0\1\0\0\0\0\0\0" + b"".join(bytes([len(l)]) + l.encode() for l in name.split(".")) + b"\0" + struct.pack("!HH", typ, 1)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(3); s.sendto(q, (srv, 53))
try: d = s.recv(1500)
except socket.timeout: print("timeout"); sys.exit()
r = d[len(q):]
if not struct.unpack("!H", d[6:8])[0]: print("-")
elif typ == 1: print(socket.inet_ntoa(r[12:16]))
else:
    rd, i, out = r[12:12 + struct.unpack("!H", r[10:12])[0]], 0, []
    while i < len(rd) and 0 < rd[i] < 192: out.append(rd[i + 1:i + 1 + rd[i]].decode()); i += 1 + rd[i]
    print(".".join(out))
P
dhcp() { n=$1; shift; IN "$n" python3 -I "$T/dhcp.py" "$@"; }
q() { n=$1; shift; IN "$n" python3 -I "$T/q.py" "$@"; }
apply() { sh "$GWT" apply > "$T/out" 2>&1 || cat "$T/out"; n=0; while [ $n -lt 30 ] && ! ss -Hlun 2>/dev/null | grep -q ':53 '; do sleep 0.1; n=$((n + 1)); done; sleep 0.3; }
LAB="network=4 name=Lab vlan=40 subnet=192.168.40.1/24 mode=gateway isolate=0 domain=home.lan ipv6=slaac"
TWO="network=5 name=Two vlan=50 subnet=192.168.50.1/24 mode=gateway isolate=0"
GUEST="network=6 name=Guest vlan=41 subnet=10.41.0.1/16 mode=gateway isolate=1 mgmt=0 ipv6=slaac"
printf '%s\n' "$LAB" "$TWO" "$GUEST" > "$T/networks.conf"
apply
IN lab ip addr add 192.168.40.9/24 dev e0; IN two ip addr add 192.168.50.9/24 dev e0; IN guest ip addr add 10.41.0.9/16 dev e0
NAS=$(dhcp lab nas 020000000a01)
check "a home device gets an address and its name" "$NAS" "$(q lab 192.168.40.1 nas)"
case "$NAS" in 192.168.40.1[0-9][0-9]) ;; *) check "  the address is of its network" 192.168.40.1xx "$NAS" ;; esac
check "an open network's device resolves it too (control: the names are served)" "$NAS nas.home.lan" "$(q two 192.168.50.1 nas) $(q two 192.168.50.1 "$NAS")"
check "a guest device does not: neither the name nor who has the address" "- -" "$(q guest 10.41.0.1 nas) $(q guest 10.41.0.1 "$NAS")"
GN=$(dhcp guest nas 020000000b01)
case "$GN" in 10.41.0.1[0-9][0-9]) x=yes ;; *) x="no ($GN)" ;; esac; check "a guest device that calls itself nas gets an address" yes "$x"
check "  the home network's nas is still the home device" "$NAS $NAS" "$(q lab 192.168.40.1 nas) $(q lab 192.168.40.1 nas.home.lan)"
check "  the name works among the guests" "$GN" "$(q guest 10.41.0.1 nas)"
check "  and the home network does not learn who has the guest's address" "-" "$(q lab 192.168.40.1 "$GN")"
GP=$(dhcp guest phone e0 renew); case "$GP" in 10.41.0.1[0-9][0-9]) x=yes ;; *) x="no ($GP)" ;; esac
check "a guest's renewal by unicast reaches its own server" yes "$x"
LP=$(dhcp lab laptop e0 renew); case "$LP" in 192.168.40.1[0-9][0-9]) x=yes ;; *) x="no ($LP)" ;; esac
check "a home device's renewal too" yes "$x"
check "router advertisements in both (an address of the network's prefix)" "yes yes" "$(for n in lab guest; do
	k=0; r=no; while [ $k -lt 60 ]; do IN $n ip -6 addr show dev e0 scope global | grep -q 'inet6 2001:db8:aa00:' && { r=yes; break; }; sleep 0.1; k=$((k + 1)); done; echo $r; done | tr '\n' ' ' | sed 's/ $//')"
# names no client gets
x=; i=16
for nm in wpad WPAD wpad.home.lan wpad.x isatap myrouter MyRouter.home.lan; do i=$((i + 1)); a=$(dhcp lab $nm 0200000000$i); case "$a" in 192.168.40.*) ;; *) x="$x $nm:$a" ;; esac; done
check "devices that call themselves wpad, isatap, as the router: they get an address" "" "$x"
check "  but not the name" "- - - - - -" "$(for nm in wpad wpad.home.lan wpad.x isatap myrouter myrouter.home.lan; do q lab 192.168.40.1 $nm; done | tr '\n' ' ' | sed 's/ $//')"
check "  the other names still work" "$NAS" "$(q lab 192.168.40.1 nas)"
home=$(cat "$G/dnsmasq.pid")
printf '%s\n' "$LAB" "$TWO" "$GUEST lease=1h" > "$T/networks.conf"; apply
check "the guest network changed: the home network's server is the same process" "$home" "$(cat "$G/dnsmasq.pid")"
check "  the guest's lease and name are kept" "$GN" "$(q guest 10.41.0.1 nas)"
# the guest portal beside the guests' own server: names first, then the portal's page, then the internet
cat > "$T/srv.py" <<'P'
import socket, sys
s = socket.socket(); s.setsockopt(1, 2, 1); s.bind(("", int(sys.argv[1]))); s.listen(8)
while True: c = s.accept()[0]; c.sendall(sys.argv[2].encode()); c.close()
P
printf 'import socket, sys\ntry: s = socket.create_connection((sys.argv[1], 80), 3); print(s.recv(99).decode())\nexcept Exception: print("closed")\n' > "$T/get.py"
IN up ip addr add 10.9.0.20/24 dev e0; IN up ip addr add 203.0.113.9/32 dev lo; IN guest ip route replace default via 10.41.0.1
IN up python3 -I "$T/srv.py" 80 internet & python3 -I "$T/srv.py" 8082 portal &
printf '%s\n' "$LAB" "$TWO" "$GUEST lease=1h portal=captive:8082" > "$T/networks.conf"; apply; sleep 0.5
check "portal on: the guest's names still work, a page of the internet is the portal's" "$GN portal" "$(q guest 10.41.0.1 nas) $(IN guest python3 -I "$T/get.py" 203.0.113.9)"
check "  switching it on did not restart the home network's server" "$home" "$(cat "$G/dnsmasq.pid")"
sh "$GWT" captive allow 6 "$(IN guest ip -o link show e0 | sed 's/.*link.ether \([^ ]*\) .*/\1/')" > /dev/null 2>&1
check "  the guest let in: the internet, and names" "$GN internet" "$(q guest 10.41.0.1 nas) $(IN guest python3 -I "$T/get.py" 203.0.113.9)"
echo "passed $pass, failed $fail"
kill $(cat "$G"/dnsmasq*.pid) $P_lab $P_two $P_guest $P_up $(jobs -p) 2>/dev/null
[ $fail = 0 ]
