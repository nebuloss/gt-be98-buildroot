#!/bin/sh
# shellcheck shell=busybox
# The service is sourced: its functions and the settings below are used by it.
# shellcheck disable=SC2034,SC2329
# SPDX-License-Identifier: GPL-2.0
# Offline test of client isolation from the network list to the port flag
# (no device, no root): sh test/gt-be98-wifi-isolate-test.sh
# One flag (brport/isolated) has two writers, init.d/gt-be98-wifi
# (isolate_ports) and sbin/gt-be98-netguard (rule 3). Their real text runs on
# one fake sysfs tree: the generator renders a list, gen_networks and write_l2
# make l2.conf, the BSSes of the plan become ports as hostapd makes them
# (every AP MLD mld<k> one port), then each writer runs, in both orders: the
# flags must be the wanted ones and the second writer must change nothing.
# SVC= / NETGUARD= : another version of either script (the mutants; an old
# version must be RED).
set -u
here=$(cd "$(dirname "$0")" && pwd)
SVC=${SVC:-$here/../src/init.d/gt-be98-wifi}
G=${NETGUARD:-$here/../src/sbin/gt-be98-netguard}
T=$(mktemp -d) || exit 1
trap 'rm -rf "${T:?}"' EXIT
S="$T/net"; mkdir -p "$T/bin" "$S" "$T/run"
fail=0 n=0
check() {
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
# fakes: ip and logger log; bridge writes the flag as the kernel would
printf '#!/bin/sh\necho "ip $*" >> "%s/acts"\n' "$T" > "$T/bin/ip"
printf '#!/bin/sh\nshift 3; echo "log $*" >> "%s/acts"\n' "$T" > "$T/bin/logger"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/iw"
# the driver's module file (the generator looks for its 2.4 GHz member support)
printf '#!/bin/sh\necho "%s/ko"\n' "$T" > "$T/bin/modinfo"; echo GT-BE98-mlo.txt > "$T/ko"
cat > "$T/bin/bridge" <<Y
#!/bin/sh
[ "\$1 \$2 \$3 \$5" = "link set dev isolated" ] && [ -e "$S/\$4/brport/isolated" ] || exit 1
case "\$6" in on) echo 1 ;; off) echo 0 ;; *) exit 1 ;; esac > "$S/\$4/brport/isolated"
Y
chmod +x "$T/bin/"*
PATH="$T/bin:$PATH"
export GT_BE98_RUN="$T/run" GT_BE98_SYSNET="$S" GT_BE98_WIFI_GEN="$here/../src/sbin/gt-be98-wifi-gen" \
	GT_BE98_NETWORKS="$T/objs" GT_BE98_WIFI_L2="$T/run/gt-be98-wifi/l2.conf" GT_BE98_LAN_CONF="$T/none" \
	MLO_MEMBERS_FILE="$T/none"
