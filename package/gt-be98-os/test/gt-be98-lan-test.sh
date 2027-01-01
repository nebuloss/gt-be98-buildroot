#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Unit test of the wired-LAN policy (no device, no root): sh test/gt-be98-lan-test.sh
#  1. sbin/gt-be98-netguard --selftest (the bridge-port verdicts, with controls);
#  2. init.d/gt-be98-lan load_conf: which LAN_PORTS / LAN_BRIDGE / LAN_ADDR it
#     accepts (rnr0 never);
#  2c-2e. the routed wired LAN (D19): the rule set in NAT / refused / plain mode
#     (checked by the kernel with `unshare -rn nft -c -f`, with a bad-rule-set
#     control), the subnet helpers and the NAT clash check;
#  3. init.d/gt-be98-router load_conf: a router LAN may be the wired LAN bridge,
#     never a bare wired port or a brwifi bridge; refused when gt-be98-lan owns
#     an address on a bridge ROUTER_LANS does not list.
# The service scripts are sourced with the OpenRC helpers stubbed.
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [BOARD-GATE] these checks exercise the RT-BE86U leaf line (mesh leaf, its jacks
# rnr3..rnr6, ...): its image's release file says "board RT-BE86U". The GT-BE98's
# side of each gate: gt-be98-boardgate-test.sh
BG86=$(mktemp); printf 'release=test\nboard RT-BE86U\n' > "$BG86"; export GT_BE98_RELEASE_FILE="$BG86"
SRC="$here/../src"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
# the host's own /etc/gt-be98-networks.conf never reaches a case (4g sets its own)
GT_BE98_NETWORKS=$T/no-networks.conf; export GT_BE98_NETWORKS
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $*"; }
ko() { fail=$((fail + 1)); echo "FAIL $*"; }

# 1. netguard verdicts
if sh "$SRC/sbin/gt-be98-netguard" --selftest > "$T/ng.out" 2>&1; then
	ok "netguard --selftest ($(tail -n1 "$T/ng.out"))"
else
	ko "netguard --selftest"; cat "$T/ng.out"
fi

# 2. gt-be98-lan conf validation: <expect 0|1> <LAN_PORTS> [LAN_BRIDGE] [LAN_ADDR]
lan_case() {
	printf 'LAN_PORTS="%s"\nLAN_BRIDGE="%s"\nLAN_ADDR="%s"\n' "$2" "${3:-br-lan}" "${4:-}" > "$T/lan.conf"
	(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		load_conf
	)
	r=$?; [ $r -ne 0 ] && r=1
	if [ "$r" = "$1" ]; then ok "lan load_conf rc=$1: ports='$2' bridge=${3:-br-lan} addr=${4:-}"
	else ko "lan load_conf want rc=$1 got $r: ports='$2' bridge=${3:-br-lan} addr=${4:-}"; fi
}
lan_case 0 "rnr1"
lan_case 0 "rnr1 rnr2 rnr3"
lan_case 1 "rnr0"				# the uplink
lan_case 1 "rnr1 rnr0"				# ... anywhere in the list
lan_case 1 "eth0"				# the USB lifeline
lan_case 1 "bcawl0"				# Wi-Fi joins through hostapd, not here
lan_case 0 ""					# nothing configured: a clean no-op (D41: in the default runlevel)
lan_case 1 "rnr1" brwifi1			# never a Wi-Fi network bridge
lan_case 0 "rnr2" br-lan 192.168.50.1/24
lan_case 1 "rnr2" br-lan 192.168.50.1		# not CIDR

# 2a. LAN_MTU: 1280..10240 (jumbo, the Runner's max_mtu), empty = unchanged
mtu_case() {
	printf 'LAN_PORTS="rnr2"\nLAN_MTU="%s"\n' "$2" > "$T/lan.conf"
	(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		load_conf
	)
	r=$?; [ $r -ne 0 ] && r=1
	if [ "$r" = "$1" ]; then ok "lan load_conf rc=$1: LAN_MTU='$2'"
	else ko "lan load_conf want rc=$1 got $r: LAN_MTU='$2'"; fi
}
mtu_case 0 ""
mtu_case 0 9000
mtu_case 0 1280
mtu_case 0 10240
mtu_case 1 10241
mtu_case 1 1279
mtu_case 1 09000

# 2b. gt-be98-lan forward filter: into the bridge only replies, DNAT, and UDP to
# an IPv4 multicast group (forwarded only by router mode's igmpproxy), then drop
r=$(
	eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
	nft() { cat; }
	LAN_CONF_FILE="$T/lan.conf"
	. "$SRC/init.d/gt-be98-lan"
	LAN_BRIDGE=br-lan; lan_nft_text
)
o=$(printf '%s\n' "$r" | sed -n 's/^[[:space:]]*\(oifname "br-lan" .*\)$/\1/p' | tr '\n' '|')
if [ "$o" = 'oifname "br-lan" iifname "br-lan" accept|oifname "br-lan" ct state established,related accept|oifname "br-lan" ct status dnat accept|oifname "br-lan" ip daddr 224.0.0.0/4 meta l4proto udp accept|oifname "br-lan" counter drop|' ]; then
	ok "lan forward filter: replies, DNAT, UDP multicast, then drop"
else
	ko "lan forward filter: got [$o]"
fi

# nft dry run in a user + network namespace (kernel-checked, no root needed):
# 0 ok, 1 rejected, 2 not available here (then the cases say SKIP, never PASS)
nft_check() {
	command -v unshare >/dev/null 2>&1 && [ -x "${NFT:-/sbin/nft}" ] || return 2
	unshare -rn "${NFT:-/sbin/nft}" -c -f "$1" >"$T/nft.err" 2>&1 || return 1
}
# the checker itself: a known-bad rule set must be rejected
printf 'table inet t {\n chain fwd {\n  type filter hook forward priority 0; policy accept;\n }\n}\n' > "$T/bad.nft"
nft_check "$T/bad.nft"; r=$?
case $r in 1) ok "nft -c control: a bad rule set (chain named fwd) is rejected";; 2) echo "SKIP nft -c: no unshare/nft here";; *) ko "nft -c control: the bad rule set was accepted";; esac
NFT_OK=$r

# 2c/2d. the routed LAN rule set: NAT mode and refused mode
lan_text() {
	(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		LAN_BRIDGE=br-lan; LAN_ADDR=192.168.50.1/24; lan_nft_text "$@"
	)
}
lan_text rnr0 nat > "$T/nat.nft"
o=$(sed -n 's/^[[:space:]]*\(iifname "br-lan" .*\|oifname "rnr0" ip saddr .*\)$/\1/p' "$T/nat.nft" | tr '\n' '|')
if [ "$o" = 'iifname "br-lan" oifname "rnr0" accept|iifname "br-lan" counter drop|oifname "rnr0" ip saddr 192.168.50.0/24 masquerade|' ]; then
	ok "routed LAN (nat): br-lan -> WAN only, then drop; masquerade 192.168.50.0/24 out of rnr0"
else ko "routed LAN (nat): got [$o]"; fi
if [ $NFT_OK != 2 ]; then nft_check "$T/nat.nft" && ok "routed LAN (nat): nft -c accepts it" || { ko "routed LAN (nat): nft -c"; cat "$T/nft.err"; }; fi
lan_text rnr0 refused > "$T/ref.nft"
o=$(sed -n 's/^[[:space:]]*\(iifname "br-lan" .*\|.*masquerade\)$/\1/p' "$T/ref.nft" | tr '\n' '|')
if [ "$o" = 'iifname "br-lan" oifname "rnr0" meta nfproto ipv6 accept|iifname "br-lan" counter drop|' ] && grep -q '^delete table ip gt_be98_lan_nat' "$T/ref.nft"; then
	ok "routed LAN (refused): IPv6 to the WAN only, then drop; no masquerade, NAT table deleted"
else ko "routed LAN (refused): got [$o]"; fi
if [ $NFT_OK != 2 ]; then nft_check "$T/ref.nft" && ok "routed LAN (refused): nft -c accepts it" || { ko "routed LAN (refused): nft -c"; cat "$T/nft.err"; }; fi
lan_text > "$T/plain.nft"
if [ $NFT_OK != 2 ]; then nft_check "$T/plain.nft" && ok "plain LAN (no LAN_ADDR): nft -c accepts it" || { ko "plain LAN: nft -c"; cat "$T/nft.err"; }; fi
if ! grep -qE '^[[:space:]]*iifname "br-lan"' "$T/plain.nft"; then ok "plain LAN: nothing filtered out of the bridge (router mode may own it)"
else ko "plain LAN: an out-of-bridge rule without LAN_ADDR"; fi

# 2e. the subnet helpers and the NAT clash check (WAN address, Wi-Fi station routed network)
lan_fn() {
	(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf"; GT_BE98_STA_ROUTED="$T/sta.routed"
		. "$SRC/init.d/gt-be98-lan"
		wan_addrs() { echo "$WANA"; }
		LAN_ADDR=192.168.50.1/24; "$@"
	)
}
ov() { if lan_fn cidr_overlap "$2" "$3"; then r=0; else r=1; fi
	if [ $r = $1 ]; then ok "cidr_overlap $2 $3 = $1"; else ko "cidr_overlap $2 $3 want $1"; fi; }
ov 0 192.168.50.1/24 192.168.50.200/24
ov 1 192.168.50.1/24 192.168.51.1/24
ov 0 192.168.0.0/16 192.168.50.1/24
ov 1 10.0.0.95/24 192.168.50.1/24
[ "$(lan_fn lan_subnet)" = 192.168.50.0/24 ] && ok "lan_subnet 192.168.50.1/24 = 192.168.50.0/24" || ko "lan_subnet: $(lan_fn lan_subnet)"
: > "$T/sta.routed"
WANA=10.0.0.95/24; export WANA
[ -z "$(lan_fn nat_clash rnr0)" ] && ok "nat_clash: WAN 10.0.0.95/24, no station networks -> none" || ko "nat_clash: false clash"
WANA=192.168.50.7/24
case "$(lan_fn nat_clash rnr0)" in *"WAN address 192.168.50.7/24"*) ok "nat_clash: WAN 192.168.50.7/24 inside the LAN -> refused";; *) ko "nat_clash: WAN clash not seen";; esac
WANA=10.0.0.95/24; printf 'brwifi60 10.60.0.0/16\n' > "$T/sta.routed"
[ -z "$(lan_fn nat_clash rnr0)" ] && ok "nat_clash: station network 10.60.0.0/16 -> none" || ko "nat_clash: false station clash"
printf 'brwifi60 10.60.0.0/16\nbrwifi50 192.168.50.0/24\n' > "$T/sta.routed"
case "$(lan_fn nat_clash rnr0)" in *"station routed network 192.168.50.0/24"*) ok "nat_clash: station network 192.168.50.0/24 -> refused";; *) ko "nat_clash: station clash not seen";; esac
# the real wan_addrs on the kernel's text (a fake ip): a point-to-point PPPoE address is LOCAL/32 (q294's gt-be98-gw twin)
lan_ip() {
	(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf"; GT_BE98_STA_ROUTED="$T/sta.routed"
		. "$SRC/init.d/gt-be98-lan"
		ip() { printf '%s\n' "$IPOUT"; }
		LAN_ADDR=192.168.50.1/24; "$@"
	)
}
: > "$T/sta.routed"
IPOUT='7: pppoe-wan    inet 198.51.100.10 peer 198.51.100.1/32 scope global pppoe-wan\       valid_lft forever preferred_lft forever'; export IPOUT
[ "$(lan_ip wan_addrs pppoe-wan)" = 198.51.100.10/32 ] && ok "wan_addrs: the PPPoE point-to-point address -> 198.51.100.10/32" || ko "wan_addrs peer form: got [$(lan_ip wan_addrs pppoe-wan)]"
[ -z "$(lan_ip nat_clash pppoe-wan)" ] && ok "nat_clash: a PPPoE address outside the LAN -> none" || ko "nat_clash: false PPPoE clash"
IPOUT='7: pppoe-wan    inet 192.168.50.9 peer 198.51.100.1/32 scope global pppoe-wan'
case "$(lan_ip nat_clash pppoe-wan)" in *"WAN address 192.168.50.9/32"*) ok "nat_clash: a PPPoE address inside the LAN -> refused (was never seen)";; *) ko "nat_clash: PPPoE clash not seen: [$(lan_ip nat_clash pppoe-wan)]";; esac
IPOUT='2: rnr0    inet 192.0.2.95/24 brd 192.0.2.255 scope global rnr0'
[ "$(lan_ip wan_addrs rnr0)" = 192.0.2.95/24 ] && ok "wan_addrs: control: a plain address keeps its prefix" || ko "wan_addrs plain: got [$(lan_ip wan_addrs rnr0)]"
ov 0 192.168.50.9 192.168.50.1/24
ov 1 198.51.100.10 192.168.50.1/24

# 3. gt-be98-router LAN names: <expect 0|1> <ROUTER_LANS>
router_case() {
	mkdir -p "$T/router"
	printf 'ROUTER_WAN="rnr0"\nROUTER_LANS="%s"\n' "$2" > "$T/router/router.conf"
	(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		ROUTER_DIR="$T/router"; GT_BE98_LAN_APPLIED="$T/lan.applied"
		. "$SRC/init.d/gt-be98-router"
		load_conf
	)
	r=$?; [ $r -ne 0 ] && r=1
	if [ "$r" = "$1" ]; then ok "router load_conf rc=$1: LANS='$2'"
	else ko "router load_conf want rc=$1 got $r: LANS='$2'"; fi
}
router_case 0 "bcawl3=192.168.83.1/24"
router_case 0 "br-lan=192.168.50.1/24"
router_case 0 "bcawl3=192.168.83.1/24 br-lan=192.168.50.1/24"
router_case 1 "rnr1=192.168.50.1/24"		# a bare wired port
router_case 1 "rnr0=192.168.50.1/24"
router_case 1 "brwifi1=192.168.50.1/24"	# a Wi-Fi network bridge
# one owner per LAN: gt-be98-lan owns an address on br-lan -> router mode must list br-lan
printf 'bridge br-lan\nnft\naddr 192.168.50.1/24 br-lan\nnat rnr0 192.168.50.0/24\n' > "$T/lan.applied"
router_case 1 "bcawl3=192.168.83.1/24"		# br-lan owned by gt-be98-lan, not listed
router_case 0 "bcawl3=192.168.83.1/24 br-lan=192.168.50.1/24"
rm -f "$T/lan.applied"
router_case 0 "bcawl3=192.168.83.1/24"		# control: no wired LAN address

# 4. VLAN jacks (LAN_PORT_<port>): profiles, network resolution, BPDU guard,
# the apply/reload/stop sequence, the empty-config no-op
# 4a. profiles: <expect 0|1> <conf lines (\n-separated)> [VPORTS expected]
vp_case() {
	printf "$2\n" > "$T/lan.conf"
	r=$(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		WIFI_TRUNK_T=${TRUNK:-rnr0}; wifi_trunk() { echo "$WIFI_TRUNK_T"; }
		load_conf || exit 1
		echo "ports=[$VPORTS] $(for p in $VPORTS; do eval "printf '%s=%s ' $p \$VNATIVE_$p"; done)"
	)
	rc=$?; [ $rc -ne 0 ] && rc=1
	if [ "$rc" = "$1" ] && { [ $rc = 1 ] || [ -z "${3:-}" ] || [ "$r" = "$3" ]; }; then ok "VLAN profile rc=$1: $(printf "$2" | tr '\n' ' ') ${3:-}"
	else ko "VLAN profile want rc=$1 [${3:-}] got rc=$rc [$r]: $2"; fi
}
vp_case 0 'LAN_PORT_rnr2="native=921 tagged=none"' "ports=[rnr2] rnr2=921 "
vp_case 0 'LAN_PORT_rnr2="native=921"' "ports=[rnr2] rnr2=921 "
vp_case 0 'LAN_PORT_rnr2="native=921"\nLAN_PORT_rnr3="native=30"' "ports=[rnr2 rnr3] rnr2=921 rnr3=30 "
vp_case 0 'LAN_PORT_rnr2="native=921 enabled=0"' "ports=[] "		# disabled: no jack
vp_case 0 '' "ports=[] "						# nothing at all: no error (the no-op)
vp_case 0 'LAN_PORT_rnr1="native=921"' "ports=[] "			# rnr1 is never a bare VLAN port any more (its jacks: 4b0)
vp_case 1 'LAN_PORT_rnr2="native=921 tagged=all"'			# a bare port: tagged=none only (the 2.5G jacks take a list: 4f)
vp_case 1 'LAN_PORT_rnr2="native=921 tagged=30"'
vp_case 1 'LAN_PORT_rnr2="native=0"'
vp_case 1 'LAN_PORT_rnr2="native=4095"'
vp_case 1 'LAN_PORT_rnr2="native=0921"'
vp_case 1 'LAN_PORT_rnr2="tagged=none"'					# no native
vp_case 1 'LAN_PORT_rnr2="native=921 enabled=2"'
vp_case 1 'LAN_PORT_rnr2="native=921 foo=1"'
vp_case 1 'LAN_PORT_rnr2="native=921;reboot"'				# characters outside the profile's
vp_case 1 'LAN_PORT_rnr0="native=921"'					# the uplink, never
vp_case 1 'LAN_PORT_rnr2="native=921"\nLAN_PORTS="rnr2"'		# one or the other
vp_case 0 'LAN_PORT_rnr2="native=921"\nLAN_PORTS="rnr3"' "ports=[rnr2] rnr2=921 "
TRUNK=rnr2 vp_case 1 'LAN_PORT_rnr2="native=921"'			# the Wi-Fi trunk port
TRUNK=rnr3 vp_case 0 'LAN_PORT_rnr2="native=921"' "ports=[rnr2] rnr2=921 "
# the RT-BE86U's four jacks (labelled 4..1 = rnr3..rnr6), all on one network
vp_case 0 'LAN_PORT_rnr3="native=10"\nLAN_PORT_rnr4="native=10"\nLAN_PORT_rnr5="native=10 enabled=1"\nLAN_PORT_rnr6="native=10 tagged=none"' "ports=[rnr3 rnr4 rnr5 rnr6] rnr3=10 rnr4=10 rnr5=10 rnr6=10 "
vp_case 0 'LAN_PORT_rnr6="native=10 enabled=0"\nLAN_PORT_rnr4="native=20"' "ports=[rnr4] rnr4=20 "
vp_case 1 'LAN_PORT_rnr5="native=10 tagged=all"'			# a bare port on the RT-BE86U too: tagged=none only
vp_case 0 'LAN_PORT_rnr7="native=10"' "ports=[] "			# no such port on any board: not a profile key
vp_case 0 'LAN_PORT_rnr6="native=10"\nLAN_PORTS="rnr4"' "ports=[rnr6] rnr6=10 "
vp_case 1 'LAN_PORT_rnr4="native=10"\nLAN_PORTS="rnr4"'		# one or the other, rnr4 too

