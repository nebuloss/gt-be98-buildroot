#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-wifi-sta (no device, no root):
#   sh test/gt-be98-wifi-sta-test.sh
# Every tool it drives is a fake that logs its command line to $T/log
# (wpa_cli answers from $T/wpa-state-<dev>, start-stop-daemon runs nothing);
# the checks are on those commands and on the files the helper writes. Runs
# with SH=sh (default), dash or bash. Not with "busybox sh": it runs its own
# ip/sysctl/start-stop-daemon applets before PATH, so the fakes would not be
# reached (the helper is executed, not sourced: no function can stand in);
# the image has no busybox at all (/bin/sh is bash), so nothing is lost.
set -u
case "${SH:-sh}" in *busybox*) echo "skip: SH=$SH (busybox applets shadow the fakes, see the header)"; exit 0 ;; esac
here=$(cd "$(dirname "$0")" && pwd)
# [BOARD-GATE] these checks exercise the RT-BE86U leaf line (mesh leaf, its jacks
# rnr3..rnr6, ...): its image's release file says "board RT-BE86U". The GT-BE98's
# side of each gate: gt-be98-boardgate-test.sh
BG86=$(mktemp); printf 'release=test\nboard RT-BE86U\n' > "$BG86"; export GT_BE98_RELEASE_FILE="$BG86"
H="$here/../src/sbin/gt-be98-wifi-sta"
T=$(mktemp -d)
# the fakes' sleepers are found by their pid files
trap 'for f in $(find "$T" -name "*.pid"); do kill "$(cat "$f")" 2>/dev/null; done; rm -rf "$T"' EXIT
fail=0 n=0
check() {
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
mkdir -p "$T/bin"
for t in nft sysctl logger rc-service hostapd_cli gt-be98-fwd; do
	printf '#!/bin/sh\necho "%s $*" >> "$FAKE/log"\nexit 0\n' "$t" > "$T/bin/$t"
done
# iw: keeps each netdev's 4-address mode (set 4addr on|off) and reports it (info)
cat > "$T/bin/iw" <<'X'
#!/bin/sh
echo "iw $*" >> "$FAKE/log"
[ "$1 $3 $4" = "dev set 4addr" ] && echo "$5" > "$FAKE/4addr-$2"
[ "$1 $3" = "dev info" ] && [ "$(cat "$FAKE/4addr-$2" 2>/dev/null)" = on ] && printf '\t4addr: on\n'
exit 0
X
# ip: a bridge port is the netdev's master link (link set dev X master B / nomaster)
cat > "$T/bin/ip" <<'X'
#!/bin/sh
echo "ip $*" >> "$FAKE/log"
if [ "$1 $2 $3" = "link set dev" ]; then
	case "$5" in
	master) mkdir -p "$FAKE/net/$4"; ln -sfn "../$6" "$FAKE/net/$4/master" ;;
	nomaster) rm -f "$FAKE/net/$4/master" ;;
	esac