# the MLO build: 2.4 GHz, 5 GHz-high and 6 GHz on one wiphy
radios() {
	local p
	rm -rf "${S:?}"
	for p in 0:a4:phy0 1:a8:phy9 2:ac:phy9 3:a0:phy9; do
		mkdir -p "$S/bcawl${p%%:*}/phy80211"
		echo "${p##*:}" > "$S/bcawl${p%%:*}/phy80211/name"
		p=${p%:*}; echo "00:00:5e:00:53:${p#*:}" > "$S/bcawl${p%%:*}/address"
	done
}
ebegin() { :; }; eend() { return "${1:-0}"; }; einfo() { :; }
ewarn() { echo "  ! $*" >> "$T/out"; }; eerror() { echo "  E $*" >> "$T/out"; }
sed "s|/sys/class/net|$S|g" "$SVC" > "$T/svc"	# isolate_ports names it literally
# shellcheck disable=SC1091
. "$T/svc"
WIFI_NETWORKS="$T/nets" WIFI_SLOTS="$T/slots" WIFI_MAX_BSS=4 HOSTAPD_CONFS='' REGDB_OK=0
WIFI_BRIDGES='' WIFI_VLANS='' WIFI_ISOLATE='' WIFI_TRUNK=rnr0
port() {	# port BRIDGE PORT: enslaved, the flags as the kernel creates a port
	mkdir -p "$S/$2/brport" "$S/$1/brif"
	echo 0 > "$S/$2/brport/hairpin_mode"; echo 0 > "$S/$2/brport/isolated"
	echo 0 > "$S/$2/brport/multicast_to_unicast"
	ln -sfn "../../$2/brport" "$S/$1/brif/$2"
}
unport() { rm -rf "${S:?}/$1/brif/${2:?}" "${S:?}/${2:?}"; }	# unport BRIDGE PORT: the netdev deleted
ports() {	# the plan's BSSes and each bridge's trunk VLAN as ports, fresh flags
	local b i v
	radios
	awk '$1 == "bss" && $8 != "-" { print $8, $3 }' "$STATE/gen/plan" | sort -u > "$T/pp"
	while read -r b i; do port "$b" "$i"; done < "$T/pp"
	for v in $WB_VLANS; do port "${v%%:*}" "rnr0.${v#*:}"; done
	for v in ${EXTRA:-}; do port "${v%%:*}" "${v#*:}"; done	# <bridge>:<port>
}
flags() {	# "<port>=<isolated>" of every bridge port, sorted
	local f
	for f in "$S"/*/brif/*; do
		[ -e "$f/isolated" ] && echo "${f##*/}=$(cat "$f/isolated")"
	done | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'
}
init_w() { isolate_ports "$WB"; }	# writer 1, as apply_hostapd calls it
guard_w() { : > "$T/acts"; sh "$G" --sweep; }	# writer 2
render() {	# the list in $T/nets -> plan, l2.conf; WB = the effective bridges
	: > "$T/out"
	WIFI_BRIDGES='' WIFI_VLANS='' WIFI_ISOLATE='' WIFI_ISOLATE_BSS=''
	gen_networks 2>> "$T/out" || { echo "FAIL render:"; cat "$T/out"; fail=1; return 1; }
	write_l2
	WB=$WIFI_BRIDGES WB_VLANS=$WIFI_VLANS
}
l2() { sed -n "s/^$1=//p" "$STATE/l2.conf"; }
# both <name> <flags wanted>: the ports of the last render, each writer first
# in turn; the flags after both, and nothing changed by the second one
both() {
	local a
	ports; init_w; a=$(flags); guard_w
	check "$1: init script" "$2" "$a"
	check "$1: then the guard: same flags, nothing written, nothing detached" "$2 0" "$(flags) $(grep -cE '^ip |isolated=' "$T/acts")"
	ports; guard_w; a=$(flags); init_w
	check "$1: guard first" "$2" "$a"
	check "$1: then the init script: same flags" "$2" "$(flags)"
	check "$1: multicast_to_unicast of mld<k> not touched" "" "$(grep -l 1 "$S"/mld*/brport/multicast_to_unicast 2>/dev/null)"
}
hdr() { printf 'country=FR\nradio=6g\nchannel=37\nwidth=160\nradio=5gh\nchannel=100\nwidth=80\n'; }
net() {	# net ID VLAN BANDS ISOLATE MLD
	printf 'network=%s\nssid=n%s\nsecurity=sae\npassphrase=password%s\nvlan=%s\nbands=%s\nisolate=%s\nmld_ap=%s\n' "$1" "$1" "$1" "$2" "$3" "$4" "$5"
}
ALL="2g 5gl 5gh 6g"
radios	# the generator reads the radios' addresses

# 1. an isolated MLO network alone on its bridge: every Wi-Fi port, the AP
# MLD's too, never the trunk VLAN
{ hdr; net 1 10 "$ALL" 1 1; } > "$T/nets"; render
check "isolated MLO network: the bridge whole" '"brwifi1"|""' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
both "isolated MLO network" "bcawl0=1 bcawl1=1 bcawl2=1 bcawl3=1 mld0=1 rnr0.10=0"

# 2. control: the same network not isolated
{ hdr; net 1 10 "$ALL" 0 1; } > "$T/nets"; render
both "MLO network, not isolated" "bcawl0=0 bcawl1=0 bcawl2=0 bcawl3=0 mld0=0 rnr0.10=0"