# 4b0. the 2.5G jacks (RTL8372 ports 4..7): LAN_JACK_<n>, or RC9's
# LAN_PORT_rnr1 for all four while no LAN_JACK_<n> line exists; a refused
# jack is off (logged), the others unaffected; VLAN 1 never (the routed
# LAN's bare rnr1). <expect rc> <conf lines> [expected "jacks=[..] n=V .."] [an error text expected]
jk_case() {
	printf "$2\n" > "$T/lan.conf"
	: > "$T/jk.err"
	r=$(
		eerror() { echo "E $*" >> "$T/jk.err"; }; ebegin() { :; }; eend() { :; }; ewarn() { echo "W $*" >> "$T/jk.err"; }
		LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		WIFI_TRUNK_T=${TRUNK:-rnr0}; wifi_trunk() { echo "$WIFI_TRUNK_T"; }
		load_conf || exit 1
		echo "jacks=[$JACKS] $(for n in $JACKS; do eval "printf '%s=%s ' $n \$JNATIVE_$n"; done)"
	)
	rc=$?; [ $rc -ne 0 ] && rc=1
	e=ok; [ -z "${4:-}" ] || grep -q -- "$4" "$T/jk.err" || e="no error '$4' in [$(tr '\n' '|' < "$T/jk.err")]"
	if [ "$rc" = "$1" ] && { [ $rc = 1 ] || [ "$r" = "$3" ]; } && [ "$e" = ok ]; then ok "2.5G jacks rc=$1: $(printf "$2" | tr '\n' ' ') -> ${3:-refused}${4:+ ($4)}"
	else ko "2.5G jacks want rc=$1 [${3:-}] got rc=$rc [$r] $e: $2"; fi
}
jk_case 0 'LAN_JACK_6="native=921 tagged=none enabled=1"' "jacks=[6] 6=921 "
jk_case 0 'LAN_JACK_4="native=921"\nLAN_JACK_6="native=30"' "jacks=[4 6] 4=921 6=30 "
jk_case 0 'LAN_JACK_5="native=921 enabled=0"' "jacks=[] "				# disabled: off
jk_case 0 'LAN_JACK_4=""\nLAN_JACK_5=""\nLAN_JACK_6=""\nLAN_JACK_7=""' "jacks=[] "	# the shipped empties
jk_case 0 'LAN_PORT_rnr1="native=921 tagged=none enabled=1"' "jacks=[4 5 6 7] 4=921 5=921 6=921 7=921 "	# RC9 migration: all four
jk_case 0 'LAN_PORT_rnr1="native=921 enabled=0"' "jacks=[] "
jk_case 0 'LAN_PORT_rnr1="native=921"\nLAN_JACK_6="native=30"' "jacks=[6] 6=30 " "W LAN_PORT_rnr1 ignored"	# LAN_JACK_<n> wins
jk_case 0 'LAN_PORT_rnr1=""\nLAN_JACK_6="native=30"' "jacks=[6] 6=30 "		# what the web UI writes: rnr1 emptied, a line per jack with a profile
jk_case 0 'LAN_PORT_rnr1=""' "jacks=[] "						# ... no jack with a profile: all off
jk_case 0 'LAN_PORT_rnr1="native=921"\nLAN_JACK_6=""' "jacks=[4 5 6 7] 4=921 5=921 6=921 7=921 "	# an EMPTY LAN_JACK_<n> is no profile: still the migration
jk_case 0 'LAN_PORT_rnr1="native=921"\nLAN_JACK_8="native=30"' "jacks=[4 5 6 7] 4=921 5=921 6=921 7=921 "	# no jack 8: still the migration
jk_case 0 'LAN_JACK_4="native=921 tagged=all,30"\nLAN_JACK_6="native=30"' "jacks=[6] 6=30 " "E LAN_JACK_4: tagged VLAN 'all' refused.*jack 4 off"	# one refused, the other kept
for b in 'native=1' 'native=0' 'native=4095' 'native=0921' 'tagged=none' 'native=921 enabled=2' 'native=921 foo=1' 'native=921;reboot' 'native=921 tagged=921' 'native=921 tagged=1'; do
	jk_case 0 "LAN_JACK_7=\"$b\"\nLAN_JACK_4=\"native=30\"" "jacks=[4] 4=30 " "jack 7 off"
done
jk_case 0 'LAN_JACK_7="native=1"' "jacks=[] " "VLAN 1 is the untagged LAN on bare rnr1"
jk_case 0 'LAN_PORT_rnr1="native=1"' "jacks=[] " "VLAN 1 is the untagged LAN on bare rnr1"	# the migration too
jk_case 0 'LAN_PORT_rnr1="native=921 tagged=921"' "jacks=[] " "the four 2.5G jacks are off"	# the migration's profile: a tag equal to its native
TRUNK=rnr1 jk_case 0 'LAN_JACK_6="native=921"' "jacks=[] " "rnr1 is the Wi-Fi trunk port"
TRUNK=rnr2 jk_case 0 'LAN_JACK_6="native=921"' "jacks=[6] 6=921 "			# control: the trunk elsewhere
# never mixed with the routed LAN's rnr1 (all four jacks untagged on bare rnr1, VLAN 1)
jk_case 1 'LAN_PORTS="rnr1"\nLAN_JACK_6="native=921"' "" "rnr1 is in LAN_PORTS.*one or the other"
jk_case 0 'LAN_PORTS="rnr1"\nLAN_JACK_6="native=921 enabled=0"' "jacks=[] "		# a disabled jack: no conflict
jk_case 1 'LAN_PORTS="rnr1"\nLAN_PORT_rnr1="native=921"'				# the migration's profile
jk_case 0 'LAN_PORTS="rnr1"\nLAN_JACK_6=""' "jacks=[] "				# control: no profile
jk_case 0 'LAN_PORTS="rnr2"\nLAN_JACK_6="native=921"' "jacks=[6] 6=921 "		# control: another routed port

# the shipped conf: nothing configured (the service in the default runlevel is a no-op)
r=$(
	eerror() { :; }; LAN_CONF_FILE="$SRC/conf.d/gt-be98-lan"
	. "$SRC/init.d/gt-be98-lan"
	wifi_trunk() { echo rnr0; }
	load_conf && echo "ok [$LAN_PORTS] [$VPORTS] [$LAN_ADDR]"
)
[ "$r" = "ok [] [] []" ] && ok "the shipped conf.d: loads, no LAN port, no VLAN jack, no address (start is the no-op)" || ko "the shipped conf.d: [$r]"

# a conf saved by an older image (/jffs state.tgz restores it over the image
# default at every boot): the LAN_PORT_* keys are ABSENT, not empty. Same as
# empty: loads, no jack, and start runs no command at all
grep -v '^LAN_PORT_' "$SRC/conf.d/gt-be98-lan" > "$T/old.conf"
r=$(
	eerror() { :; }; LAN_CONF_FILE="$T/old.conf"
	. "$SRC/init.d/gt-be98-lan"
	wifi_trunk() { echo rnr0; }
	load_conf && echo "ok [$LAN_PORTS] [$VPORTS] keys=$(grep -c '^LAN_PORT_' "$T/old.conf")"
)
[ "$r" = "ok [] [] keys=0" ] && ok "older-image conf (LAN_PORT_* absent): loads, no LAN port, no VLAN jack" || ko "older-image conf: [$r]"

# 4b. VLAN -> network bridge: the running Wi-Fi's l2.conf, else the web UI's
# file as a whole (WIFI_VLANS, then its network list), else the defaults file
nb() {
	(
		eerror() { :; }; LAN_CONF_FILE="$T/lan.conf"
		GT_BE98_WIFI_L2="$T/l2.conf" GT_BE98_WIFI_CONFS="$T/wifi-ap $T/wifi"
		. "$SRC/init.d/gt-be98-lan"
		lan_net_bridge "$1" || echo none
	)
}
nb_case() { r=$(nb "$1"); if [ "$r" = "$2" ]; then ok "VLAN $1 -> $2 ($3)"; else ko "VLAN $1: want $2 got $r ($3)"; fi; }
rm -f "$T/l2.conf" "$T/wifi-ap" "$T/wifi"
printf 'country=FR\nradio=2g\nchannel=6\nnetwork=7\nssid=a\nvlan=921\nnetwork=12\nssid=b\nvlan=30\nradio=5gl\nvlan=99\n' > "$T/networks.conf"
printf 'WIFI_NETWORKS=%s\nWIFI_VLANS=""\n' "$T/networks.conf" > "$T/wifi"
nb_case 921 brwifi7 "defaults file, network list"
nb_case 30 brwifi12 "the second network"
nb_case 99 none "a vlan= line outside a network block"
nb_case 31 none "no network on it"
printf 'WIFI_NETWORKS=""\nWIFI_VLANS="brwifi3:31"\n' > "$T/wifi-ap"
nb_case 31 brwifi3 "the web UI file's WIFI_VLANS"
nb_case 921 none "the web UI file wins as a whole (its list is empty)"
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi40:921"\n' > "$T/l2.conf"
nb_case 921 brwifi40 "the running Wi-Fi's effective list first"
nb_case 31 none "... and only it while Wi-Fi runs"
rm -f "$T/l2.conf" "$T/wifi-ap"

# 4c. the BPDU guard rule set, kernel-checked
gt() {
	(
		eerror() { :; }; LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		guard_nft_text "$@"
	)
}
gt "rnr1" "rnr0.921" "" > "$T/g1.nft"
gt "rnr1 rnr3" "rnr0.921 rnr0.30" "rnr3" > "$T/g2.nft"
o=$(sed -n 's/^[[:space:]]*\(i\|o\)ifname \(.*\)$/\1 \2/p' "$T/g1.nft" | tr '\n' '|')
if [ "$o" = 'i @tripped drop|i "rnr1" ether daddr 01:80:c2:00:00:00 add @tripped { iifname } counter name "bpdu_in_rnr1" drop|o @tripped drop|o "rnr0.921" ether daddr 01:80:c2:00:00:00 counter name "bpdu_out_rnr0_921" drop|' ]
then ok "BPDU guard rules: latched ports dropped both ways; a BPDU from the jack latches it; none into the trunk VLAN"
else ko "BPDU guard rules: got [$o]"; fi
grep -q 'elements = { "rnr3" }' "$T/g2.nft" && ! grep -q elements "$T/g1.nft" &&
	ok "BPDU guard: a latched port stays latched across a reload (elements), none otherwise" || ko "BPDU guard: latched elements"
gt "" "rnr0.921 rnr0.30" "" "921 30" > "$T/g3.nft"
o=$(sed -n 's/^[[:space:]]*\(i\|o\)ifname \(.*\)$/\1 \2/p' "$T/g3.nft" | tr '\n' '|')
if [ "$o" = 'i @tripped drop|i "rnr1.921" ether daddr 01:80:c2:00:00:00 add @bpdu_src_921 { ether saddr }|i "rnr1.921" ether daddr 01:80:c2:00:00:00 counter name "bpdu_in_rnr1_921" drop|i "rnr1.30" ether daddr 01:80:c2:00:00:00 add @bpdu_src_30 { ether saddr }|i "rnr1.30" ether daddr 01:80:c2:00:00:00 counter name "bpdu_in_rnr1_30" drop|o @tripped drop|o "rnr0.921" ether daddr 01:80:c2:00:00:00 counter name "bpdu_out_rnr0_921" drop|o "rnr0.30" ether daddr 01:80:c2:00:00:00 counter name "bpdu_out_rnr0_30" drop|' ] &&
	[ "$(grep -c 'type ether_addr; size 64; flags dynamic;' "$T/g3.nft")" = 2 ] && ! grep -q 'rnr1.921.*@tripped' "$T/g3.nft"
then ok "BPDU guard rules (2.5G jacks, VLANs 921 30): a BPDU on rnr1.<vid> keeps its source (bpdu_src_<vid>, 64 max) and is dropped by its own rule (a full set never lets one through); rnr1.<vid> itself never latched"
else ko "BPDU guard rules (2.5G jacks): got [$o]"; fi
if [ $NFT_OK != 2 ]; then
	nft_check "$T/g1.nft" && ok "BPDU guard (1 jack): nft -c accepts it" || { ko "BPDU guard (1 jack): nft -c"; cat "$T/nft.err"; }
	nft_check "$T/g2.nft" && ok "BPDU guard (2 jacks, 1 latched): nft -c accepts it" || { ko "BPDU guard (2 jacks): nft -c"; cat "$T/nft.err"; }
	nft_check "$T/g3.nft" && ok "BPDU guard (2.5G jacks on 2 VLANs): nft -c accepts it" || { ko "BPDU guard (2.5G jacks): nft -c"; cat "$T/nft.err"; }
fi
# 4d. the BPDU guard in a kernel (user + network namespace, veth): a BPDU from
# the jack moves its counter and latches it, after which even a plain frame
# from it is dropped; control: the same frames from a jack not in the guard
# pass. SKIP (never PASS) where namespaces, veth or python are missing.
if [ $NFT_OK != 2 ] && command -v python3 >/dev/null 2>&1; then
	sed 's/rnr1/ja/g; s/rnr0\.921/tk/g; s/rnr0_921/tk/g' "$T/g1.nft" > "$T/gk.nft"
	cat > "$T/gk.sh" <<-EOF
	set -e
	ip link add brwifi1 type bridge stp_state 0
	ip link add ja type veth peer name xa
	ip link add jc type veth peer name xc
	ip link add tk type veth peer name xt
	for i in ja jc tk; do ip link set \$i master brwifi1; done
	for i in brwifi1 ja xa jc xc tk xt; do ip link set \$i up; done
	# a port forwards up to 10 ms after "up" (the kernel's link watch); a frame sent before is lost
	for i in ja jc tk; do n=0; until ip -d link show \$i | grep -q 'state forwarding' || [ \$n -ge 100 ]; do sleep 0.02; n=\$((n + 1)); done; done
	${NFT:-/sbin/nft} -f "$T/gk.nft"
	python3 -I "$T/gk.py"
	${NFT:-/sbin/nft} list counters table bridge gt_be98_lan_guard | tr -d '\n\t' ; echo
	${NFT:-/sbin/nft} list set bridge gt_be98_lan_guard tripped | tr -d '\n\t' ; echo
	EOF
	cat > "$T/gk.py" <<-'EOF'
	import socket, time
	def tx(dev, frames):
	    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW); s.bind((dev, 0))
	    for f in frames: s.send(f)
	def rx_on(dev):
	    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x88b5)); s.bind((dev, 0)); s.settimeout(0.5); return s
	def got(s, mark):
	    n = 0
	    try:
	        while True:
	            if mark in s.recv(2048): n += 1
	    except socket.timeout: pass
	    return n
	bpdu = bytes.fromhex("0180c2000000020000000a010026424203") + b"\0" * 35
	def plain(src, mark): return bytes.fromhex("ffffffffffff" + src + "88b5") + mark + b"\0" * 40
	r = rx_on("xt")
	tx("xc", [bpdu, plain("020000000c01", b"CTL1")])     # control jack: not guarded
	print("control", got(r, b"CTL1"))
	tx("xa", [plain("020000000a01", b"PRE1")])            # guarded jack before any BPDU
	print("before", got(r, b"PRE1"))
	tx("xa", [bpdu]); time.sleep(0.2)
	tx("xa", [plain("020000000a01", b"POST")])            # after: latched
	print("after", got(r, b"POST"))
	EOF
	if unshare -rn sh "$T/gk.sh" > "$T/gk.out" 2>&1; then
		o=$(tr '\n' '|' < "$T/gk.out")
		case "$o" in
		"control 1|before 1|after 0|"*"bpdu_in_ja {packets 1 "*"bpdu_out_tk {packets 1 "*'elements = { "ja" }'*)
			ok "BPDU guard in a kernel: the jack forwards, a BPDU latches it (counter 1), then it is cut; the unguarded control jack still forwards, and its BPDU never reaches the trunk (egress counter 1)" ;;
		*) ko "BPDU guard in a kernel: [$o]" ;;
		esac
	else
		case "$(cat "$T/gk.out")" in
		*"Operation not supported"*|*"not permitted"*|*"Unknown device type"*) echo "SKIP BPDU guard in a kernel: $(head -n1 "$T/gk.out")" ;;
		*) ko "BPDU guard in a kernel: the namespace setup failed: $(tr '\n' ' ' < "$T/gk.out")" ;;
		esac
	fi