fi
exit 0
X
# dnsmasq: daemonizes (a sleeper) and writes the pid-file= of its config
cat > "$T/bin/dnsmasq" <<'X'
#!/bin/sh
echo "dnsmasq $*" >> "$FAKE/log"
c=${1#--conf-file=}
sleep 1000 & echo $! > "$(sed -n 's/^pid-file=//p' "$c")"
exit 0
X
# nft -c refuses a file holding the word REFUSE (the two-way control); the
# bridging witness table: "-f -" keeps it, "list table bridge ..." prints it
# with the counters of $FAKE/wcount ("<own> <foreign>")
cat > "$T/bin/nft" <<'X'
#!/bin/sh
echo "nft $*" >> "$FAKE/log"
[ "$1" = -c ] && grep -q REFUSE "$3" && exit 1
if [ "$1 $2" = "-f -" ]; then cat > "$FAKE/wtable.in"; grep -q 'table bridge gt_be98_sta_w {$' "$FAKE/wtable.in" && cp "$FAKE/wtable.in" "$FAKE/wtable"; exit 0; fi
if [ "$1 $2 $3 $4" = "list table bridge gt_be98_sta_w" ]; then
	[ -f "$FAKE/wtable" ] || exit 1
	read -r o f < "$FAKE/wcount" 2>/dev/null || { o=0; f=0; }
	sed -e "/daddr != /s/counter\$/counter packets $f bytes 0/" -e "/daddr [0-9a-f]/s/counter\$/counter packets $o bytes 0/" "$FAKE/wtable"
	exit 0
fi
[ "$1 $2 $3 $4" = "delete table bridge gt_be98_sta_w" ] && rm -f "$FAKE/wtable"
exit 0
X
cat > "$T/bin/wpa_cli" <<'X'
#!/bin/sh
d=; while [ $# -gt 0 ]; do case $1 in -p) shift 2 ;; -i) d=$2; shift 2 ;; *) break ;; esac; done
echo "wpa_cli $d $*" >> "$FAKE/log"
case "$1" in
status) cat "$FAKE/wpa-state-$d" 2>/dev/null ;;
reconfigure) cat "$FAKE/reconf" 2>/dev/null || echo OK ;;
signal_poll) cat "$FAKE/signal-$d" 2>/dev/null ;;
esac
exit 0
X
cat > "$T/bin/wpa_supplicant" <<'X'
#!/bin/sh
echo "wpa_supplicant $*" >> "$FAKE/log"
p=; while [ $# -gt 0 ]; do [ "$1" = -P ] && p=$2; shift; done
sleep 1000 & echo $! > "$p"
[ -f "$FAKE/assoc" ] && cp "$FAKE/assoc" "$FAKE/wpa-state-bcawl0"
exit 0
X
cat > "$T/bin/start-stop-daemon" <<'X'
#!/bin/sh
echo "ssd $*" >> "$FAKE/log"
case " $* " in
*" --start "*) pf=; while [ $# -gt 0 ]; do [ "$1" = --pidfile ] && pf=$2; shift; done
	sleep 1000 & echo $! > "$pf" ;;
*" --stop "*) pf=; while [ $# -gt 0 ]; do [ "$1" = --pidfile ] && pf=$2; shift; done
	kill "$(cat "$pf")" 2>/dev/null ;;
esac
exit 0
X
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" FAKE="$T" GT_BE98_RUN="$T/run" GT_BE98_SYSNET="$T/net" \
	GT_BE98_CONFD="$T/confd" GT_BE98_LOGDIR="$T/logs" GT_BE98_FWD="$T/bin/gt-be98-fwd"
mkdir -p "$T/run/gt-be98-wifi" "$T/net/bcawl0" "$T/net/brwifi50/bridge" "$T/net/brwifi60/bridge"
: > "$T/confd"
S="$T/run/gt-be98-wifi/sta"; D="$T/run/gt-be98-wifi/sta-dns"
run() { : > "$T/log"; ${SH:-sh} "$H" "$@" > "$T/out" 2>&1; rc=$?; }
log() { grep -E "$1" "$T/log" | tr '\n' '|' | sed 's/|$//'; }
assoc() { printf 'bssid=02:00:5e:00:53:01\nfreq=%s\nssid=up\nwpa_state=COMPLETED\nkey_mgmt=WPA2-PSK\n' "$1"; }

# ---- freq ----
assoc 5180 > "$T/wpa-state-bcawl0"; run freq bcawl0
check "freq: associated" "0 5180" "$rc $(cat "$T/out")"
printf 'wpa_state=SCANNING\nfreq=5180\n' > "$T/wpa-state-bcawl0"; run freq bcawl0
check "freq: not associated, exit 1, nothing printed" "1 " "$rc $(cat "$T/out")"
run freq eth0
check "freq eth0: refused" 1 "$rc"

# ---- up: a new station waits for its association ----
printf 'ctrl_interface=/run/wpa_supplicant\nnetwork={\n\tssid=7570\n}\n' > "$T/sta.conf"
rm -f "$T/wpa-state-bcawl0"; assoc 5200 > "$T/assoc"
echo 'STA_WAIT=3' > "$T/confd"
run up bcawl0 "$T/sta.conf" sum1
check "up: managed, up, wpa_supplicant -B on bcawl0 with the config" \
	"0 iw dev bcawl0 set type managed|ip link set dev bcawl0 up|wpa_supplicant -B -i bcawl0 -c $T/sta.conf -P $S/bcawl0.wpa.pid -f $T/logs/wpa_supplicant-bcawl0.log" \
	"$rc $(log '^(iw dev bcawl0 set|ip link|wpa_supplicant)')"
cp "$T/log" "$T/log.first"
check "up: the DHCP client in its own mount namespace, never through the manager" \
	"/usr/bin/unshare -- -m /bin/sh -c|mount --bind \"\$1\" /var/run/dhcpcd|-c \"\$3\" -4 \"\$4\"|$S/dhcpcd-bcawl0 $S/bcawl0.dhcpcd.conf" \
	"$(grep -o '/usr/bin/unshare -- -m /bin/sh -c' "$T/log")|$(grep -o 'mount --bind "$1" /var/run/dhcpcd' "$T/log")|$(grep -o '\-c "$3" -4 "$4"' "$T/log")|$(grep -o "$S/dhcpcd-bcawl0 $S/bcawl0.dhcpcd.conf" "$T/log")"
check "up: dhcpcd config: only bcawl0, no gateway of its own, never gives up" "allowinterfaces bcawl0|nogateway|timeout 0" \
	"$(grep -E '^(allowinterfaces|nogateway|timeout)' "$S/bcawl0.dhcpcd.conf" | tr '\n' '|' | sed 's/|$//')"
check "up: waited for COMPLETED (status polled), state 0700, sum kept" "yes drwx------ sum1" \
	"$(grep -q 'wpa_cli bcawl0 status' "$T/log" && echo yes || echo no) $(ls -ld "$S" | cut -c1-10) $(cat "$S/bcawl0.sum")"
rm -f "$T/assoc"
run up bcawl0 "$T/sta.conf" sum1
check "up again, same config: nothing restarted, nothing re-read" "0 ||" "$rc $(log '^wpa_supplicant')|$(log 'reconfigure')|$(log 'ssd .*--start')"
run up bcawl0 "$T/sta.conf" sum2
check "up, config changed: wpa_cli reconfigure, the process kept" "0 wpa_cli bcawl0 reconfigure|" "$rc $(log 'reconfigure')|$(log '^wpa_supplicant')"
echo FAIL > "$T/reconf"; run up bcawl0 "$T/sta.conf" sum3; rm -f "$T/reconf"
check "up, reconfigure refused: restarted" "0 yes" "$rc $(log '^wpa_supplicant' | grep -q -- '-i bcawl0' && echo yes || echo no)"
run up bcawl0 "$T/sta.conf" sum3 restart
check "up restart (an AP interface appeared): stopped, started again" "0 yes yes" \
	"$rc $(log 'ssd --stop --pidfile '"$S"'/bcawl0.wpa.pid' | grep -q . && echo yes || echo no) $(log '^wpa_supplicant' | grep -q . && echo yes || echo no)"
run up bcawl0 /nonexistent sum
check "up, no config: refused" 1 "$rc"

# ---- the DHCP client's script ----
echo bcawl0 > "$T/run/gt-be98-wifi/stations"
dhcp() {	# reason [extra env]
	: > "$T/log"
	env reason="$1" interface=bcawl0 new_ip_address=192.0.2.20 new_subnet_cidr=24 \
		new_network_number=192.0.2.0 new_routers="192.0.2.1 192.0.2.254" \
		new_domain_name_servers="192.0.2.53 198.51.100.53" ${SH:-sh} "$H" > "$T/out" 2>&1
	rc=$?
}
: > "$T/run/gt-be98-wifi/routed"
dhcp BOUND
check "BOUND: lease, default via the first router at metric 3000, resolv for dnsmasq" \
	"0 ip=192.0.2.20/24 net=192.0.2.0/24 gw=192.0.2.1|ip route replace default via 192.0.2.1 dev bcawl0 metric 3000|nameserver 192.0.2.53 nameserver 198.51.100.53" \
	"$rc $(tr '\n' ' ' < "$S/bcawl0.lease" | sed 's/ dns=.*//')|$(log 'route replace default')|$(tr '\n' ' ' < "$D/resolv.conf" | sed 's/ $//')"
printf 'STA_METRIC=4000\nSTA_DEFAULT_ROUTE=0\n' > "$T/confd"; dhcp BOUND
check "BOUND, STA_DEFAULT_ROUTE=0: no default route of the box" "" "$(log 'route replace default via .* metric')"
: > "$T/confd"
dhcp NOCARRIER
check "NOCARRIER: lease gone, the default route deleted" "0 no ip route del default dev bcawl0 metric 3000" \
	"$rc $([ -f "$S/bcawl0.lease" ] && echo yes || echo no) $(log 'route del default')"
: > "$T/run/gt-be98-wifi/stations"; dhcp BOUND
check "a dhcpcd event for a netdev that is no station: ignored" "0 no" "$rc $([ -f "$S/bcawl0.lease" ] && echo yes || echo no)"
echo bcawl0 > "$T/run/gt-be98-wifi/stations"

# ---- routed networks ----
printf 'brwifi50 192.168.50.1/24\nbrwifi60 10.60.0.1/16\n' > "$T/run/gt-be98-wifi/routed"
rm -f "$S/bcawl0.lease"; run route
check "route, no lease: addresses, rules, unreachable table" \
	"0 ip addr replace 192.168.50.1/24 dev brwifi50|ip rule add iif brwifi50 table 181 priority 181|ip addr replace 10.60.0.1/16 dev brwifi60|ip rule add iif brwifi60 table 181 priority 181|ip route replace unreachable default table 181" \
	"$rc $(log '^ip (addr replace|rule add|route replace)')"
dhcp BOUND
check "route with the lease (from the BOUND event): default via the uplink + its subnet in table 181" \
	"ip route replace default via 192.0.2.1 dev bcawl0 table 181|ip route replace 192.0.2.0/24 dev bcawl0 table 181" \
	"$(log 'table 181' | tr '|' '\n' | grep 'route replace' | tr '\n' '|' | sed 's/|$//')"
check "nft: NAT of both subnets out of the station only, forward station-only" \
	"oifname \"bcawl0\" ip saddr { 192.168.50.0/24, 10.60.0.0/16 } masquerade|iifname \"brwifi50\" oifname \"bcawl0\" accept|iifname \"brwifi50\" drop|oifname \"brwifi60\" drop" \
	"$(grep -o 'oifname "bcawl0" ip saddr {[^}]*} masquerade' "$S/gt_be98_sta.nft")|$(grep -o 'iifname "brwifi50" oifname "bcawl0" accept' "$S/gt_be98_sta.nft")|$(grep -o 'iifname "brwifi50" drop' "$S/gt_be98_sta.nft")|$(grep -o 'oifname "brwifi60" drop' "$S/gt_be98_sta.nft")"
check "nft: checked (-c) before applied" "nft -c -f $S/gt_be98_sta.nft|nft -f $S/gt_be98_sta.nft" "$(log '^nft')"
check "dnsmasq: both bridges, ranges from the second host, router/DNS = the bridge, no loopback" \
	"dhcp-option=tag:brwifi50,option:router,192.168.50.1|dhcp-range=set:brwifi50,192.168.50.2,192.168.50.254,255.255.255.0,12h|dhcp-range=set:brwifi60,10.60.0.2,10.60.255.254,255.255.0.0,12h|interface=brwifi50|except-interface=lo" \
	"$(grep -E '^(interface=brwifi50|dhcp-range|dhcp-option=tag:brwifi50,option:router|except-interface)' "$D/dnsmasq.conf" | sort -t= -k1,1 -s | grep -v '^except' | tr '\n' '|')$(grep '^except' "$D/dnsmasq.conf")"
# dnsmasq drops to nobody before it watches the resolv-file's directory
# (1102-1143-os-sta U4): that directory and file must be readable by others,
# and the station state (0700) must not hold them
rf=$(sed -n 's/^resolv-file=//p' "$D/dnsmasq.conf")
check "dnsmasq's resolv-file: outside the 0700 state, directory 0755, file 0644" "$D/resolv.conf drwxr-xr-x -rw-r--r-- drwx------" \
	"$rf $(ls -ld "${rf%/*}" | cut -c1-10) $(ls -l "$rf" | cut -c1-10) $(ls -ld "$S" | cut -c1-10)"
check "dnsmasq's pid and lease files beside it" "$D/dnsmasq.pid $D/dnsmasq.leases" \
	"$(sed -n 's/^pid-file=//p' "$D/dnsmasq.conf") $(sed -n 's/^dhcp-leasefile=//p' "$D/dnsmasq.conf")"
check "forwarding held as sta (gt-be98-fwd), recorded" "gt-be98-fwd hold sta yes" "$(log 'gt-be98-fwd') $([ -f "$S/ipfwd" ] && echo yes || echo no)"
run route
check "route again, same networks: dnsmasq not restarted" "" "$(log '^dnsmasq')"
printf 'brwifi50 192.168.50.1/24\n' > "$T/run/gt-be98-wifi/routed"; run route
check "a routed network removed: its rule and address go, dnsmasq restarted" \
	"ip rule del iif brwifi60 table 181 priority 181|ip addr del 10.60.0.1/16 dev brwifi60|yes" \
	"$(log 'brwifi60' | tr '|' '\n' | grep -E 'rule del|addr del' | head -2 | tr '\n' '|')$(log '^dnsmasq' | grep -q . && echo yes || echo no)"
printf 'brwifi50 192.168.50.1/24\nbr0 192.168.70.1/24\nbrwifi51 192.168.71.1/24\n' > "$T/run/gt-be98-wifi/routed"; run route
check "route: a non-Wi-Fi bridge refused, a missing bridge skipped, rc 1, the valid one applied" "1 no no yes" \
	"$rc $(log 'dev br0' | grep -q . && echo yes || echo no) $(log 'brwifi51' | grep -q 'addr replace' && echo yes || echo no) $(log 'addr replace 192.168.50.1/24' | grep -q . && echo yes || echo no)"
printf 'brwifi50 192.168.50.1/24\n' > "$T/run/gt-be98-wifi/routed"
# control: nft refusing the ruleset is reported
sed -i 's/^STA_TABLE=.*//' "$T/confd"; echo 'REFUSE' > "$T/run/gt-be98-wifi/refuse"
cp "$H" "$T/helper"; sed -i 's/echo "# generated by gt-be98-wifi-sta - do not edit"$/echo "# generated by gt-be98-wifi-sta - do not edit REFUSE"/' "$T/helper"
: > "$T/log"; ${SH:-sh} "$T/helper" route > "$T/out" 2>&1; rc=$?
check "control: nft -c refusing the ruleset makes route fail, nothing applied" "1 " "$rc $(log '^nft -f')"
# unroute
run unroute
check "unroute: dnsmasq stopped, nft table, rule, address, table, forwarding released (sta)" \
	"0 yes|nft delete table ip gt_be98_sta|ip rule del iif brwifi50 table 181 priority 181|ip addr del 192.168.50.1/24 dev brwifi50|ip route flush table 181|yes" \
	"$rc $(log 'sta-dns/dnsmasq.pid' | grep -q stop && echo yes || echo no)|$(log '^nft delete')|$(log 'rule del')|$(log 'addr del')|$(log 'route flush')|$(log 'gt-be98-fwd release sta' | grep -q . && echo yes || echo no)"
: > "$T/run/gt-be98-wifi/routed"; run route
check "route with no routed network: unroute (no address, no nft table)" "0 " "$rc $(log 'addr replace')"

# ---- down ----
run down bcawl0
check "down: DHCP client and wpa_supplicant stopped, default route and addresses flushed" \
	"0 yes yes|ip route del default dev bcawl0 metric 3000|ip -4 addr flush dev bcawl0 scope global" \
	"$rc $(log "ssd --stop --pidfile $S/bcawl0.dhcp.pid" | grep -q . && echo yes || echo no) $(log "ssd --stop --pidfile $S/bcawl0.wpa.pid" | grep -q . && echo yes || echo no)|$(log 'route del default')|$(log 'addr flush')"
check "down: its state gone" "no no" "$([ -f "$S/bcawl0.sum" ] && echo yes || echo no) $([ -f "$S/bcawl0.lease" ] && echo yes || echo no)"
run down 'bcawl0;x'
check "down 'bcawl0;x': refused" 1 "$rc"
run nonsense
check "unknown command: usage, rc 2" "2 yes" "$rc $(grep -q 'gt-be98-wifi-sta up DEV' "$T/out" && echo yes || echo no)"

# ---- repeater: 4-address mode before the join, a port of the repeated bridge ----
mkdir -p "$T/run/gt-be98-wifi/gen"; P="$T/run/gt-be98-wifi/gen/plan"
echo 'repeater bcawl0 multiap brwifi60' > "$P"
run repeater bcawl0
check "repeater: mode and bridge from the plan" "0 multiap brwifi60" "$rc $(cat "$T/out")"
rm -f "$T/4addr-bcawl0" "$T/net/bcawl0/master"; echo 'STA_WAIT=1' > "$T/confd"
run up bcawl0 "$T/sta.conf" rs1
check "up repeater: 4addr on and the bridge port BEFORE wpa_supplicant, once" \
	"0 iw dev bcawl0 set type managed|iw dev bcawl0 set 4addr on|ip link set dev bcawl0 master brwifi60|ip link set dev bcawl0 up|wpa_supplicant" \
	"$rc $(log '^(iw dev bcawl0 set|ip link set dev bcawl0|wpa_supplicant)' | sed 's/|wpa_supplicant [^|]*/|wpa_supplicant/')"
check "up repeater: wpa_supplicant also on the bridge (-b: EAPOL to a bridge port)" "yes" \
	"$(log '^wpa_supplicant' | grep -q -- '-i bcawl0 -b brwifi60 -c' && echo yes || echo no)"
check "control: the first (3-address) station started without -b" "1 0" \
	"$(grep -c '^wpa_supplicant -B -i bcawl0 -c ' "$T/log.first") $(grep -c '^wpa_supplicant .* -b ' "$T/log.first")"
check "up repeater: no DHCP client (a bridge port is no IP host)" "no" \
	"$(log 'ssd --start' | grep -q 'dhcp.pid' && echo yes || echo no)"
run up bcawl0 "$T/sta.conf" rs1
check "up repeater again: already a port, nothing restarted or re-bridged" "0 |" \
	"$rc $(log '^wpa_supplicant')|$(log 'master brwifi')"
# the mode changes under a running station: it rejoins in the new mode
: > "$P"
run up bcawl0 "$T/sta.conf" rs2
check "repeater off under a running station: restarted, detached, 4addr off" "0 yes ip link set dev bcawl0 nomaster|iw dev bcawl0 set 4addr off" \
	"$rc $(log '^wpa_supplicant' | grep -q . && echo yes || echo no) $(log '(nomaster|4addr off)')"
check "control: a 3-address station gets its DHCP client again" "yes" \
	"$(log 'ssd --start' | grep -q 'dhcp.pid' && echo yes || echo no)"
echo 'repeater bcawl0 4addr brwifi60' > "$P"
run up bcawl0 "$T/sta.conf" rs3
check "repeater on under a running station: restarted in 4addr, bridged" "0 yes iw dev bcawl0 set 4addr on|ip link set dev bcawl0 master brwifi60" \
	"$rc $(log '^wpa_supplicant' | grep -q . && echo yes || echo no) $(log '(4addr on|master brwifi)')"
echo 'repeater bcawl0 4addr brwifi61' > "$P"
run up bcawl0 "$T/sta.conf" rs4
check "repeater bridge missing: reported, the old port left, rc 0" "0 ip link set dev bcawl0 nomaster yes" \
	"$rc $(log 'nomaster') $(grep -q 'repeater bridge brwifi61 missing' "$T/out" && echo yes || echo no)"
echo 'repeater bcawl0 4addr -' > "$P"
run repeater bcawl0
check "repeater with no repeated network: bridge -" "0 4addr -" "$rc $(cat "$T/out")"
echo 'repeater bcawl0 4addr brwifi60' > "$P"; run up bcawl0 "$T/sta.conf" rs5
run down bcawl0
check "down repeater: detached, 4addr off" "0 ip link set dev bcawl0 nomaster|iw dev bcawl0 set 4addr off" "$rc $(log '(nomaster|4addr)')"
: > "$P"; run repeater bcawl0
check "control: no repeater line, exit 1" "1 " "$rc $(cat "$T/out")"

# ---- bridged (owner 11-23): the client Wi-Fi's bridging, and its witness ----
mkdir -p "$T/net/bcawl0"; echo 02:00:00:00:00:b0 > "$T/net/bcawl0/address"
printf 'wpa_state=COMPLETED\nssid=up\n' > "$T/wpa-state-bcawl0"
echo 'repeater bcawl0 4addr brwifi60' > "$P"; mkdir -p "$T/net/brwifi60/bridge"; rm -f "$T/net/bcawl0/master"
run up bcawl0 "$T/sta.conf" rs7
check "4addr port: the witness table loaded (own / foreign unicast counters on bcawl0)" "yes yes" \
	"$(grep -q 'iifname "bcawl0" ether daddr 02:00:00:00:00:b0 counter' "$T/wtable" 2>/dev/null && echo yes || echo no) $(grep -q 'iifname "bcawl0" ether daddr != 02:00:00:00:00:b0 ether daddr & 01:00:00:00:00:00 == 00:00:00:00:00:00 counter' "$T/wtable" 2>/dev/null && echo yes || echo no)"
echo "12 0" > "$T/wcount"; run bridged bcawl0
check "4addr, only frames for the station itself: unproven" "bridged unproven mode=4addr bridge=brwifi60 own=12 foreign=0" "$(cut -d' ' -f1-6 "$T/out")"
echo "12 3" > "$T/wcount"; run bridged bcawl0
check "4addr, frames for another address: bridged yes" "bridged yes mode=4addr own=12 foreign=3" "$(cut -d' ' -f1-3,5,6 "$T/out")"
echo 'repeater bcawl0 multiap brwifi60' > "$P"; run bridged bcawl0
check "multiap associated: yes (wpa_supplicant completes it only with a backhaul BSS)" "bridged yes mode=multiap" "$(cut -d' ' -f1-3 "$T/out")"
printf 'wpa_state=SCANNING\n' > "$T/wpa-state-bcawl0"; run bridged bcawl0
check "not associated: no" "bridged no" "$(cut -d' ' -f1-2 "$T/out")"
: > "$P"; printf 'wpa_state=COMPLETED\n' > "$T/wpa-state-bcawl0"; run bridged bcawl0
check "3-address: no, never a bridge port" "bridged no mode=3addr bridge=-" "$(cut -d' ' -f1-4 "$T/out")"
run up bcawl0 "$T/sta.conf" rs8
check "leaving repeater mode drops the witness table" no "$([ -f "$T/wtable" ] && echo yes || echo no)"

# ---- the FALLBACK (owner 11-23): unproven / not joined STA_BRIDGE_WAIT s -> 3-address, the
# network's addresses onto the station; STA_REBRIDGE s later bridging again ----
printf '#!/bin/sh\necho "l2 $*" >> "$FAKE/log"\n' > "$T/bin/l2"; printf '#!/bin/sh\necho "addrfollow" >> "$FAKE/log"\n' > "$T/bin/af"; chmod +x "$T/bin/l2" "$T/bin/af"
export GT_BE98_L2="$T/bin/l2" GT_BE98_STA_ADDR_FOLLOW="$T/bin/af"
U="$T/run/gt-be98-wifi/sta-unbridged"; HOLD="$T/run/gt-be98-l2/uplink-wifi/brwifi100007"
mkdir -p "$T/net/brwifi100007/bridge"; printf 'STA_WAIT=1\nSTA_BRIDGE_WAIT=60\nSTA_REBRIDGE=600\n' > "$T/confd"
printf 'ctrl_interface=/run/wpa_supplicant\nnetwork={\n\tssid=7570\n\tmulti_ap_backhaul_sta=1\n}\n' > "$T/sta.conf"
echo 'repeater bcawl0 4addr brwifi100007' > "$P"; rm -f "$S/bcawl0.fb" "$T/net/bcawl0/master" "$U" "$HOLD"; run down bcawl0
assoc 5180 > "$T/assoc"; export GT_BE98_NOW=1000
run up bcawl0 "$T/sta.conf" fb1
check "bridging begins: a port of the network bridge, its uplink hold (no wired trunk VLAN), the trial at t=1000" "brwifi100007 yes yes trial 1000" \
	"$(basename "$(readlink "$T/net/bcawl0/master")") $([ -e "$HOLD" ] && echo yes || echo no) $(grep -q '^l2 sync' "$T/log" && echo yes || echo no) $(grep '^trial' "$S/bcawl0.fb")"
echo "9 0" > "$T/wcount"; GT_BE98_NOW=1030 run fbcheck bcawl0 "$T/sta.conf" fb1
check "t+30, unproven: still bridging" "bridging brwifi100007" "$(sed -n 's/^state //p' "$S/bcawl0.fb") $(basename "$(readlink "$T/net/bcawl0/master")")"
GT_BE98_NOW=1061 run fbcheck bcawl0 "$T/sta.conf" fb1
check "t+61, still unproven: FALLEN BACK: out of the bridge, 4addr off, the hold gone, the addresses follow (sta-unbridged), wpa restarted" \
	"fallen - off no bcawl0 brwifi100007 yes yes" \
	"$(sed -n 's/^state //p' "$S/bcawl0.fb") $(readlink "$T/net/bcawl0/master" || echo -) $(cat "$T/4addr-bcawl0") $([ -e "$HOLD" ] && echo yes || echo no) $(cat "$U") $(grep -q addrfollow "$T/log" && echo yes || echo no) $(grep -q 'ssd --stop --pidfile .*bcawl0.wpa.pid' "$T/log" && echo yes || echo no)"
check "... the rejoin uses a conf without the Multi-AP backhaul element" "yes 0" \
	"$(grep -q -- "-c $S/bcawl0.3addr.conf" "$T/log" && echo yes || echo no) $(grep -c multi_ap_backhaul_sta "$S/bcawl0.3addr.conf")"
GT_BE98_NOW=1100 run bridged bcawl0
check "bridged: no, says why and when it tries again" "bridged no yes 561s" \
	"$(cut -d' ' -f1-2 "$T/out") $(grep -q 'the other access point does not allow bridging' "$T/out" && echo yes || echo no) $(grep -o '[0-9]*s from now' "$T/out" | cut -d' ' -f1)"
run fbcheck bcawl0 "$T/sta.conf" fb1
GT_BE98_NOW=1400 run fbcheck bcawl0 "$T/sta.conf" fb1
check "fallen, before STA_REBRIDGE: nothing changes" "fallen -" "$(sed -n 's/^state //p' "$S/bcawl0.fb") $(readlink "$T/net/bcawl0/master" || echo -)"
GT_BE98_NOW=1661 run fbcheck bcawl0 "$T/sta.conf" fb1
check "t+600 fallen: bridging tried again (4addr on, port of the bridge, the addresses back, a new trial)" "brwifi100007 on no trial 1661" \
	"$(basename "$(readlink "$T/net/bcawl0/master")") $(cat "$T/4addr-bcawl0") $([ -e "$U" ] && echo yes || echo no) $(grep '^trial' "$S/bcawl0.fb")"
echo "9 4" > "$T/wcount"; GT_BE98_NOW=1700 run fbcheck bcawl0 "$T/sta.conf" fb1
GT_BE98_NOW=1900 run fbcheck bcawl0 "$T/sta.conf" fb1
check "control: frames for another address seen: bridged, and it stays (no fallback after the wait)" "bridged brwifi100007" \
	"$(sed -n 's/^state //p' "$S/bcawl0.fb") $(basename "$(readlink "$T/net/bcawl0/master")")"
# Multi-AP: the join not completed in the wait -> fallen back too
echo 'repeater bcawl0 multiap brwifi100007' > "$P"; run down bcawl0; rm -f "$T/net/bcawl0/master"
GT_BE98_NOW=2000 run up bcawl0 "$T/sta.conf" fb2; printf 'wpa_state=SCANNING\n' > "$T/wpa-state-bcawl0"
GT_BE98_NOW=2061 run fbcheck bcawl0 "$T/sta.conf" fb2
check "multiap not joined in 60 s: fallen back (the bridged join did not complete)" "fallen yes" \
	"$(sed -n 's/^state //p' "$S/bcawl0.fb") $(grep -q 'did not complete' "$S/bcawl0.fb" && echo yes || echo no)"
# [STA-TRUNK-RELOAD] the RT-BE86U leaf, 12-09: a reload restarted wpa_supplicant on a
# link bridged for 40 min; the monitor saw no supplicant, the trial was from the first
# join (stale) -> fallen at once -> rejoined WITHOUT multi_ap_backhaul_sta -> SCANNING
run down bcawl0; rm -f "$T/net/bcawl0/master"; printf 'wpa_state=COMPLETED\n' > "$T/wpa-state-bcawl0"
GT_BE98_NOW=3000 run up bcawl0 "$T/sta.conf" fb3; GT_BE98_NOW=3010 run fbcheck bcawl0 "$T/sta.conf" fb3
check "reload repro: multiap joined -> bridged" "bridged" "$(sed -n 's/^state //p' "$S/bcawl0.fb")"
printf 'wpa_state=SCANNING\n' > "$T/wpa-state-bcawl0"
GT_BE98_NOW=5400 run fbcheck bcawl0 "$T/sta.conf" fb3
check "reload repro: bridged, then not associated 40 min after the first trial: a NEW trial, not fallen" "bridging 5400 no" \
	"$(sed -n 's/^state //p' "$S/bcawl0.fb") $(sed -n 's/^trial //p' "$S/bcawl0.fb") $([ -f "$S/bcawl0.3addr.conf" ] && echo yes || echo no)"
GT_BE98_NOW=5430 run fbcheck bcawl0 "$T/sta.conf" fb3
check "... and within the wait: still bridging" "bridging" "$(sed -n 's/^state //p' "$S/bcawl0.fb")"
# a supplicant restart (reload) while bridging with a stale trial: the join is a new trial
fb_stale() { printf 'state bridging\ntrial 100\n' > "$S/bcawl0.fb"; }
fb_stale; GT_BE98_NOW=6000 run down bcawl0; fb_stale; GT_BE98_NOW=6000 run up bcawl0 "$T/sta.conf" fb4
printf 'wpa_state=SCANNING\n' > "$T/wpa-state-bcawl0"
check "a (re)started supplicant: the trial restarts at the join (6000, not 100)" "6000" "$(sed -n 's/^trial //p' "$S/bcawl0.fb")"
GT_BE98_NOW=6030 run fbcheck bcawl0 "$T/sta.conf" fb4
check "... 30 s later, not joined yet: still bridging (no 3-address conf)" "bridging no" \
	"$(sed -n 's/^state //p' "$S/bcawl0.fb") $([ -f "$S/bcawl0.3addr.conf" ] && echo yes || echo no)"
# a mesh leaf's trunk (plan bhtrunk): never falls back, however long the join takes
printf 'repeater bcawl0 multiap -\nbhtrunk bcawl0 80,10\n' > "$P"
GT_BE98_NOW=7000 run fbcheck bcawl0 "$T/sta.conf" fb4
GT_BE98_NOW=9000 run fbcheck bcawl0 "$T/sta.conf" fb4
check "trunk station (bhtrunk), not joined for 3000 s: never fallen, Multi-AP conf kept" "bridging no" \
	"$(sed -n 's/^state //p' "$S/bcawl0.fb") $([ -f "$S/bcawl0.3addr.conf" ] && echo yes || echo no)"
echo 'repeater bcawl0 multiap brwifi100007' > "$P"
run down bcawl0
check "down: the fallback state, the unbridged line and the hold cleared" "no no no" \
	"$([ -f "$S/bcawl0.fb" ] && echo yes || echo no) $([ -e "$U" ] && echo yes || echo no) $([ -e "$HOLD" ] && echo yes || echo no)"
unset GT_BE98_NOW

# ---- the band order (generator fallback=, plan staband): bandstep ----
BF="$T/run/gt-be98-wifi/sta-band"
sig() { printf 'RSSI=%s\nLINKSPEED=866\nNOISE=9999\nFREQUENCY=5955\n' "$1" > "$T/signal-bcawl0"; }
scan() { printf 'wpa_state=SCANNING\n' > "$T/wpa-state-bcawl0"; }
printf 'station 6g bcawl0 %s/sta.conf x -\nstaband 6g 6g,5gh,5gl\n' "$T" > "$P"; rm -f "$S/band" "$BF"
scan; GT_BE98_NOW=5000 run bandstep bcawl0
check "bandstep: first step unassociated, the band's timers start, nothing moves" "0 6g 5000 no" "$rc $(sed -n 's/^band //p' "$S/band") $(sed -n 's/^since //p' "$S/band") $([ -f "$BF" ] && echo yes || echo no)"
GT_BE98_NOW=5089 run bandstep bcawl0
check "bandstep: 89 s unassociated (STA_BAND_WAIT 90): stays" "no " "$([ -f "$BF" ] && echo yes || echo no) $(log rc-service)"
GT_BE98_NOW=5090 run bandstep bcawl0
check "bandstep: 90 s unassociated: the next band of the order (5gh), the service reloaded" "5gh rc-service gt-be98-wifi reload" "$(cat "$BF") $(log rc-service)"
sed -i 's/^staband 6g /staband 5gh /' "$P"; assoc 5500 > "$T/wpa-state-bcawl0"; sig -60
GT_BE98_NOW=5100 run bandstep bcawl0
check "bandstep: on 5gh, associated at -60 dBm: new band timers, associated, stays" "5gh 5100 5100 " "$(sed -n 's/^band //p' "$S/band") $(sed -n 's/^since //p' "$S/band") $(sed -n 's/^ok //p' "$S/band") $(log rc-service)"
GT_BE98_NOW=5200 run band
check "band: the band, the order, the association age" "0 band 5gh order 6g,5gh,5gl since 5100 associated 100s ago weak -" "$rc $(cat "$T/out")"
GT_BE98_NOW=6899 run bandstep bcawl0
check "bandstep: on a fallback band 1799 s: stays" "" "$(log rc-service)"
GT_BE98_NOW=6900 run bandstep bcawl0
check "bandstep: on a fallback band 1800 s (STA_BAND_RETURN): back to the first band" "6g rc-service gt-be98-wifi reload" "$(cat "$BF") $(log rc-service)"
sed -i 's/^staband 5gh /staband 6g /' "$P"; sig -85
GT_BE98_NOW=7000 run bandstep bcawl0
GT_BE98_NOW=7119 run bandstep bcawl0
check "bandstep: -85 dBm (weaker than -82) for 119 s: weak noted, stays" "7000 " "$(sed -n 's/^weak //p' "$S/band") $(log rc-service)"
sig -70; GT_BE98_NOW=7130 run bandstep bcawl0
check "control: the signal recovers: the weak mark cleared" "" "$(sed -n 's/^weak //p' "$S/band")"
sig -85; GT_BE98_NOW=7200 run bandstep bcawl0; GT_BE98_NOW=7320 run bandstep bcawl0
check "bandstep: weak for 120 s (STA_BAND_WEAK_TIME): forward to 5gh, says why" "5gh rc-service gt-be98-wifi reload yes" \
	"$(cat "$BF") $(log rc-service) $(grep -q 'client Wi-Fi band 6g -> 5gh: signal -85 dBm' "$T/out" && echo yes || echo no)"
sed -i 's/^staband 6g /staband 5gl /' "$P"; sig -90
GT_BE98_NOW=8000 run bandstep bcawl0; GT_BE98_NOW=8300 run bandstep bcawl0
check "bandstep: weak on the LAST band: no move (forward only)" "5gh " "$(cat "$BF") $(log rc-service)"
scan; GT_BE98_NOW=9000 run bandstep bcawl0; GT_BE98_NOW=9090 run bandstep bcawl0
check "bandstep: unassociated 90 s on the last band: the order wraps to the first" "6g" "$(cat "$BF")"
echo 'STA_BAND_WAIT=30' > "$T/confd"
sed -i 's/^staband 5gl /staband 6g /' "$P"; GT_BE98_NOW=9100 run bandstep bcawl0; GT_BE98_NOW=9130 run bandstep bcawl0
check "STA_BAND_WAIT=30 (conf.d): moves after 30 s" "5gh" "$(cat "$BF")"
: > "$T/confd"
printf 'station 6g bcawl0 %s/sta.conf x -\n' "$T" > "$P"
GT_BE98_NOW=9200 run bandstep bcawl0
check "no staband line (fallback= removed): the band state and the choice forgotten, band exit 1" "no no 1" \
	"$([ -f "$S/band" ] && echo yes || echo no) $([ -f "$BF" ] && echo yes || echo no) $(run band; echo $rc)"
rm -f "$T/signal-bcawl0"

# the uplink stays away: every round of the order takes twice as long, up to STA_BAND_RETURN (a move restarts
# the access points of two radios); an association starts over
cp "$P" "$T/plan.keep"; rm -rf "$S/band" "$BF" "$BF.tries"; scan
moves() {	# FROM TO: the seconds between the moves, the reload's effect (the plan's band) included
	local t=$1 l=$1 b out=
	while [ $t -le "$2" ]; do
		: > "$T/log"; GT_BE98_NOW=$t run bandstep bcawl0
		if [ -n "$(log rc-service)" ]; then out="$out $((t - l))"; l=$t; b=$(cat "$BF"); sed -i "s/^staband [^ ]* /staband $b /" "$P"; fi
		t=$((t + 30))
	done
	echo "${out# }"
}
printf 'station 6g bcawl0 %s/sta.conf x -\nstaband 6g 6g,5gh,5gl\n' "$T" > "$P"
check "bandstep: no uplink for hours: 90 s in the first round, twice that in each further one, at most 1800 s (+ the poll)" "90 120 120 210 210 210 390 390 390 750 750 750 1470 1470 1470 1830 1830" "$(moves 20000 32500)"
assoc 5955 > "$T/wpa-state-bcawl0"; sig -60; GT_BE98_NOW=33000 run bandstep bcawl0; check "  associated: forgotten" no "$([ -e "$BF.tries" ] && echo yes || echo no)"
scan; rm -f "$S/band"; check "  gone again: 90 s first" "90" "$(moves 40000 40100)"
cp "$T/plan.keep" "$P"; rm -rf "$S/band" "$BF" "$BF.tries"

# ---- the link watchdog: linkwatch (a station idle and not associated is escalated) ----
LW="$S/bcawl0.lw"
# a fresh fake supplicant; the previous one is killed first, or it outlives the test as an orphan
# that holds the caller's stdout pipe open (a `| tail` never returned)
lwsup() { [ -s "$S/bcawl0.wpa.pid" ] && kill "$(cat "$S/bcawl0.wpa.pid")" 2>/dev/null; sleep 1000 & echo $! > "$S/bcawl0.wpa.pid"; }
echo 'STA_WAIT=1' > "$T/confd"; rm -f "$LW" "$T/assoc"; scan; lwsup
GT_BE98_NOW=10000 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: first idle sight: the period starts, nothing done" "0 10000 0 " "$rc $(sed -n 's/^since //p' "$LW") $(sed -n 's/^step //p' "$LW") $(log '^(wpa_cli.*(enable_network|reassociate)|wpa_supplicant -B|rc-service)')"
GT_BE98_NOW=10059 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: 59 s idle (STA_LINK_IDLE 60): nothing" "" "$(log '^(wpa_cli.*(enable_network|reassociate)|wpa_supplicant -B|rc-service)')"
GT_BE98_NOW=10060 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: 60 s idle: step 1 = enable_network all + reassociate, to syslog" "wpa_cli bcawl0 enable_network all|wpa_cli bcawl0 reassociate yes 1" \
	"$(log '^wpa_cli.*(enable_network|reassociate)') $(grep -q 'logger.*linkwatch.*step 1' "$T/log" && echo yes || echo no) $(sed -n 's/^step //p' "$LW")"
GT_BE98_NOW=10119 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: 59 s after step 1: nothing" "" "$(log '^(wpa_cli.*(enable_network|reassociate)|wpa_supplicant -B|rc-service)')"
GT_BE98_NOW=10120 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: 60 s after step 1: step 2 = wpa_supplicant restarted, to syslog" "yes yes 2 " \
	"$(grep -q '^wpa_supplicant -B -i bcawl0' "$T/log" && echo yes || echo no) $(grep -q 'logger.*linkwatch.*step 2' "$T/log" && echo yes || echo no) $(sed -n 's/^step //p' "$LW") $(log 'rc-service')"
GT_BE98_NOW=10180 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: 60 s after step 2: step 3 = gt-be98-wifi restarted, to syslog, next gap doubled" "rc-service gt-be98-wifi restart yes 10180 1200" \
	"$(log 'rc-service') $(grep -q 'logger.*linkwatch.*step 3, gt-be98-wifi restarted' "$T/log" && echo yes || echo no) $(sed -n 's/^svc //p' "$LW") $(sed -n 's/^gap //p' "$LW")"
lwsup; GT_BE98_NOW=10240 run linkwatch bcawl0 "$T/sta.conf" sumlw; GT_BE98_NOW=10300 run linkwatch bcawl0 "$T/sta.conf" sumlw
lwsup; GT_BE98_NOW=10360 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: step 3 again 180 s later (gap 1200): rate-limited, step 1 instead, to syslog" "|wpa_cli bcawl0 enable_network all|wpa_cli bcawl0 reassociate yes" \
	"$(log 'rc-service')|$(log '^wpa_cli.*(enable_network|reassociate)') $(grep -q 'logger.*linkwatch.*rate-limited' "$T/log" && echo yes || echo no)"
printf 'wpa_state=ASSOCIATING\n' > "$T/wpa-state-bcawl0"; GT_BE98_NOW=10400 run linkwatch bcawl0 "$T/sta.conf" sumlw
scan; GT_BE98_NOW=10459 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "control: ASSOCIATING is working on it: the idle period restarts (59 s later: nothing), the service gap kept" "10400 1200 " \
	"$(sed -n 's/^since //p' "$LW") $(sed -n 's/^gap //p' "$LW") $(log '^(wpa_cli.*(enable_network|reassociate)|wpa_supplicant -B|rc-service)')"
GT_BE98_NOW=11380 run linkwatch bcawl0 "$T/sta.conf" sumlw; lwsup; GT_BE98_NOW=11440 run linkwatch bcawl0 "$T/sta.conf" sumlw
GT_BE98_NOW=11500 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: the gap doubles up to STA_LINK_SVC_MAX (1200 -> 2400 at the 2nd service restart)" "rc-service gt-be98-wifi restart 2400" "$(log 'rc-service') $(sed -n 's/^gap //p' "$LW")"
printf 'svc 0\ngap 3600\nstep 2\nsince 1\n' > "$LW"; GT_BE98_NOW=20000 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: the gap is capped at STA_LINK_SVC_MAX (3600)" "3600" "$(sed -n 's/^gap //p' "$LW")"
assoc 5180 > "$T/wpa-state-bcawl0"; GT_BE98_NOW=20010 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "linkwatch: associated: state forgotten, the recovery said to syslog" "no yes" \
	"$([ -f "$LW" ] && echo yes || echo no) $(grep -q 'logger.*linkwatch: associated again' "$T/log" && echo yes || echo no)"
printf 'STA_WAIT=1\nSTA_LINKWATCH=0\n' > "$T/confd"; scan
GT_BE98_NOW=30000 run linkwatch bcawl0 "$T/sta.conf" sumlw; GT_BE98_NOW=30100 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "STA_LINKWATCH=0: off, nothing done, no state" "no " "$([ -f "$LW" ] && echo yes || echo no) $(log '^(wpa_cli.*(enable_network|reassociate)|wpa_supplicant -B|rc-service)')"
printf 'STA_WAIT=1\nSTA_LINK_IDLE=30\n' > "$T/confd"; rm -f "$LW"
GT_BE98_NOW=40000 run linkwatch bcawl0 "$T/sta.conf" sumlw; GT_BE98_NOW=40030 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "STA_LINK_IDLE=30 (conf.d): step 1 after 30 s" "1" "$(sed -n 's/^step //p' "$LW")"
# step 3 held while the driver refuses a channel (sta_halt_ch of the RECOVERY line of the health node of
# the station's own radio, PCIe domain 2 here); every other answer of the node is no hold
echo 'STA_WAIT=1' > "$T/confd"
N="$T/dbg/bca/dom2/health"; mkdir -p "${N%/*}" "$T/dbg/bca/dom0" "$T/dbg/bca/dom10" "$T/pci/0002:01:00.0"; ln -sfn "$T/pci/0002:01:00.0" "$T/net/bcawl0/device"
health() {	# health <the end of the RECOVERY line> [<file>]
	printf 'radio 6726b0 fw_halted=0\nRECOVERY radio_rebind=1 rebind_n=2 ok=2 fail=0 refused=0 given_up=0 why=trap | stg_live_skip=0 rxr_legacy=0%s\nRXRATE 0\n' "$1" > "${2:-$N}"
}
lwat() {	# lwat <now> [<svc> <gap>]: one step at <now>; with svc and gap: step 2 was taken 60 s before
	[ $# = 1 ] || printf 'since %s\nstep 2\nsvc %s\ngap %s\n' "$(($1 - 60))" "$2" "$3" > "$LW"
	lwsup; GT_BE98_NOW=$1 GT_BE98_DEBUGFS="$T/dbg" run linkwatch bcawl0 "$T/sta.conf" sumlw
}
lws() { tr '\n' ' ' < "$LW" 2>/dev/null; }
lwl() { grep -c '^logger.*linkwatch' "$T/log"; }
did() { log '^(wpa_cli.*(enable_network|reassociate)|wpa_supplicant -B|rc-service)' | sed 's/ -i bcawl0 .*//'; }
health ' | sta_halt_ch=1 sta_join_refused=3'; lwat 50000 0 600
check "linkwatch, a channel refused: step 3 held: no service restart, step 1 instead" "wpa_cli bcawl0 enable_network all|wpa_cli bcawl0 reassociate" "$(did)"
check "... one line in syslog, which says why and what to do" "1 yes" \
	"$(lwl) $(grep -q '^logger.*step 3 held, .*the Wi-Fi driver refuses 1 channel(s) on this radio.*halted its firmware.*side is fixed: rc-service gt-be98-wifi restart' "$T/log" && echo yes || echo no)"
check "... not counted as a restart (svc, gap), step 1 noted, the next idle period from here" "since 50000 step 1 svc 0 gap 600 " "$(lws)"
lwat 50010
check "... the next poll: nothing said, nothing done" "0||since 50000 step 1 svc 0 gap 600 " "$(lwl)|$(did)|$(lws)"
lwat 50060
check "... 60 s later step 2 as ever: the supplicant restarted" "wpa_supplicant -B|since 50060 step 2 svc 0 gap 600 " "$(did)|$(lws)"
lwat 50120
check "... then held again: one line, no service restart" "1 yes 0" "$(lwl) $(grep -q '^logger.*step 3 held' "$T/log" && echo yes || echo no) $(grep -c '^rc-service' "$T/log")"
health ' | sta_halt_ch=0 sta_join_refused=0'; lwat 50180; lwat 50240
check "the count back at 0 (the module reloaded): step 3 the next time it is due, the gap from its old value" "rc-service gt-be98-wifi restart|since 50240 step 0 svc 50240 gap 1200 " "$(did)|$(lws)"
health ' | sta_halt_ch=2 sta_join_refused=9'; lwat 60000 59500 1200
check "held inside the service gap: the gap kept as it was, the hold is what is said" "0 since 60000 step 1 svc 59500 gap 1200 yes" \
	"$(grep -c '^rc-service' "$T/log") $(lws)$(grep -q '^logger.*step 3 held.*refuses 2 channel' "$T/log" && echo yes || echo no)"
health ' | sta_halt_ch=0 sta_join_refused=0'; lwat 60000 59500 1200
check "control: 0 inside the gap: rate-limited as ever" "0 yes" "$(grep -c '^rc-service' "$T/log") $(grep -q '^logger.*rate-limited (700s left)' "$T/log" && echo yes || echo no)"
health ' | sta_halt_ch=1 sta_join_refused=3'; assoc 5180 > "$T/wpa-state-bcawl0"; lwat 61000 0 600
check "associated while a channel is refused (another one): state forgotten, no hold said" "no 0" "$([ -f "$LW" ] && echo yes || echo no) $(grep -c 'step 3 held' "$T/log")"
scan
nohold() {	# nohold <what the node is>: step 3 restarts the service as ever
	lwat 70000 0 600
	check "no hold: $1: step 3 restarts the service" "rc-service gt-be98-wifi restart|since 70000 step 0 svc 70000 gap 1200 |0" "$(did)|$(lws)|$(grep -c 'step 3 held' "$T/log")"
}
health ' | sta_halt_ch=0 sta_join_refused=7'; nohold "0 channels refused (joins refused earlier)"
health ''; nohold "the field absent (a driver without the retry limit)"
for v in x '' -1 3x 1.5 0x1 99999999999999999999; do health " | sta_halt_ch=$v sta_join_refused=3"; nohold "the field is '$v'"; done
printf 'verdict=UNREAD sta_halt_ch=4\n' > "$N"; nohold "no RECOVERY line"
: > "$N"; nohold "an empty node"
rm -f "$N"; mkdir "$N"; nohold "a node that cannot be read"
rmdir "$N"; nohold "no node (debugfs not mounted, the driver gone)"
health ' | sta_halt_ch=1 sta_join_refused=3' "$T/dbg/bca/dom0/health"; health ' | sta_halt_ch=1 sta_join_refused=3' "$T/dbg/bca/dom10/health"; health ' | sta_halt_ch=0 sta_join_refused=0'
nohold "a channel refused on another radio only"
rm -f "$T/net/bcawl0/device"; health ' | sta_halt_ch=1 sta_join_refused=3'; nohold "a netdev without a device"
mkdir -p "$T/pci/000a:01:00.0"; ln -sfn "$T/pci/000a:01:00.0" "$T/net/bcawl0/device"; lwat 80000 0 600
check "PCIe domain 000a is dom10: held" "0 yes" "$(grep -c '^rc-service' "$T/log") $(grep -q 'step 3 held' "$T/log" && echo yes || echo no)"
rm -rf "${T:?}/net/bcawl0/device" "${T:?}/dbg"; rm -f "$LW"
run linkwatch eth0 "$T/sta.conf" sumlw
check "linkwatch eth0: refused" 1 "$rc"
# the limit of step 3 across the monitor's restart: the service restart ends in a new monitor, which keeps
# the time of that restart and the gap, never the idle period or the step
printf 'STA_WAIT=0\nSTA_POLL=3\n' > "$T/confd"
mon() {	# mon <now>: the real monitor starts, and is stopped before its first poll
	local i=0 p
	: > "$T/log"; GT_BE98_NOW=$1 ${SH:-sh} "$H" monitor > "$T/out" 2>&1 & p=$!
	while ! grep -q '^logger.*monitor: every' "$T/log" && [ $i -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
	kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
}
lwst() { if [ -f "$LW" ]; then lws; else echo none; fi; }
rm -f "$LW"; scan
printf 'since 1\nstep 2\nsvc 0\ngap 600\n' > "$LW"; mon 90000
check "a new monitor: an old idle period without a service restart: forgotten" none "$(lwst)"
lwat 90000 0 600; mon 90040
check "a new monitor after step 3: the restart's time and the gap kept, the idle period and the step not" "since  step 0 svc 90000 gap 1200 " "$(lwst)"
lwat 90050
check "... its first poll does nothing, the idle period starts there" "||since 90050 step 0 svc 90000 gap 1200 " "$(did)|$(grep '^logger' "$T/log")|$(lwst)"
lwat 91079; a=$(did); lwat 91139; a="$a|$(did)"; lwat 91199
check "... steps 1 and 2 as ever; step 3 due 1199 s after the restart: rate-limited" "wpa_cli bcawl0 enable_network all|wpa_cli bcawl0 reassociate|wpa_supplicant -B|0 yes" \
	"$a|$(grep -c '^rc-service' "$T/log") $(grep -q '^logger.*rate-limited (1s left)' "$T/log" && echo yes || echo no)"
lwat 91259; lwat 91319
check "... the next time it is due the gap is over: restarted, the gap doubled again" "rc-service gt-be98-wifi restart|since 91319 step 0 svc 91319 gap 2400 " "$(did)|$(lwst)"
mon 91360; assoc 5180 > "$T/wpa-state-bcawl0"; lwat 91370
check "associated after that restart: said, the limit forgotten" "yes none" "$(grep -q "^logger.*associated again (last step 0, a service restart at 91319)" "$T/log" && echo yes || echo no) $(lwst)"
scan; mon 91400
check "no state file (a reboot, or associated since): a new monitor makes none" none "$(lwst)"
# an outage of 55 min, polled once a minute, each service restart ending in a new monitor 40 s later
printf 'STA_WAIT=0\nSTA_POLL=3\nSTA_LINK_SVC_MIN=300\nSTA_LINK_SVC_MAX=1200\n' > "$T/confd"; : > "$T/restarts"
t=0
while [ $t -le 3300 ]; do
	lwat $((100000 + t))
	if grep -q '^rc-service gt-be98-wifi restart' "$T/log"; then printf '%s ' $t >> "$T/restarts"; mon $((100000 + t + 40)); fi
	t=$((t + 60))
done
check "an outage of 55 min (gap 300 to 1200): service restarts after 180 s, then 600, 1200 and 1200 s apart" "180 780 1980 3180 " "$(cat "$T/restarts")"
# a state that cannot be right is no state: it never holds step 3 back
printf 'STA_WAIT=0\nSTA_POLL=3\n' > "$T/confd"
for v in "since 1|step 2|svc 200000|gap 3600" "since 1|step 2|svc 199000|gap 1"; do
	echo "$v" | tr '|' '\n' > "$LW"; mon 200000; v=${v#since 1|step 2|}
	check "kept: ${v%|*}, ${v#*|} (a new monitor at 200000)" "since  step 0 ${v%|*} ${v#*|} " "$(lwst)"
done
for v in "svc 200001|gap 1200" "svc 199000|gap 3601" "svc 199000|gap x" "svc 199000|gap -5" "svc 199000|gap 0" "svc 199000|gap 0900" "svc 199000|gap " \
	"svc 199000" "svc x|gap 1200" "svc |gap 1200" "svc 0|gap 1200" "gap 1200" "svc 99999999999999999999|gap 1200" "svc 199000|gap 99999999999999999999" ""; do
	echo "since 1|step 2|$v" | tr '|' '\n' > "$LW"; mon 200000
	check "not kept: '$v'" none "$(lwst)"
done
: > "$LW"; mon 200000; check "not kept: an empty file" none "$(lwst)"
lwat 200000; lwat 200060; lwat 200120; lwat 200180
check "... and step 3 comes when it is due, with the first gap" "rc-service gt-be98-wifi restart|since 200180 step 0 svc 200180 gap 1200 " "$(did)|$(lwst)"
# the hold and the limit: a held step 3 is no restart, and the gap runs on under it
mkdir -p "${N%/*}" "$T/pci/0002:01:00.0"; ln -sfn "$T/pci/0002:01:00.0" "$T/net/bcawl0/device"; health ' | sta_halt_ch=1 sta_join_refused=3'
mon 200220; lwat 200230; lwat 200290; lwat 200350; lwat 200410
check "a channel refused inside the gap: held, the restart's time and the gap untouched" "yes 0 since 200410 step 1 svc 200180 gap 1200 " \
	"$(grep -q '^logger.*step 3 held' "$T/log" && echo yes || echo no) $(grep -c '^rc-service' "$T/log") $(lwst)"
mon 200450
check "... the next monitor keeps them too" "since  step 0 svc 200180 gap 1200 " "$(lwst)"
health ' | sta_halt_ch=0 sta_join_refused=0'; lwat 200460; lwat 200520; lwat 200580; lwat 200640
check "... the count back at 0 inside the gap: rate-limited, no restart" "0 yes" "$(grep -c '^rc-service' "$T/log") $(grep -q '^logger.*rate-limited (740s left)' "$T/log" && echo yes || echo no)"
lwat 201320; lwat 201380
check "... after the gap: restarted, the gap doubled once" "rc-service gt-be98-wifi restart|since 201380 step 0 svc 201380 gap 2400 " "$(did)|$(lwst)"
rm -rf "${T:?}/net/bcawl0/device" "${T:?}/dbg"
check "the monitor runs linkwatch for every station" yes "$(sed -n '/^monitor()/,/^}/p' "$H" | grep -q 'linkwatch "$d" "$c" "$s"' && echo yes || echo no)"
: > "$T/confd"; kill "$(cat "$S/bcawl0.wpa.pid")" 2>/dev/null; rm -f "$LW"

# ---- [LW-RATE] the D4 stall vs the service restart it causes (leaf 12-21: a step 3 every ~65 s) ----
# The supplicant log is appended across restarts: only what follows the monitor's start counts;
# a step 3's rate limit (svc, gap) is carried over the restart; its idle period is not.
WL="$T/logs/wpa_supplicant-bcawl0.log"; mkdir -p "$T/logs"
printf '#!/bin/sh\ncat "$FAKE/dmesg" 2>/dev/null\n' > "$T/bin/dmesg"; chmod +x "$T/bin/dmesg"; : > "$T/dmesg"
lwmon() {	# the monitor's start, then stopped (no station in the plan: the loop does nothing)
	${SH:-sh} "$H" monitor > /dev/null 2>&1 & m=$!; sleep 1; kill $m 2>/dev/null; wait $m 2>/dev/null
}
echo 'STA_WAIT=1' > "$T/confd"; rm -f "$LW" "$S/bcawl0.lwlog"; scan; lwsup
printf 'CTRL-EVENT-SCAN-FAILED ret=-16\nCTRL-EVENT-SCAN-FAILED ret=-16\n' > "$WL"
GT_BE98_NOW=50000 run linkwatch bcawl0 "$T/sta.conf" sumlw; GT_BE98_NOW=50010 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "LW-RATE: 2 scans failed -16: D4, step 3 at the next poll, its limit noted for the restart (svc gap)" "rc-service gt-be98-wifi restart|svc 50010|gap 1200" \
	"$(log 'rc-service')|$(sed -n '/^svc /p;/^gap /p' "$LW" 2>/dev/null | tr '\n' '|' | sed 's/|$//')"
lwmon
check "LW-RATE: the monitor's start keeps the step-3 limit, not the idle period; the log size marked" "svc=50010 gap=1200 step=0 since= lwlog=$(wc -c < "$WL")" \
	"svc=$(sed -n 's/^svc //p' "$LW") gap=$(sed -n 's/^gap //p' "$LW") step=$(sed -n 's/^step //p' "$LW") since=$(sed -n 's/^since //p' "$LW") lwlog=$(cat "$S/bcawl0.lwlog" 2>/dev/null)"
GT_BE98_NOW=50075 run linkwatch bcawl0 "$T/sta.conf" sumlw; GT_BE98_NOW=50085 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "LW-RATE: after the restart the failures logged before it do not count: no step 3" "" "$(log '^(wpa_cli.*(enable_network|reassociate)|wpa_supplicant -B|rc-service)')"
printf 'CTRL-EVENT-SCAN-FAILED ret=-16\nCTRL-EVENT-SCAN-FAILED ret=-16\n' >> "$WL"
GT_BE98_NOW=50095 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "LW-RATE: new failures within the carried gap (1200 s): no service restart" "" "$(log 'rc-service')"
GT_BE98_NOW=50135 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "LW-RATE: ... the plain idle steps instead (60 s: step 1), still no service restart" "|wpa_cli bcawl0 enable_network all|wpa_cli bcawl0 reassociate 1" \
	"$(log 'rc-service')|$(log '^wpa_cli.*(enable_network|reassociate)') $(sed -n 's/^step //p' "$LW")"
assoc 5180 > "$T/wpa-state-bcawl0"; GT_BE98_NOW=50100 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "LW-RATE: associated: the limit forgotten" "no" "$([ -f "$LW" ] && echo yes || echo no)"
# the hold meets the D4 shortcut (RT-BE86U): while the driver refuses a channel a firmware stall must
# not ask for step 3 at every poll (it would be held each time: one line and one step 1 per 10 s)
scan; rm -f "$LW"; echo 0 > "$S/bcawl0.lwlog"; mkdir -p "${N%/*}" "$T/pci/0002:01:00.0"; ln -sfn "$T/pci/0002:01:00.0" "$T/net/bcawl0/device"; health ' | sta_halt_ch=1 sta_join_refused=3'; lwh=0; lwr=0
for lwt in 70000 70010 70020; do GT_BE98_NOW=$lwt GT_BE98_DEBUGFS="$T/dbg" run linkwatch bcawl0 "$T/sta.conf" sumlw; lwh=$((lwh + $(grep -c 'step 3 held' "$T/log" || true))); lwr=$((lwr + $(grep -c '^rc-service' "$T/log" || true))); done
check "LW-RATE: a firmware stall while a channel is refused: the shortcut waits, step 3 is not asked at each poll" "0 0" "$lwh $lwr"
health ' | sta_halt_ch=0 sta_join_refused=0'; rm -f "$LW"; lwr=0
for lwt in 71000 71010; do GT_BE98_NOW=$lwt GT_BE98_DEBUGFS="$T/dbg" run linkwatch bcawl0 "$T/sta.conf" sumlw; lwr=$((lwr + $(grep -c '^rc-service' "$T/log" || true))); done
check "LW-RATE: ... control: the same stall with no channel refused goes straight to step 3" "1" "$lwr"
# a monitor start with no step 3 before it (a boot, an operator restart): the failures logged
# before it still do not count
scan; rm -f "$LW"; printf 'CTRL-EVENT-SCAN-FAILED ret=-16\nCTRL-EVENT-SCAN-FAILED ret=-16\n' > "$WL"; lwmon
GT_BE98_NOW=60000 run linkwatch bcawl0 "$T/sta.conf" sumlw; GT_BE98_NOW=60010 run linkwatch bcawl0 "$T/sta.conf" sumlw
check "LW-RATE: no carried limit, failures only from before the monitor's start: no D4 step 3" "" "$(log 'rc-service')"
# the GT-BE98 (no board line): no D4 and no log mark; the limit is carried as on every board (lw_carry)
scan; rm -f "$LW" "$S/bcawl0.lwlog"; printf 'since 1\nstep 2\nsvc 1\ngap 1200\n' > "$LW"
GT_BE98_RELEASE_FILE=/dev/null lwmon
check "LW-RATE GT-BE98: the monitor marks no log; the limit is carried as on every board, the idle period is not" "svc=1 gap=1200 step=0 since= lwlog=no" \
	"svc=$(sed -n 's/^svc //p' "$LW" 2>/dev/null) gap=$(sed -n 's/^gap //p' "$LW" 2>/dev/null) step=$(sed -n 's/^step //p' "$LW" 2>/dev/null) since=$(sed -n 's/^since //p' "$LW" 2>/dev/null) lwlog=$([ -f "$S/bcawl0.lwlog" ] && echo yes || echo no)"
: > "$T/confd"; kill "$(cat "$S/bcawl0.wpa.pid")" 2>/dev/null; rm -f "$LW" "$S/bcawl0.lwlog" "$WL" "$T/bin/dmesg"

if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED"; fi
exit $fail