# 3. a bridge shared by an isolated MLO network and an open one: the isolated
# one's plain BSSes and its AP MLD (listed once, not once per link)
{ hdr; net 1 10 "$ALL" 1 1; net 5 10 "2g 5gl" 0 0; } > "$T/nets"; render
check "shared bridge, MLO network isolated: its netdevs listed, mld0 once" '""|"bcawl3 bcawl0 bcawl1 mld0 bcawl2"' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
# the MLO network's password opens the hidden placeholders, so they are isolated like it (D-MLO-ISO-3)
check "shared bridge, MLO network isolated: ap_isolate in both placeholders, not in the open SSID" "1 1 0" \
	"$(for p in bcawl1:gt-be98-mlo-5gh bcawl2:gt-be98-mlo-6g bcawl0-1:n5; do f=$(grep -lxF "ssid=${p#*:}" "$STATE"/gen/*.conf | head -1); awk -v s="ssid=${p#*:}" '/^(interface|bss)=/ {c = 0; p = 0} $0 == s {p = 1} $0 == "ap_isolate=1" {c = 1} p && c {f = 1} END {print f + 0}' "$f"; done | tr '\n' ' ' | sed 's/ $//')"
both "shared bridge, MLO network isolated" "bcawl0-1=0 bcawl0=1 bcawl1=1 bcawl2=1 bcawl3-1=0 bcawl3=1 mld0=1 rnr0.10=0"

# 4. the reverse: the MLO network open, the other SSID isolated
{ hdr; net 1 10 "$ALL" 0 1; net 5 10 "2g 5gl" 1 0; } > "$T/nets"; render
check "shared bridge, the other SSID isolated: mld0 not listed" '""|"bcawl3-1 bcawl0-1"' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
both "shared bridge, the other SSID isolated" "bcawl0-1=1 bcawl0=0 bcawl1=0 bcawl2=0 bcawl3-1=1 bcawl3=0 mld0=0 rnr0.10=0"

# 5. two MLO networks on one bridge, the second isolated (mld1, not mld0)
{ hdr; net 1 10 "5gh 6g" 0 1; net 2 10 "5gh 6g" 1 1; } > "$T/nets"; render
check "two MLO networks, one bridge, the second isolated: mld1 listed" '""|"mld1"' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
both "two MLO networks, one bridge, the second isolated" "bcawl1=0 bcawl2=0 mld0=0 mld1=1 rnr0.10=0"
# ... and each on its own bridge
{ hdr; net 1 10 "5gh 6g" 0 1; net 2 20 "5gh 6g" 1 1; } > "$T/nets"; render
both "two MLO networks, two bridges, the second isolated" "bcawl1=0 bcawl2=0 mld0=0 mld1=1 rnr0.10=0 rnr0.20=0"

# ... a third link on 2.4 GHz (mld_2g=1 on a 3-member load: a 7th field on the
# plan's mld line): still one port
echo 3 > "$STATE/mlo.members"
{ hdr; printf 'radio=2g\nbe=1\n'; net 1 10 "$ALL" 1 1; echo mld_2g=1; net 5 10 "2g 5gl" 0 0; } > "$T/nets"; render
check "shared bridge, a 3-link MLO network isolated: the plan's line, mld0 once" 'bcawl2 bcawl1 1 bcawl3|"mld0 bcawl0 bcawl1 bcawl2"' \
	"$(awk '$1 == "mld" { print $4, $5, $6, $7 }' "$STATE/gen/plan")|$(l2 WIFI_ISOLATE_BSS)"
both "shared bridge, a 3-link MLO network isolated" "bcawl0-1=0 bcawl0=1 bcawl1=1 bcawl2=1 bcawl3=0 mld0=1 rnr0.10=0"
rm -f "$STATE/mlo.members" "$T/slots"

# ... mld0 changes hands between two lists of one process: the open MLO network
# goes, the isolated one becomes mld0
{ hdr; net 1 10 "5gh 6g" 0 1; net 2 10 "5gh 6g" 1 1; } > "$T/nets"; render
{ hdr; net 2 10 "5gh 6g" 1 1; net 5 10 "2g" 0 0; } > "$T/nets"; render
check "mld0 is another network's now: listed for its new owner" '""|"bcawl1 mld0 bcawl2"' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
rm -f "$T/slots"

# 6. a list without MLO: whole and shared bridges as before
{ hdr; net 1 10 "2g 5gl" 1 0; net 5 20 "2g" 1 0; net 6 20 "5gl" 0 0; } > "$T/nets"; render
check "no MLO network: the lists as before" '"brwifi1"|"bcawl3-1"' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
both "no MLO network" "bcawl0-1=0 bcawl0=1 bcawl3-1=1 bcawl3=1 rnr0.10=0 rnr0.20=0"

# 7. a port that comes later (hostapd restarted, the module reloaded): the
# guard alone, said in its log; then the list reloaded with isolate=0
{ hdr; net 1 10 "$ALL" 1 1; } > "$T/nets"; render
ports; unport brwifi1 mld0; init_w
port brwifi1 mld0; guard_w
check "mld0 added later: the guard isolates it, one log line" "1 log isolated=1 on mld0 (bridge brwifi1)" \
	"$(cat "$S/mld0/brport/isolated") $(grep 'isolated=' "$T/acts")"
for p in mld0.sta1 bcawl0.sta1 bh0.10 mldx xmld0; do port brwifi1 $p; done; init_w
check "4-address client ports (mld0.sta1, bcawl0.sta1) isolated, other names not (init script)" "1 1 0 0 0" \
	"$(for p in mld0.sta1 bcawl0.sta1 bh0.10 mldx xmld0; do cat "$S/$p/brport/isolated"; done | tr '\n' ' ' | sed 's/ $//')"
unport brwifi1 bh0.10	# (rule 7 detaches it: gt-be98-netguard-test.sh)
guard_w
check "... the guard agrees: nothing written" "0" "$(grep -c 'isolated=' "$T/acts")"
{ hdr; net 1 10 "$ALL" 0 1; } > "$T/nets"; render
init_w; a=$(flags); guard_w
check "list reloaded with isolate=0, the ports kept: every flag off, the guard writes nothing" "0 0" "$(echo "$a" | grep -c '=1') $(grep -c 'isolated=' "$T/acts")"

# 7a. the list rendered again in the same apply (a station's frequency
# changed): the isolated netdevs of a shared bridge stay listed, with and
# without an AP MLD
for m in 1 0; do
	{ hdr; net 1 10 "$ALL" 1 $m; net 5 10 "2g 5gl" 0 0; } > "$T/nets"; render
	a=$WIFI_ISOLATE_BSS; ports; init_w; b=$(flags)
	gen_networks again 2>> "$T/out"; init_w
	check "rendered again (mld_ap=$m): the list and every flag as before, some isolated" "$a|$b|yes" \
		"$WIFI_ISOLATE_BSS|$(flags)|$(case "$b" in *=1*) echo yes ;; *) echo no ;; esac)"
	guard_w
	check "... the guard has nothing to put back" "0" "$(grep -c 'isolated=' "$T/acts")"
done
# ... and the clock moves between the two runs, into the isolated network's
# window, out of it, or becomes trusted: the second run keeps the first one's
# reading, or the network comes up with its isolation unknown (D-ISO-SCHED-1)
printf '#!/bin/sh\n[ "$1" = now ] && [ -s "%s/now" ] && cat "%s/now"\n' "$T" "$T" > "$T/bin/fake-sched"; chmod +x "$T/bin/fake-sched"
WIFI_SCHED="$T/bin/fake-sched"
for c in "6 09:00|1 09:00|off|0" "1 09:00|6 09:00|on|2" "|6 09:00|on|2" "6 09:00||off|0"; do
	{ hdr; net 1 10 "2g 5gl" 1 0; echo 'schedule=weekdays@08:00-18:00'; net 5 10 "2g 5gl" 0 0; } > "$T/nets"; rm -f "$T/slots"
	echo "${c%%|*}" | grep . > "$T/now"; render
	a="$WIFI_ISOLATE_BSS|$(cat "$STATE/gen/sched")"; b=${c#*|}; echo "${b%%|*}" | grep . > "$T/now"
	gen_networks again 2>> "$T/out"; ports; init_w
	b=${c#*|*|}; for p in $(awk '$1 == "bss" && $8 != "-" && $5 == 1 { print $3 }' "$STATE/gen/plan"); do echo "$p $(cat "$S/$p/brport/isolated")"; done > "$T/iso"
	check "rendered again, clock '${c%%|*}' then '$(cat "$T/now")': the first reading; the isolated network's ports, all isolated" \
		"$a|net 1 ${b%|*}|${b#*|} isolated, 0 open" "$WIFI_ISOLATE_BSS|$(cat "$STATE/gen/sched")|$(cat "$STATE/gen/sched")|$(grep -c ' 1$' "$T/iso") isolated, $(grep -c ' 0$' "$T/iso") open"
done
WIFI_SCHED=/bin/false; rm -f "$T/slots"
WIFI_ISOLATE_BSS=stale; WIFI_NETWORKS='' gen_networks; WIFI_NETWORKS="$T/nets"
check "control: a first run without a network list empties it" "" "$WIFI_ISOLATE_BSS"

# 7b. 4-address clients (wds=1), whose ports hostapd names <netdev>.sta<n>:
# each follows its BSS or AP MLD, on a shared bridge too; no other name does
{ hdr; net 1 10 "$ALL" 1 1; echo wds=1; net 5 10 "2g 5gl" 0 0; echo wds=1; } > "$T/nets"; render
check "shared bridge with 4-address clients: only the netdevs listed" '""|"bcawl3 bcawl0 bcawl1 mld0 bcawl2"' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
EXTRA="brwifi1:bcawl0.sta1 brwifi1:mld0.sta2 brwifi1:bcawl0-1.sta1 brwifi1:bcawl3-1.sta12 brwifi1:bcawl0.station brwifi1:mld0.10"
both "shared bridge, 4-address clients of the isolated network and of the open one" \
	"bcawl0-1.sta1=0 bcawl0-1=0 bcawl0.sta1=1 bcawl0.station=0 bcawl0=1 bcawl1=1 bcawl2=1 bcawl3-1.sta12=0 bcawl3-1=0 bcawl3=1 mld0.10=0 mld0.sta2=1 mld0=1 rnr0.10=0"
{ hdr; net 5 10 "2g 5gl" 1 0; echo wds=1; net 6 10 "2g 5gl" 0 0; echo wds=1; } > "$T/nets"; rm -f "$T/slots"; render
EXTRA="brwifi5:bcawl0.sta1 brwifi5:bcawl0-1.sta1"
both "the same without an AP MLD" "bcawl0-1.sta1=0 bcawl0-1=0 bcawl0.sta1=1 bcawl0=1 bcawl3-1=0 bcawl3=1 rnr0.10=0"
{ hdr; net 1 10 "$ALL" 0 1; echo wds=1; } > "$T/nets"; rm -f "$T/slots"; render
EXTRA="brwifi1:bcawl0.sta1 brwifi1:mld0.sta2"
both "not isolated: its 4-address clients stay open" "bcawl0.sta1=0 bcawl0=0 bcawl1=0 bcawl2=0 bcawl3=0 mld0.sta2=0 mld0=0 rnr0.10=0"
{ hdr; net 1 10 "$ALL" 1 1; echo wds=1; } > "$T/nets"; render
both "isolated whole: its 4-address clients too, as before" "bcawl0.sta1=1 bcawl0=1 bcawl1=1 bcawl2=1 bcawl3=1 mld0.sta2=1 mld0=1 rnr0.10=0"
EXTRA=

# 7c. extra passwords (extra_password=): the port <netdev>.v<vlan> sits in the bridge of ITS VLAN and goes by its
# SSID's isolate=1, whoever else is on that bridge; the bridge is there before hostapd, with its trunk VLAN
export GT_BE98_VSTA=1; printf 'network=2 name=kids vlan=20\n' > "$T/objs"
pnet() { net "$1" "$2" "$3" "$4" 0 | sed 's/^security=sae$/security=psk2/'; echo 'extra_password=20|kid|kidpassword'; }
EXTRA="brwifi100002:bcawl3.v20"
{ hdr; pnet 1 10 2g 0; } > "$T/nets"; rm -f "$T/slots"; render
check "extra password: the bridge and the VLAN of its network, no SSID on it" "brwifi1 brwifi100002|brwifi1:10 brwifi100002:20" "$(echo $WIFI_BRIDGES)|$(echo $WIFI_VLANS)"
both "extra password, not isolated" "bcawl3.v20=0 bcawl3=0 rnr0.10=0 rnr0.20=0"
{ hdr; pnet 1 10 2g 1; } > "$T/nets"; rm -f "$T/slots"; render
both "extra password of an isolated SSID" "bcawl3.v20=1 bcawl3=1 rnr0.10=0 rnr0.20=0"
{ hdr; pnet 1 10 2g 1; net 5 20 2g 0 0; } > "$T/nets"; rm -f "$T/slots"; render
check "... into a bridge with an open SSID: its BSS is listed" '"brwifi1"|"bcawl3"' "$(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)"
both "... into a bridge with an open SSID" "bcawl3-1=0 bcawl3.v20=1 bcawl3=1 rnr0.10=0 rnr0.20=0"
{ hdr; pnet 1 10 2g 0; net 5 20 2g 1 0; } > "$T/nets"; rm -f "$T/slots"; render
both "extra password of an open SSID into an isolated SSID's bridge" "bcawl3-1=1 bcawl3.v20=0 bcawl3=0 rnr0.10=0 rnr0.20=0"
{ hdr; pnet 1 10 2g 1; net 5 20 2g 1 0; net 6 20 2g 0 0; } > "$T/nets"; rm -f "$T/slots"; render
both "three SSIDs, two isolated, one of them by its extra password" "bcawl3-1=1 bcawl3-2=0 bcawl3.v20=1 bcawl3=1 rnr0.10=0 rnr0.20=0"
EXTRA=; unset GT_BE98_VSTA; rm -f "$T/objs" "$T/slots"

# 8. teardown: stop deletes mld0 and l2.conf; a bridge the wired jacks keep
# (gt-be98-l2) has its trunk VLAN left: the guard has nothing to do
{ hdr; net 1 10 "$ALL" 1 1; } > "$T/nets"; render
ports; init_w; bridge link set dev rnr0.10 isolated off
for p in mld0 bcawl0 bcawl1 bcawl2 bcawl3; do unport brwifi1 $p; done
rm -f "$STATE/l2.conf"; mkdir -p "$T/run/gt-be98-l2"
printf 'trunk rnr0\nuplink rnr0\nvid 10\nmade_bridge 1\nmade_vlan 1\nuser lan\n' > "$T/run/gt-be98-l2/brwifi1"
guard_w
check "teardown: the trunk VLAN stays, not isolated; the guard does nothing" "rnr0.10=0 0" "$(flags) $(grep -c . "$T/acts")"

# 9. the calls in apply_hostapd (the real one; what needs a kernel, hostapd or
# another tool is a stub): l2.conf names the isolated ports before the first
# radio starts, so the guard never judges a port by an old list, and
# isolate_ports runs after the last one. A radio's start is a fake: its BSSes
# become ports, as hostapd makes them. The guard does not run here, or it
# would hide a missing call
rm -rf "${T:?}/run/gt-be98-l2"
apply() (	# apply <what sta_prepare returns: 2 = a station's frequency changed>
	STA_RC=$1
	: > "$T/started"; radios; rm -f "$STATE/l2.conf"; rm -rf "$STATE/applied"
	WIFI_BRIDGES='' WIFI_VLANS='' WIFI_ISOLATE='' WIFI_ISOLATE_BSS='' WIFI_STA=true WIFI_L2=true
	for f in ap_override stop_legacy write_leds mon_prune vlan_prune net_yield hap_daemon_stop hap_daemon_start unit_remove \
		rate_apply vif_prune br_prune net_prune sta_mon_apply mon_apply txp_apply members_up ids_prune mesh_apply; do
		eval "$f() { :; }"
	done
	hap_running() { return 1; }
	sta_prepare() { return "$STA_RC"; }
	net_up() { port "$1" "$2.$3"; }
	mld_create() { mld_want | while read -r i _; do mkdir -p "$S/$i"; done; }
	unit_apply() {
		local b i
		echo "$1 $(l2 WIFI_ISOLATE)|$(l2 WIFI_ISOLATE_BSS)" >> "$T/started"
		awk -v d="$1" '$1 == "bss" && $2 == d { print $8, $3 }' "$STATE/gen/plan" > "$T/pp"
		while read -r b i; do [ -e "$S/$b/brif/$i" ] || port "$b" "$i"; done < "$T/pp"
		mkdir -p "$STATE/applied"; cp "$STATE/want/$1" "$STATE/applied/$1"
	}
	apply_hostapd
)
applied() {	# applied <name> <sta_prepare's rc> <l2.conf's two lists> <flags wanted>
	apply "$2" >> "$T/out" 2>&1; a=$?
	check "apply_hostapd, $1: rc 0, l2.conf complete at the start of each of the 4 radios" "0 4 $3" \
		"$a $(wc -l < "$T/started" | tr -d ' ') $(cut -d' ' -f2- "$T/started" | sort -u)"
	check "apply_hostapd, $1: the flags it leaves" "$4" "$(flags)"
}
{ hdr; net 1 10 "$ALL" 1 1; } > "$T/nets"
applied "isolated MLO network" 0 '"brwifi1"|""' "bcawl0=1 bcawl1=1 bcawl2=1 bcawl3=1 mld0=1 rnr0.10=0"
{ hdr; net 1 10 "$ALL" 1 1; net 5 10 "2g 5gl" 0 0; } > "$T/nets"
SH_F="bcawl0-1=0 bcawl0=1 bcawl1=1 bcawl2=1 bcawl3-1=0 bcawl3=1 mld0=1 rnr0.10=0"
applied "shared bridge" 0 '""|"bcawl3 bcawl0 bcawl1 mld0 bcawl2"' "$SH_F"
applied "shared bridge, rendered again for a station" 2 '""|"bcawl3 bcawl0 bcawl1 mld0 bcawl2"' "$SH_F"

if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED ($n checks)"; fi
exit $fail