else
	echo "SKIP BPDU guard in a kernel: no nft/unshare/python3"
fi
# 4d'. the 2.5G jacks' guard in a kernel: jv stands for rnr1.921 (the jacks
# of VLAN 921), tk for the trunk VLAN. A BPDU from jv is dropped (never
# reaches the trunk), counted, its source kept in bpdu_src_921; jv itself is
# NOT latched (a plain frame still forwards: the switch cuts the jack, not
# the VLAN). Then gt-be98-netguard reads that very listing (the kernel's own
# nft output format) and latches the jacks of VLAN 921.
if [ $NFT_OK != 2 ] && command -v python3 >/dev/null 2>&1; then
	sed 's/rnr1\.921/jv/g; s/rnr0\.921/tk/g; s/rnr0_921/tk/g' "$T/g3.nft" | sed 's/rnr1\.30/jw/g; s/rnr0\.30/tw/g; s/rnr0_30/tw/g' > "$T/gj.nft"
	cat > "$T/gj.sh" <<-EOF
	set -e
	ip link add brwifi1 type bridge stp_state 0
	ip link add jv type veth peer name xv
	ip link add tk type veth peer name xt
	for i in jv tk; do ip link set \$i master brwifi1; done
	for i in brwifi1 jv xv tk xt; do ip link set \$i up; done
	# a port forwards up to 10 ms after "up" (the kernel's link watch); a frame sent before is lost
	for i in jv tk; do n=0; until ip -d link show \$i | grep -q 'state forwarding' || [ \$n -ge 100 ]; do sleep 0.02; n=\$((n + 1)); done; done
	${NFT:-/sbin/nft} -f "$T/gj.nft"
	python3 -I "$T/gj.py"
	${NFT:-/sbin/nft} list table bridge gt_be98_lan_guard > "$T/gj.list"
	EOF
	cat > "$T/gj.py" <<-'EOF'
	import socket, time
	def tx(dev, frames):
	    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW); s.bind((dev, 0))
	    for f in frames: s.send(f)
	def rx_on(dev, proto):
	    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(proto)); s.bind((dev, 0)); s.settimeout(0.5); return s
	def got(s, mark):
	    n = 0
	    try:
	        while True:
	            if mark in s.recv(2048): n += 1
	    except socket.timeout: pass
	    return n
	bpdu = bytes.fromhex("0180c2000000" "02000000a007" "0026424203") + b"BPDU" + b"\0" * 31
	def plain(src, mark): return bytes.fromhex("ffffffffffff" + src + "88b5") + mark + b"\0" * 40
	r = rx_on("xt", 0x88b5); ra = rx_on("xt", 0x0003)
	tx("xv", [plain("020000000a01", b"PRE1")]); print("pre", got(r, b"PRE1"))
	tx("xv", [bpdu]); time.sleep(0.2); print("bpdu", got(ra, b"BPDU"))
	tx("xv", [plain("020000000a01", b"POST")]); print("post", got(r, b"POST"))
	EOF
	if unshare -rn sh "$T/gj.sh" > "$T/gj.out" 2>&1; then
		o=$(tr '\n' '|' < "$T/gj.out"); l=$(tr -d '\n\t' < "$T/gj.list")
		case "$o|$l" in
		"pre 1|bpdu 0|post 1||"*"counter bpdu_in_rnr1_921 {packets 1 "*"set bpdu_src_921 {"*"02:00:00:00:a0:07"*)
			ok "2.5G jacks' guard in a kernel: the BPDU from the jacks' VLAN dropped (0 on the trunk), counted, its source 02:00:00:00:a0:07 in bpdu_src_921; the VLAN itself not cut (a plain frame forwards before and after)" ;;
		*) ko "2.5G jacks' guard in a kernel: [$o] [$l]" ;;
		esac
		# netguard reads the kernel's listing: the source, attributed (no driver: every jack of 921)
		mkdir -p "$T/ngk/bin" "$T/ngk/run" "$T/ngk/net" "$T/ngk/rtl"
		printf '#!/bin/sh\ncat "%s"\n' "$T/gj.list" > "$T/ngk/bin/nft"; printf '#!/bin/sh\nexit 0\n' > "$T/ngk/bin/logger"; chmod +x "$T/ngk/bin/"*
		printf 'guard\njack 4 brwifi1 921\njack 6 brwifi1 921\njack 7 brwifi2 30\n' > "$T/ngk/run/gt-be98-lan.applied"
		echo 0 > "$T/ngk/rtl/jack_block"; : > "$T/ngk/rtl/l2_lookup"
		: > "$T/ngk/lan.conf"
		GT_BE98_SYSNET="$T/ngk/net" GT_BE98_RUN="$T/ngk/run" GT_BE98_LAN_CONF="$T/ngk/lan.conf" GT_BE98_WIFI_L2="$T/ngk/none" \
			GT_BE98_RTL8372="$T/ngk/rtl" PATH="$T/ngk/bin:$PATH" sh "$SRC/sbin/gt-be98-netguard" --sweep 2>/dev/null
		r="$(cat "$T/ngk/run/gt-be98-lan.tripped.src" 2>/dev/null)|$(tr '\n' ' ' < "$T/ngk/run/gt-be98-lan.tripped" 2>/dev/null)|$(cat "$T/ngk/rtl/jack_block")"
		[ "$r" = "02:00:00:00:a0:07 921|jack4 jack6 |80" ] &&
			ok "netguard on the kernel's own listing: source 02:00:00:00:a0:07 on VLAN 921 read, jacks 4 and 6 (not 7 of VLAN 30) latched, jack_block 80" ||
			ko "netguard on the kernel's listing: [$r]"
	else
		case "$(cat "$T/gj.out")" in
		*"Operation not supported"*|*"not permitted"*|*"Unknown device type"*) echo "SKIP 2.5G jacks' guard in a kernel: $(head -n1 "$T/gj.out")" ;;
		*) ko "2.5G jacks' guard in a kernel: the namespace setup failed: $(tr '\n' ' ' < "$T/gj.out")" ;;
		esac
	fi
else
	echo "SKIP 2.5G jacks' guard in a kernel: no nft/unshare/python3"
fi

# 4e. the service: apply, reload, stop with fakes (ip on a fake sysfs, the
# gt-be98-l2 and nft calls logged): the guard is loaded before a jack joins,
# a reload moves a jack whose network changed and lets go of the old bridge,
# a jack with no network is not bridged, stop undoes all; an empty conf is a
# clean no-op that touches nothing
mkdir -p "$T/svc/bin" "$T/svc/net"
cat > "$T/svc/bin/ip" <<'X'
#!/bin/sh
echo "ip $*" >> "$SVCT/seq"
case "$*" in
"link set "*" master "*) mkdir -p "$SVCT/net/$3"; ln -sfn "../$5" "$SVCT/net/$3/master" ;;
"link set "*" nomaster") rm -f "$SVCT/net/$3/master" ;;
esac
exit 0
X
printf '#!/bin/sh\necho "l2 $*" >> "$SVCT/seq"\n' > "$T/svc/bin/l2"
printf '#!/bin/sh\necho "nft $*" >> "$SVCT/seq"\n[ "$1" = -c ] || [ "$1" = -f ] && cat > /dev/null\nexit 0\n' > "$T/svc/bin/nft"
printf '#!/bin/sh\necho "bridge $*" >> "$SVCT/seq"\n' > "$T/svc/bin/bridge"
printf '#!/bin/sh\necho "modprobe $*" >> "$SVCT/seq"\n' > "$T/svc/bin/modprobe"
printf '#!/bin/sh\necho "rmmod $*" >> "$SVCT/seq"\n' > "$T/svc/bin/rmmod"
chmod +x "$T/svc/bin/"*
mkdir -p "$T/svc/net/rnr1" "$T/svc/net/rnr3"
# the service with its /sys/class/net paths pointed at the fake tree
cp "$SRC/init.d/gt-be98-lan" "$T/svc/lan"; sed -i "s|/sys/class/net/|$T/svc/net/|g" "$T/svc/lan"; SRCLAN="$T/svc/lan"
svcf() {
	(
		eerror() { echo "E $*" >> "$SVCT/seq"; }; ebegin() { :; }; eend() { return "${1:-0}"; }; ewarn() { echo "W $*" >> "$SVCT/seq"; }; einfo() { :; }
		SVCT="$T/svc"; export SVCT; PATH="$T/svc/bin:$PATH"
		LAN_CONF_FILE="$T/lan.conf" GT_BE98_L2="$T/svc/bin/l2" GT_BE98_LAN_APPLIED="$T/svc/applied" \
			GT_BE98_LAN_TRIPPED="$T/svc/tripped" GT_BE98_WIFI_L2="$T/svc/l2.conf" GT_BE98_WIFI_CONFS="$T/svc/none"
		. "$SRCLAN"
		APPLIED="$T/svc/applied"
		wifi_trunk() { echo rnr0; }
		LAN_IFACE_WAIT=0
		"$@"
	)
}
: > "$T/svc/seq"; printf 'LAN_PORTS=""\n' > "$T/lan.conf"; rm -f "$T/svc/applied"
svcf start; r=$?
if [ $r = 0 ] && [ ! -s "$T/svc/seq" ] && [ -f "$T/svc/applied" ] && [ ! -s "$T/svc/applied" ]; then
	ok "empty conf: start rc 0, no command at all (no module, no bridge, no nft), an empty applied file"
else ko "empty conf: rc $r, seq [$(tr '\n' '|' < "$T/svc/seq")]"; fi
: > "$T/svc/seq"; cp "$T/old.conf" "$T/lan.conf"; rm -f "$T/svc/applied"
svcf start; r=$?
if [ $r = 0 ] && [ ! -s "$T/svc/seq" ] && [ -f "$T/svc/applied" ] && [ ! -s "$T/svc/applied" ]; then
	ok "older-image conf (keys absent): start rc 0, no command at all, an empty applied file"
else ko "older-image conf start: rc $r, seq [$(tr '\n' '|' < "$T/svc/seq")]"; fi
: > "$T/svc/seq"; svcf reload
[ ! -s "$T/svc/seq" ] || [ "$(cat "$T/svc/seq")" = "" ] && ok "older-image conf: reload runs no command" || ko "older-image conf reload: [$(tr '\n' '|' < "$T/svc/seq")]"
printf 'LAN_PORTS=""\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcf stop
[ ! -s "$T/svc/seq" ] && ok "empty conf: stop runs no command" || ko "empty conf stop: [$(tr '\n' '|' < "$T/svc/seq")]"
# the 2.5G jacks: the driver's sysfs (a fake directory: plain files), every
# write logged as "put <attr> <value>"; PUTFAIL="<attr>:<error text>:<n>"
# makes the first n writes of <attr> fail with that text (what the shell
# prints for the driver's errno)
mkdir -p "$T/svc/rtl" "$T/svc/net/rnr2"
printf '#!/bin/sh\necho "sleep $*" >> "$SVCT/seq"\n' > "$T/svc/bin/sleep"
printf '#!/bin/sh\necho "modprobe $*" >> "$SVCT/seq"\necho "rtl8372 1 0 - Live" >> "$SVCT/modules"\n' > "$T/svc/bin/modprobe"
printf '#!/bin/sh\necho "rmmod $*" >> "$SVCT/seq"\n: > "$SVCT/modules"\n' > "$T/svc/bin/rmmod"
chmod +x "$T/svc/bin/"*
svcj() {
	(
		eerror() { echo "E $*" >> "$SVCT/seq"; }; ebegin() { :; }; eend() { return "${1:-0}"; }; ewarn() { echo "W $*" >> "$SVCT/seq"; }; einfo() { :; }
		SVCT="$T/svc"; export SVCT; PATH="$T/svc/bin:$PATH"
		LAN_CONF_FILE="$T/lan.conf" GT_BE98_L2="$T/svc/bin/l2" GT_BE98_LAN_APPLIED="$T/svc/applied" \
			GT_BE98_LAN_TRIPPED="$T/svc/tripped" GT_BE98_WIFI_L2="$T/svc/l2.conf" GT_BE98_WIFI_CONFS="$T/svc/none" \
			GT_BE98_RTL8372="$T/svc/rtl" GT_BE98_PROC_MODULES="$T/svc/modules" GT_BE98_SWITCH_WAIT=${SW:-3} \
			GT_BE98_NETWORKS="$GT_BE98_NETWORKS"
		. "$SRCLAN"
		APPLIED="$T/svc/applied"
		wifi_trunk() { echo rnr0; }
		LAN_IFACE_WAIT=0
		rtl_put() {
			echo "put $1 $2" >> "$SVCT/seq"
			if [ -n "${PUTFAIL:-}" ] && [ "${PUTFAIL%%:*}" = "$1" ]; then
				c=$(cat "$SVCT/putn" 2>/dev/null || echo 0)
				if [ "$c" -lt "${PUTFAIL##*:}" ]; then
					echo $((c + 1)) > "$SVCT/putn"; RTL_ERR="sh: line 1: printf: write error: $(echo "$PUTFAIL" | cut -d: -f2)"; return 1
				fi
			fi
			RTL_ERR=$( { printf '%s\n' "$2" > "$RTL_DIR/$1"; } 2>&1 )
		}
		"$@"
	)
}
seqf() { grep -v '^ip link set rnr[123] \(up\|down\)$\|^ip -4 addr flush\|^W \|^E ' "$T/svc/seq" | tr '\n' '|'; }
jp() { cat "$T/svc/rtl/jack_profiles"; }
rm -f "$T/svc/applied" "$T/svc/tripped" "$T/svc/putn"; : > "$T/svc/modules"
printf '4=1 5=1 6=1 7=1\n' > "$T/svc/rtl/jack_profiles"; echo 0x0 > "$T/svc/rtl/jack_block"; : > "$T/svc/rtl/l2_lookup"
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi7:921 brwifi8:30"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=921 tagged=none enabled=1"\nLAN_JACK_5="native=55"\nLAN_JACK_6="native=921"\nLAN_JACK_7="native=30"\nLAN_PORT_rnr2="native=30"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj start; r=$?
o=$(seqf)
[ "$o" = "modprobe rtl8372|put jack_profiles 4=921 5=off 6=921 7=30|put jack_block 0|nft -c -f -|nft -f -|l2 up lan brwifi8 rnr0 30 rnr1|l2 up lan brwifi7 rnr0 921 rnr1|ip link set rnr2 master brwifi8|" ] &&
	ok "start: the module, the WHOLE set (jack 5 off: no network on VLAN 55), the latch (0), the guard, then each network bridge ONCE with rnr1 (rnr1.<vid>), then the bare rnr2" ||
	ko "start sequence: [$o]"
grep -q '^E LAN_JACK_5: no network on VLAN 55.*jack 5 off' "$T/svc/seq" && [ $r = 0 ] && ok "start: jack 5 refused (logged), rc 0 (a Wi-Fi reload retries)" || ko "start: jack 5 / rc $r"
check_applied() { if [ "$(tr '\n' '|' < "$T/svc/applied")" = "$1" ]; then ok "applied: $1"; else ko "applied: want [$1] got [$(tr '\n' '|' < "$T/svc/applied")]"; fi; }
check_applied "module rtl8372|jacks 4=921 5=off 6=921 7=30|guard|vport rnr2 brwifi8 30|jack 4 brwifi7 921|jack 6 brwifi7 921|jack 7 brwifi8 30|"
[ "$(jp)" = "4=921 5=off 6=921 7=30" ] && ok "the driver holds 4=921 5=off 6=921 7=30" || ko "driver set: $(jp)"
# reload, nothing changed: the same set again (a no-op in the driver), the bridges re-asserted
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_profiles 4=921 5=off 6=921 7=30|put jack_block 0|nft -c -f -|nft -f -|l2 up lan brwifi8 rnr0 30 rnr1|l2 up lan brwifi7 rnr0 921 rnr1|" ] &&
	ok "reload unchanged: the same set (no-op), the bridges re-asserted, no module load, no move" || ko "reload unchanged: [$(seqf)]"
# the web UI moves jack 7 to VLAN 921: brwifi8 keeps rnr2 but no longer rnr1.30
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=921"\nLAN_JACK_6="native=921"\nLAN_JACK_7="native=921"\nLAN_PORT_rnr2="native=30"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_profiles 4=921 5=off 6=921 7=921|put jack_block 0|nft -c -f -|nft -f -|l2 up lan brwifi8 rnr0 30|l2 up lan brwifi7 rnr0 921 rnr1|" ] &&
	ok "reload, jack 7 moved to VLAN 921: the switch first, then brwifi8 re-stated WITHOUT rnr1 (gt-be98-l2 removes rnr1.30), brwifi7 with it" || ko "reload jack 7 moved: [$(seqf)]"
# the network of 921 moves to brwifi9: the jacks' bridge is let go, the new one taken
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:921 brwifi8:30"\n' > "$T/svc/l2.conf"
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_profiles 4=921 5=off 6=921 7=921|put jack_block 0|l2 down lan brwifi7|nft -c -f -|nft -f -|l2 up lan brwifi8 rnr0 30|l2 up lan brwifi9 rnr0 921 rnr1|" ] &&
	ok "reload, VLAN 921's network now brwifi9: brwifi7 let go, brwifi9 taken with rnr1" || ko "reload network moved: [$(seqf)]"
# the BPDU guard latched jack 6 (gt-be98-netguard): reload keeps its VLAN, writes the latch
echo jack6 > "$T/svc/tripped"; echo 0x0 > "$T/svc/rtl/jack_block"
: > "$T/svc/seq"; svcj reload
[ "$(cat "$T/svc/rtl/jack_block")" = 64 ] && grep -q '^put jack_profiles 4=921 5=off 6=921 7=921$' "$T/svc/seq" && grep -q '^W 2.5G jacks latched off by the loop guard (BPDU or RLDP, jack_block 64)' "$T/svc/seq" &&
	ok "latched jack 6: the set unchanged, jack_block 64 written after it (the latch survives a module reload: re-written at every set)" || ko "latch: block $(cat "$T/svc/rtl/jack_block") [$(tr '\n' '|' < "$T/svc/seq")]"
# a latch that cannot be written: the latched jack written off instead
: > "$T/svc/seq"; rm -f "$T/svc/putn"; PUTFAIL="jack_block:Input/output error:9" svcj reload
[ "$(jp)" = "4=921 5=off 6=off 7=921" ] && ok "jack_block refused (-EIO): jack 6 written off instead (never left forwarding)" || ko "block refused: $(jp) [$(tr '\n' '|' < "$T/svc/seq")]"
rm -f "$T/svc/tripped" "$T/svc/putn"
# the configurator still running: -EAGAIN retried, then written
: > "$T/svc/seq"; PUTFAIL="jack_profiles:Resource temporarily unavailable:2" svcj reload
[ "$(grep -c '^sleep 1$' "$T/svc/seq") $(grep -c '^put jack_profiles' "$T/svc/seq") $(jp)" = "2 3 4=921 5=off 6=921 7=921" ] &&
	ok "-EAGAIN twice: retried after 1 s each, written on the third try" || ko "EAGAIN: [$(tr '\n' '|' < "$T/svc/seq")]"
rm -f "$T/svc/putn"; : > "$T/svc/seq"; PUTFAIL="jack_profiles:Resource temporarily unavailable:99" SW=3 svcj reload; r=$?
[ "$(grep -c '^sleep 1$' "$T/svc/seq") $r" = "3 1" ] && grep -q '^E the RTL8372 is not configured after 3 s' "$T/svc/seq" && ! grep -q 'l2 up .* rnr1$' "$T/svc/seq" &&
	ok "-EAGAIN for good: bounded (3 s here, 20 by default), rc 1, no jack bridged (no rnr1.<vid>)" || ko "EAGAIN bound: rc $r [$(tr '\n' '|' < "$T/svc/seq")]"
rm -f "$T/svc/putn"; svcj reload; grep -q '^jack 4 brwifi9 921$' "$T/svc/applied" && ok "control: a reload once the switch answers bridges the jacks again" || ko "re-bridge after EAGAIN"
rm -f "$T/svc/putn"; : > "$T/svc/seq"; PUTFAIL="jack_profiles:Invalid argument:1" svcj reload; r=$?
[ "$(grep -c '^sleep' "$T/svc/seq") $r" = "0 1" ] && grep -q "^E the RTL8372 refused jack_profiles '4=921 5=off 6=921 7=921': Invalid argument" "$T/svc/seq" &&
	! grep -q '^jack ' "$T/svc/applied" && grep -q '^vport rnr2 ' "$T/svc/applied" && grep -q '^l2 down lan brwifi9' "$T/svc/seq" &&
	ok "control: -EINVAL is not retried; rc 1; the jacks' bridge let go, the bare rnr2 kept" || ko "EINVAL: rc $r [$(tr '\n' '|' < "$T/svc/seq")] applied [$(tr '\n' '|' < "$T/svc/applied")]"
rm -f "$T/svc/putn"; : > "$T/svc/seq"; svcj reload
grep -q '^l2 up lan brwifi9 rnr0 921 rnr1$' "$T/svc/seq" && ok "control: the next reload bridges the jacks again" || ko "re-bridge: [$(tr '\n' '|' < "$T/svc/seq")]"
# the real rtl_put: an error the shell reports (here a directory) is captured, not retried
r=$(
	eerror() { echo "E $*"; }; ewarn() { :; }
	LAN_CONF_FILE="$T/lan.conf"; . "$SRC/init.d/gt-be98-lan"
	mkdir -p "$T/rtlx/jack_profiles"; RTL_GLOB="$T/rtlx"; SWITCH_WAIT=2
	sleep() { echo slept; }
	jacks_write "4=off 5=off 6=off 7=off"; echo "rc=$?"
)
case "$r" in "E the RTL8372 refused jack_profiles '4=off 5=off 6=off 7=off': Is a directory"*"rc=1") ok "the real rtl_put: the shell's error text captured (Is a directory), refused at once, no sleep" ;; *) ko "real rtl_put: [$r]" ;; esac
# no driver bound and the module not loaded (LAN_SWITCH_MONITOR=no): refused at once
mv "$T/svc/rtl" "$T/svc/rtl.off"; : > "$T/svc/modules"; : > "$T/svc/seq"; svcj reload; r=$?
[ "$(grep -c '^sleep' "$T/svc/seq") $r" = "0 1" ] && grep -q '^E rtl8372 is not loaded' "$T/svc/seq" && ok "no driver and no module: refused at once, rc 1" || ko "no driver: rc $r [$(tr '\n' '|' < "$T/svc/seq")]"
mv "$T/svc/rtl.off" "$T/svc/rtl"; echo "rtl8372 1 0 - Live" > "$T/svc/modules"; svcj reload >/dev/null
# stop: every jack off FIRST, then the guard, the module, the bridges let go
: > "$T/svc/seq"; svcj stop
o=$(seqf)
[ "$o" = "put jack_profiles 4=off 5=off 6=off 7=off|put jack_block 0|nft delete table bridge gt_be98_lan_guard|ip link set rnr2 nomaster|rmmod rtl8372|l2 down lan brwifi8|l2 down lan brwifi9|" ] &&
	ok "stop: the four jacks off in the switch BEFORE anything else (no jack forwards into a bridge losing rnr1.<vid>), the guard, rnr2 out, the module, each bridge let go once" || ko "stop: [$o]"
[ ! -e "$T/svc/applied" ] && [ ! -e "$T/svc/tripped" ] && ok "stop: applied state and the latch cleared" || ko "stop: state left"
# restart clears the latch: stop + start (start removes it too)
echo jack6 > "$T/svc/tripped"; echo "x 1" > "$T/svc/tripped.src"
: > "$T/svc/seq"; svcj start
[ ! -e "$T/svc/tripped" ] && [ ! -e "$T/svc/tripped.src" ] && grep -q '^put jack_block 0$' "$T/svc/seq" &&
	ok "start (restart's second half): the latch and the seen sources cleared, jack_block 0 written" || ko "start clears: [$(tr '\n' '|' < "$T/svc/seq")]"
svcj stop
# the routed LAN (LAN_PORTS=rnr1): every jack untagged on bare rnr1 (VLAN 1); stop: off
printf 'LAN_PORTS="rnr1"\nLAN_PORT_rnr1=""\n' > "$T/lan.conf"; echo "4=off 5=off 6=off 7=off" > "$T/svc/rtl/jack_profiles"
: > "$T/svc/seq"; svcj start
[ "$(jp)" = "4=1 5=1 6=1 7=1" ] && grep -q '^jacks 4=1 5=1 6=1 7=1$' "$T/svc/applied" && ! grep -q '^l2 ' "$T/svc/seq" &&
	ok "LAN_PORTS=rnr1: the set 4=1 5=1 6=1 7=1 (a former VLAN set undone), no network bridge" || ko "routed rnr1: $(jp) [$(tr '\n' '|' < "$T/svc/seq")]"
: > "$T/svc/seq"; svcj reload
! grep -q '^put jack_profiles' "$T/svc/seq" && ok "LAN_PORTS=rnr1: reload never touches the set" || ko "routed reload: [$(tr '\n' '|' < "$T/svc/seq")]"
svcj stop; [ "$(jp)" = "4=off 5=off 6=off 7=off" ] && ok "LAN_PORTS=rnr1: stop writes the jacks off" || ko "routed stop: $(jp)"
# RC9's conf (LAN_PORT_rnr1 only): the migration, all four jacks on its VLAN
printf 'LAN_PORT_rnr1="native=921 tagged=none enabled=1"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj start
[ "$(jp)" = "4=921 5=921 6=921 7=921" ] && grep -q '^l2 up lan brwifi9 rnr0 921 rnr1$' "$T/svc/seq" && ! grep -q 'ip link set rnr1 master' "$T/svc/seq" &&
	ok "RC9 conf (LAN_PORT_rnr1): all four jacks on VLAN 921 through rnr1.921, bare rnr1 never enslaved" || ko "migration: $(jp) [$(tr '\n' '|' < "$T/svc/seq")]"
svcj stop

# 4f. tagged VLANs on the 2.5G jacks (LAN_JACK_<n> tagged=none|all|<list>)
# parse: <expect rc> <conf lines> <expected "<n>=<native>[<tagged>] " words> [an error text expected]
jt_case() {
	printf "$2\n" > "$T/lan.conf"
	: > "$T/jk.err"
	r=$(
		eerror() { echo "E $*" >> "$T/jk.err"; }; ebegin() { :; }; eend() { :; }; ewarn() { echo "W $*" >> "$T/jk.err"; }
		LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		wifi_trunk() { echo rnr0; }
		load_conf || exit 1
		for n in $JACKS; do eval "printf '%s=%s[%s] ' $n \$JNATIVE_$n \"\$JTAGGED_$n\""; done
	)
	rc=$?; [ $rc -ne 0 ] && rc=1
	e=ok; [ -z "${4:-}" ] || grep -q -- "$4" "$T/jk.err" || e="no error '$4' in [$(tr '\n' '|' < "$T/jk.err")]"
	if [ "$rc" = "$1" ] && [ "$r" = "$3" ] && [ "$e" = ok ]; then ok "tagged jacks rc=$1: $(printf "$2" | tr '\n' ' ') -> [$3]${4:+ ($4)}"
	else ko "tagged jacks want rc=$1 [$3] got rc=$rc [$r] $e: $2"; fi
}
jt_case 0 'LAN_JACK_6="native=30 tagged=40,921 enabled=1"' "6=30[40 921] "
jt_case 0 'LAN_JACK_6="native=30 tagged=921,40"' "6=30[921 40] "		# as written (the set sorts them)
jt_case 0 'LAN_JACK_6="native=30 tagged=all"' "6=30[all] "
jt_case 0 'LAN_JACK_6="native=30 tagged=none"' "6=30[] "
jt_case 0 'LAN_JACK_6="native=30"' "6=30[] "					# no tagged= is none
jt_case 0 'LAN_JACK_6="native=30 tagged=40 enabled=0"' ""			# disabled: off, tags and all
jt_case 0 'LAN_PORT_rnr1="native=921 tagged=30"' "4=921[30] 5=921[30] 6=921[30] 7=921[30] "	# RC9 migration: the profile of all four
for b in 'tagged=30' 'tagged=1' 'tagged=0' 'tagged=4095' 'tagged=040' 'tagged=40,40' 'tagged=40,' 'tagged=,40' 'tagged=40,,50' 'tagged=' 'tagged=all,40' 'tagged=none,40' 'tagged=40;50'; do
	jt_case 0 "LAN_JACK_6=\"native=30 $b\"\nLAN_JACK_4=\"native=921\"" "4=921[] " "jack 6 off"
done
l=$(seq -s, 100 131); jt_case 0 "LAN_JACK_6=\"native=30 tagged=$l\"" "6=30[$(seq -s' ' 100 131)] "	# 32: the cap
l=$(seq -s, 100 132); jt_case 0 "LAN_JACK_6=\"native=30 tagged=$l\"\nLAN_JACK_4=\"native=921\"" "4=921[] " "33 tagged VLANs refused (at most 32 per jack)"
vp_case 1 'LAN_PORT_rnr3="native=30 tagged=40"'					# never on a bare port

# resolution against the networks: <native> <JTAGGED> -> "rc=<rc> [JT]"
jtr() {
	(
		eerror() { echo "E $*" >> "$T/jtr.err"; }
		LAN_CONF_FILE="$T/lan.conf"; GT_BE98_WIFI_L2="$T/l2t.conf"; GT_BE98_WIFI_CONFS="$T/wifi-ap $T/wifi"
		. "$SRC/init.d/gt-be98-lan"
		JT=; jack_tagged 6 "$1" "$2"; echo "rc=$? [$JT]"
	)
}
jtr_case() {
	: > "$T/jtr.err"; r=$(jtr "$1" "$2")
	e=ok; [ -z "${5:-}" ] || grep -q -- "$5" "$T/jtr.err" || e="no error '$5' in [$(tr '\n' '|' < "$T/jtr.err")]"
	[ -n "${5:-}" ] || [ ! -s "$T/jtr.err" ] || e="unexpected error [$(tr '\n' '|' < "$T/jtr.err")]"
	if [ "$r" = "$3" ] && [ "$e" = ok ]; then ok "tagged resolution: native $1 tagged '$2' -> $3 ($4)"
	else ko "tagged resolution: native $1 tagged '$2': want [$3] got [$r] $e ($4)"; fi
}
rm -f "$T/wifi-ap" "$T/wifi"
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi7:921 brwifi8:30 brwifi9:40 brwifi1:1 brwifi10:5 brwifi3:921"\n' > "$T/l2t.conf"
jtr_case 30 all "rc=0 [6:brwifi10:5 6:brwifi9:40 6:brwifi7:921]" "every network but VLAN 1 and the native, ascending, a VID once (its first network)"
jtr_case 921 all "rc=0 [6:brwifi10:5 6:brwifi8:30 6:brwifi9:40]" "another native: 30 in, 921 out"
jtr_case 30 "921 40" "rc=0 [6:brwifi9:40 6:brwifi7:921]" "a list: each to its network, ascending"
jtr_case 30 "40 77" "rc=1 [6:brwifi9:40]" "a listed VLAN with no network: not carried, the others are" "tagged VLAN 77 has no network"
jtr_case 30 "" "rc=0 []" "none"
printf 'WIFI_VLANS="brwifi8:30"\n' > "$T/l2t.conf"
jtr_case 30 all "rc=0 []" "all with no other network: nothing tagged"
printf 'WIFI_VLANS="brwifi8:30 %s"\n' "$(for v in $(seq 100 131); do printf 'brwifi%s:%s ' $v $v; done)" > "$T/l2t.conf"
r=$(jtr 30 all); [ "$(echo "$r" | tr ' ' '\n' | grep -c '^\[\{0,1\}6:brwifi')" = 32 ] && case "$r" in rc=0*) true ;; *) false ;; esac &&
	ok "tagged=all over 32 other networks: all 32 carried" || ko "all x32: [$r]"
printf 'WIFI_VLANS="brwifi8:30 %s"\n' "$(for v in $(seq 100 132); do printf 'brwifi%s:%s ' $v $v; done)" > "$T/l2t.conf"
jtr_case 30 all "rc=1 []" "33 other networks: more than the driver takes, the native only" "tagged=all is 33 VLANs, more than 32"
# Wi-Fi not running: the configured network list, as for the native VLAN
rm -f "$T/l2t.conf"
printf 'WIFI_NETWORKS=%s\nWIFI_VLANS=""\n' "$T/networks.conf" > "$T/wifi"
jtr_case 30 all "rc=0 [6:brwifi7:921]" "Wi-Fi stopped: the network list (921, 30; the vlan= outside a network ignored)"
printf 'WIFI_NETWORKS=""\nWIFI_VLANS="brwifi3:31"\n' > "$T/wifi-ap"
jtr_case 30 all "rc=0 [6:brwifi3:31]" "the web UI file wins as a whole, as for the native VLAN"
rm -f "$T/wifi-ap" "$T/wifi"

# the service with tagged jacks: the whole set with "+<t>,..", every VID a
# jack carries bridged with rnr1 (gt-be98-l2 makes rnr1.<vid>), the guard
# on every rnr1.<vid>, the applied state, a reload re-resolving all
printf '#!/bin/sh\necho "nft $*" >> "$SVCT/seq"\ncase "$1" in -f) cat > "$SVCT/nft.in" ;; -c) cat > /dev/null ;; esac\nexit 0\n' > "$T/svc/bin/nft"
chmod +x "$T/svc/bin/nft"
rm -f "$T/svc/applied" "$T/svc/tripped" "$T/svc/putn"; : > "$T/svc/modules"
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:921 brwifi8:30 brwifi5:40"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=40 tagged=none enabled=1"\nLAN_JACK_6="native=30 tagged=921,40 enabled=1"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj start; r=$?
o=$(seqf)
[ $r = 0 ] && [ "$o" = "modprobe rtl8372|put jack_profiles 4=40 5=off 6=30+40,921 7=off|put jack_block 0|nft -c -f -|nft -f -|l2 up lan brwifi5 rnr0 40 rnr1|l2 up lan brwifi8 rnr0 30 rnr1|l2 up lan brwifi9 rnr0 921 rnr1|" ] &&
	ok "tagged start: the set 6=30+40,921 (sorted, the driver's syntax), then each bridge of a VID any jack carries ONCE with rnr1 (40: jack 4's native and jack 6's tag), 921 a tag only" ||
	ko "tagged start: rc $r [$o]"
check_applied "module rtl8372|jacks 4=40 5=off 6=30+40,921 7=off|guard|jack 4 brwifi5 40|jack 6 brwifi8 30|jacktag 6 brwifi5 40|jacktag 6 brwifi9 921|"
[ "$(jp)" = "4=40 5=off 6=30+40,921 7=off" ] && ok "the driver holds 4=40 5=off 6=30+40,921 7=off" || ko "driver set: $(jp)"
g=$(sed -n 's/^[[:space:]]*iifname "\(rnr1\.[0-9]*\)" ether daddr 01:80:c2:00:00:00 counter.*/\1/p' "$T/svc/nft.in" | tr '\n' ' ')
[ "$g" = "rnr1.40 rnr1.30 rnr1.921 " ] && grep -q 'set bpdu_src_921 {' "$T/svc/nft.in" && grep -q 'counter bpdu_out_rnr0_921 { }' "$T/svc/nft.in" &&
	ok "tagged start: the BPDU guard on every rnr1.<vid> a jack carries, the tag-only 921 included (its source set, no BPDU out on rnr0.921)" ||
	ko "tagged guard: [$g] $(grep -c bpdu_src_ "$T/svc/nft.in")"
# Wi-Fi adds a network (VLAN 50) and the jack asks for all: the reload re-resolves
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:921 brwifi8:30 brwifi5:40 brwifi6:50"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=40 tagged=none enabled=1"\nLAN_JACK_6="native=30 tagged=all enabled=1"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_profiles 4=40 5=off 6=30+40,50,921 7=off|put jack_block 0|nft -c -f -|nft -f -|l2 up lan brwifi5 rnr0 40 rnr1|l2 up lan brwifi8 rnr0 30 rnr1|l2 up lan brwifi6 rnr0 50 rnr1|l2 up lan brwifi9 rnr0 921 rnr1|" ] &&
	ok "tagged=all: every network but the native (40 50 921), brwifi6 taken with rnr1" || ko "tagged=all reload: [$(seqf)]"
# the network of 921 goes away (gt-be98-wifi's reload then reloads this service): 921 is no longer carried
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi8:30 brwifi5:40 brwifi6:50"\n' > "$T/svc/l2.conf"
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_profiles 4=40 5=off 6=30+40,50 7=off|put jack_block 0|l2 down lan brwifi9|nft -c -f -|nft -f -|l2 up lan brwifi5 rnr0 40 rnr1|l2 up lan brwifi8 rnr0 30 rnr1|l2 up lan brwifi6 rnr0 50 rnr1|" ] &&
	! grep -q 921 "$T/svc/applied" && ok "a network gone: tagged=all drops 921 from the switch first, then brwifi9 let go" || ko "network gone: [$(seqf)] [$(tr '\n' '|' < "$T/svc/applied")]"
# a listed VLAN with no network: not carried, logged, rc 1, the jack's other VLANs kept
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=40 tagged=none enabled=1"\nLAN_JACK_6="native=30 tagged=50,77 enabled=1"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload; r=$?
[ $r = 1 ] && [ "$(jp)" = "4=40 5=off 6=30+50 7=off" ] && grep -q '^E LAN_JACK_6: tagged VLAN 77 has no network' "$T/svc/seq" &&
	ok "a listed VLAN with no network: 77 not carried (logged, rc 1), 6=30+50 kept" || ko "listed VLAN without network: rc $r $(jp) [$(tr '\n' '|' < "$T/svc/seq")]"
# a tag shared with a bare port's native: one bridge, rnr2 and rnr1.50 in it
printf 'LAN_PORT_rnr1=""\nLAN_JACK_6="native=30 tagged=50"\nLAN_PORT_rnr2="native=50"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
o=$(seqf)
case "$o" in *"l2 up lan brwifi6 rnr0 50 rnr1|"*"ip link set rnr2 master brwifi6|"*) ok "jack 6's tag 50 = rnr2's native: brwifi6 once with rnr1 (rnr1.50) and rnr2" ;; *) ko "shared VID: [$o]" ;; esac
[ "$(grep -c '^l2 up lan brwifi6 ' "$T/svc/seq")" = 1 ] && ok "... one gt-be98-l2 call for it" || ko "shared VID calls: [$o]"
# tagged back to none: the tag-only bridge brwifi6 keeps rnr2 but no longer rnr1.50
printf 'LAN_PORT_rnr1=""\nLAN_JACK_6="native=30 tagged=none"\nLAN_PORT_rnr2="native=50"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_profiles 4=off 5=off 6=30 7=off|put jack_block 0|nft -c -f -|nft -f -|l2 up lan brwifi6 rnr0 50|l2 up lan brwifi8 rnr0 30 rnr1|" ] &&
	! grep -q '^jacktag ' "$T/svc/applied" && ok "tagged=none again: the set 6=30, brwifi6 re-stated WITHOUT rnr1 (rnr1.50 removed), no jacktag line" || ko "tagged none: [$(seqf)]"
# a latched jack with tags whose jack_block cannot be written: written off, tags and all
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=40"\nLAN_JACK_6="native=30 tagged=40"\n' > "$T/lan.conf"
echo jack6 > "$T/svc/tripped"
: > "$T/svc/seq"; rm -f "$T/svc/putn"; PUTFAIL="jack_block:Input/output error:9" svcj reload
[ "$(jp)" = "4=40 5=off 6=off 7=off" ] && ok "latched jack 6 with tagged VLANs, jack_block refused: jack 6 written off (no tag left forwarding)" || ko "latched tagged: $(jp)"
rm -f "$T/svc/tripped" "$T/svc/putn"
# stop: the jacks off first, every bridge let go once, the tag-only ones included
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=40"\nLAN_JACK_6="native=30 tagged=921"\n' > "$T/lan.conf"
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:921 brwifi8:30 brwifi5:40"\n' > "$T/svc/l2.conf"
svcj reload > /dev/null; : > "$T/svc/seq"; svcj stop
o=$(seqf)
[ "$o" = "put jack_profiles 4=off 5=off 6=off 7=off|put jack_block 0|nft delete table bridge gt_be98_lan_guard|rmmod rtl8372|l2 down lan brwifi5|l2 down lan brwifi8|l2 down lan brwifi9|" ] &&
	ok "tagged stop: the jacks off first, then each bridge let go once, brwifi9 (921, a tag only) too" || ko "tagged stop: [$o]"

# netguard on a BPDU from a jack's TAGGED VLAN (rnr1.40, jack 6 carries 40
# tagged): attributed over the jacks CARRYING 40 (no driver answer here:
# all of them = 4 native, 6 tagged); control: without the jacktag line,
# jack 4 only
for c in tag ctl; do
	rm -rf "$T/ngt"; mkdir -p "$T/ngt/bin" "$T/ngt/run" "$T/ngt/net" "$T/ngt/rtl"
	printf 'table bridge gt_be98_lan_guard {\n\tcounter bpdu_in_rnr1_40 {\n\t\tpackets 1 bytes 60\n\t}\n\tset bpdu_src_40 {\n\t\ttype ether_addr\n\t\tsize 64\n\t\tflags dynamic\n\t\telements = { 02:00:00:00:a0:08 }\n\t}\n}\n' > "$T/ngt/list"
	printf '#!/bin/sh\ncat "%s"\n' "$T/ngt/list" > "$T/ngt/bin/nft"; printf '#!/bin/sh\nexit 0\n' > "$T/ngt/bin/logger"; chmod +x "$T/ngt/bin/"*
	printf 'guard\njack 4 brwifi5 40\njack 6 brwifi8 30\n' > "$T/ngt/run/gt-be98-lan.applied"
	[ $c = tag ] && echo 'jacktag 6 brwifi5 40' >> "$T/ngt/run/gt-be98-lan.applied"
	echo 0 > "$T/ngt/rtl/jack_block"; : > "$T/ngt/rtl/l2_lookup"; : > "$T/ngt/lan.conf"
	GT_BE98_SYSNET="$T/ngt/net" GT_BE98_RUN="$T/ngt/run" GT_BE98_LAN_CONF="$T/ngt/lan.conf" GT_BE98_WIFI_L2="$T/ngt/none" \
		GT_BE98_RTL8372="$T/ngt/rtl" PATH="$T/ngt/bin:$PATH" sh "$SRC/sbin/gt-be98-netguard" --sweep 2>/dev/null
	r="$(tr '\n' ' ' < "$T/ngt/run/gt-be98-lan.tripped" 2>/dev/null)|$(cat "$T/ngt/rtl/jack_block")"
	if [ $c = tag ]; then
		[ "$r" = "jack4 jack6 |80" ] && ok "netguard, BPDU on rnr1.40 (jack 6's tag): jacks 4 and 6 latched (both carry 40), jack_block 80" || ko "netguard tagged BPDU: [$r]"
	else
		[ "$r" = "jack4 |16" ] && ok "control: without jack 6's jacktag line only jack 4 (40 native) is latched" || ko "netguard tagged control: [$r]"
	fi
done

# 4g. networks WITHOUT an SSID: the web UI's /etc/gt-be98-networks.conf
netl() {	# lan_net_list with Wi-Fi running ($1 = its WIFI_VLANS, "-" = Wi-Fi stopped, no conf) and the networks file $T/nets.conf
	(
		eerror() { :; }; LAN_CONF_FILE="$T/lan.conf"; GT_BE98_NETWORKS="$T/nets.conf"; GT_BE98_WIFI_CONFS="$T/none"
		if [ "$1" = - ]; then GT_BE98_WIFI_L2="$T/none"; else GT_BE98_WIFI_L2="$T/l2n.conf"; printf 'WIFI_VLANS="%s"\n' "$1" > "$T/l2n.conf"; fi
		. "$SRC/init.d/gt-be98-lan"
		shift; "$@"
	)
}
printf '# /etc/gt-be98-networks.conf - written by the web UI\nnetwork=1 name=Default vlan=1 subnet=\nnetwork=3 name=Cameras%%20wired vlan=930 subnet=192.168.30.1/24\nnetwork=4 name=Office vlan=921 subnet=\nnetwork=5 name=x vlan=940 subnet= dhcp=1\nnetwork=06 name=lead vlan=950 subnet=\nnetwork=7 name=big vlan=4095 subnet=\nnetwork=987654 name=id vlan=960 subnet=\nvlan=970 network=8 name=order\n' > "$T/nets.conf"
r=$(netl "brwifi7:921 brwifi9:925" lan_net_list | tr '\n' ' ')
[ "$r" = "brwifi100003:930 brwifi100004:921 brwifi100005:940 brwifi100008:970 brwifi7:921 brwifi9:925 " ] &&
	ok "networks file: each network brwifi<100000+id>, BEFORE the Wi-Fi's (owner 11-23: the network owns its bridge); VLAN 1, VID 4095, id 06, id 987654 skipped; an unknown key and any key order taken" || ko "networks file list: [$r]"
r=$(netl "brwifi7:921 brwifi9:925" lan_net_bridge 921); [ "$r" = brwifi100004 ] && ok "VLAN 921 is a network of the list: its own bridge brwifi100004 (its SSIDs join it: gt-be98-wifi-gen -L), never an SSID's brwifi7" || ko "921 -> $r"
r=$(netl "brwifi7:921 brwifi9:925" lan_net_bridge 925); [ "$r" = brwifi9 ] && ok "control: VLAN 925, an SSID's VLAN with no network object (a hand-written Wi-Fi list): the SSID's brwifi9" || ko "925 -> $r"
r=$(netl "brwifi7:921" lan_net_bridge 930); [ "$r" = brwifi100003 ] && ok "VLAN 930, a network without an SSID: brwifi100003" || ko "930 -> $r"
r=$(netl "brwifi7:921" lan_net_bridge 1 || echo none); [ "$r" = none ] && ok "VLAN 1 (Default, the untagged trunk): no bridge" || ko "1 -> $r"
r=$(netl - lan_net_bridge 921); [ "$r" = brwifi100004 ] && ok "Wi-Fi stopped and no Wi-Fi conf: 921 from the networks file (brwifi100004)" || ko "stopped 921 -> $r"
r=$(netl "brwifi7:921" eval 'JT=; jack_tagged 6 930 all; echo "$JT"'); [ "$r" = "6:brwifi100004:921 6:brwifi100005:940 6:brwifi100008:970" ] &&
	ok "tagged=all, native 930: every other network of the box (921 in its own bridge, 940, 970), each VLAN once, not 1, not 930" || ko "all from file: [$r]"
mv "$T/nets.conf" "$T/nets.off"
r=$(netl "brwifi7:921" lan_net_bridge 930 || echo none); [ "$r" = none ] && ok "control: without the networks file VLAN 930 has no network" || ko "control 930 -> $r"
mv "$T/nets.off" "$T/nets.conf"
featq() { (
	eerror() { :; }; LAN_CONF_FILE="$T/lan.conf"; GT_BE98_LANTOOL="$1"; . "$SRC/init.d/gt-be98-lan"
	echo "$extra_commands|$(features)"
); }
printf '#!/bin/sh\n[ "$1" = leaf ] && echo no\n' > "$T/lt-no"; printf '#!/bin/sh\n[ "$1" = leaf ] && echo yes\n' > "$T/lt-yes"; chmod +x "$T/lt-no" "$T/lt-yes"
r=$(featq "$T/lt-no")
[ "$r" = "features|features tagged networks netbridges leaftrunk" ] && ok "rc-service gt-be98-lan features (an extra command: answers when stopped too): features tagged networks netbridges leaftrunk" || ko "features: [$r]"
r=$(featq "$T/lt-yes")
[ "$r" = "features|features tagged networks netbridges leaftrunk leaf" ] && ok "features on a mesh leaf: ... leaftrunk leaf" || ko "features leaf: [$r]"
r=$(featq "$T/absent-tool")
[ "$r" = "features|features tagged networks netbridges leaftrunk" ] && ok "features control: no leaf tool answer: no leaf word" || ko "features no tool: [$r]"
# the service: a jack on a network without an SSID, and one tagged with one
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:921"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=930"\nLAN_JACK_6="native=921 tagged=940"\n' > "$T/lan.conf"
rm -f "$T/svc/applied" "$T/svc/tripped" "$T/svc/putn"; : > "$T/svc/modules"
: > "$T/svc/seq"; GT_BE98_NETWORKS="$T/nets.conf" svcj start; r=$?
o=$(seqf)
[ $r = 0 ] && [ "$o" = "modprobe rtl8372|put jack_profiles 4=930 5=off 6=921+940 7=off|put jack_block 0|nft -c -f -|nft -f -|l2 up lan brwifi100003 rnr0 930 rnr1|l2 up lan brwifi100004 rnr0 921 rnr1|l2 up lan brwifi100005 rnr0 940 rnr1|" ] &&
	ok "service: jack 4 on a network without an SSID (brwifi100003 + rnr0.930, lan its user), jack 6 tagged 940 (brwifi100005), 921 its network's brwifi100004 (an SSID's brwifi9 never)" || ko "service no-SSID: rc $r [$o]"
GT_BE98_NETWORKS="$T/nets.conf" svcj stop > /dev/null
# the gateway networks follow every reload and start that bridged jacks
# (GW_FOLLOW: rc-service --ifstarted gt-be98-gw reload); control: an empty conf
printf '#!/bin/sh\necho "gwfollow $*" >> "$SVCT/seq"\n' > "$T/svc/bin/gwfollow"; chmod +x "$T/svc/bin/gwfollow"
rm -f "$T/svc/applied" "$T/svc/tripped" "$T/svc/putn"; : > "$T/svc/modules"
: > "$T/svc/seq"; GT_BE98_GW_FOLLOW="$T/svc/bin/gwfollow reload" GT_BE98_NETWORKS="$T/nets.conf" svcj start
o=$(seqf); case "$o" in *"l2 up lan brwifi100005 rnr0 940 rnr1|gwfollow reload|") ok "start: gt-be98-gw reload follows the bridges (last)" ;; *) ko "start gw follow: [$o]" ;; esac
: > "$T/svc/seq"; GT_BE98_GW_FOLLOW="$T/svc/bin/gwfollow reload" GT_BE98_NETWORKS="$T/nets.conf" svcj reload
o=$(seqf); case "$o" in *"|gwfollow reload|") ok "reload: gt-be98-gw reload follows (last)" ;; *) ko "reload gw follow: [$o]" ;; esac
GT_BE98_NETWORKS="$T/nets.conf" svcj stop > /dev/null
printf 'LAN_PORTS=""\n' > "$T/lan.conf"; rm -f "$T/svc/applied"
: > "$T/svc/seq"; GT_BE98_GW_FOLLOW="$T/svc/bin/gwfollow reload" svcj start
[ ! -s "$T/svc/seq" ] && ok "control: an empty conf's start runs no gt-be98-gw reload (nothing bridged)" || ko "empty conf gw follow: [$(tr '\n' '|' < "$T/svc/seq")]"
# the forwarding owner: the routed LAN holds ip_forward as "lan", stop releases it
r=$(
	eerror() { :; }; ewarn() { :; }; ebegin() { :; }; eend() { :; }
	LAN_CONF_FILE="$T/lan.conf"; GT_BE98_FWD="$T/svc/bin/fwd"; . "$SRC/init.d/gt-be98-lan"
	APPLIED="$T/fwd.applied"; : > "$APPLIED"; LAN_ADDR=192.168.50.1/24; LAN_BRIDGE=br-lan
	printf '#!/bin/sh\necho "fwd $*" >> "%s"\n' "$T/fwd.log" > "$T/svc/bin/fwd"; chmod +x "$T/svc/bin/fwd"; : > "$T/fwd.log"
	lan_wan() { echo rnr0; }; nat_clash() { :; }; lan_nft() { :; }; lan_route_table() { :; }; ip() { :; }
	lan_routed_apply; lan_routed_apply
	printf '%s' "$(tr '\n' '|' < "$T/fwd.log")$(grep -c '^ipfwd lan$' "$APPLIED")"
	while read -r k v w x; do [ "$k" = ipfwd ] && "$FWD" release lan; done < "$APPLIED"
	echo "|$(tail -n1 "$T/fwd.log")"
)
[ "$r" = "fwd hold lan|1|fwd release lan" ] && ok "routed LAN: forwarding held once as lan (gt-be98-fwd), released at stop" || ko "routed LAN fwd: [$r]"
# router mode and gateway networks exclude each other (D-GW5): router refused while gt-be98-gw applied a network
printf 'net 4 brwifi100004 192.168.40.1/24\n' > "$T/gw.applied"
mkdir -p "$T/router"; printf 'ROUTER_WAN="rnr0"\nROUTER_LANS="bcawl3=192.168.83.1/24"\n' > "$T/router/router.conf"
r=$( ( eerror() { echo "E $*"; }; ROUTER_DIR="$T/router"; GT_BE98_LAN_APPLIED="$T/none"; GT_BE98_GW_APPLIED="$T/gw.applied"; . "$SRC/init.d/gt-be98-router"; load_conf ) 2>&1; echo "rc=$?")
case "$r" in *"gateway networks are applied"*rc=1) ok "router mode refused while gateway networks are applied" ;; *) ko "router vs gw: [$r]" ;; esac
: > "$T/gw.applied"
r=$( ( eerror() { echo "E $*"; }; ROUTER_DIR="$T/router"; GT_BE98_LAN_APPLIED="$T/none"; GT_BE98_GW_APPLIED="$T/gw.applied"; . "$SRC/init.d/gt-be98-router"; load_conf ) 2>&1; echo "rc=$?")
[ "$r" = "rc=0" ] && ok "control: no gateway network applied: router load_conf rc 0" || ko "router control: [$r]"
# persistence: the networks file is saved and restored (a cold boot does not wait for the web UI)
sed -n 's/^ALLOW_PATHS="\(.*\)"$/ \1 /p' "$SRC/conf.d/gt-be98-jffs" | grep -q ' etc/gt-be98-networks.conf ' && ok "conf.d/gt-be98-jffs ALLOW_PATHS lists etc/gt-be98-networks.conf" || ko "ALLOW_PATHS lacks the networks file"

# 4h. a disabled jack (enabled=0) is switched off: its PHY powered down (the
# driver's jack_disabled), not only out of every VLAN; no jack enabled after a
# reload: the switch back to its boot state (the module unloaded); the
# RTL8372's loop detection (jack_status loop=1) latched like a BPDU.
dis() {	# JDISABLED of a conf
	printf "$1\n" > "$T/lan.conf"
	(
		eerror() { :; }; ewarn() { :; }; LAN_CONF_FILE="$T/lan.conf"
		. "$SRC/init.d/gt-be98-lan"
		wifi_trunk() { echo rnr0; }
		load_conf || exit 1
		echo "[$JACKS] [$JDISABLED] $(jack_down)"
	)
}
dis_case() { r=$(dis "$2"); if [ "$r" = "$1" ]; then ok "disabled jacks $1: $(printf "$2" | tr '\n' ' ')"; else ko "disabled jacks: want $1 got $r: $2"; fi; }
dis_case "[6] [5] 32" 'LAN_JACK_5="native=921 enabled=0"\nLAN_JACK_6="native=921"'
dis_case "[] [4 7] 144" 'LAN_JACK_4="native=921 enabled=0"\nLAN_JACK_7="native=30 tagged=40 enabled=0"'
dis_case "[] [4 5 6 7] 240" 'LAN_PORT_rnr1="native=921 enabled=0"'		# the RC9 migration's profile: all four
dis_case "[6] [] 0" 'LAN_JACK_5=""\nLAN_JACK_6="native=921"'			# control: no profile is off, not disabled
dis_case "[4] [] 0" 'LAN_JACK_7="native=921 enabled=2"\nLAN_JACK_4="native=30"'	# control: a refused profile is off, not disabled
dis_case "[] [6] 64" 'LAN_PORTS="rnr1"\nLAN_JACK_6="native=921 enabled=0"'	# the routed LAN takes it too (4=1..: jack 6 dark)
# the service with a driver that has jack_disabled
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:921 brwifi8:30"\n' > "$T/svc/l2.conf"
rm -f "$T/svc/applied" "$T/svc/tripped" "$T/svc/putn"; : > "$T/svc/modules"; echo 0x00 > "$T/svc/rtl/jack_disabled"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=921"\nLAN_JACK_6="native=921 tagged=none enabled=0"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj start
o=$(seqf)
[ "$o" = "modprobe rtl8372|put jack_profiles 4=921 5=off 6=off 7=off|put jack_block 0|put jack_disabled 64|nft -c -f -|nft -f -|l2 up lan brwifi9 rnr0 921 rnr1|" ] &&
	ok "start, jack 6 enabled=0: off in the set, then its PHY down (jack_disabled 64) after the latch" || ko "start disabled: [$o]"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=921"\nLAN_JACK_6="native=921 tagged=none enabled=1"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
o=$(seqf)
[ "$o" = "put jack_profiles 4=921 5=off 6=921 7=off|put jack_block 0|put jack_disabled 0|nft -c -f -|nft -f -|l2 up lan brwifi9 rnr0 921 rnr1|" ] &&
	ok "reload, jack 6 enabled again: in its VLAN, its PHY up (jack_disabled 0)" || ko "reload enabled: [$o]"
: > "$T/svc/seq"; svcj reload
! grep -q '^put jack_disabled' "$T/svc/seq" && ok "control: nothing disabled and the driver has none down: jack_disabled not written" || ko "jack_disabled rewritten: [$(seqf)]"
rm -f "$T/svc/rtl/jack_disabled"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=921"\nLAN_JACK_6="native=921 enabled=0"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload; r=$?
[ $r = 0 ] && ! grep -q '^put jack_disabled' "$T/svc/seq" && grep -q '^W the RTL8372 driver has no jack_disabled: the disabled jack(s) 6 are off' "$T/svc/seq" && [ "$(jp)" = "4=921 5=off 6=off 7=off" ] &&
	ok "an older driver (no jack_disabled): the disabled jack off in the set, logged, rc 0" || ko "older driver: rc $r [$(tr '\n' '|' < "$T/svc/seq")]"
# no jack enabled any more: the module this service loaded is unloaded (the switch in reset, as at boot)
echo 0x00 > "$T/svc/rtl/jack_disabled"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_4="native=921 enabled=0"\nLAN_JACK_6="native=921 enabled=0"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload; r=$?
o=$(seqf)
[ $r = 0 ] && [ "$o" = "rmmod rtl8372|l2 down lan brwifi9|nft delete table bridge gt_be98_lan_guard|" ] && ! grep -q '^module rtl8372$\|^jacks ' "$T/svc/applied" &&
	ok "reload, no jack enabled: rtl8372 unloaded FIRST (the switch held in reset: every jack dark), the bridge let go, the guard removed; no module/jacks line left" || ko "release: rc $r [$o] applied [$(tr '\n' '|' < "$T/svc/applied")]"
echo "rtl8372 1 0 - Live" > "$T/svc/modules"	# (the fake rmmod emptied it; a fake driver dir stays)
: > "$T/svc/seq"; svcj reload
[ -z "$(seqf)" ] && ok "control: the next reload with no jack does nothing (already released)" || ko "released reload: [$(seqf)]"
: > "$T/svc/modules"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_6="native=921"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
case "$(seqf)" in "modprobe rtl8372|put jack_profiles 4=off 5=off 6=921 7=off|put jack_block 0|"*) ok "a jack enabled again: the module loaded again, the set written" ;; *) ko "reload after release: [$(seqf)]" ;; esac
# a module this service did not load: kept, the jacks written off, the jacks line dropped
sed -i '/^module rtl8372$/d' "$T/svc/applied"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_6=""\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
o=$(seqf)
case "$o" in "put jack_profiles 4=off 5=off 6=off 7=off|put jack_block 0|"*) ! grep -q '^rmmod' "$T/svc/seq" && ! grep -q '^jacks ' "$T/svc/applied" &&
	ok "control: the module not this service's: never unloaded, the jacks written off, the jacks line dropped" || ko "not ours: [$o]" ;; *) ko "not ours: [$o]" ;; esac
svcj stop > /dev/null
# the routed LAN (LAN_PORTS=rnr1) keeps the switch even with no jack profile
printf 'LAN_PORTS="rnr1"\n' > "$T/lan.conf"; rm -f "$T/svc/applied"; : > "$T/svc/modules"
svcj start > /dev/null; : > "$T/svc/seq"; svcj reload
! grep -q '^rmmod' "$T/svc/seq" && grep -q '^module rtl8372$' "$T/svc/applied" && ok "control: LAN_PORTS=rnr1, reload: the switch kept (the routed LAN owns it)" || ko "routed release: [$(tr '\n' '|' < "$T/svc/seq")]"
# ... and a jack switched off there by a reload (the set itself untouched), then on again
printf 'LAN_PORTS="rnr1"\nLAN_JACK_6="native=921 enabled=0"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_disabled 64|" ] && ok "LAN_PORTS=rnr1, reload with jack 6 enabled=0: jack_disabled 64 only (the set 4=1.. untouched)" || ko "routed disable: [$(seqf)]"
printf 'LAN_PORTS="rnr1"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj reload
[ "$(seqf)" = "put jack_disabled 0|" ] && ok "... enabled again: jack_disabled 0" || ko "routed enable: [$(seqf)]"
svcj stop > /dev/null
rm -f "$T/svc/rtl/jack_disabled"
# netguard: a jack the driver reports in a loop (RLDP) is latched like a BPDU's
for c in loop ctl noapp; do
	rm -rf "$T/ngl"; mkdir -p "$T/ngl/bin" "$T/ngl/run" "$T/ngl/net" "$T/ngl/rtl"
	printf '#!/bin/sh\nexit 0\n' > "$T/ngl/bin/nft"; printf '#!/bin/sh\nexit 0\n' > "$T/ngl/bin/logger"; chmod +x "$T/ngl/bin/"*
	printf 'jacks 4=921 5=off 6=921 7=off\nguard\njack 4 brwifi9 921\njack 6 brwifi9 921\n' > "$T/ngl/run/gt-be98-lan.applied"
	[ $c = noapp ] && sed -i '/^jacks /d' "$T/ngl/run/gt-be98-lan.applied"
	l=1; [ $c = ctl ] && l=0
	printf 'port=4 link=up speed=1000 vid=921 blocked=0 tagged=none enabled=1 loop=0 loop_pair=-\nport=5 link=down speed=? vid=off blocked=0 tagged=none enabled=1 loop=0 loop_pair=-\nport=6 link=up speed=1000 vid=921 blocked=0 tagged=none enabled=1 loop=%s loop_pair=6\nport=7 link=down speed=? vid=off blocked=0 tagged=none enabled=1 loop=0 loop_pair=-\n' $l > "$T/ngl/rtl/jack_status"
	echo 0x00 > "$T/ngl/rtl/jack_block"; : > "$T/ngl/rtl/l2_lookup"; : > "$T/ngl/lan.conf"
	GT_BE98_SYSNET="$T/ngl/net" GT_BE98_RUN="$T/ngl/run" GT_BE98_LAN_CONF="$T/ngl/lan.conf" GT_BE98_WIFI_L2="$T/ngl/none" \
		GT_BE98_RTL8372="$T/ngl/rtl" PATH="$T/ngl/bin:$PATH" sh "$SRC/sbin/gt-be98-netguard" --sweep 2>/dev/null
	r="$( { tr '\n' ' ' < "$T/ngl/run/gt-be98-lan.tripped"; } 2>/dev/null)|$( { cat "$T/ngl/run/gt-be98-lan.tripped.loop"; } 2>/dev/null)|$(cat "$T/ngl/rtl/jack_block")"
	case $c in
	loop) [ "$r" = "jack6 |jack6 6|64" ] && ok "netguard, jack_status loop=1 on jack 6 (RLDP): jack 6 latched (its pair kept in .loop), jack_block 64" || ko "netguard RLDP: [$r]" ;;
	ctl) [ "$r" = "||0x00" ] && ok "control: loop=0 everywhere: nothing latched, jack_block untouched" || ko "netguard RLDP control: [$r]" ;;
	noapp) [ "$r" = "||0x00" ] && ok "control: no jack set applied by gt-be98-lan (no jacks line): the loop guard does not run" || ko "netguard RLDP noapp: [$r]" ;;
	esac
done
# gt-be98-lan carries that latch exactly like a BPDU's: written after every set, cleared by a restart
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:921"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr1=""\nLAN_JACK_6="native=921"\n' > "$T/lan.conf"
rm -f "$T/svc/applied" "$T/svc/putn"; : > "$T/svc/modules"; svcj start > /dev/null
echo jack6 > "$T/svc/tripped"; echo "jack6 6" > "$T/svc/tripped.loop"; echo 0x0 > "$T/svc/rtl/jack_block"
: > "$T/svc/seq"; svcj reload
[ "$(cat "$T/svc/rtl/jack_block")" = 64 ] && [ -e "$T/svc/tripped.loop" ] && ok "an RLDP latch survives a reload: jack_block 64 re-written after the set" || ko "RLDP latch reload: [$(tr '\n' '|' < "$T/svc/seq")]"
svcj stop > /dev/null
[ ! -e "$T/svc/tripped" ] && [ ! -e "$T/svc/tripped.loop" ] && ok "stop (restart's first half) clears the RLDP latch and its reason" || ko "RLDP latch not cleared"
echo jack6 > "$T/svc/tripped"; echo "jack6 6" > "$T/svc/tripped.loop"
svcj start > /dev/null
[ ! -e "$T/svc/tripped.loop" ] && ok "start clears it too" || ko "start keeps .loop"
svcj stop > /dev/null

# 4i. q293 O: `rc-service gt-be98-lan restart` (the web UI's "Clear guard")
# must clear an RLDP latch and a BPDU trip, and a latch must never come back
# from a reading taken before the clear: gt-be98-netguard and gt-be98-lan
# share the latch lock (tripped.lock). A loop seen by the reloaded driver
# (a fresh detection) latches again.
ngsweep() {	# one netguard sweep on the service's own fake files
	mkdir -p "$T/svc/ngrun" "$T/svc/ngnet"
	printf '#!/bin/sh\nexit 0\n' > "$T/svc/bin/logger"; chmod +x "$T/svc/bin/logger"
	GT_BE98_SYSNET="$T/svc/ngnet" GT_BE98_RUN="$T/svc/ngrun" GT_BE98_LAN_APPLIED="$T/svc/applied" GT_BE98_LAN_TRIPPED="$T/svc/tripped" \
		GT_BE98_LAN_CONF="$T/lan.conf" GT_BE98_WIFI_L2="$T/svc/none" GT_BE98_RTL8372="$T/svc/rtl" PATH="$T/svc/bin:$PATH" \
		sh "$SRC/sbin/gt-be98-netguard" --sweep 2>/dev/null
}
jsl() { printf 'port=4 link=down speed=? vid=1 blocked=0 tagged=none enabled=1 loop=0 loop_pair=-\nport=5 link=down speed=? vid=1 blocked=0 tagged=none enabled=1 loop=0 loop_pair=-\nport=6 link=up speed=1000 vid=1 blocked=0 tagged=none enabled=1 loop=%s loop_pair=%s\nport=7 link=down speed=? vid=1 blocked=0 tagged=none enabled=1 loop=0 loop_pair=-\n' "$1" "$2" > "$T/svc/rtl/jack_status"; }
latch() { echo "$( { tr '\n' ' ' < "$T/svc/tripped"; } 2>/dev/null)|$( { tr '\n' ' ' < "$T/svc/tripped.loop"; } 2>/dev/null)|$( { cat "$T/svc/tripped.src"; } 2>/dev/null)|$(cat "$T/svc/rtl/jack_block")"; }
printf 'LAN_PORTS="rnr1"\n' > "$T/lan.conf"
rm -rf "$T/svc/applied" "$T/svc/tripped" "$T/svc/tripped.loop" "$T/svc/tripped.src" "$T/svc/tripped.lock"; : > "$T/svc/modules"; echo 0x00 > "$T/svc/rtl/jack_block"
svcj start > /dev/null; jsl 1 6; ngsweep
[ "$(latch)" = "jack6 |jack6 6 ||64" ] && ok "O: the routed LAN, jack_status loop=1 on jack 6: latched (.loop 'jack6 6'), jack_block 64" || ko "O latch: [$(latch)]"
svcj reload > /dev/null; [ "$(cat "$T/svc/rtl/jack_block")" = 64 ] && ok "O: reload keeps jack_block 64" || ko "O reload: $(cat "$T/svc/rtl/jack_block")"
echo rnr2 >> "$T/svc/tripped"; echo "02:00:00:00:a0:07 921" > "$T/svc/tripped.src"	# a BPDU trip too
# the race of q293: a netguard sweep holds the lock (it read loop=1 before the restart) and writes its latch late;
# the restart must wait for it, so its clear comes AFTER that write
printf '#!/bin/sh\necho "sleep $*" >> "$SVCT/seq"\nexec /bin/sleep "$@"\n' > "$T/svc/bin/sleep"; chmod +x "$T/svc/bin/sleep"
/bin/sleep 30 & hp=$!
mkdir "$T/svc/tripped.lock"; echo $hp > "$T/svc/tripped.lock/pid"
( svcj stop; svcj start ) > /dev/null 2>&1 & rp=$!
/bin/sleep 2
w=$( [ -e "$T/svc/tripped" ] && [ -s "$T/svc/applied" ] && echo waited || echo ran)
echo jack6 >> "$T/svc/tripped"; echo "jack6 6" >> "$T/svc/tripped.loop"	# the late write of the stale reading
rm -rf "$T/svc/tripped.lock"; kill $hp 2>/dev/null; wait $hp 2>/dev/null
wait $rp
[ "$w" = waited ] && ok "O race: the restart waits while netguard holds the latch lock" || ko "O race: the restart did not wait"
jsl '?' -; [ "$(latch)" = "|||0" ] && [ ! -e "$T/svc/tripped.lock" ] && ok "O race: after the restart the RLDP latch, its .loop and the BPDU trip are gone, jack_block 0, the lock released" || ko "O race clear: [$(latch)]"
# while the SERVICE holds the lock, a sweep latches nothing (it reads nothing of a state being cleared)
/bin/sleep 30 & hp=$!; mkdir "$T/svc/tripped.lock"; echo $hp > "$T/svc/tripped.lock/pid"
jsl 1 6; ngsweep
[ "$(latch)" = "|||0" ] && ok "O: a sweep while gt-be98-lan holds the lock writes no latch" || ko "O lock held: [$(latch)]"
rm -rf "$T/svc/tripped.lock"; kill $hp 2>/dev/null; wait $hp 2>/dev/null
# the reloaded driver: configuring (loop=?), then no loop: nothing; then a FRESH detection: latched again
jsl '?' -; ngsweep; jsl 0 -; ngsweep
[ "$(latch)" = "|||0" ] && ok "O: after the restart, the reloaded driver's loop=? then loop=0: not re-latched" || ko "O fresh 0: [$(latch)]"
jsl 1 6; ngsweep
[ "$(latch)" = "jack6 |jack6 6 ||64" ] && ok "O: a loop the reloaded driver detects (loop=1): latched again" || ko "O fresh 1: [$(latch)]"
# a holder that died with the lock: the next sweep takes it over
svcj stop > /dev/null; svcj start > /dev/null
mkdir "$T/svc/tripped.lock"; echo 999999 > "$T/svc/tripped.lock/pid"; jsl 1 6; ngsweep
[ "$(latch)" = "jack6 |jack6 6 ||64" ] && [ ! -e "$T/svc/tripped.lock" ] && ok "a lock left by a dead holder: taken over, released" || ko "stale lock: [$(latch)]"
svcj stop > /dev/null
printf '#!/bin/sh\necho "sleep $*" >> "$SVCT/seq"\n' > "$T/svc/bin/sleep"; chmod +x "$T/svc/bin/sleep"

# 4j. [RT-BE86U, owner 2026-12-07] a mesh LEAF's rnr0 is its LAN trunk: LAN_PORT_rnr0="native=<vid>|none
# tagged=<vid>[,<vid>...]" only when `gt-be98-lan rnr0-role` says lan (a station trunk=1) AND the
# leaf's uplink runs (trunk bhs); each tagged VID's network bridge gets rnr0.<vid> (gt-be98-l2 wired
# member), the native one bare rnr0; dhcpcd let go of rnr0; one BPDU latch for the whole port.
printf '#!/bin/sh\ncase "$1" in leaf) if [ "${LEAF:-}" = yes ] || [ "${ROLE:-}" = lan ]; then echo yes; else echo no; fi ;; *) echo "${ROLE:-uplink}" ;; esac\n' > "$T/svc/bin/lantool"
printf '#!/bin/sh\necho "dhcpcd $*" >> "$SVCT/seq"\n' > "$T/svc/bin/dhcpcd"
chmod +x "$T/svc/bin/lantool" "$T/svc/bin/dhcpcd"
r0_case() {	# <expect 0|1> <conf> [expected "ports=[..] r0=<native>/<tagged> on=<1|>"]; ROLE, TRUNK from the env
	printf "$2\n" > "$T/lan.conf"
	r=$(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf" GT_BE98_LANTOOL="$T/svc/bin/lantool"
		. "$SRC/init.d/gt-be98-lan"
		WIFI_TRUNK_T=${TRUNK:-bhs}; wifi_trunk() { echo "$WIFI_TRUNK_T"; }
		load_conf || exit 1
		echo "ports=[$VPORTS] r0=$R0_NATIVE/$R0_TAGGED on=$R0_ON"
	)
	rc=$?; [ $rc -ne 0 ] && rc=1
	if [ "$rc" = "$1" ] && { [ $rc = 1 ] || [ -z "${3:-}" ] || [ "$r" = "$3" ]; }; then ok "leaf rnr0 rc=$1 (role ${ROLE:-uplink}, trunk ${TRUNK:-bhs}): $2 ${3:-}"
	else ko "leaf rnr0 want rc=$1 [${3:-}] got rc=$rc [$r] (role ${ROLE:-uplink}, trunk ${TRUNK:-bhs}): $2"; fi
}
export ROLE=lan
r0_case 0 'LAN_PORT_rnr0="native=none tagged=20,30"' "ports=[] r0=/20 30 on=1"		# the trunk to a managed switch
r0_case 0 'LAN_PORT_rnr0="native=20 tagged=30"' "ports=[rnr0] r0=20/30 on=1"		# one network untagged
r0_case 0 'LAN_PORT_rnr0="native=20"' "ports=[rnr0] r0=20/ on=1"			# an access port (tagged=none)
r0_case 0 'LAN_PORT_rnr0="tagged=20"' "ports=[] r0=/20 on=1"				# native absent = none
r0_case 0 'LAN_PORT_rnr0="native=none tagged=20 enabled=0"' "ports=[] r0=/ on="		# off
r0_case 1 'LAN_PORT_rnr0="native=none tagged=none"'					# carries nothing
r0_case 1 'LAN_PORT_rnr0="native=20 tagged=20"'					# tagged = native
r0_case 1 'LAN_PORT_rnr0="tagged=1"'
r0_case 1 'LAN_PORT_rnr0="tagged=20,20"'
r0_case 1 'LAN_PORT_rnr0="tagged=all"'						# a list only (the leaf's networks are few)
r0_case 1 'LAN_PORT_rnr0="native=1"'
r0_case 1 'LAN_PORT_rnr0="native=20 foo=1"'
r0_case 1 'LAN_PORT_rnr0="native=none tagged=20"\nLAN_PORTS="rnr0"'			# never in the routed br-lan
TRUNK=rnr0 r0_case 0 'LAN_PORT_rnr0="native=none tagged=20,30"' "ports=[] r0=/ on="	# leaf uplink not up yet: later
ROLE=uplink r0_case 1 'LAN_PORT_rnr0="native=none tagged=20,30"'			# control: not a leaf: refused
ROLE=uplink r0_case 1 'LAN_PORT_rnr0="native=20"'					# control: as before
unset ROLE
# the guard rule of a leaf's rnr0: the bare port and every rnr0.<vid>, one counter
gt "rnr0" "bhs.20 rnr0.20 bhs.30 rnr0.30" "" > "$T/g0.nft"
grep -q 'iifname "rnr0\*" ether daddr 01:80:c2:00:00:00 add @tripped { iifname } counter name "bpdu_in_rnr0" drop' "$T/g0.nft" &&
	grep -q 'oifname "rnr0.20" ether daddr 01:80:c2:00:00:00 counter name "bpdu_out_rnr0_20" drop' "$T/g0.nft" &&
	ok "BPDU guard (leaf rnr0 trunk): one rule for rnr0 and rnr0.*, latching the port; no BPDU sent out of rnr0.<vid>" || ko "BPDU guard leaf rnr0: [$(grep ifname "$T/g0.nft" | tr '\n' '|')]"
grep -q '"rnr2\*"' "$T/g2.nft" "$T/g1.nft" && ko "BPDU guard: a wildcard on another port" || ok "control: the other ports' rules match their own name only"
if [ $NFT_OK != 2 ]; then nft_check "$T/g0.nft" && ok "BPDU guard (leaf rnr0): nft -c accepts it" || { ko "BPDU guard (leaf rnr0): nft -c"; cat "$T/nft.err"; }; fi
# the service on a leaf: rnr0 a trunk to a managed switch (VLANs 20, 30 tagged)
mkdir -p "$T/svc/net/rnr0"
svc0() {
	(
		eerror() { echo "E $*" >> "$SVCT/seq"; }; ebegin() { :; }; eend() { return "${1:-0}"; }; ewarn() { echo "W $*" >> "$SVCT/seq"; }; einfo() { :; }
		SVCT="$T/svc"; export SVCT; PATH="$T/svc/bin:$PATH"
		LAN_CONF_FILE="$T/lan.conf" GT_BE98_L2="$T/svc/bin/l2" GT_BE98_LAN_APPLIED="$T/svc/applied" \
			GT_BE98_LAN_TRIPPED="$T/svc/tripped" GT_BE98_WIFI_L2="$T/svc/l2.conf" GT_BE98_WIFI_CONFS="$T/svc/none" \
			GT_BE98_LANTOOL="$T/svc/bin/lantool" GT_BE98_NETWORKS="$T/no-networks.conf"
		. "$SRCLAN"
		APPLIED="$T/svc/applied"
		wifi_trunk() { echo bhs; }
		LAN_IFACE_WAIT=0
		"$@"
	)
}
seq0() { grep -v '^W \|^E ' "$T/svc/seq" | tr '\n' '|'; }
export ROLE=lan
printf 'WIFI_TRUNK="bhs"\nWIFI_VLANS="brwifi200020:20 brwifi200030:30"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr0="native=none tagged=20,30"\n' > "$T/lan.conf"
rm -f "$T/svc/applied" "$T/svc/tripped"; : > "$T/svc/seq"; svc0 start; r=$?
[ $r = 0 ] && [ "$(seq0)" = "ip -4 addr flush dev rnr0|dhcpcd -x rnr0|nft -c -f -|nft -f -|l2 up lan brwifi200020 bhs 20 rnr0|l2 up lan brwifi200030 bhs 30 rnr0|" ] &&
	ok "leaf start (rnr0 trunk 20,30): rnr0 let go by dhcpcd (address flushed), the guard first, then each network bridge on bhs with the wired member rnr0 (rnr0.<vid>)" ||
	ko "leaf start: rc $r [$(seq0)]"
check_applied "rnr0lan|guard|porttag rnr0 brwifi200020 20|porttag rnr0 brwifi200030 30|"
: > "$T/svc/seq"; svc0 reload
[ "$(seq0)" = "nft -c -f -|nft -f -|l2 up lan brwifi200020 bhs 20 rnr0|l2 up lan brwifi200030 bhs 30 rnr0|" ] &&
	ok "leaf reload unchanged: the bridges re-asserted, dhcpcd not asked again" || ko "leaf reload: [$(seq0)]"
# VLAN 20 untagged instead (the native option): bare rnr0 into brwifi200020, rnr0.20 no longer wanted
printf 'LAN_PORT_rnr0="native=20 tagged=30"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svc0 reload
[ "$(seq0)" = "nft -c -f -|nft -f -|l2 up lan brwifi200020 bhs 20|l2 up lan brwifi200030 bhs 30 rnr0|ip -4 addr flush dev rnr0|ip link set rnr0 master brwifi200020|ip link set rnr0 up|" ] &&
	ok "leaf reload to native=20 tagged=30: brwifi200020 without rnr0.20 (l2 drops it), bare rnr0 its port; brwifi200030 keeps rnr0.30" ||
	ko "leaf native reload: [$(seq0)]"
check_applied "rnr0lan|guard|vport rnr0 brwifi200020 20|porttag rnr0 brwifi200030 30|"
# a VID without a network: not carried, logged, the others are
printf 'LAN_PORT_rnr0="native=none tagged=30,40"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svc0 reload
grep -q '^E LAN_PORT_rnr0: tagged VLAN 40 has no network' "$T/svc/seq" && seq0 | grep -q 'l2 up lan brwifi200030 bhs 30 rnr0|' && ! seq0 | grep -q 'bhs 40' &&
	ok "leaf: tagged VLAN 40 with no network: refused (logged), VLAN 30 carried" || ko "leaf VID without network: [$(tr '\n' '|' < "$T/svc/seq")]"
seq0 | grep -q 'ip link set rnr0 nomaster|ip link set rnr0 down|l2 down lan brwifi200020|' &&
	ok "leaf: native 20 gone: bare rnr0 leaves brwifi200020, lan lets the bridge go" || ko "leaf native gone: [$(seq0)]"
# latched (a BPDU or the backhaul loop guard on rnr0): nothing of rnr0 bridged until a restart
echo rnr0 > "$T/svc/tripped"
printf 'LAN_PORT_rnr0="native=none tagged=20,30"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svc0 reload
grep -q '^W rnr0: latched off by a guard' "$T/svc/seq" && ! seq0 | grep -q ' rnr0|' &&
	ok "leaf: rnr0 latched: its tagged VLANs not bridged (no rnr0 wired member asked for)" || ko "leaf latched: [$(tr '\n' '|' < "$T/svc/seq")]"
rm -f "$T/svc/tripped"; svc0 reload > /dev/null
: > "$T/svc/seq"; svc0 stop
seq0 | grep -q 'nft delete table bridge gt_be98_lan_guard' && seq0 | grep -q 'l2 down lan brwifi200020|l2 down lan brwifi200030|' &&
	[ ! -e "$T/svc/applied" ] && ok "leaf stop: the guard, then lan lets go of both bridges (their rnr0.<vid> with it)" || ko "leaf stop: [$(seq0)]"
# control: the same conf on a box that is no leaf: refused, nothing touched
export ROLE=uplink
rm -f "$T/svc/applied"; : > "$T/svc/seq"; svc0 start; r=$?
[ $r = 1 ] && grep -q '^E rnr0 is the uplink and management port: never a LAN port (LAN_PORT_rnr0 refused)' "$T/svc/seq" && [ -z "$(seq0)" ] &&
	ok "control: not a leaf (role uplink): LAN_PORT_rnr0 refused, no command" || ko "control not leaf: rc $r [$(tr '\n' '|' < "$T/svc/seq")]"
unset ROLE
# the role itself (sbin/gt-be98-lan rnr0-role): lan only with BOTH the profile and a station trunk=1
role() {	# <lan conf> <network list>
	printf "$1\n" > "$T/r.lan"; printf "$2\n" > "$T/r.nets"; printf 'WIFI_NETWORKS="%s"\n' "$T/r.nets" > "$T/r.wifi"
	LAN_CONF_FILE="$T/r.lan" GT_BE98_WIFI_CONFS="$T/r.none $T/r.wifi" sh "$SRC/sbin/gt-be98-lan" rnr0-role
}
[ "$(role 'LAN_PORT_rnr0="tagged=20"' 'station=5gl\nssid=bh\nrepeater=multiap\ntrunk=1\ncarry=20')" = lan ] && ok "rnr0-role: a profile + a station trunk=1: lan" || ko "rnr0-role lan"
[ "$(role 'LAN_PORT_rnr0="tagged=20"' 'station=5gl\nssid=bh\nrepeater=multiap')" = uplink ] && ok "rnr0-role control: a station without trunk=1: uplink" || ko "rnr0-role no trunk"
[ "$(role 'LAN_PORT_rnr0="tagged=20"' 'station=5gl\nssid=bh\nnetwork=1\ntrunk=1')" = uplink ] && ok "rnr0-role control: trunk=1 of another block (a network): uplink" || ko "rnr0-role other block"
[ "$(role 'LAN_PORT_rnr0="tagged=20 enabled=0"' 'station=5gl\ntrunk=1')" = uplink ] && ok "rnr0-role control: the profile disabled: uplink" || ko "rnr0-role disabled"
[ "$(role 'LAN_PORT_rnr0=""' 'station=5gl\ntrunk=1')" = uplink ] && ok "rnr0-role control: no profile: uplink" || ko "rnr0-role no profile"


# RT-BE86U: the four bare jacks rnr3..rnr6 on one network (the client
# bridge's VLAN 10): each joins its bridge, no RTL8372 module, no switch write
mkdir -p "$T/svc/net/rnr4" "$T/svc/net/rnr5" "$T/svc/net/rnr6"
rm -f "$T/svc/applied" "$T/svc/tripped"; : > "$T/svc/modules"
printf 'WIFI_TRUNK="rnr0"\nWIFI_VLANS="brwifi9:10"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr3="native=10 tagged=none enabled=1"\nLAN_PORT_rnr4="native=10 tagged=none enabled=1"\nLAN_PORT_rnr5="native=10 tagged=none enabled=1"\nLAN_PORT_rnr6="native=10 tagged=none enabled=1"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svcj start; r=$?
o=$(seqf)
case "$o" in *modprobe*|*jack_profiles*) ko "RT-BE86U jacks: the RTL8372 touched: [$o]" ;; *) ok "RT-BE86U jacks: no RTL8372 module, no switch write" ;; esac
n=0; for p in rnr3 rnr4 rnr5 rnr6; do grep -qx "ip link set $p master brwifi9" "$T/svc/seq" && n=$((n + 1)); done
[ $r = 0 ] && [ $n = 4 ] && ok "RT-BE86U jacks: rc 0, all four (rnr3..rnr6) in brwifi9" || ko "RT-BE86U jacks: rc $r, $n of 4 in brwifi9: [$o]"
check_applied "guard|vport rnr3 brwifi9 10|vport rnr4 brwifi9 10|vport rnr5 brwifi9 10|vport rnr6 brwifi9 10|"
grep -q '^E ' "$T/svc/seq" && ko "RT-BE86U jacks: an error: $(grep '^E ' "$T/svc/seq")" || ok "RT-BE86U jacks: no error"
# a profile on a port this board lacks (rnr6 absent): skipped, logged, the others bridged
rm -rf "$T/svc/net/rnr6"; rm -f "$T/svc/applied" "$T"/svc/net/rnr[345]/master; : > "$T/svc/seq"; svcj start; r=$?
grep -q 'rnr6: no such interface' "$T/svc/seq" && grep -qx "ip link set rnr5 master brwifi9" "$T/svc/seq" &&
	ok "a port the board lacks: skipped with its reason, the others bridged" || ko "absent port: [$(tr '\n' '|' < "$T/svc/seq")]"

# 4k. [RT-BE86U, 2026-12-11] a mesh leaf's bare jacks rnr2..rnr6 as LAN trunk ports, like its rnr0:
# LAN_PORT_rnrN="native=<vid>|none tagged=<vid>[,<vid>...]" only on a mesh leaf (`gt-be98-lan leaf`)
# and while its uplink runs (trunk bhs); tagged=none + a native stays the plain access jack everywhere.
tp_case() {	# <expect 0|1> <conf> [expected "ports=[..] tports=[..] t3=<rnr3 tagged>"]; LEAF, TRUNK from the env
	printf "$2\n" > "$T/lan.conf"
	r=$(
		eerror() { :; }; ebegin() { :; }; eend() { :; }; ewarn() { :; }
		LAN_CONF_FILE="$T/lan.conf" GT_BE98_LANTOOL="$T/svc/bin/lantool"
		. "$SRC/init.d/gt-be98-lan"
		WIFI_TRUNK_T=${TRUNK:-bhs}; wifi_trunk() { echo "$WIFI_TRUNK_T"; }
		load_conf || exit 1
		eval "t3=\${TTAG_rnr3:-}"
		echo "ports=[$VPORTS] tports=[$TPORTS] t3=$t3"
	)
	rc=$?; [ $rc -ne 0 ] && rc=1
	if [ "$rc" = "$1" ] && { [ $rc = 1 ] || [ -z "${3:-}" ] || [ "$r" = "$3" ]; }; then ok "leaf trunk jack rc=$1 (leaf ${LEAF:-no}, trunk ${TRUNK:-bhs}): $2 ${3:-}"
	else ko "leaf trunk jack want rc=$1 [${3:-}] got rc=$rc [$r] (leaf ${LEAF:-no}, trunk ${TRUNK:-bhs}): $2"; fi
}
export LEAF=yes
tp_case 0 'LAN_PORT_rnr3="native=none tagged=20,30"' "ports=[] tports=[rnr3] t3=20 30"		# a trunk to a managed switch
tp_case 0 'LAN_PORT_rnr3="native=20 tagged=30"' "ports=[rnr3] tports=[rnr3] t3=30"		# one network untagged
tp_case 0 'LAN_PORT_rnr3="tagged=20"' "ports=[] tports=[rnr3] t3=20"				# native absent = none
tp_case 0 'LAN_PORT_rnr3="native=20 tagged=none"' "ports=[rnr3] tports=[] t3="			# the access jack, as before
tp_case 0 'LAN_PORT_rnr3="native=none tagged=20 enabled=0"' "ports=[] tports=[] t3="		# off
tp_case 0 'LAN_PORT_rnr3="tagged=20"\nLAN_PORT_rnr6="native=none tagged=30"' "ports=[] tports=[rnr3 rnr6] t3=20"	# two jacks
tp_case 1 'LAN_PORT_rnr3="native=none tagged=none"'						# carries nothing
tp_case 1 'LAN_PORT_rnr3="native=20 tagged=20"'							# tagged = native
tp_case 1 'LAN_PORT_rnr3="tagged=1"'
tp_case 1 'LAN_PORT_rnr3="tagged=20,20"'
tp_case 1 'LAN_PORT_rnr3="tagged=all"'
tp_case 1 'LAN_PORT_rnr3="native=none tagged=20"\nLAN_PORTS="rnr3"'				# never in the routed br-lan too
TRUNK=rnr0 tp_case 0 'LAN_PORT_rnr3="native=none tagged=20"' "ports=[] tports=[] t3="		# leaf uplink not up yet: later
LEAF=no tp_case 1 'LAN_PORT_rnr3="native=none tagged=20"'					# control: not a leaf: refused
TRUNK=rnr3 tp_case 1 'LAN_PORT_rnr3="tagged=20"'						# the Wi-Fi trunk port itself: refused (not deferred)
TRUNK=rnr3 tp_case 0 'LAN_PORT_rnr4="tagged=20"' "ports=[] tports=[] t3="			# control: another jack on that box: deferred
LEAF=no tp_case 1 'LAN_PORT_rnr3="native=20 tagged=30"'						# ... a tagged VLAN too
LEAF=no tp_case 0 'LAN_PORT_rnr3="native=20 tagged=none"' "ports=[rnr3] tports=[] t3="		# control: the access jack everywhere
# the guard rule of a leaf trunk jack: the bare jack and every rnr3.<vid>, one counter; an access jack: exact
TPORTS=rnr3 gt "rnr3" "bhs.20 rnr3.20" "" > "$T/gt3.nft"
TPORTS= gt "rnr4" "bhs.20" "" > "$T/gt4.nft"
grep -q 'iifname "rnr3\*" ether daddr 01:80:c2:00:00:00 add @tripped { iifname } counter name "bpdu_in_rnr3" drop' "$T/gt3.nft" &&
	grep -q 'oifname "rnr3.20" ether daddr 01:80:c2:00:00:00 counter name "bpdu_out_rnr3_20" drop' "$T/gt3.nft" &&
	grep -q 'iifname "rnr4" ether daddr 01:80:c2:00:00:00 add @tripped' "$T/gt4.nft" &&
	ok "BPDU guard (leaf trunk jack rnr3): one rule for rnr3 and rnr3.*; an access jack (rnr4) matched exactly" ||
	ko "BPDU guard leaf trunk jack: [$(grep ifname "$T/gt3.nft" "$T/gt4.nft" | tr '\n' '|')]"
if [ $NFT_OK != 2 ]; then nft_check "$T/gt3.nft" && ok "BPDU guard (leaf trunk jack): nft -c accepts it" || { ko "BPDU guard (leaf trunk jack): nft -c"; cat "$T/nft.err"; }; fi
# the service on a leaf: jack rnr3 a trunk (20, 30 tagged), rnr0 stays the uplink (no LAN_PORT_rnr0)
mkdir -p "$T/svc/net/rnr3" "$T/svc/net/rnr4"
printf 'WIFI_TRUNK="bhs"\nWIFI_VLANS="brwifi200020:20 brwifi200030:30"\n' > "$T/svc/l2.conf"
printf 'LAN_PORT_rnr3="native=none tagged=20,30"\n' > "$T/lan.conf"
rm -f "$T/svc/applied" "$T/svc/tripped"; : > "$T/svc/seq"; svc0 start; r=$?
[ $r = 0 ] && [ "$(seq0)" = "nft -c -f -|nft -f -|l2 up lan brwifi200020 bhs 20 rnr3|l2 up lan brwifi200030 bhs 30 rnr3|" ] &&
	ok "leaf start (jack rnr3 trunk 20,30): the guard first, then each network bridge on bhs with the wired member rnr3 (rnr3.<vid>); rnr0 untouched (no dhcpcd, no flush)" ||
	ko "leaf trunk jack start: rc $r [$(seq0)]"
check_applied "guard|porttag rnr3 brwifi200020 20|porttag rnr3 brwifi200030 30|"
grep -q 'iifname "rnr3\*"' "$T/svc/nft.in" 2>/dev/null && ok "leaf trunk jack start: the loaded guard matches rnr3 and every rnr3.<vid>" || ko "leaf trunk jack guard: [$(grep -s rnr3 "$T/svc/nft.in" | tr '\n' '|')]"
# a second jack on VLAN 20, and rnr0 too: one bridge, every wired member named
printf 'LAN_PORT_rnr0="native=none tagged=20"\nLAN_PORT_rnr3="native=none tagged=20,30"\nLAN_PORT_rnr4="tagged=20"\n' > "$T/lan.conf"
ROLE=lan; export ROLE
: > "$T/svc/seq"; svc0 reload
seq0 | grep -q 'l2 up lan brwifi200020 bhs 20 rnr0 rnr3 rnr4|' && seq0 | grep -q 'l2 up lan brwifi200030 bhs 30 rnr3|' &&
	ok "leaf: rnr0, rnr3 and rnr4 trunks on VLAN 20: one bridge, all three wired members" || ko "leaf trunk jacks shared: [$(seq0)]"
check_applied "guard|rnr0lan|porttag rnr0 brwifi200020 20|porttag rnr3 brwifi200020 20|porttag rnr3 brwifi200030 30|porttag rnr4 brwifi200020 20|"
unset ROLE
# back to rnr3 alone: rnr0 and rnr4 dropped from VLAN 20's wired members
printf 'LAN_PORT_rnr3="native=none tagged=20,30"\n' > "$T/lan.conf"; svc0 reload > /dev/null
# VLAN 30 gone from the trunk jack: its bridge, wanted by nothing else, let go
printf 'LAN_PORT_rnr3="native=none tagged=20"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svc0 reload
seq0 | grep -q 'l2 down lan brwifi200030|' && seq0 | grep -q 'l2 up lan brwifi200020 bhs 20 rnr3|' &&
	ok "leaf: tagged 30 dropped from rnr3: lan lets brwifi200030 go (the old porttag rnr3 record read)" || ko "leaf trunk jack VLAN gone: [$(seq0)]"
printf 'LAN_PORT_rnr3="native=none tagged=20,30"\n' > "$T/lan.conf"
: > "$T/svc/seq"; svc0 reload
seq0 | grep -q 'l2 up lan brwifi200020 bhs 20 rnr3|' && ! grep -q 'porttag rnr4' "$T/svc/applied" &&
	ok "leaf: rnr4's profile gone: VLAN 20 keeps rnr3 only (l2 drops rnr4.20)" || ko "leaf trunk jack gone: [$(seq0)] [$(tr '\n' '|' < "$T/svc/applied")]"
# latched (a BPDU or the backhaul loop guard on rnr3): nothing of rnr3 bridged until a restart
echo rnr3 > "$T/svc/tripped"
: > "$T/svc/seq"; svc0 reload
grep -q '^W rnr3: latched off by a guard' "$T/svc/seq" && ! seq0 | grep -q ' rnr3|' &&
	ok "leaf: rnr3 latched: its tagged VLANs not bridged (no rnr3 wired member asked for)" || ko "leaf trunk jack latched: [$(tr '\n' '|' < "$T/svc/seq")]"
rm -f "$T/svc/tripped"; svc0 reload > /dev/null
: > "$T/svc/seq"; svc0 stop
seq0 | grep -q 'l2 down lan brwifi200020|l2 down lan brwifi200030|' && [ ! -e "$T/svc/applied" ] &&
	ok "leaf stop: lan lets go of both bridges of the trunk jack (their rnr3.<vid> with it)" || ko "leaf trunk jack stop: [$(seq0)]"
# control: the same conf on a box that is no leaf: refused, nothing touched
export LEAF=no
rm -f "$T/svc/applied"; : > "$T/svc/seq"; svc0 start; r=$?
[ $r = 1 ] && grep -q '^E LAN_PORT_rnr3: tagged=20,30 native=none refused: a bare port carries its native VLAN only (tagged=none)' "$T/svc/seq" && [ -z "$(seq0)" ] &&
	ok "control: not a leaf: a tagged bare jack refused, no command" || ko "control trunk jack not leaf: rc $r [$(tr '\n' '|' < "$T/svc/seq")]"
unset LEAF
# the leaf query itself (sbin/gt-be98-lan leaf): a station trunk=1, no LAN_PORT_rnr0 needed
leafq() { printf "$1\n" > "$T/r.nets"; printf 'WIFI_NETWORKS="%s"\n' "$T/r.nets" > "$T/r.wifi"; : > "$T/r.lan"
	LAN_CONF_FILE="$T/r.lan" GT_BE98_WIFI_CONFS="$T/r.none $T/r.wifi" sh "$SRC/sbin/gt-be98-lan" leaf; }
[ "$(leafq 'station=5gl\nssid=bh\nrepeater=multiap\ntrunk=1')" = yes ] && ok "leaf: a station trunk=1, no rnr0 profile: yes" || ko "leaf query yes"
[ "$(leafq 'station=5gl\nssid=bh\nrepeater=multiap')" = no ] && ok "leaf control: a station without trunk=1: no" || ko "leaf query no trunk"
[ "$(leafq 'network=1\nssid=x\ntrunk=1')" = no ] && ok "leaf control: trunk=1 of a network block: no" || ko "leaf query network block"

echo "gt-be98-lan-test: $pass ok, $fail failed"
[ $fail -eq 0 ]
