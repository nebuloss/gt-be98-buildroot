#!/bin/sh
# shellcheck shell=busybox
# The service is sourced: its functions and the settings below are used by it.
# shellcheck disable=SC2034,SC2329
# SPDX-License-Identifier: GPL-2.0
# Offline test of the hostapd part of init.d/gt-be98-wifi (no device, no
# root): sh test/gt-be98-wifi-service-test.sh
# hostapd is a fake that keeps, like hostapd 2.12, a list of radio ifaces
# each with its BSSes, and answers the global control commands the service
# uses with hostapd's semantics (src/ap/hostapd.c):
#   ADD bss_config=<phy>:<file>  phy not served: a new iface with every
#        interface=/bss= of the file; phy served: the file must hold ONE BSS,
#        appended to that iface (hostapd_interface_init_bss)
#   REMOVE <ifname>  the first BSS of an iface: the whole iface; another BSS:
#        that BSS only (hostapd_remove_iface / hostapd_remove_bss)
#   INTERFACES, PING
# The bridge/VLAN functions are stubbed (they need a kernel); the checks are
# on the commands the service sends.
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="$here/../src/sbin/gt-be98-macalloc"
T=$(mktemp -d)
trap 'for f in $(find "$T" -name "*.pid"); do kill "$(cat "$f")" 2>/dev/null; done; kill $(fakes pids) 2>/dev/null; rm -rf "$T"' EXIT
# the fake daemons/hostapd still running, from /proc (never from a pid
# file): "fakes" = their names sorted, "fakes pids" = their pids. Only
# processes started by this test match ($T/bin/fakeproc in the command line)
fakes() {
	local c a p
	for c in /proc/[0-9]*/cmdline; do
		a=$(tr '\0' ' ' < "$c" 2>/dev/null) || continue
		case "$a" in *" $T/bin/fakeproc "*) ;; *) continue ;; esac
		p=${c#/proc/}; p=${p%/cmdline}
		if [ "${1:-}" = pids ]; then echo "$p"; continue; fi
		a=${a#*" $T/bin/fakeproc "}; a=${a%% *}; echo "${a##*/}"
	done | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'
}
# [MLO-3LINK-2G4] the driver's member file: never the real /lib/firmware
export MLO_MEMBERS_FILE="$T/fw/brcm/bca/GT-BE98-mlo.txt"
export GT_BE98_RUN="$T/run" GT_BE98_SYSNET="$T/net" GT_BE98_HAP_LOG="$T/hostapd.log" \
	GT_BE98_WIFI_GEN="$here/../src/sbin/gt-be98-wifi-gen" FAKE="$T" \
	GT_BE98_WIFI_STA="$T/bin/gt-be98-wifi-sta" GT_BE98_NETWORKS="$T/objs"
mkdir -p "$T/bin" "$T/run"
for p in 0:a4 1:a8 2:ac 3:a0; do	# bcawl<i>: phy<i>, address
	mkdir -p "$T/net/bcawl${p%%:*}/phy80211"
	echo "phy${p%%:*}" > "$T/net/bcawl${p%%:*}/phy80211/name"
	echo "00:00:5e:00:53:${p#*:}" > "$T/net/bcawl${p%%:*}/address"
done
cat > "$T/bin/hostapd_cli" <<'X'
#!/bin/sh
# hostapd_cli -p DIR -i NAME raw CMD [ARG] (global) | -i NAME status (a BSS)
# | -B -r -P PID -p DIR -i NAME -a ACTION (the mesh hook: logged, a fake
# daemon's pid written)
case " $* " in *" -a "*)
	echo "action $*" >> "$FAKE/meshlog"
	pf=; while [ $# -gt 0 ]; do [ "$1" = -P ] && pf=$2; shift; done
	[ ! -e "$FAKE/noattach" ] || { echo $$ > "$FAKE/noattach"; exec sleep 12; }	# -r and no hostapd: tried again for ever
	sh "$FAKE/bin/fakeproc" hostapd_cli-mesh > /dev/null 2>&1 < /dev/null & echo $! > "$pf"
	exit 0 ;;
esac
ifn= raw=
while [ $# -gt 0 ]; do case $1 in -i) ifn=$2; shift 2 ;; -p) shift 2 ;; raw) raw=1; shift; break ;; *) break ;; esac; done
S=$FAKE/hapd
p=$(cat "$FAKE/run/hostapd-wifi.pid" 2>/dev/null)
[ -n "$p" ] && kill -0 "$p" 2>/dev/null || { echo "Failed to connect to hostapd"; exit 255; }
touch "$S"
# a BSS's status: its state, $FAKE/state-<ifname> (a radio that fails late:
# DISABLED), else ENABLED while hostapd runs it
if [ "${1:-}" = status ]; then
	tr ' ' '\n' < "$S" | grep -qx "$ifn" || exit 1
	echo "state=$(cat "$FAKE/state-$ifn" 2>/dev/null || echo ENABLED)"
	echo "freq=$(cat "$FAKE/freq-$ifn" 2>/dev/null || echo 2412)"; exit 0
fi
# [clients] a BSS's deny list (raw DENY_ACL ADD_MAC|DEL_MAC|SHOW):
# $FAKE/denyl-<ifname>, logged "<ifname> DENY_ACL ..." (not SHOW)
if [ -n "$raw" ] && { [ "${1:-}" = DENY_ACL ] || [ "${1:-}" = ACCEPT_ACL ]; }; then
	tr ' ' '\n' < "$S" | grep -qx "${ifn%_link*}" || { echo FAIL; exit 0; }
	dl=$FAKE/denyl-$ifn; [ "$1" = DENY_ACL ] || dl=$FAKE/allowl-$ifn; touch "$dl"	# the accept list beside it
	[ "$2" != SHOW ] && [ -f "$FAKE/denyfail" ] && { echo FAIL; exit 0; }
	case "$2" in
	SHOW) echo "$ifn" >> "$FAKE/denyshow"; sed 's/$/ VLAN_ID=0/' "$dl" ;;
	ADD_MAC) echo "$ifn $*" >> "$FAKE/cmds"; grep -qx "$3" "$dl" || echo "$3" >> "$dl"; echo OK ;;
	DEL_MAC) echo "$ifn $*" >> "$FAKE/cmds"; grep -vx "$3" "$dl" > "$dl.n"; mv "$dl.n" "$dl"; echo OK ;;
	*) echo FAIL ;;
	esac
	exit 0
fi
# [DPP] a BSS's DPP commands (raw on its own socket): logged "<ifname> CMD" to
# $FAKE/dppcmds and answered as hostapd 2.12 does (ids, a key, a URI, OK)
if [ -n "$raw" ] && [ -n "$ifn" ]; then case "$1" in DPP_*|"SET dpp"*)
	echo "$ifn $*" >> "$FAKE/dppcmds"
	case "$1" in
	DPP_CONFIGURATOR_SIGN*) case "$1" in *" ssid="*) echo OK ;; *) echo FAIL ;; esac ;;	# hostapd refuses it without the SSID
	DPP_BOOTSTRAP_SET*) [ -f "$FAKE/dppfail" ] && echo FAIL || echo OK ;;
	DPP_CONFIGURATOR_ADD*) echo 1 ;;
	DPP_CONFIGURATOR_GET_KEY*) echo 30770201010420aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899 ;;
	DPP_BOOTSTRAP_GEN*|DPP_PKEX_ADD*) echo 1 ;;
	DPP_BOOTSTRAP_GET_URI*) echo "DPP:C:81/1;M:00005e0053a0;V:2;K:MDkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDIgAD;;" ;;
	*) echo OK ;;
	esac; exit 0 ;;
esac; fi
# [wifisched] a BSS's own commands (park): list_sta answers $FAKE/sta-<ifname>;
# the others are logged "<ifname> CMD ..." and answer OK (STOP_AP: FAIL when
# $FAKE/stopped-<ifname> says it is not beaconing, as cfg80211 answers)
if [ -z "$raw" ] && [ -n "$ifn" ]; then
	tr ' ' '\n' < "$S" | grep -qx "$ifn" || { echo FAIL; exit 0; }
	case "$1" in
	list_sta) cat "$FAKE/sta-$ifn" 2>/dev/null; exit 0 ;;
	STOP_AP) echo "$ifn $*" >> "$FAKE/cmds"; [ -f "$FAKE/stopped-$ifn" ] && { echo FAIL; exit 0; }; touch "$FAKE/stopped-$ifn"; echo OK; exit 0 ;;
	UPDATE_BEACON) echo "$ifn $*" >> "$FAKE/cmds"; rm -f "$FAKE/stopped-$ifn"; echo OK; exit 0 ;;
	*) echo "$ifn $*" >> "$FAKE/cmds"; echo OK; exit 0 ;;
	esac
fi
case "$1" in PING|INTERFACES) ;; *) echo "$*" >> "$FAKE/cmds"; echo "hapd $*" >> "$FAKE/seq" ;; esac
if [ -f "$FAKE/fail" ] && echo "$*" | grep -q -f "$FAKE/fail"; then echo FAIL; exit 0; fi
inuse() { tr ' ' '\n' < "$S" | grep -qx "$1"; }
case "$1" in
PING) echo PONG ;;
INTERFACES) awk '{ for (i = 2; i <= NF; i++) print $i }' "$S" ;;
ADD)	a=${2#bss_config=}; phy=${a%%:*}; f=${a#*:}
	[ -f "$f" ] || { echo FAIL; exit 0; }
	# hostapd refuses a config with an unknown item (the service's lab fault hook)
	grep -qx 'gt_be98_fault_injected=1' "$f" && { echo FAIL; exit 0; }
	names=$(sed -n 's/^\(interface\|bss\)=//p' "$f")
	for n in $names; do case $n in mld*) continue ;; esac; inuse "$n" && { echo FAIL; exit 0; }; done
	if grep -q "^$phy " "$S"; then
		[ "$(echo $names | wc -w)" = 1 ] || { echo FAIL; exit 0; }
		sed -i "s/^$phy .*/& $names/" "$S"
	else
		echo "$phy" $names >> "$S"
	fi
	echo OK ;;
REMOVE)	if grep -q "^[^ ]* $2\( \|\$\)" "$S"; then sed -i "/^[^ ]* $2\( \|\$\)/d" "$S"; echo OK
	elif inuse "$2"; then sed -i "s/ $2\( \|\$\)/\1/" "$S"; echo OK
	else echo FAIL; fi ;;
*) echo FAIL ;;
esac
X
cat > "$T/bin/ssd" <<'X'
#!/bin/sh
case " $* " in
*" --start "*)	pf=; x=; while [ $# -gt 0 ]; do [ "$1" = --pidfile ] && pf=$2; [ "$1" = --exec ] && x=$2; [ "$1" = -- ] && { shift; break; }; shift; done
	# a process whose command line is the real one's (<sh> fakeproc <exec>
	# <args>): what the service finds by command line, and the arms' check
	sh "$FAKE/bin/fakeproc" "$x" "$@" > /dev/null 2>&1 < /dev/null & echo $! > "$pf"
	case "$pf" in *hostapd*) rm -f "$FAKE/hapd"; echo "start $*" >> "$FAKE/daemon" ;; *) echo "start $pf" >> "$FAKE/stalog" ;; esac ;;
*" --stop "*)	pf=; while [ $# -gt 0 ]; do [ "$1" = --pidfile ] && pf=$2; shift; done
	kill "$(cat "$pf")" 2>/dev/null
	case "$pf" in *hostapd*) rm -f "$FAKE/hapd"; echo stop >> "$FAKE/daemon" ;; *) echo "stop $pf" >> "$FAKE/stalog" ;; esac ;;
esac
exit 0
X
# a daemon or hostapd: runs until killed (its command line carries the real one's)
printf '#!/bin/sh\nwhile :; do sleep 1; done\n' > "$T/bin/fakeproc"
# iw: "phy <phy> info" prints $FAKE/iw-<phy> when present (the interface
# combination), nothing otherwise; a monitor add/del creates/removes its
# netdev (logged to $FAKE/iwlog with every set freq); the rest succeeds
cat > "$T/bin/iw" <<'X'
#!/bin/sh
[ "$1" = phy ] && [ "$3" = info ] && [ -f "$FAKE/iw-$2" ] && cat "$FAKE/iw-$2"
case "$*" in
"phy "*" interface add "*" type monitor") mkdir -p "$FAKE/net/$5"; echo "$*" >> "$FAKE/iwlog" ;;
"dev "*" del") rm -rf "${FAKE:?}/net/$2"; echo "$*" >> "$FAKE/iwlog" ;;
"dev "*" interface add "*" type __ap") mkdir -p "$FAKE/net/$5"; echo "$*" >> "$FAKE/iwlog"; echo "iw add $5" >> "$FAKE/seq" ;;
"phy "*" interface add "*" type __ap addr "*" radios "*) mkdir -p "$FAKE/net/$5"; echo "$*" >> "$FAKE/iwlog"; echo "iw add $5" >> "$FAKE/seq" ;;
"phy "*" interface add "*" type monitor radios "*) mkdir -p "$FAKE/net/$5"; echo "$*" >> "$FAKE/iwlog" ;;
"dev "*" set freq "*) echo "$*" >> "$FAKE/iwlog" ;;
"dev "*" set txpower "*) echo "$*" >> "$FAKE/iwlog" ;;
"phy "*" set txq limit "*) echo "$*" >> "$FAKE/fqlog"; [ ! -e "$FAKE/notxq-$2" ] || exit 95 ;;
esac
exit 0
X
# ip: logs "link set dev X up|down" (the monitor path); succeeds
cat > "$T/bin/ip" <<'X'
#!/bin/sh
echo "$*" >> "$FAKE/iplog"
exit 0
X
# gt-be98-wifi-sta: logs its calls to $FAKE/stalog; freq DEV answers
# $FAKE/freq-DEV (absent: not associated); "up" of a station makes it
# associate at $FAKE/assoc-DEV when that file exists
cat > "$T/bin/gt-be98-wifi-sta" <<'X'
#!/bin/sh
case "$1" in
freq) [ -f "$FAKE/freq-$2" ] && cat "$FAKE/freq-$2" && exit 0; exit 1 ;;
joins) [ -f "$FAKE/joins-$2" ] && exit 0; exit 1 ;;
up) [ -f "$FAKE/assoc-$2" ] && cp "$FAKE/assoc-$2" "$FAKE/freq-$2"; echo "$*" >> "$FAKE/stalog"; echo "sta up $2${5:+ $5}" >> "$FAKE/seq" ;;
down) rm -f "$FAKE/freq-$2"; echo "$*" >> "$FAKE/stalog"; echo "sta down $2" >> "$FAKE/seq" ;;
route|unroute) echo "$1 $(cat "$FAKE/run/gt-be98-wifi/routed" 2>/dev/null | tr '\n' ',')" >> "$FAKE/stalog" ;;
*) echo "$*" >> "$FAKE/stalog" ;;
esac
exit 0
X
# tc: logged ($FAKE/tclog, "show" excepted); the qdiscs of each netdev kept in
# $FAKE/tc-<dev> as "qdisc show" prints them; a command matching a line of
# $FAKE/tcfail fails
cat > "$T/bin/tc" <<'X'
#!/bin/sh
case "$*" in "qdisc show dev "*) cat "$FAKE/tc-$4" 2>/dev/null; exit 0 ;; esac
echo "$*" >> "$FAKE/tclog"
[ -f "$FAKE/tcfail" ] && echo "$*" | grep -q -f "$FAKE/tcfail" && exit 1
case "$*" in
"qdisc replace dev "*" root handle 1: htb"*) echo "qdisc htb 1: root refcnt 2 r2q 10 default 0xffff" >> "$FAKE/tc-$4" ;;
"qdisc add dev "*" ingress") echo "qdisc ingress ffff: parent ffff:fff1 ----------------" >> "$FAKE/tc-$4" ;;
"qdisc del dev "*" root") grep -q htb "$FAKE/tc-$4" 2>/dev/null || exit 2; sed -i '/htb/d' "$FAKE/tc-$4" ;;
"qdisc del dev "*" ingress") grep -q ingress "$FAKE/tc-$4" 2>/dev/null || exit 2; sed -i '/ingress/d' "$FAKE/tc-$4" ;;
esac
exit 0
X
# nft: the rules it was given, kept
printf '#!/bin/sh\ncat > "$FAKE/nftin"; [ ! -f "$FAKE/nftfail" ]\n' > "$T/bin/nft"
chmod +x "$T/bin/"*
PATH="$T/bin:$PATH"

cp "$T/bin/ssd" "$T/bin/start-stop-daemon"
# busybox sh runs its own start-stop-daemon applet before PATH: a function
# wins over it (dash refuses such a name, and uses PATH)
if (eval 'a-b() { :; }') 2>/dev/null; then
	eval 'start-stop-daemon() { "$T/bin/ssd" "$@"; }'
fi
# OpenRC helpers, then the service itself
ebegin() { :; }; eend() { return "${1:-0}"; }
einfo() { echo "  * $*" >> "$T/out"; }; ewarn() { echo "  ! $*" >> "$T/out"; }
eerror() { echo "  E $*" >> "$T/out"; }
# shellcheck disable=SC1091
# (SVC=<an init script>: the same test of another version, e.g. img40's for
# the positive control of section 23)
. "${SVC:-$here/../src/init.d/gt-be98-wifi}"
# busybox sh runs its ip applet before PATH: the fake as a function
ip() { "$T/bin/ip" "$@"; }
br_create() { echo "$1" >> "$T/brlog"; return 0; }; vlan_attach() { return 0; }
vlan_prune() { :; }; br_prune() { :; }; isolate_ports() { :; }
# the VLAN networks' bridges (gt-be98-l2, tested by gt-be98-l2-test.sh): the
# calls are logged ($T/l2log), the bridge as br_create logged it
net_up() { echo "$1" >> "$T/brlog"; echo "up $*" >> "$T/l2log"; return 0; }
net_prune() { echo "prune $*" >> "$T/l2log"; }
LAN_FOLLOW=
GW_FOLLOW=
TC="$T/bin/tc"
ap_override() { :; }	# no web UI file: the settings below

WIFI_NETWORKS="$T/nets" WIFI_SLOTS="$T/slots" WIFI_MAX_BSS=4 HOSTAPD_CONFS=''
WIFI_BRIDGES='' WIFI_VLANS='' WIFI_ISOLATE='' WIFI_TRUNK=rnr0 HOSTAPD_ARGS=''
HOSTAPD_GLOBAL="$T/run/hostapd-global" HOSTAPD_CTRL="$T/run/hostapd" IFACE_WAIT=1 REGDB_OK=0
G="$T/run/gt-be98-wifi/gen"
fail=0 n=0
check() {
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
apply() {	# run apply_hostapd; $cmds = the commands it sent
	: > "$T/cmds"; : > "$T/out"
	# a subshell: what apply_hostapd adds to WIFI_* does not leak
	( apply_hostapd ) >> "$T/out" 2>&1
	rc=$?
	cmds=$(cat "$T/cmds")
}
hapd() { cat "$T/hapd" 2>/dev/null; }
net() { printf 'network=%s\nssid=%s\nsecurity=%s\npassphrase=%s\nbands=%s\nvlan=%s\n' "$@"; }
three() {
	printf 'network=30\nssid=guest\nsecurity=open-owe\nbands=2g 5gl 5gh 6g\nvlan=30\nisolate=1\n'
	net 10 home psk2sae "correct horse battery" "2g 5gl 5gh" 10
	net 20 iot psk2 "${IOTPASS:-iotpass123}" 2g 20
}

# 1. first start: one process, the four radios added whole
three > "$T/nets"
apply
check "start: rc" 0 $rc
check "start: one process, global socket only" "start -B -P $T/run/hostapd-wifi.pid -t -f $T/hostapd.log -g $T/run/hostapd-global" "$(cat "$T/daemon")"
check "start: each radio added whole" "ADD bss_config=phy3:$G/hostapd-bcawl3.conf
ADD bss_config=phy0:$G/hostapd-bcawl0.conf
ADD bss_config=phy1:$G/hostapd-bcawl1.conf
ADD bss_config=phy2:$G/hostapd-bcawl2.conf" "$cmds"
check "start: hostapd runs" "phy3 bcawl3 bcawl3-1 bcawl3-2
phy0 bcawl0 bcawl0-1
phy1 bcawl1 bcawl1-1
phy2 bcawl2" "$(hapd)"
check "start: netguard file" 'WIFI_TRUNK="rnr0" WIFI_VLANS="brwifi30:30 brwifi10:10 brwifi20:20" WIFI_ISOLATE="brwifi30" WIFI_ISOLATE_BSS="" WIFI_MCAST_TO_UNICAST="1"' \
	"$(grep -v '^#' "$T/run/gt-be98-wifi/l2.conf" | tr '\n' ' ' | sed 's/ $//')"

# 2. nothing changed: nothing sent
apply
check "unchanged: no command" "" "$cmds"

# 3. a further BSS changes (iot passphrase): that BSS only
IOTPASS=iot-new-pass three > "$T/nets"
apply
check "iot re-keyed: only bcawl3-2 re-added" "REMOVE bcawl3-2
ADD bss_config=phy3:$G/bss-bcawl3-2.conf" "$cmds"
check "iot re-keyed: others untouched" "phy3 bcawl3 bcawl3-1 bcawl3-2
phy0 bcawl0 bcawl0-1
phy1 bcawl1 bcawl1-1
phy2 bcawl2" "$(hapd)"

# 4. a network added on 5gl: one ADD
{ IOTPASS=iot-new-pass three; net 40 cam sae camera-pass 5gl 40; } > "$T/nets"
# [HAPKEY-RADIO-COUNT] the radio's live extra BSS and a 4-addr backhaul
# AP_VLAN share its wiphy: still keyed by the wiphy, not by the netdev name
for v in bcawl0-1 bcawl0.sta0; do mkdir -p "$T/net/$v/phy80211"; echo phy0 > "$T/net/$v/phy80211/name"; done
apply
rm -rf "$T/net/bcawl0-1" "$T/net/bcawl0.sta0"
check "cam added: one BSS" "ADD bss_config=phy0:$G/bss-bcawl0-2.conf" "$cmds"

# 5. a network removed (home, on three radios): three REMOVEs, nothing else
{ IOTPASS=iot-new-pass three | awk '/^network=10$/ { s = 1; next } /^network=/ { s = 0 } !s'
  net 40 cam sae camera-pass 5gl 40; } > "$T/nets"
apply
check "home removed: its three BSSes only" "REMOVE bcawl3-1
REMOVE bcawl0-1
REMOVE bcawl1-1" "$cmds"
check "home removed: iot and cam keep their netdevs" "phy3 bcawl3 bcawl3-2
phy0 bcawl0 bcawl0-2
phy1 bcawl1
phy2 bcawl2" "$(hapd)"

# 6. the anchor (guest) changes: every radio it is on restarts
sed -i 's/^ssid=guest$/ssid=guest2/' "$T/nets"
apply
check "anchor changed: radio restarts" "REMOVE bcawl3
ADD bss_config=phy3:$G/hostapd-bcawl3.conf
REMOVE bcawl0
ADD bss_config=phy0:$G/hostapd-bcawl0.conf
REMOVE bcawl1
ADD bss_config=phy1:$G/hostapd-bcawl1.conf
REMOVE bcawl2
ADD bss_config=phy2:$G/hostapd-bcawl2.conf" "$cmds"

# 7. a radio-wide line (5gl channel): that radio only
{ printf 'radio=5gl\nchannel=44\n'; cat "$T/nets"; } > "$T/nets.new"; mv "$T/nets.new" "$T/nets"
apply
check "5gl channel: 5gl restarts alone" "REMOVE bcawl0
ADD bss_config=phy0:$G/hostapd-bcawl0.conf" "$cmds"

# 8. hostapd lost a BSS: added again
sed -i 's/ bcawl3-2//' "$T/hapd"
apply
check "lost BSS: added again" "ADD bss_config=phy3:$G/bss-bcawl3-2.conf" "$cmds"

# 9. a per-BSS ADD fails: the radio is restarted
{ cat "$T/nets"; net 50 cam2 sae camera-pass2 2g 50; } > "$T/nets.new"; mv "$T/nets.new" "$T/nets"
echo 'bss-bcawl3-1' > "$T/fail"
apply
rm -f "$T/fail"
check "failed BSS add: radio restart" "ADD bss_config=phy3:$G/bss-bcawl3-1.conf
REMOVE bcawl3
ADD bss_config=phy3:$G/hostapd-bcawl3.conf" "$cmds"
check "failed BSS add: radio complete" "phy3 bcawl3 bcawl3-1 bcawl3-2" "$(hapd | grep '^phy3')"

# 10. a refused list (a list-wide error): nothing sent, everything left as it was
cp "$T/nets" "$T/nets.ok"; before=$(hapd)
printf 'radio=2g\nchannel=999\n' >> "$T/nets"
apply
check "refused list: rc 1, no command, hostapd as before" "1 - same" "$rc -$cmds $( [ "$(hapd)" = "$before" ] && echo same || echo changed)"
cp "$T/nets.ok" "$T/nets"
# 10b. one bad network (WPA2 on 6 GHz) is skipped, not the list: rc 0,
# nothing sent (the other networks did not change), the skip reported
# (run 1105-0223/0227: one network that cannot run must not take the
# radios down)
net 60 bad psk2 password6 6g 60 >> "$T/nets"
apply
check "bad network: rc 0, no command, hostapd as before" "0 - same" "$rc -$cmds $( [ "$(hapd)" = "$before" ] && echo same || echo changed)"
check "bad network: skipped, reported" "skipped 60|yes" \
	"$(grep '^skipped ' "$G/plan")|$(grep -q '! Wi-Fi network(s) 60 skipped' "$T/out" && echo yes || echo no)"
cp "$T/nets.ok" "$T/nets"
apply
check "bad network removed: no skipped line" "0 0" "$rc $(grep -c '^skipped ' "$G/plan")"

# 11. HOSTAPD_ARGS changed: the process restarts, every radio is added again
: > "$T/daemon"
HOSTAPD_ARGS=-d
apply
check "HOSTAPD_ARGS: process restarted" "stop
start -B -P $T/run/hostapd-wifi.pid -t -f $T/hostapd.log -g $T/run/hostapd-global -d" "$(cat "$T/daemon")"
check "HOSTAPD_ARGS: 4 radios added" 4 "$(echo "$cmds" | grep -c '^ADD bss_config=phy[0-3]:.*/hostapd-bcawl')"
HOSTAPD_ARGS=
apply

# 12. a ready-made config on another radio, beside the networks
awk '/^network=/ { n = $0 } !(n == "network=30" && /^bands=/) { print; next } { print "bands=2g 5gl 5gh" }' "$T/nets" > "$T/nets.new"
mv "$T/nets.new" "$T/nets"	# guest leaves 6g: bcawl2 is free
cat > "$T/legacy.conf" <<'EOF'
interface=bcawl2
driver=nl80211
hw_mode=a
op_class=131
channel=37
ssid=x
EOF
HOSTAPD_CONFS="$T/legacy.conf"
apply
check "ready-made config: bcawl2 from it" "REMOVE bcawl2
ADD bss_config=phy2:$T/legacy.conf" "$cmds"
echo "ieee80211ax=1" >> "$T/legacy.conf"
apply
check "ready-made config changed: its radio restarts" "REMOVE bcawl2
ADD bss_config=phy2:$T/legacy.conf" "$cmds"
sed -i 's/^bands=2g 5gl 5gh$/bands=2g 5gl 5gh 6g/' "$T/nets"
apply
check "radio in both sources: refused (rc 1)" "1" "$rc"
check "radio in both sources: said so" "yes" "$(grep -q 'already configured' "$T/out" && echo yes || echo no)"
HOSTAPD_CONFS=

# 13. nothing configured: the process stops
: > "$T/nets"
apply
check "no network: hostapd stopped" "stop" "$(tail -n1 "$T/daemon")"
check "no network: no state left" "" "$(ls "$T/run/gt-be98-wifi/applied" 2>/dev/null)"
check "no network: no error" "0 " "$rc $(grep -E ' E |cannot' "$T/out")"

# 14. the BSS cap per radio: WIFI_MAX_BSS, else what the driver advertises
combo() {	# combo PHY N: iw phy PHY info, as iw 6.17 prints a combination
	printf '\tvalid interface combinations:\n\t\t * #{ AP } <= %s,\n\t\t   total <= %s, #channels <= 1\n' "$2" "$2" > "$T/iw-$1"
}
cap() { : > "$T/out"; wifi_max_bss; echo "$MAX_BSS $(cat "$T/run/gt-be98-wifi/max-bss") $(grep -c ' ! ' "$T/out")"; }
check "cap: no iw combination, unset: 4" "4 4 0" "$(WIFI_MAX_BSS=; cap)"
for p in 0 1 2 3; do combo phy$p 8; done
check "cap: driver advertises 8, unset: 8" "8 8 0" "$(WIFI_MAX_BSS=; cap)"
combo phy1 4
check "cap: the smallest radio wins" "4 4 0" "$(WIFI_MAX_BSS=; cap)"
combo phy1 8
check "cap: WIFI_MAX_BSS=3 kept" "3 3 0" "$(WIFI_MAX_BSS=3; cap)"
check "cap: WIFI_MAX_BSS=12 above the driver's: 8, warned" "8 8 1" "$(WIFI_MAX_BSS=12; cap)"
check "cap: WIFI_MAX_BSS=x: the driver's, warned" "8 8 1" "$(WIFI_MAX_BSS=x; cap)"
for p in 0 1 2 3; do combo phy$p 16; done
check "cap: never above 8 (the BSSID rule)" "8 8 0" "$(WIFI_MAX_BSS=; cap)"
rm -f "$T"/iw-phy*
# the generator gets it: 5 networks on 2.4 GHz pass at 8, are refused at 4
for p in 0 1 2 3; do combo phy$p 8; done
for i in 1 2 3 4 5; do net $((60 + i)) "m$i" sae "password$i" 2g $((60 + i)); done > "$T/nets"
WIFI_MAX_BSS=; apply
check "5 networks on one radio, driver cap 8: rc 0, 5 BSSes" "0 5" "$rc $(awk '$1 == "bss" && $2 == "bcawl3"' "$G/plan" | wc -l | tr -d ' ')"
# [MAC-ALLOC] the Runner ports' addresses reach the generator (-E): a port
# holding b2:..:a1 (the 2.4 GHz radio's first stock secondary, prefix b2)
# moves that radio's block to the next stock LA prefix (ba)
printf '#!/bin/sh\n[ "$1" = --claims ] && echo "rnr4 b2:00:5e:00:53:a1"\n' > "$T/bin/macaddr-stub"; chmod +x "$T/bin/macaddr-stub"
# (RT-BE86U only: the GT-BE98's image has no "board" line, its BSSIDs stay
# RC17.3's, no -E, no claims file)
printf 'release-mode no\n' > "$T/release"; export GT_BE98_RELEASE_FILE="$T/release"
MACADDR_TOOL=$T/bin/macaddr-stub; WIFI_MAX_BSS=; apply; MACADDR_TOOL=$T/bin/absent
check "MAC-ALLOC: GT-BE98 image: no -E, claims ignored, the block stays at b2" "0 absent 1 b2:00:5e:00:53:a1" \
	"$rc $([ -e "$T/run/gt-be98-wifi/addr-claims" ] && echo present || echo absent) $(awk '$1 == "bss" && $7 == "b2:00:5e:00:53:a1"' "$G/plan" | wc -l | tr -d ' ') $(awk '$1 == "bss" && $2 == "bcawl3" && $6 == 1 { print $7 }' "$G/plan")"
printf 'release-mode no\nboard RT-BE86U\n' > "$T/release"
MACADDR_TOOL=$T/bin/macaddr-stub; WIFI_MAX_BSS=; apply; MACADDR_TOOL=$T/bin/absent
check "MAC-ALLOC: the ports' addresses passed (-E): rc 0, claims kept, b2:..:a1 unused, the block moved to ba" "0 rnr4 b2:00:5e:00:53:a1 0 ba:00:5e:00:53:a1" \
	"$rc $(cat "$T/run/gt-be98-wifi/addr-claims") $(awk '$1 == "bss" && $7 == "b2:00:5e:00:53:a1"' "$G/plan" | wc -l | tr -d ' ') $(awk '$1 == "bss" && $2 == "bcawl3" && $6 == 1 { print $7 }' "$G/plan")"
rm -f "$T/release"; unset GT_BE98_RELEASE_FILE
rm -f "$T"/iw-phy*
apply
check "5 networks on one radio, no cap advertised (4): refused" "1" "$rc"
: > "$T/nets"; apply; WIFI_MAX_BSS=4

# 15. schedules: the list is rendered at the time gt-be98-wifi-sched gives;
# a network leaving/entering its window is one BSS removed/added
WIFI_SCHED="$T/bin/fake-sched"
printf '#!/bin/sh\n[ "$1" = now ] && [ -f "$FAKE/now" ] && cat "$FAKE/now" && exit 0\nexit 1\n' > "$WIFI_SCHED"
chmod +x "$WIFI_SCHED"
{ net 1 always sae password1 2g 1; net 2 office sae password2 2g 2; printf 'schedule=weekdays@08:00-18:00\n'; } > "$T/nets"
rm -f "$T/slots"
echo '1 09:00' > "$T/now"; apply
check "schedule, Mon 09:00: both BSSes" "0 phy3 bcawl3 bcawl3-1 net 2 on" "$rc $(hapd) $(cat "$G/sched")"
echo '6 09:00' > "$T/now"; apply
check "schedule, Sat 09:00: office's BSS removed alone" "0 REMOVE bcawl3-1 phy3 bcawl3 net 2 off" "$rc $cmds $(hapd) $(cat "$G/sched")"
check "schedule, Sat: office's slot kept" "2g 1 2 1" "$(grep '^2g 1 ' "$T/slots")"
echo '1 08:00' > "$T/now"; apply
check "schedule, Mon 08:00: office's BSS added back alone" "0 ADD bss_config=phy3:$G/bss-bcawl3-1.conf" "$rc $cmds"
rm -f "$T/now"; echo '6 09:00' > "$T/now.x"; apply
check "schedule, clock not synchronised: every network runs, warned" "0 - net 2 on yes" \
	"$rc -$cmds $(cat "$G/sched") $(grep -q 'schedules are not applied' "$T/out" && echo yes || echo no)"
: > "$T/nets"; apply

# a network that ends by itself (until=), no schedule= in the list: the seconds reach the generator
{ net 1 always sae password1 2g 1; net 2 guest sae password2 2g 2; echo until=1767312000; } > "$T/nets"
echo '4 12:00 1767311999' > "$T/now"; apply; check "until: before the end: both BSSes" "0 net 2 on bcawl3 bcawl3-1" "$rc $(cat "$G/sched") $(awk '$1 == "bss" { print $3 }' "$G/plan" | tr '\n' ' ' | sed 's/ $//')"
echo '4 12:01 1767312000' > "$T/now"; apply; check "until: the end: its BSS removed alone" "0 REMOVE bcawl3-1 net 2 off" "$rc $cmds $(cat "$G/sched")"
rm -f "$T/now"; : > "$T/out"; apply; check "until: clock not synchronised: off, and said" "0 - net 2 off yes" "$rc -$cmds $(cat "$G/sched") $(grep -q 'ends by itself (until=) is off' "$T/out" && echo yes || echo no)"
# 15b. [wifisched] the radio's FIRST BSS scheduled off while another runs:
# PARKED (its stations deauthenticated, STOP_AP), never removed (a REMOVE of
# a first BSS is the whole radio); on again: UPDATE_BEACON + REKEY_GTK
pk() { apply; : > "$T/cmds"; ( park_apply ) >> "$T/out" 2>&1; pcmds=$(cat "$T/cmds" | tr '\n' '|'); }
{ net 2 office sae password2 2g 2; printf 'schedule=weekdays@08:00-18:00\n'; net 1 always sae password1 2g 1; } > "$T/nets"
rm -f "$T/slots" "$T/run/gt-be98-wifi/parked" "$T"/stopped-*
echo '1 09:00' > "$T/now"; pk
check "park, Mon 09:00: office is the anchor, both run, nothing parked" "0 phy3 bcawl3 bcawl3-1|" "$rc $(hapd)|$pcmds"
echo 'aa:bb:cc:00:00:01' > "$T/sta-bcawl3"
echo '6 09:00' > "$T/now"; pk
check "park, Sat 09:00: no radio change (no REMOVE/ADD), the plan parks bcawl3" "0 - phy3 bcawl3 bcawl3-1 park 2g bcawl3 bcawl3 2" \
	"$rc -$cmds $(hapd) $(grep '^park ' "$G/plan")"
check "park, Sat 09:00: its client deauthenticated, then STOP_AP" "bcawl3 deauthenticate aa:bb:cc:00:00:01 reason=3|bcawl3 STOP_AP|" "$pcmds"
check "park, Sat: parked state + office's slot 0 kept" "bcawl3 |2g 0 2" "$(cat "$T/run/gt-be98-wifi/parked")|$(grep '^2g 0 ' "$T/slots" | cut -d' ' -f1-3)"
rm -f "$T/sta-bcawl3"; pk
check "park, a second apply: parked again (idempotent: STOP_AP answers FAIL, harmless)" "0 -|bcawl3 STOP_AP|" "$rc -$cmds|$pcmds"
echo '1 08:00' > "$T/now"; pk
check "park, Mon 08:00: started again alone (UPDATE_BEACON + REKEY_GTK), no radio change" "0 -|bcawl3 UPDATE_BEACON|bcawl3 REKEY_GTK|" "$rc -$cmds|$pcmds"
check "park, Mon: nothing parked" "" "$(tr -d ' ' < "$T/run/gt-be98-wifi/parked")"
# the only network of the radio scheduled off: no park (nothing else runs), the radio goes
{ net 2 office sae password2 2g 2; printf 'schedule=weekdays@08:00-18:00\n'; } > "$T/nets"
echo '6 09:00' > "$T/now"; pk
check "park, the radio's only network off: not parked, nothing of it runs" "0 [] 0" "$rc [$(hapd)] $(grep -c '^park ' "$G/plan")"
# no trusted time: schedule_default=off keeps it off (parked: another network runs)
{ net 2 office sae password2 2g 2; printf 'schedule=weekdays@08:00-18:00\nschedule_default=off\n'; net 1 always sae password1 2g 1; } > "$T/nets"
rm -f "$T/now"; pk
check "schedule_default=off, clock not synchronised: off (parked), warned" "net 2 off|park 2g bcawl3 bcawl3 2|yes" \
	"$(cat "$G/sched")|$(grep '^park ' "$G/plan")|$(grep -q 'schedule_default' "$T/out" && echo yes || echo no)"
: > "$T/nets"; apply; rm -f "$T/run/gt-be98-wifi/parked"; WIFI_SCHED=/nonexistent

# 15c. [clients] blocked clients (block=): every BSS's deny file, its path
# under gen; a changed list changes no BSS (no REMOVE/ADD) and is pushed
# live (DENY_ACL), the steer daemon's own entries left alone
dn() { : > "$T/cmds"; ( deny_apply ) >> "$T/out" 2>&1; dcmds=$(cat "$T/cmds" | tr '\n' '|'); }
B1=02:00:5e:00:53:01 B2=02:00:5e:00:53:02 SH9=02:00:5e:00:53:99
{ net 1 a sae password1 "2g 5gl" 1; printf 'block=%s\n' $B1; net 2 b sae password2 2g 2; } > "$T/nets"
rm -f "$T/slots" "$T"/denyl-*; apply
check "block: started; deny_mac_file names gen (not gen.new); the file" "0 $G/deny-bcawl3 $B1 $G/deny-bcawl3-1" \
	"$rc $(sed -n 's/^deny_mac_file=//p' "$G/hostapd-bcawl3.conf" | head -n1) $(cat "$G/deny-bcawl3") $(sed -n 's/^deny_mac_file=//p' "$G/bss-bcawl3-1.conf")"
dn
check "block: pushed live on network 1's BSSes only" "bcawl0 DENY_ACL ADD_MAC $B1|bcawl3 DENY_ACL ADD_MAC $B1|" \
	"$(echo "$dcmds" | tr '|' '\n' | LC_ALL=C sort | grep . | tr '\n' '|')"
dn
check "block: again: nothing to push" "" "$dcmds"
echo $SH9 >> "$T/denyl-bcawl3"	# a band hold of the steer daemon
{ net 1 a sae password1 "2g 5gl" 1; printf 'block=%s\n' $B2; net 2 b sae password2 2g 2; } > "$T/nets"
apply
check "block: another list: no BSS removed or added" "0 -" "$rc -$cmds"
dn
check "block: the new one added, the old one removed, the steer hold kept" "bcawl3 DENY_ACL ADD_MAC $B2|bcawl3 DENY_ACL DEL_MAC $B1|$(LC_ALL=C; printf '%s\n' $SH9 $B2 | sort | tr '\n' ' ')" \
	"$(echo "$dcmds" | tr '|' '\n' | grep '^bcawl3' | tr '\n' '|')$(LC_ALL=C sort "$T/denyl-bcawl3" | tr '\n' ' ')"
{ net 1 a sae password1 "2g 5gl" 1; net 2 b sae password2 2g 2; } > "$T/nets"; apply; dn
check "block: none left: removed live, the steer hold still kept" "0 - $SH9" "$rc -$(echo "$cmds" | grep -c 'ADD\|REMOVE' | sed 's/^0$//') $(cat "$T/denyl-bcawl3")"
check "block: the record of what was pushed follows (empty)" "0" "$(wc -c < "$T/run/gt-be98-wifi/deny/bcawl3" | tr -d ' ')"
# the usual case, nobody blocked: hostapd is not even asked
rm -f "$T/denyshow"; dn; check "block: nobody blocked: no command, no question" " no" "$dcmds $([ -e "$T/denyshow" ] && echo yes || echo no)"
# hostapd refuses the change: said, and tried again at the next apply
{ net 1 a sae password1 "2g 5gl" 1; printf 'block=%s\n' $B1; } > "$T/nets"; apply; touch "$T/denyfail"; : > "$T/out"; dn; rm -f "$T/denyfail"
check "block: refused by hostapd: said, the record not moved" "1 0" "$(grep -c 'BSS bcawl3: hostapd refused 1 change' "$T/out") $(wc -c < "$T/run/gt-be98-wifi/deny/bcawl3" | tr -d ' ')"
dn; check "block: ... and pushed at the next apply" 1 "$(echo "$dcmds" | tr '|' '\n' | grep -c "^bcawl3 DENY_ACL ADD_MAC $B1$")"
# a radio put back on its last good config: hostapd has that config's (older) list
: > "$T/denyl-bcawl3"; dn
check "block: a BSS that came back with an older list gets the block again" "bcawl3 DENY_ACL ADD_MAC $B1|" "$dcmds"
: > "$T/nets"; apply; dn; rm -f "$T"/denyl-*
check "block: no plan BSS: the records go" "" "$(ls "$T/run/gt-be98-wifi/deny" 2>/dev/null)"
# 15c2. [clients] "only these devices" (allow=): the accept list the same way; hostapd's is exactly the list
an() { : > "$T/cmds"; ( allow_apply ) >> "$T/out" 2>&1; acmds=$(cat "$T/cmds" | tr '\n' '|'); }
rm -f "$T/slots" "$T"/allowl-* "$T/denyshow"
{ net 1 a sae password1 "2g 5gl" 1; printf 'allow=%s\n' $B1; net 2 b sae password2 2g 2; } > "$T/nets"; apply
check "allow: started; accept_mac_file names gen (not gen.new), the mode beside it; network 2 has neither" "0 $G/allow-bcawl3 $B1 1 0" \
	"$rc $(sed -n 's/^accept_mac_file=//p' "$G/hostapd-bcawl3.conf" | head -n1) $(cat "$G/allow-bcawl3") $(grep -c '^macaddr_acl=1$' "$G/hostapd-bcawl3.conf") $(grep -c '^macaddr_acl\|^accept_mac' "$G/bss-bcawl3-1.conf")"
an; check "allow: pushed on network 1's BSSes only" "bcawl0 ACCEPT_ACL ADD_MAC $B1|bcawl3 ACCEPT_ACL ADD_MAC $B1|" "$(echo "$acmds" | tr '|' '\n' | LC_ALL=C sort | grep . | tr '\n' '|')"
an; check "allow: again: nothing to push" "" "$acmds"
{ net 1 a sae password1 "2g 5gl" 1; printf 'allow=%s\n' $B2; net 2 b sae password2 2g 2; } > "$T/nets"; apply; c0=$cmds
echo $SH9 >> "$T/allowl-bcawl3"; an
check "allow: another list: no BSS removed or added; the new one first, then whoever is not on it goes" \
	"- bcawl3 ACCEPT_ACL ADD_MAC $B2|bcawl3 ACCEPT_ACL DEL_MAC $B1|bcawl3 ACCEPT_ACL DEL_MAC $SH9|$B2" "-$c0 $(echo "$acmds" | tr '|' '\n' | grep '^bcawl3' | tr '\n' '|')$(cat "$T/allowl-bcawl3")"
: > "$T/allowl-bcawl3"; touch "$T/denyfail"; : > "$T/out"; an; rm -f "$T/denyfail"
check "allow: refused by hostapd: said" 1 "$(grep -c 'BSS bcawl3: hostapd refused 1 change(s) of the allowed-device list' "$T/out")"
an; check "allow: ... and pushed at the next apply" "bcawl3 ACCEPT_ACL ADD_MAC $B2|" "$acmds"
{ net 1 a sae password1 "2g 5gl" 1; net 2 b sae password2 2g 2; } > "$T/nets"; apply; rm -f "$T/denyshow"; an
check "allow: the last one gone: the BSS is made again without the mode; no list, no command, no question" "yes 0  no" \
	"$(echo "$cmds" | grep -q 'ADD bss_config=' && echo yes || echo no) $(grep -c '^macaddr_acl' "$G/hostapd-bcawl3.conf") $acmds $([ -e "$T/denyshow" ] && echo yes || echo no)"
check "allow: every apply pushes it, beside the blocked ones" "2 2" "$(grep -c '^	deny_apply$' "$here/../src/init.d/gt-be98-wifi") $(grep -A1 '^	deny_apply$' "$here/../src/init.d/gt-be98-wifi" | grep -c '^	allow_apply$')"
: > "$T/nets"; apply; rm -f "$T"/allowl-*

# 15c3. extra passwords (extra_password=): the files named under gen, a changed one restarts its BSS alone, a
# bridge that is not there is refused before hostapd makes its own, the last good settings have their own copy
export GT_BE98_VSTA=1; printf 'network=2 name=kids vlan=20\n' > "$T/objs"
pn() { net 2 b sae password2 2g 2; net 1 a psk2 password1 2g 1; echo "extra_password=20|kid|$1"; }
pn kidpassword > "$T/nets"; rm -f "$T/slots"; apply; I=$(awk '$1 == "bss" && $5 == 1 { print $3 }' "$G/plan")
check "extra password: started, the files under gen" "0 $G/psk-$I $G/vlan-$I 20 $I.v20 brwifi100002" \
	"$rc $(sed -n 's/^wpa_psk_file=//p' "$G/bss-$I.conf") $(sed -n 's/^vlan_file=//p' "$G/bss-$I.conf") $(cat "$G/vlan-$I")"
check "extra password: in the radio's config the same" 2 "$(grep -cE "^(wpa_psk|vlan)_file=$G/(psk|vlan)-$I\$" "$G/hostapd-bcawl3.conf")"
check "extra password: nothing from its interface is taken by this router itself" "2 1 1" \
	"$(grep -c "iifname { \"$I.v20\" } counter drop" "$T/nftin") $(grep -c 'hook input' "$T/nftin") $(grep -c 'hook forward' "$T/nftin")"
apply; check "extra password: again: nothing restarted" "0 -" "$rc -$cmds"
: > "$T/nftfail"; apply; check "extra password: rules that do not load are an error of the service" "1 1" "$rc $(grep -c 'E the rules for the interfaces of extra passwords' "$T/out")"; rm -f "$T/nftfail"; apply
pn otherpassword > "$T/nets"; apply
check "extra password: another one: that BSS alone, with it" "0 REMOVE $I|ADD bss_config=phy3:$G/bss-$I.conf| 1" "$rc $(echo "$cmds" | tr '\n' '|') $(grep -c otherpassword "$G/psk-$I")"
: > "$T/out"; ( conf_check "$G/bss-$I.conf" "brwifi1 brwifi2 brwifi100002" ) >> "$T/out" 2>&1; a=$?; ( conf_check "$G/bss-$I.conf" "brwifi1 brwifi2" ) >> "$T/out" 2>&1
check "extra password: conf_check: its bridge has to be one of the service's" "0 1 1" "$a $? $(grep -c 'vlan_file= names brwifi100002, not in WIFI_BRIDGES' "$T/out")"
a="$T/run/gt-be98-wifi"; rm -rf "$a/cand/bcawl3"; ( cand_save bcawl3 ) >> "$T/out" 2>&1
check "extra password: the kept settings have their own copy, for root alone, and point at it" "1 -rw------- 1 $a/good/bcawl3/psk-$I" \
	"$(grep -c otherpassword "$a/cand/bcawl3/psk-$I") $(ls -l "$a/cand/bcawl3/psk-$I" | cut -c1-10) $(grep -c "brwifi100002" "$a/cand/bcawl3/vlan-$I") $(sed -n 's/^wpa_psk_file=//p' "$a/cand/bcawl3/bss-$I.conf")"
# no bridge for its network: that password alone goes; the BSS, the radio and the other SSID stay, and it comes back
net_up() { echo "$1" >> "$T/brlog"; echo "up $*" >> "$T/l2log"; [ "$1" != "${NOBR:-}" ]; }
NOBR=brwifi100002; pn otherpassword > "$T/nets"; apply
check "extra password, no bridge: said, an error of the service, its BSS alone again" "1 1 REMOVE $I|ADD bss_config=phy3:$G/bss-$I.conf|" \
	"$rc $(grep -c "BSS $I: its extra passwords for VLAN 20 are left out" "$T/out") $(echo "$cmds" | tr '\n' '|')"
check "extra password, no bridge: neither file has it, both SSIDs run, the file is for root alone" "0 0 2 -rw-------" \
	"$(grep -c otherpassword "$G/psk-$I") $(grep -c brwifi "$G/vlan-$I") $(hapd | tr ' ' '\n' | grep -c '^bcawl3') $(ls -l "$G/psk-$I" | cut -c1-10)"
apply; check "extra password, no bridge: the next apply restarts nothing" "1 -" "$rc -$cmds"
NOBR=; apply
check "extra password: the bridge is there again: the BSS with its password" "0 REMOVE $I|ADD bss_config=phy3:$G/bss-$I.conf| 1" "$rc $(echo "$cmds" | tr '\n' '|') $(grep -c otherpassword "$G/psk-$I")"
net_up() { echo "$1" >> "$T/brlog"; echo "up $*" >> "$T/l2log"; return 0; }
# on the FIRST access point of a radio
{ net 1 a psk2 password1 2g 1; echo "extra_password=20|kid|kidpassword"; } > "$T/nets"; rm -f "$T/slots"; apply
{ net 1 a psk2 password1 2g 1; echo "extra_password=20|kid|otherpassword"; } > "$T/nets"; apply
check "extra password on a radio's first BSS: another one starts the radio again, with it" "0 REMOVE bcawl3|ADD bss_config=phy3:$G/hostapd-bcawl3.conf| 1" "$rc $(echo "$cmds" | tr '\n' '|') $(grep -c otherpassword "$G/psk-bcawl3")"
sed -i 's/vlan=20/vlan=20 x=/; s/^network=2 /network=7 /' "$T/objs"; apply
check "extra password: the same VLAN, another bridge: started again" "0 REMOVE bcawl3|ADD bss_config=phy3:$G/hostapd-bcawl3.conf| 20 bcawl3.v20 brwifi100007" "$rc $(echo "$cmds" | tr '\n' '|') $(cat "$G/vlan-bcawl3")"
check "extra password: in no message" 0 "$(grep -cE 'kidpassword|otherpassword' "$T/out")"
unset GT_BE98_VSTA; rm -f "$T/objs"; : > "$T/nets"; apply
# 15d. [DPP] Wi-Fi Easy Connect: hostapd the configurator (dpp_apply after
# every apply): one configurator for the process from a kept key, every BSS
# of the network its configuration object, the anchor the QR bootstrap
# (URI in $STATE/dpp/<id>.uri) and the PKEX code; keys made once, kept 0600
DPP_DIR="$T/dppkeys"
export GT_BE98_GEN_DPP_AKM=1	# dpp_akm=1 is for the tests only (gt-be98-wifi-gen)
dp() { apply; : > "$T/dppcmds"; ( dpp_apply ) >> "$T/out" 2>&1; dcmds=$(cat "$T/dppcmds" | tr '\n' '|'); }
{ net 1 home psk2sae password1 "2g 5gl" 1; printf 'dpp=1\ndpp_akm=1\ndpp_pkex=Code1234\n'; } > "$T/nets"
rm -rf "$T/slots" "$DPP_DIR"; dp
KEYHEX=30770201010420aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899
check "dpp: first apply: keys made by hostapd (configurator, then the network's bootstrap), own Connector on both BSSes and no configuration object there, QR bootstrap + PKEX on the 2.4 GHz BSS, each bound to the network" \
"bcawl3 DPP_PKEX_REMOVE *|bcawl3 SET dpp_configurator_params |bcawl0 DPP_PKEX_REMOVE *|bcawl0 SET dpp_configurator_params |bcawl3 DPP_BOOTSTRAP_REMOVE *|bcawl3 DPP_CONFIGURATOR_REMOVE *|bcawl3 DPP_CONFIGURATOR_ADD|bcawl3 DPP_CONFIGURATOR_GET_KEY 1|bcawl3 DPP_CONFIGURATOR_REMOVE 1|bcawl3 DPP_CONFIGURATOR_ADD key=$KEYHEX|bcawl3 DPP_CONFIGURATOR_SIGN  conf=ap-dpp ssid=686f6d65 configurator=1|bcawl3 DPP_CONFIGURATOR_ADD|bcawl3 DPP_CONFIGURATOR_GET_KEY 1|bcawl3 DPP_CONFIGURATOR_REMOVE 1|bcawl3 DPP_BOOTSTRAP_GEN type=qrcode mac=00:00:5e:00:53:a0 chan=81/1 key=$KEYHEX|bcawl3 DPP_BOOTSTRAP_SET 1  conf=sta-psk-sae-dpp ssid=686f6d65 pass=70617373776f726431 configurator=1|bcawl3 DPP_BOOTSTRAP_GET_URI 1|bcawl3 DPP_BOOTSTRAP_GEN type=pkex|bcawl3 DPP_BOOTSTRAP_SET 1  conf=sta-psk-sae-dpp ssid=686f6d65 pass=70617373776f726431 configurator=1|bcawl3 DPP_PKEX_ADD own=1 code=Code1234|bcawl0 DPP_CONFIGURATOR_SIGN  conf=ap-dpp ssid=686f6d65 configurator=1|" "$dcmds"
check "dpp: the URI of network 1 and its BSS, for the web UI" "DPP:C:81/1;M:00005e0053a0;V:2;K:MDkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDIgAD;;|bcawl3" \
	"$(cat "$T/run/gt-be98-wifi/dpp/1.uri")|$(cat "$T/run/gt-be98-wifi/dpp/1.bss")"
check "dpp: both keys kept, mode 600" "600 600" "$(stat -c %a "$DPP_DIR/configurator.key") $(stat -c %a "$DPP_DIR/net-1.key")"
dp
check "dpp: a second apply reuses the kept keys (no GET_KEY), same bootstrap" "0 1" \
	"$(echo "$dcmds" | tr '|' '\n' | grep -c GET_KEY) $(echo "$dcmds" | tr '|' '\n' | grep -c "DPP_BOOTSTRAP_GEN type=qrcode mac=00:00:5e:00:53:a0 chan=81/1 key=$KEYHEX")"
# a code does not outlive the name and password it was shown for, nor its network
gk() { echo "$dcmds" | tr '|' '\n' | grep -c GET_KEY; }; kf() { ls "$DPP_DIR" 2>/dev/null | tr '\n' ' '; }
cp "$T/nets" "$T/nets0"
for x in 's/^passphrase=.*/passphrase=password9/' 's/^ssid=.*/ssid=other/' 's/^dpp_pkex=.*/dpp_pkex=Code5678/'; do sed -i "$x" "$T/nets"; dp; printf '%s ' "$(gk)"; dp; printf '%s ' "$(gk)"; done > "$T/dppk"
check "dpp: a new key after another password and another name, once each, none after another code word" "1 0 1 0 0 0 " "$(cat "$T/dppk")"
cp "$T/nets0" "$T/nets"; rm -f "$DPP_DIR/net-1.pkex"
pk() { dp; printf '%s:%s ' "$(echo "$dcmds" | tr '|' '\n' | grep -c DPP_PKEX_ADD)" "$(cat "$T/run/gt-be98-wifi/dpp/1.pkex")"; }
{ pk; sed -i 's/^passphrase=.*/passphrase=password9/' "$T/nets"; pk; pk; sed -i 's/^dpp_pkex=.*/dpp_pkex=Code5678/' "$T/nets"; pk; pk
	sed -i 's/^ssid=.*/ssid=other/' "$T/nets"; pk; sed -i 's/^ssid=.*/ssid=home/' "$T/nets"; pk; } > "$T/dppw"
check "dpp: a code word is off after another password or name, on again with another word or the old ones" \
	"1:on 0:old 0:old 1:on 1:on 0:old 1:on " "$(cat "$T/dppw")"
check "dpp: the word's record holds no word" "0 600" "$(grep -c Code "$DPP_DIR/net-1.pkex") $(stat -c %a "$DPP_DIR/net-1.pkex")"
rm -f "$DPP_DIR/net-1.of"; dp
check "dpp: a key without its record may be of an older password: a new one, with its record" "1 configurator.key net-1.key net-1.of net-1.pkex " "$(gk) $(kf)"
echo FAILSET > "$T/dppfail"; dp; rm -f "$T/dppfail"
check "dpp: hostapd does not bind the code: the code goes, no URI is shown" "1 no" "$(echo "$dcmds" | tr '|' '\n' | grep -c '^bcawl3 DPP_BOOTSTRAP_REMOVE 1$' | sed 's/^2$/1/') $([ -f "$T/run/gt-be98-wifi/dpp/1.uri" ] && echo yes || echo no)"
{ cat "$T/nets0"; net 2 second psk2sae password2 2g 2; echo dpp=1; } > "$T/nets"; dp; k2=$(kf)
sed -i 's/^dpp=1$/ dpp = 1 /' "$T/nets"; dp; dp
check "dpp: dpp = 1 with spaces: the keys stay" "0 $k2" "$(gk) $(kf)"
{ cat "$T/nets0"; net 2 second psk2sae password2 2g 2; echo dpp=0; } > "$T/nets"; dp
check "dpp: a second network's key, forgotten with its dpp=1; network 1 keeps its own" "configurator.key net-1.key net-1.of net-1.pkex net-2.key net-2.of |configurator.key net-1.key net-1.of net-1.pkex " "$k2|$(kf)"
mv "$T/nets" "$T/nets.away"; ( dpp_forget ) >> "$T/out" 2>&1; mv "$T/nets.away" "$T/nets"
check "dpp: no list to be read: nothing is forgotten" "configurator.key net-1.key net-1.of net-1.pkex " "$(kf)"
net 1 home psk2sae password1 "2g 5gl" 1 > "$T/nets"; dp
check "dpp: the last dpp=1 gone: only the configurator's key stays" "configurator.key " "$(kf)"
check "dpp: dpp= removed: the earlier state is cleared once, no URI left" "bcawl3 DPP_PKEX_REMOVE *|bcawl3 SET dpp_configurator_params |bcawl0 DPP_PKEX_REMOVE *|bcawl0 SET dpp_configurator_params |bcawl3 DPP_BOOTSTRAP_REMOVE *|bcawl3 DPP_CONFIGURATOR_REMOVE *| no" \
	"$dcmds $(ls "$T/run/gt-be98-wifi/dpp" > /dev/null 2>&1 && echo yes || echo no)"
dp
check "dpp: and no DPP command at all once cleared" "" "$dcmds"
unset GT_BE98_GEN_DPP_AKM
: > "$T/nets"; apply

# 16. a monitor radio: hostapd releases it, its primary goes down, <dev>mon
# is created and tuned; back to AP: the monitor goes first, then the radio
WIFI_MAX_BSS=4
{ net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
rm -f "$T/slots" "$T/iwlog" "$T/iplog"; apply
check "monitor control: 2g and 5gh run" "0 phy3 bcawl3 phy1 bcawl1" "$rc $(hapd | tr '\n' ' ' | sed 's/ $//')"
{ printf 'country=US\nradio=5gh\nmonitor=1\nchannel=149\nwidth=80\n'; net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
: > "$T/iplog"; apply
check "monitor=1: bcawl1 removed from hostapd, nothing else" "0 REMOVE bcawl1 phy3 bcawl3" "$rc $cmds $(hapd)"
check "monitor=1: primary down, then bcawl1mon created, up, tuned 5745/80/5775" \
	"link set dev bcawl1 down|link set dev bcawl1mon up|phy phy1 interface add bcawl1mon type monitor|dev bcawl1mon set freq 5745 80 5775" \
	"$(grep -E 'bcawl1' "$T/iplog" | tr '\n' '|')$(tr '\n' '|' < "$T/iwlog" | sed 's/|$//')"
check "monitor=1: owned, netdev present" "bcawl1mon yes" "$(cat "$T/run/gt-be98-wifi/monitors") $([ -d "$T/net/bcawl1mon" ] && echo yes || echo no)"
: > "$T/iwlog"; apply
check "monitor unchanged: no hostapd command, re-tuned only" "- dev bcawl1mon set freq 5745 80 5775" "-$cmds $(cat "$T/iwlog")"
{ printf 'radio=5gh\nmonitor=1\nchannel=36\nwidth=20\n'; net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
apply
check "a 5gh channel 5gh does not have: refused, the monitor kept" "1 yes" "$rc $([ -d "$T/net/bcawl1mon" ] && echo yes || echo no)"
{ printf 'radio=5gh\nmonitor=1\nchannel=100\nwidth=20\n'; net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
: > "$T/iwlog"; apply
check "monitor on 100/20: HT20 form" "dev bcawl1mon set freq 5500 HT20" "$(cat "$T/iwlog")"
{ net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
: > "$T/iwlog"; apply
check "monitor off: deleted, then bcawl1 back in hostapd" "0 dev bcawl1mon del ADD bss_config=phy1:$G/hostapd-bcawl1.conf no" \
	"$rc $(cat "$T/iwlog") $cmds $([ -d "$T/net/bcawl1mon" ] && echo yes || echo no)"
check "monitor off: none owned" "" "$(cat "$T/run/gt-be98-wifi/monitors")"
# LEDs: led=0 -> $STATE/leds for gt-be98-leds
{ printf 'radio=2g\nled=0\nradio=6g\nled=0\n'; net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
apply
check "led=0 on 2g and 6g: WIFI_LEDS_OFF in band order" 'WIFI_LEDS_OFF="bcawl3 bcawl2"' "$(grep -v '^#' "$T/run/gt-be98-wifi/leds")"
{ net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"; apply
check "led default: none off" 'WIFI_LEDS_OFF=""' "$(grep -v '^#' "$T/run/gt-be98-wifi/leds")"
# [THERMAL/TXPWR] txpower=N: iw ... set txpower limit N*100 after the start;
# no longer listed: back to auto, once
{ printf 'radio=5gh\ntxpower=17\n'; net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
: > "$T/iwlog"; apply
check "txpower=17 on 5gh: limit 1700 on bcawl1, owned" "0 dev bcawl1 set txpower limit 1700 bcawl1" \
	"$rc $(grep txpower "$T/iwlog") $(cat "$T/run/gt-be98-wifi/txpower")"
: > "$T/iwlog"; apply
check "txpower=17 again: set again (the firmware may have restarted)" "dev bcawl1 set txpower limit 1700" "$(grep txpower "$T/iwlog")"
{ net 1 a sae password1 "2g 5gh" 1; } > "$T/nets"
: > "$T/iwlog"; apply
check "txpower dropped: bcawl1 back to auto, none owned" "0 dev bcawl1 set txpower auto " \
	"$rc $(grep txpower "$T/iwlog") $(cat "$T/run/gt-be98-wifi/txpower")"
: > "$T/iwlog"; apply
check "no txpower anywhere: no iw txpower call" "" "$(grep txpower "$T/iwlog")"
# WIFI_FLOW_QUEUES: off by default, said to the driver at every apply, once per wiphy; the web UI's file wins
fqlog() { awk '{ print $2, $6 }' "$T/fqlog" | tr '\n' ' '; cat "$T/run/gt-be98-wifi/flow-queues"; }
fqcmds() { : > "$T/fqlog"; apply; echo "$rc $(fqlog)"; }
check "flow queues: off by default, on each wiphy" "0 phy0 1 phy1 1 phy2 1 phy3 1 off" "$(fqcmds)"
check "WIFI_FLOW_QUEUES=1: 8192 on each wiphy" "0 phy0 8192 phy1 8192 phy2 8192 phy3 8192 on" "$(WIFI_FLOW_QUEUES=1; fqcmds)"
WIFI_FLOW_QUEUES=1; fqcmds > /dev/null
check "flow queues on: nothing of hostapd touched" "" "$cmds"
WIFI_FLOW_QUEUES=
echo phy1 > "$T/net/bcawl2/phy80211/name"
check "two radios on one wiphy: set once there" "0 phy0 8192 phy1 8192 phy3 8192 on" "$(WIFI_FLOW_QUEUES=1; fqcmds)"
echo phy2 > "$T/net/bcawl2/phy80211/name"
: > "$T/notxq-phy2"
check "a driver that refuses them: the others set, no failed apply, said" "0 phy0 8192 phy1 8192 phy2 8192 phy3 8192 refused" "$(WIFI_FLOW_QUEUES=1; fqcmds)"
check "a driver without them, off: that is off" "0 phy0 1 phy1 1 phy2 1 phy3 1 off" "$(fqcmds)"
rm -f "$T/notxq-phy2"
# (the real ap_override, stubbed above for the other checks, on a file of the web UI)
fqfile() {	# $1: its line, $2: the setting of conf.d
	( eval "$(sed -n '/^ap_override() {/,/^}/p' "${SVC:-$here/../src/init.d/gt-be98-wifi}")"
	printf 'WIFI_NETWORKS="%s"\n%s\n' "$T/nets" "$1" > "$T/ap-conf"
	WIFI_AP_CONF="$T/ap-conf"; WIFI_FLOW_QUEUES=$2; ap_override; echo "$WIFI_NETWORKS $WIFI_FLOW_QUEUES" )
}
for v in 'WIFI_FLOW_QUEUES="1"|0|1' 'WIFI_FLOW_QUEUES=1|0|1' 'WIFI_FLOW_QUEUES="0"|1|0' '|1|1' 'WIFI_FLOW_QUEUES="2"|0|0' 'WIFI_FLOW_QUEUES="1; x"|0|0'; do
	w=${v#*|}
	check "the web UI's file [${v%%|*}], the settings ${w%|*}" "$T/nets ${w#*|}" "$(fqfile "${v%%|*}" "${w%|*}")"
done
# a monitor alone (no BSS anywhere): the process stops, the monitor is made
{ printf 'radio=5gl\nmonitor=1\n'; printf 'radio=2g\nmonitor=1\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
: > "$T/iwlog"; apply
check "monitors only: hostapd stopped, two monitors" "0 stop 2" "$rc $(tail -n1 "$T/daemon") $(grep -c 'type monitor' "$T/iwlog")"
( stop_hostapd ) >> "$T/out" 2>&1
check "stop: monitors deleted, leds file gone" "0 no" "$(grep -c . "$T/run/gt-be98-wifi/monitors") $([ -f "$T/run/gt-be98-wifi/leds" ] && echo yes || echo no)"
: > "$T/nets"; apply

# 17. a station (Wi-Fi uplink) on 5gl beside a network on 2g and 5gl
WIFI_MAX_BSS=4
rm -f "$T/slots" "$T/iwlog" "$T/stalog" "$T/seq" "$T"/freq-* "$T"/assoc-*
sta() { printf 'station=5gl\nenabled=%s\nssid=uplink\nsecurity=psk2\npassphrase=uplinkpass1\n' "${1:-1}"; }
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
apply
check "station control: the network on bcawl3 and bcawl0" "0 phy3 bcawl3 phy0 bcawl0" "$rc $(hapd | tr '\n' ' ' | sed 's/ $//')"
: > "$T/seq"; echo 5200 > "$T/assoc-bcawl0"
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
apply
check "station added: hostapd releases bcawl0, the AP interface, the station, then the APs (A1 order)" \
	"0 hapd REMOVE bcawl0|iw add bcawl0-1|sta up bcawl0 restart|hapd ADD bss_config=phy0:$G/hostapd-bcawl0.conf" \
	"$rc $(tr '\n' '|' < "$T/seq" | sed 's/|$//')"
check "station added: the network on the virtual interface, channel 40 (the uplink's 5200 MHz), 80 MHz kept" \
	"phy3 bcawl3 phy0 bcawl0-1 interface=bcawl0-1 channel=40 vht_oper_centr_freq_seg0_idx=42" \
	"$(hapd | tr '\n' ' ')$(grep -E '^(interface|channel|vht_oper_centr_freq_seg0_idx)=' "$G/hostapd-bcawl0.conf" | tr '\n' ' ' | sed 's/ $//')"
check "station added: unit first, stations, vifs, the monitor started" \
	"first bcawl0-1|bcawl0|bcawl0-1|start $T/run/gt-be98-wifi-sta.pid" \
	"$(grep '^first' "$T/run/gt-be98-wifi/applied/bcawl0")|$(cat "$T/run/gt-be98-wifi/stations")|$(cat "$T/run/gt-be98-wifi/vifs")|$(grep "^start" "$T/stalog")"
check "station added: the station config is 0600, its passphrase quoted" "-rw------- 1" \
	"$(ls -l "$G/sta-bcawl0.conf" | cut -c1-10) $(grep -c '^	psk="uplinkpass1"$' "$G/sta-bcawl0.conf")"
: > "$T/seq"; apply
check "station unchanged: no hostapd command, the station kept (up, same config)" "0 - sta up bcawl0" "$rc -$cmds $(tr '\n' '|' < "$T/seq" | sed 's/|$//')"
# [lane wps-sta 12-08] a 4-address station about to (re)join while its radio's APs beacon: hostapd leaves
# the radio first (the core-down window), the AP phase brings it back after the join
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; printf 'repeater=4addr\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
apply; : > "$T/seq"; : > "$T/joins-bcawl0"; apply
check "4addr station rejoins, radio APs running: REMOVE before the station's up, ADD after" \
	"0 hapd REMOVE bcawl0-1|sta up bcawl0|hapd ADD bss_config=phy0:$G/hostapd-bcawl0.conf" \
	"$rc $(tr '\n' '|' < "$T/seq" | sed 's/|$//')"
rm -f "$T/joins-bcawl0"; : > "$T/seq"; apply
check "control: the same station not rejoining: the APs untouched" "0 sta up bcawl0" "$rc $(tr '\n' '|' < "$T/seq" | sed 's/|$//')"
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
: > "$T/joins-bcawl0"; : > "$T/seq"; apply
check "control: a 3-address station rejoining: the APs untouched" "0 sta up bcawl0" "$rc $(tr '\n' '|' < "$T/seq" | sed 's/|$//')"
rm -f "$T/joins-bcawl0"; : > "$T/seq"
# the uplink moved the radio: the APs follow (radio restart on channel 36)
rm -f "$T/assoc-bcawl0"; echo 5180 > "$T/freq-bcawl0"; : > "$T/seq"; apply
check "uplink on 5180 MHz: the radio restarts on channel 36" \
	"0 sta up bcawl0|hapd REMOVE bcawl0-1|hapd ADD bss_config=phy0:$G/hostapd-bcawl0.conf channel=36" \
	"$rc $(tr '\n' '|' < "$T/seq" | sed 's/|$//') $(grep '^channel=' "$G/hostapd-bcawl0.conf")"
# routed network behind the station
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; net 1 a sae password1 "2g 5gl" 1
  printf 'network=50\nssid=rep\nsecurity=sae\npassphrase=password5\nbands=5gl\nrouted=192.168.50.1/24\n'; } > "$T/nets"
: > "$T/stalog"; apply
check "routed network: its BSS on bcawl0-2, the routed list, route applied" \
	"0 phy3 bcawl3 phy0 bcawl0-1 bcawl0-2 brwifi50 192.168.50.1/24 route brwifi50 192.168.50.1/24," \
	"$rc $(hapd | tr '\n' ' ')$(cat "$T/run/gt-be98-wifi/routed") $(grep '^route' "$T/stalog")"
check "routed network: no VLAN for its bridge (l2.conf)" "no" "$(grep -q 'brwifi50:' "$T/run/gt-be98-wifi/l2.conf" && echo yes || echo no)"
# repeater: the station 4-address, the repeated network bridged to it (no VLAN, no route)
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; printf 'repeater=multiap\n'; net 1 a sae password1 "2g 5gl" 1
  printf 'network=60\nssid=rpt\nsecurity=sae\npassphrase=password6\nbands=5gl\nrepeated=1\nisolate=1\n'; } > "$T/nets"
: > "$T/stalog"; : > "$T/brlog"; apply
check "repeated network: its bridge created, the repeaters list, nothing routed" \
	"0 yes bcawl0 brwifi60|" \
	"$rc $(grep -qx brwifi60 "$T/brlog" && echo yes || echo no) $(cat "$T/run/gt-be98-wifi/repeaters")|$(cat "$T/run/gt-be98-wifi/routed")"
check "repeated network: no VLAN for its bridge, isolated (l2.conf)" "no yes" \
	"$(grep -q 'brwifi60:' "$T/run/gt-be98-wifi/l2.conf" && echo yes || echo no) $(grep -q '^WIFI_ISOLATE=".*brwifi60' "$T/run/gt-be98-wifi/l2.conf" && echo yes || echo no)"
# control: the same station without repeater= has no repeaters line (the network refused: no 4-address uplink)
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
apply
check "control: no repeater, the repeaters list empty" "0 " "$rc $(cat "$T/run/gt-be98-wifi/repeaters")"
# station off: the APs leave the virtual interfaces first, the station goes,
# the radio netdev is an AP again, the virtual interface is deleted
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta 0; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
: > "$T/seq"; : > "$T/iwlog"; : > "$T/stalog"; apply
check "station off: REMOVE the radio, station down, ADD on bcawl0, vif deleted, monitor stopped" \
	"0 hapd REMOVE bcawl0-1|sta down bcawl0|hapd ADD bss_config=phy0:$G/hostapd-bcawl0.conf dev bcawl0-1 del phy3 bcawl3 phy0 bcawl0 stop $T/run/gt-be98-wifi-sta.pid" \
	"$rc $(tr '\n' '|' < "$T/seq" | sed 's/|$//') $(cat "$T/iwlog") $(hapd | tr '\n' ' ')$(grep '^stop' "$T/stalog")"
check "station off: no station, no vif" "|" "$(cat "$T/run/gt-be98-wifi/stations")|$(cat "$T/run/gt-be98-wifi/vifs")"
# a station alone (no network on any radio): no hostapd, the station runs
{ sta; } > "$T/nets"; : > "$T/seq"; apply
check "station only: hostapd stopped, the station up" "0 stop sta up bcawl0" "$rc $(tail -n1 "$T/daemon") $(tr '\n' '|' < "$T/seq" | grep -o 'sta up bcawl0')"
( stop_hostapd ) >> "$T/out" 2>&1
check "stop: the station down, routing undone" "down bcawl0 unroute" "$(grep -E '^(down|unroute)' "$T/stalog" | tail -n2 | cut -d' ' -f1,2 | tr '\n' ' ' | sed 's/ *$//')"
# the client Wi-Fi's band order (station fallback=): the band gt-be98-wifi-sta chose ($STATE/sta-band, generator -Y)
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; printf 'fallback=2g\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
: > "$T/seq"; apply
check "fallback=2g: the station on its station= band, the plan's band order" "0 bcawl0 staband 5gl 5gl,2g" \
	"$rc $(cat "$T/run/gt-be98-wifi/stations") $(grep '^staband ' "$G/plan")"
echo 2g > "$T/run/gt-be98-wifi/sta-band"; : > "$T/seq"; apply
check "sta-band 2g: the 5gl station down first, the station up on bcawl3, staband 2g" "0 yes yes bcawl3 staband 2g 5gl,2g" \
	"$rc $(grep -q 'sta down bcawl0' "$T/seq" && echo yes || echo no) $(grep -q 'sta up bcawl3' "$T/seq" && echo yes || echo no) $(cat "$T/run/gt-be98-wifi/stations") $(grep '^staband ' "$G/plan")"
echo 6g > "$T/run/gt-be98-wifi/sta-band"; apply
check "sta-band 6g (not in the order): the station= band, warned" "0 bcawl0 yes" \
	"$rc $(cat "$T/run/gt-be98-wifi/stations") $(grep -q -- '-Y 6g: not a band of the station' "$T/out" && echo yes || echo no)"
( stop_hostapd ) >> "$T/out" 2>&1
check "stop: the band choice forgotten (a start begins on the station= band)" "no" "$([ -f "$T/run/gt-be98-wifi/sta-band" ] && echo yes || echo no)"
: > "$T/nets"; apply

# 18. beacon protection: the radios whose driver advertises it (iw phy info
# "[ BEACON_PROTECTION ]", open-wifi SD-BCNPROT) get beacon_prot=1 on their
# SAE/OWE BSSes; the _CLIENT feature alone is not it
rm -f "$T/slots" "$T"/iw-phy*
{ net 1 a sae password1 "2g 5gl" 1; net 2 b psk2 password2 2g 2; } > "$T/nets"
apply
check "no radio advertises it: rc 0, no beacon_prot" "0 0" "$rc $(cat "$G"/hostapd-*.conf | grep -c '^beacon_prot=1$')"
printf '\tSupported extended features:\n\t\t* [ BEACON_PROTECTION ]: beacon protection support\n' > "$T/iw-phy3"
printf '\tSupported extended features:\n\t\t* [ BEACON_PROTECTION_CLIENT ]: beacon protection support (client)\n' > "$T/iw-phy0"
check "bcnprot_bands: phy3 (2g) only, not the _CLIENT one (phy0)" "2g" "$(bcnprot_bands)"
apply
check "2g advertises it: its SAE BSS (bcawl3) beacon_prot=1, its WPA2 BSS and 5gl none; 2g restarts alone" \
	"0 1 0 0 REMOVE bcawl3|ADD bss_config=phy3:$G/hostapd-bcawl3.conf" \
	"$rc $(grep -c '^beacon_prot=1$' "$G/hostapd-bcawl3.conf") $(grep -c '^beacon_prot=1$' "$G/bss-bcawl3-1.conf") $(grep -c '^beacon_prot' "$G/hostapd-bcawl0.conf") $(echo "$cmds" | tr '\n' '|' | sed 's/|$//')"
rm -f "$T"/iw-phy*; : > "$T/nets"; apply

# 19. a radio re-probed by the driver (open-wifi radio_rebind): its netdev
# comes back under the same name with a new ifindex; the reload restarts
# that radio alone (hostapd is bound to the old netdev), its station too
rm -f "$T/slots"; WIFI_MAX_BSS=4
for i in 0 1 2 3; do echo "1$i" > "$T/net/bcawl$i/ifindex"; done
{ net 1 a sae password1 "2g 5gl" 1; net 2 b sae password2 2g 2; } > "$T/nets"
apply
check "ids: recorded for the started radios only (bcawl3 13, bcawl0 10)" "0 bcawl0:10 bcawl3:13" \
	"$rc $(for f in "$T"/run/gt-be98-wifi/ids/*; do printf '%s:%s ' "${f##*/}" "$(cat "$f")"; done | sed 's/ $//')"
apply
check "ids: same netdevs, no command" "0 -" "$rc -$cmds"
echo 23 > "$T/net/bcawl3/ifindex"
apply
check "bcawl3 re-probed (ifindex 13 -> 23): that radio alone restarted, whole (its two BSSes)" \
	"0 REMOVE bcawl3|ADD bss_config=phy3:$G/hostapd-bcawl3.conf phy0 bcawl0|phy3 bcawl3 bcawl3-1" \
	"$rc $(echo "$cmds" | tr '\n' '|' | sed 's/|$//') $(hapd | tr '\n' '|' | sed 's/|$//')"
check "re-probe: said so, the new ifindex recorded, bcawl0 untouched" "yes 23 10" \
	"$(grep -q 'radio bcawl3 was re-probed by the Wi-Fi driver' "$T/out" && echo yes || echo no) $(cat "$T/run/gt-be98-wifi/ids/bcawl3") $(cat "$T/run/gt-be98-wifi/ids/bcawl0")"
apply
check "after the restart: no command" "0 -" "$rc -$cmds"
# a radio no longer configured is forgotten (a later re-probe of it is not ours)
{ net 1 a sae password1 2g 1; net 2 b sae password2 2g 2; } > "$T/nets"
apply
check "5gl no longer configured: removed, its id forgotten" "0 REMOVE bcawl0 bcawl3" \
	"$rc $cmds $(ls "$T/run/gt-be98-wifi/ids" | tr '\n' ' ' | sed 's/ $//')"
# a station radio re-probed: its AP interface went with the old wiphy; the
# station restarts (wpa_supplicant is bound to the old netdev), then the APs
rm -f "$T/slots" "$T"/freq-* "$T"/assoc-*
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
apply
echo 1 > "$T/net/bcawl0-1/ifindex" 2>/dev/null
check "station radio: running, its id recorded" "0 phy0 bcawl0-1 10" "$rc $(hapd | grep '^phy0') $(cat "$T/run/gt-be98-wifi/ids/bcawl0")"
echo 30 > "$T/net/bcawl0/ifindex"; rm -rf "${T:?}/net/bcawl0-1"; : > "$T/seq"
apply
check "station radio re-probed: the AP interface again, the station restarted, then its APs (A1 order)" \
	"0 iw add bcawl0-1|sta up bcawl0 restart|hapd REMOVE bcawl0-1|hapd ADD bss_config=phy0:$G/hostapd-bcawl0.conf" \
	"$rc $(tr '\n' '|' < "$T/seq" | sed 's/|$//')"
check "station radio re-probed: the new id recorded, 2g untouched (no command for bcawl3)" "30 0" \
	"$(cat "$T/run/gt-be98-wifi/ids/bcawl0") $(echo "$cmds" | grep -c bcawl3)"
# the daemon: started when not running, stopped with the service; stop
# forgets every id (an unload is not a re-probe)
WIFI_REPROBE="$here/../src/sbin/gt-be98-wifi-reprobe"; : > "$T/stalog"
reprobe_start; reprobe_start
check "reprobe daemon: started once" "start $T/run/gt-be98-wifi-reprobe.pid" "$(grep 'reprobe' "$T/stalog")"
reprobe_stop
check "reprobe daemon: stopped" "stop $T/run/gt-be98-wifi-reprobe.pid no" "$(grep '^stop.*reprobe' "$T/stalog") $([ -f "$T/run/gt-be98-wifi-reprobe.pid" ] && echo yes || echo no)"
( stop_hostapd ) >> "$T/out" 2>&1
check "stop: the ids forgotten" "no" "$([ -d "$T/run/gt-be98-wifi/ids" ] && echo yes || echo no)"
for i in 0 1 2 3; do rm -f "$T/net/bcawl$i/ifindex"; done
: > "$T/nets"; apply

# 20. a radio that fails LATE (hostapd answered the ADD, then its setup
# failed: DISABLED in hostapd's list): a failure, never "unchanged"; that
# radio alone retried 3 times (30 s, 2 min, 10 min), then left and reported;
# the other radio untouched; a new config starts over; ENABLED clears it
export GT_BE98_LOG="$T/slog"; : > "$T/slog"
default_status() { return 0; }
rm -f "$T/slots" "$T"/state-*; WIFI_MAX_BSS=4
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
F="$T/run/gt-be98-wifi/failed/bcawl0"
at() { export GT_BE98_NOW=$1; apply; }
at 1000
check "late failure control: both radios run, no record" "0 phy3 bcawl3|phy0 bcawl0 no" "$rc $(hapd | tr '\n' '|' | sed 's/|$//') $([ -f "$F" ] && echo yes || echo no)"
echo DISABLED > "$T/state-bcawl0"
printf '1000.1: bcawl0: interface state COUNTRY_UPDATE->DISABLED\n1000.2: bcawl0: AP-DISABLED \n' >> "$T/hostapd.log"
at 1001
check "bcawl0 DISABLED: a failure (rc 1), no command, recorded (state, tries 0, retry at +30 s), hostapd's reason kept" \
	"1 - state=DISABLED tries=0 next=1031 given_up=0 yes" \
	"$rc -$cmds $(grep -E '^(state|tries|next|given_up)=' "$F" | tr '\n' ' ')$(grep -q '^reason=.*interface state COUNTRY_UPDATE->DISABLED' "$F" && echo yes || echo no)"
check "  syslog: FAILED, retry 1/3 in 30 s; the service output an error" "1 yes" \
	"$(grep -c 'radio bcawl0 FAILED to start (hostapd: DISABLED): .*interface state COUNTRY_UPDATE->DISABLED.*; retry 1/3 in 30 s' "$T/slog") $(grep -q ' E radio bcawl0 failed to start' "$T/out" && echo yes || echo no)"
# the reason: hostapd's cause lines just before the failure (q135, img38: they name no interface), never another
# radio's line, and not the REMOVE of a radio already down (DISABLED->DISABLED) that follows
cp "$T/hostapd.log" "$T/hostapd.log.keep"
printf '%s\n' '1001.1: bcawl0: interface state UNINITIALIZED->COUNTRY_UPDATE' '1001.2: bcawl0: interface state COUNTRY_UPDATE->HT_SCAN' \
	'1001.3: bcawl0: interface state HT_SCAN->DFS' '1001.4: bcawl3: STA 02:00:5e:00:53:01 IEEE 802.11: authenticated' \
	'1001.5: DFS start_dfs_cac() failed, -1' '1001.6: Interface initialization failed' '1001.7: bcawl0: interface state DFS->DISABLED' \
	'1001.8: bcawl0: AP-DISABLED ' '1002.1: bcawl0: interface state DISABLED->DISABLED' '1002.2: bcawl3: Failed to do something' >> "$T/hostapd.log"
check "hap_reason: the cause lines + the failure, no other radio, not the REMOVE" \
	"DFS start_dfs_cac() failed, -1; Interface initialization failed; bcawl0: interface state DFS->DISABLED" "$(hap_reason bcawl0)"
check "hap_reason: an interface with no failure falls back to its own error lines" "bcawl3: Failed to do something " "$(hap_reason bcawl3)"
check "hap_reason: no log line at all: empty" "" "$(HAP_LOG=$T/none hap_reason bcawl1)"
cp "$T/hostapd.log.keep" "$T/hostapd.log"
at 1020; check "1020: not due, nothing sent" "1 -" "$rc -$cmds"
nadd=0; tried() { nadd=$((nadd + $(echo "$cmds" | grep -c '^ADD bss_config=phy0:'))); }
at 1031; tried
check "1031: retry 1/3: bcawl0 alone REMOVE + ADD, 2g untouched" "REMOVE bcawl0|ADD bss_config=phy0:$G/hostapd-bcawl0.conf 1 0" \
	"$(echo "$cmds" | tr '\n' '|' | sed 's/|$//') $(grep '^tries=' "$F" | cut -d= -f2) $(echo "$cmds" | grep -c bcawl3)"
at 1032; tried
check "1032: DISABLED again: retry 2/3 in 120 s, nothing sent" "1 - next=1152 1" "$rc -$cmds $(grep '^next=' "$F") $(grep -c 'FAILED again (hostapd: DISABLED, try 1/3).*retry 2/3 in 120 s' "$T/slog")"
at 1100; tried; at 1152; tried; at 1153; tried
check "1152: retry 2; 1153: DISABLED again, retry 3/3 in 600 s" "tries=2 next=1753" "$(grep '^tries=' "$F") $(grep '^next=' "$F")"
at 1753; tried; at 1754; tried
check "1753: retry 3; 1754: given up, said once" "tries=3 given_up=1 1" \
	"$(grep '^tries=' "$F") $(grep '^given_up=' "$F") $(grep -c 'radio bcawl0 FAILED to start (hostapd: DISABLED) after 3 retries' "$T/slog")"
at 5000; tried; at 9000; tried
check "given up: no more command, exactly 3 retries (ADDs) in all, never a command for 2g" "- 3 0" \
	"-$cmds $nadd $(grep -c 'bcawl3' "$T/cmds")"
check "given up: no second syslog line" "1" "$(grep -c 'after 3 retries' "$T/slog")"
: > "$T/out"; ( status ) >> "$T/out" 2>&1; src=$?
check "status: an error naming bcawl0, given up, the reason; non-zero" "yes 1" \
	"$(grep -q ' E radio bcawl0 FAILED to start (DISABLED), given up after 3 retries: .*interface state COUNTRY_UPDATE->DISABLED' "$T/out" && echo yes || echo no) $src"
# a new config of that radio: a new count, restarted at once (no previous
# settings kept: the bounded retries; RESTORE-LAST-GOOD has its own checks)
rm -rf "$T/run/gt-be98-wifi/good"
sed -i '1i radio=5gl\nchannel=44' "$T/nets"
at 9001
check "5gl channel changed: restarted at once" "REMOVE bcawl0|ADD bss_config=phy0:$G/hostapd-bcawl0.conf" "$(echo "$cmds" | tr '\n' '|' | sed 's/|$//')"
at 9002
check "  still DISABLED: a NEW record (tries 0, next +30)" "tries=0 next=9032" "$(grep '^tries=' "$F") $(grep '^next=' "$F")"
rm -f "$T/state-bcawl0"; at 9003
check "ENABLED: the record goes, recovered said, rc 0" "0 no 1" "$rc $([ -f "$F" ] && echo yes || echo no) $(grep -c 'radio bcawl0 recovered (ENABLED)' "$T/slog")"
# a failure INSIDE the ADD (hostapd answers FAIL): the same budget
sed -i '/^radio=5gl$/d; /^channel=44$/d' "$T/nets"
rm -rf "$T/run/gt-be98-wifi/good"
echo 'hostapd-bcawl0' > "$T/fail"; at 9100
check "ADD FAIL: rc 1, recorded ADD-FAILED, retry at +30" "1 state=ADD-FAILED next=9130" "$rc $(grep '^state=' "$F") $(grep '^next=' "$F")"
at 9110; check "  9110: held (no ADD for bcawl0)" "0" "$(echo "$cmds" | grep -c 'ADD bss_config=phy0')"
at 9130; check "  9130: retry 1 (the ADD sent again, FAIL again: retry 2 in 120 s)" "1 tries=1 next=9250" \
	"$(echo "$cmds" | grep -c 'ADD bss_config=phy0') $(grep '^tries=' "$F") $(grep '^next=' "$F")"
rm -f "$T/fail"; at 9250; at 9251
check "  9250: the retry works; 9251: ENABLED, record cleared" "no" "$([ -f "$F" ] && echo yes || echo no)"
# a radio leaving the plan takes its record with it; stop forgets all
echo DISABLED > "$T/state-bcawl0"; at 9300
{ net 1 a sae password1 2g 1; } > "$T/nets"; rm -f "$T/state-bcawl0"; at 9301
check "5gl out of the plan: its record gone" "no" "$([ -f "$F" ] && echo yes || echo no)"
( stop_hostapd ) >> "$T/out" 2>&1
check "stop: no failed dir" "no" "$([ -d "$T/run/gt-be98-wifi/failed" ] && echo yes || echo no)"
unset GT_BE98_NOW GT_BE98_LOG; : > "$T/nets"; apply

# 21. a dead hostapd (the stub: its pid killed, the fake's interface list
# gone with it): the reload the watcher runs restarts the process and adds
# every radio again, said; a dead process is never "unchanged"
rm -f "$T/slots" "$T"/state-*
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"; apply
kill "$(cat "$T/run/hostapd-wifi.pid")" 2>/dev/null; rm -f "$T/hapd"; sleep 0.2 2>/dev/null || sleep 1
: > "$T/daemon"; apply
check "dead hostapd: rc 0, the process started again, both radios added, said" \
	"0 start yes ADD bss_config=phy3:$G/hostapd-bcawl3.conf|ADD bss_config=phy0:$G/hostapd-bcawl0.conf yes" \
	"$rc $(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//') $(hap_running && echo yes || echo no) $(echo "$cmds" | tr '\n' '|' | sed 's/|$//') $(grep -q '! hostapd had died' "$T/out" && echo yes || echo no)"
: > "$T/nets"; apply

# 22. the 6 GHz band of the country, read from the 6 GHz wiphy (iw phy): the
# generator's -6, so a 320 MHz block never runs past it (owner 11-10: 320 is
# the 6 GHz default; DE/FR end at channel 93, 6425 MHz)
rm -f "$T/slots" "$T"/iw-phy*
{ printf 'country=US\nradio=6g\nchannel=65\n'; net 1 a sae password1 6g 1; } > "$T/nets"
apply
check "no iw channel list: no -6 (country US: band 233), ch 65 at 320 -> centre 95" "0 95" "$rc $(sed -n 's/^eht_oper_centr_freq_seg0_idx=//p' "$G/hostapd-bcawl2.conf")"
{ printf '\tFrequencies:\n'; c=1; while [ $c -le 93 ]; do printf '\t\t\t* %s.0 MHz [%s] (23.0 dBm)\n' $((5950 + 5 * c)) $c; c=$((c + 4)); done
  printf '\t\t\t* 6475.0 MHz [105] (disabled)\n\t\t\t* 5180.0 MHz [36] (20.0 dBm)\n'; } > "$T/iw-phy2"
check "six_top: the last enabled 6 GHz channel (93), not the disabled 105, not a 5 GHz one" "93" "$(six_top)"
apply
check "iw lists 1-93: -6 93 -> ch 65 at 320 takes centre 63 (33-93), the radio restarts" "0 63 REMOVE bcawl2" \
	"$rc $(sed -n 's/^eht_oper_centr_freq_seg0_idx=//p' "$G/hostapd-bcawl2.conf") $(echo "$cmds" | head -n1)"
# REGULATORY (q505) in the service (-S): the generator reads the wiphy list
# itself; a stored config it does not allow is lowered, never refused
{ printf '\tFrequencies:\n'; c=1; while [ $c -le 61 ]; do printf '\t\t\t* %s.0 MHz [%s] (23.0 dBm)\n' $((5950 + 5 * c)) $c; c=$((c + 4)); done
  printf '\t\t\t* 6275.0 MHz [65] (disabled)\n'; } > "$T/iw-phy2"
{ printf 'country=US\nradio=6g\nchannel=37\nwidth=320\n'; net 1 a sae password1 6g 1; } > "$T/nets"
apply
check "REGULATORY: iw lists 1-61 (65 disabled), stored 37/320 (1-61, -6 61): runs at 320 (centre 31)" "0 31" "$rc $(sed -n 's/^eht_oper_centr_freq_seg0_idx=//p' "$G/hostapd-bcawl2.conf")"
{ printf 'country=US\nradio=6g\nchannel=65\nwidth=20\n'; net 1 a sae password1 6g 1; } > "$T/nets"
apply
check "REGULATORY: stored 6g 65 (disabled on the wiphy): the service runs the default channel 37, warned, rc 0" "0 37 yes" \
	"$rc $(sed -n 's/^channel=//p' "$G/hostapd-bcawl2.conf") $(grep -q 'channel 65 is not allowed .*running on channel 37 instead' "$T/out" && echo yes || echo no)"
rm -f "$T"/iw-phy*; : > "$T/nets"; apply

# 23. the lifecycle under OpenRC (img40, q180: hostapd + both daemons ran
# under a service OpenRC called stopped; `stop` stopped nothing). openrc-run
# 0.56's gate, modelled from its source: start marks the service started
# iff start() returns 0, else stopped (svc_start_real); stop of a stopped
# service runs nothing ("already stopped", svc_stop); reload runs only when
# started (openrc-run.sh extra_started_commands) and takes no lock. The
# checks read /proc (fakes), never a pid file. Positive control: SVC=<the
# img40 script> fails the "partial failure" and "reload behind a stop" checks
RCS=stopped
service_started() { [ "$RCS" = started ]; }
rc() {	# rc start|stop|reload|status: openrc-run's gate; RC = rc + the state after (no subshell: RCS)
	local r=0
	case $1 in
	start) if [ "$RCS" != started ]; then RCS=starting; ( start ) >> "$T/out" 2>&1; r=$?
		if [ $r = 0 ]; then RCS=started; else RCS=stopped; fi; fi ;;
	stop) if [ "$RCS" != stopped ]; then RCS=stopping; ( stop ) >> "$T/out" 2>&1; RCS=stopped; fi ;;
	reload) if [ "$RCS" = started ]; then ( reload ) >> "$T/out" 2>&1; r=$?; else r=1; fi ;;
	status) if [ "$RCS" = started ]; then ( status ) >> "$T/out" 2>&1; r=$?; else r=3; fi ;;
	esac
	RC="$r $RCS"
}
wifi_loaded() { return 0; }; WIFI_UNLOAD_ON_STOP=no; leds_apply() { :; }
WIFI_SCHED="$here/../src/sbin/gt-be98-wifi-sched"; WIFI_REPROBE="$here/../src/sbin/gt-be98-wifi-reprobe"
WIFI_RFSCAN=/nonexistent	# hermetic: these checks count the daemons without it (its own come below)
kill $(fakes pids) 2>/dev/null; rm -f "$T"/run/*.pid "$T/fail" "$T"/state-*; rm -rf "$T/run/gt-be98-wifi" "$T/slots"
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"; : > "$T/out"
rc start; check "lifecycle control: a clean start: started, hostapd + both daemons" "0 started|gt-be98-wifi-reprobe gt-be98-wifi-sched hostapd" "$RC|$(fakes)"
rc status; r=$RC; rc stop
check "lifecycle control: status rc 0; stop leaves nothing" "0 started|0 stopped|" "$r|$RC|$(fakes)"
# one radio fails inside its ADD at start (q180: bcawl3 ADD-FAILED)
echo 'hostapd-bcawl3' > "$T/fail"; : > "$T/out"
rc start; check "partial failure at start: STARTED (degraded), hostapd + both daemons run" "0 started|gt-be98-wifi-reprobe gt-be98-wifi-sched hostapd" "$RC|$(fakes)"
r=$(grep -q 'started DEGRADED' "$T/out" && echo yes || echo no); rc status
check "  said DEGRADED; status non-zero, naming bcawl3" "yes 1 started yes" \
	"$r $RC $(grep -q ' E radio bcawl3 FAILED to start' "$T/out" && echo yes || echo no)"
rc stop; sleep 1
check "  stop: stopped, NOTHING left (checked by /proc)" "0 stopped|" "$RC|$(fakes)"
rm -f "$T/fail"
# a start that runs nothing (the network list missing): failed, and nothing left
WIFI_NETWORKS="$T/missing"; : > "$T/out"
rc start; check "hard failure at start (list missing): rc 1, stopped, nothing running" "1 stopped|" "$RC|$(fakes)"
WIFI_NETWORKS="$T/nets"
# a reload that passed OpenRC's gate before a stop and runs after it (no
# OpenRC lock on reload): it must start nothing
rc start; RCS=stopping; ( stop ) >> "$T/out" 2>&1; RCS=stopped
: > "$T/out"; ( reload ) >> "$T/out" 2>&1
check "reload behind a stop: starts no daemon and no hostapd" "" "$(fakes)"
# what an earlier version left running without pid files: the next start stops it
sh "$T/bin/fakeproc" "$WIFI_REPROBE" run > /dev/null 2>&1 < /dev/null &
sh "$T/bin/fakeproc" /usr/sbin/hostapd -B -g "$(hap_global)" > /dev/null 2>&1 < /dev/null &
sleep 1; : > "$T/out"; o1=$(fakes)
check "orphans control: 2 running before the start" "gt-be98-wifi-reprobe hostapd" "$o1"
rc start; r=$RC; sleep 1
check "orphans: start stops them (said), then runs exactly one of each" "0 started|2|gt-be98-wifi-reprobe gt-be98-wifi-sched hostapd" \
	"$r|$(grep -c 'ran without a pid file naming it: stopped' "$T/out")|$(fakes)"
rc stop
# the 802.11k/v daemon (gt-be98-wifi-steer): runs only while the applied
# plan has a kv line (generator KV=1, a kv=1 network); a reload starts or
# stops it; stop leaves nothing. Control: the same list without kv=1
WIFI_STEER="$here/../src/sbin/gt-be98-wifi-steer"; : > "$T/out"
rc start; check "steer daemon: no kv network: not started" "0 started|gt-be98-wifi-reprobe gt-be98-wifi-sched hostapd" "$RC|$(fakes)"
{ net 1 a sae password1 "2g 5gl" 1; printf 'kv=1\n'; } > "$T/nets"
GT_BE98_KV=1; export GT_BE98_KV
rc reload; check "steer daemon: a kv=1 network added (KV=1): reload starts it" "0 started|gt-be98-wifi-reprobe gt-be98-wifi-sched gt-be98-wifi-steer hostapd" "$RC|$(fakes)"
rc reload; check "steer daemon: a reload with it running: still exactly one" "gt-be98-wifi-reprobe gt-be98-wifi-sched gt-be98-wifi-steer hostapd" "$(fakes)"
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
rc reload; sleep 1; check "steer daemon: kv=1 gone: reload stops it" "0 started|gt-be98-wifi-reprobe gt-be98-wifi-sched hostapd" "$RC|$(fakes)"
{ net 1 a sae password1 "2g 5gl" 1; printf 'kv=1\n'; } > "$T/nets"
rc reload; rc stop; sleep 1
check "steer daemon: stop leaves nothing" "0 stopped|" "$RC|$(fakes)"
unset GT_BE98_KV; WIFI_STEER=/nonexistent
# the RF-environment daemon (gt-be98-rfscan): runs while the service does;
# a reload keeps exactly one; stop leaves nothing, its cache removed.
# Control: the start before it (WIFI_RFSCAN unset = not installed) ran none
WIFI_RFSCAN="$here/../src/sbin/gt-be98-rfscan"; : > "$T/out"
rc start; check "rfscan daemon: a start runs it" "0 started|gt-be98-rfscan gt-be98-wifi-reprobe gt-be98-wifi-sched hostapd" "$RC|$(fakes)"
rc reload; check "rfscan daemon: a reload with it running: still exactly one" "gt-be98-rfscan gt-be98-wifi-reprobe gt-be98-wifi-sched hostapd" "$(fakes)"
mkdir -p "$T/run/gt-be98-rfscan/5gl"; rc stop; sleep 1
check "rfscan daemon: stop leaves nothing, its cache removed" "0 stopped||no" "$RC|$(fakes)|$([ -d "$T/run/gt-be98-rfscan" ] && echo yes || echo no)"
WIFI_RFSCAN=/nonexistent
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
# the lock: a live holder makes the next one wait (taken over after
# SVC_LOCK_WAIT s, said); a dead holder's is taken at once
if command -v svc_lock > /dev/null 2>&1; then
	sleep 0 & dl=$!; wait $dl; mkdir -p "$SVC_LOCK"; echo "$dl" > "$SVC_LOCK/pid"; : > "$T/out"
	t0=$(date +%s); ( svc_lock; svc_unlock ); t1=$(date +%s)
	check "lock: a dead holder's lock taken at once, released" "yes no" "$([ $((t1 - t0)) -le 1 ] && echo yes || echo no) $([ -d "$SVC_LOCK" ] && echo yes || echo no)"
	sleep 30 & ll=$!; mkdir -p "$SVC_LOCK"; echo "$ll" > "$SVC_LOCK/pid"; : > "$T/out"
	t0=$(date +%s); ( SVC_LOCK_WAIT=2; svc_lock; svc_unlock ); t1=$(date +%s); kill $ll 2>/dev/null
	check "lock: a live holder waited for (2 s), then taken over, said" "yes 1" "$([ $((t1 - t0)) -ge 2 ] && echo yes || echo no) $(grep -c 'lock held by pid' "$T/out")"
	rm -rf "$SVC_LOCK"
else
	check "lock: svc_lock exists" "yes" "no"
fi
kill $(fakes pids) 2>/dev/null

# 25b. RESTORE-LAST-GOOD (RC17, docs/WIFI-PREVIOUS-SETTINGS.md): settings never
# tried before fail -> the radio's last good settings put back once, not retried;
# $STATE/previous/<dev> says so; a revert restarts nothing
P0="$T/run/gt-be98-wifi/previous/bcawl0"; GD="$T/run/gt-be98-wifi/good"
rm -rf "$T/slots" "$T"/state-* "$T/fail" "$GD" "$T/run/gt-be98-wifi/previous" "$T/run/gt-be98-wifi/cand"
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"; export GT_BE98_LOG="$T/slog"; : > "$T/slog"
at 3000; at 3001
check "RLG control: both radios run, ENABLED settings kept as good (5gl, 2g), no record" "0 yes yes no" \
	"$rc $([ -f "$GD/bcawl0/unit" ] && echo yes || echo no) $([ -f "$GD/bcawl3/unit" ] && echo yes || echo no) $([ -f "$P0" ] && echo yes || echo no)"
check "RLG: the good copy points at its own files (not the generated ones)" "0 yes" \
	"$(grep -c "$G/" "$GD/bcawl0/unit") $(grep -q "^conf $GD/bcawl0/hostapd-bcawl0.conf\$" "$GD/bcawl0/unit" && echo yes || echo no)"
# R1: new settings hostapd refuses (ADD FAIL): the previous ones put back at once
sed -i '1i radio=5gl\nchannel=44\nwidth=40' "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"; : > "$T/slog"
at 3002
check "R1 ADD-FAILED: rc 1; REMOVE, the new ADD (FAIL), the previous ADD; 2g untouched" \
	"1 REMOVE bcawl0|ADD bss_config=phy0:$G/hostapd-bcawl0.conf|ADD bss_config=phy0:$GD/bcawl0/hostapd-bcawl0.conf 0" \
	"$rc $(echo "$cmds" | tr '\n' '|' | sed 's/|$//') $(echo "$cmds" | grep -c bcawl3)"
check "R1: previous record (state, saved with channel 44, running without), no failed record, bcawl0 runs" \
	"dev=bcawl0 band=5gl state=ADD-FAILED yes yes no phy3 bcawl3|phy0 bcawl0" \
	"$(grep -E '^(dev|band|state)=' "$P0" | tr '\n' ' ')$(grep -q '^saved=country=FR channel=44 width=40$' "$P0" && echo yes || echo no) $(grep -q '^running=country=FR$' "$P0" && echo yes || echo no) $([ -f "$F" ] && echo yes || echo no) $(hapd | tr '\n' '|' | sed 's/|$//')"
check "R1: syslog says it once" "1" "$(grep -c 'radio bcawl0: its saved settings failed (hostapd: ADD-FAILED): .*running its previous settings (RESTORE-LAST-GOOD)' "$T/slog")"
at 3003
check "R1: the next apply: not retried (no command), rc 0 (a standing condition), said as a warning" "0 - yes" "$rc -$cmds $(grep -q '! radio bcawl0: previous settings running' "$T/out" && echo yes || echo no)"
check "R1: the record: one automatic retry pending at +600 s" "retry=pending retry_at=3602 retry_note=" "$(grep -E '^retry' "$P0" | tr '\n' ' ' | sed 's/ $//')"
at 3200
check "R1: 200 s later: still not retried (no 30/120 s retry)" "0 -" "$rc -$cmds"
: > "$T/out"; ( status ) >> "$T/out" 2>&1; src=$?
check "R1 status: the previous-settings line, non-zero" "yes 1" \
	"$(grep -q ' E radio bcawl0 (5gl): previous settings running (country=FR); the saved settings (country=FR channel=44 width=40) failed: ' "$T/out" && echo yes || echo no) $src"
: > "$T/out"; ( prev_report ) >> "$T/out" 2>&1
check "R1 prev_report outside the apply that restored: the same line, a warning" "1" "$(grep -c '! radio bcawl0 (5gl): previous settings running (country=FR); the saved settings (country=FR channel=44 width=40) failed' "$T/out")"
# R1a: the previous settings come back with the passwords of NOW: one that was taken out stays out, a kept one works
rm -rf "$T/slots" "$T"/state-* "$T/fail" "$GD" "$T/run/gt-be98-wifi/previous" "$T/run/gt-be98-wifi/cand"; export GT_BE98_VSTA=1
printf 'network=2 name=kids vlan=20\nnetwork=3 name=work vlan=30\n' > "$T/objs"
xn() { net 1 a psk2 password1 "2g 5gl" 1; for x in "$@"; do echo "extra_password=$x"; done; }
for c in "both gone" "one gone" "WPA3 now"; do
	rm -f "$T/fail"; : > "$T/nets"; at 3990	# (nothing of the round before)
	rm -rf "$T/slots" "$T"/state-* "$GD" "$T/run/gt-be98-wifi/previous" "$T/run/gt-be98-wifi/cand"
	xn "20|kid|kidpassword" "30|work|workpassword" > "$T/nets"; at 4000; at 4001
	case $c in
	both*) xn > "$T/nets"; w="0 0|" ;;
	one*) xn "30|work|workpassword" > "$T/nets"; w="0 1|30 bcawl0.v30 brwifi100003" ;;
	*) xn | sed 's/=psk2$/=sae/' > "$T/nets"; w="0 0|" ;;
	esac
	sed -i '1i radio=5gl\nchannel=44\nwidth=40' "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"; at 4002
	check "R1a previous settings, extra passwords, $c: put back, with the passwords of now" "ADD bss_config=phy0:$GD/bcawl0/hostapd-bcawl0.conf $w 1 -rw-------" \
		"$(echo "$cmds" | tail -n1) $(grep -c kidpassword "$GD/bcawl0/psk-bcawl0") $(grep -c workpassword "$GD/bcawl0/psk-bcawl0")|$(grep . "$GD/bcawl0/vlan-bcawl0") $(grep -c '^wpa_passphrase=password1$' "$GD/bcawl0/hostapd-bcawl0.conf") $(ls -l "$GD/bcawl0/psk-bcawl0" | cut -c1-10)"
done
# R1a2: a password is taken out WHILE the previous settings run, on a later network of the radio: gone at once
rm -f "$T/fail"; : > "$T/nets"; at 3990; rm -rf "$T/slots" "$T"/state-* "$GD" "$T/run/gt-be98-wifi/previous" "$T/run/gt-be98-wifi/cand"
xn2() { net 1 a sae password1 "2g 5gl" 1; net 9 b psk2 password9 "2g 5gl" 9; for x in "$@"; do echo "extra_password=$x"; done; }
xn2 "20|kid|kidpassword" > "$T/nets"; at 4000; at 4001
{ printf 'radio=5gl\nchannel=44\nwidth=40\n'; xn2 "20|kid|kidpassword"; } > "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"; at 4002; at 4003
a="$cmds $(cat "$GD"/bcawl0/psk-* | grep -c kidpassword)"
{ printf 'radio=5gl\nchannel=44\nwidth=40\n'; xn2; } > "$T/nets"; at 4004
check "R1a2: previous settings run: left alone, the password works; taken out: the radio is started without it" " 1|ADD bss_config=phy0:$GD/bcawl0/hostapd-bcawl0.conf 0" \
	"$a|$(echo "$cmds" | tail -n1) $(cat "$GD"/bcawl0/psk-* | grep -c kidpassword)"
at 4005; check "R1a2: and then left alone again" "0 -" "$rc -$cmds"
# the record of a radio's settings never holds a secret that stands in its block, however the list is written
{ printf ' radio = 5gl\n channel=44\n passphrase=Inthewrongplace1\n network=1\n passphrase=password1\n'; } > "$T/rb"
check "radio_block: an indented list: the radio's own options, no passphrase" "country=FR channel=44" "$(WIFI_NETWORKS=$T/rb; radio_block 5gl)"
rm -f "$T/fail"; : > "$T/nets"; at 3991; rm -rf "$T"/state-* "$GD" "$T/run/gt-be98-wifi/previous" "$T/run/gt-be98-wifi/cand"
unset GT_BE98_VSTA; rm -rf "$T/objs" "$T/slots" "$T/fail"
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"; at 3000; at 3001
sed -i '1i radio=5gl\nchannel=44\nwidth=40' "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"; at 3002
# R1b: another new save that fails too: tried once, the previous ones back again, a new record
sed -i 's/^channel=44$/channel=48/' "$T/nets"; at 3300
check "R1b another new save (48): tried, failed, previous back; the record names 48" \
	"1 2 yes" "$rc $(echo "$cmds" | grep -c '^ADD') $(grep -q '^saved=country=FR channel=48 width=40$' "$P0" && echo yes || echo no)"
# R1c revert: the running settings saved again: the record goes, nothing restarted
sed -i '/^radio=5gl$/d; /^channel=48$/d; /^width=40$/d' "$T/nets"; rm -f "$T/fail"; at 3400
check "R1c revert: rc 0, no command, no record, its unit on the generated files again" "0 - no yes" \
	"$rc -$cmds $([ -f "$P0" ] && echo yes || echo no) $(grep -q "^conf $G/hostapd-bcawl0.conf\$" "$T/run/gt-be98-wifi/applied/bcawl0" && echo yes || echo no)"
at 3401; check "R1c: then unchanged" "0 -" "$rc -$cmds"
# R2: new settings that fail AFTER the ADD (DISABLED): the previous ones put back at the failure
sed -i '1i radio=5gl\nchannel=44\nwidth=40' "$T/nets"; at 3500
check "R2 control: the new settings started (REMOVE + ADD)" "0 REMOVE bcawl0|ADD bss_config=phy0:$G/hostapd-bcawl0.conf" "$rc $(echo "$cmds" | tr '\n' '|' | sed 's/|$//')"
echo DISABLED > "$T/state-bcawl0"; printf '3500.5: bcawl0: interface state HT_SCAN->DISABLED\n' >> "$T/hostapd.log"; at 3501
check "R2 DISABLED: rc 1, REMOVE + the previous ADD, record state DISABLED with hostapd's reason" \
	"1 REMOVE bcawl0|ADD bss_config=phy0:$GD/bcawl0/hostapd-bcawl0.conf state=DISABLED yes no" \
	"$rc $(echo "$cmds" | tr '\n' '|' | sed 's/|$//') $(grep '^state=' "$P0") $(grep -q '^reason=.*HT_SCAN->DISABLED' "$P0" && echo yes || echo no) $([ -f "$F" ] && echo yes || echo no)"
rm -f "$T/state-bcawl0"; at 3502
check "R2: the previous settings run: kept, not retried, rc 0" "0 -" "$rc -$cmds"
# R3: the previous settings stop running too: forgotten, the saved ones tried again (bounded retries)
echo DISABLED > "$T/state-bcawl0"; at 3600
check "R3 previous DISABLED too: record and good copy gone, the saved settings tried again" \
	"no no ADD bss_config=phy0:$G/hostapd-bcawl0.conf" \
	"$([ -f "$P0" ] && echo yes || echo no) $([ -d "$GD/bcawl0" ] && echo yes || echo no) $(echo "$cmds" | grep '^ADD')"
at 3601
check "R3: still DISABLED: the bounded retries (a failed record, retry at +30)" "yes next=3631" "$([ -f "$F" ] && echo yes || echo no) $(grep '^next=' "$F")"
rm -f "$T/state-bcawl0"; at 3602; at 3603
check "R3: ENABLED: the failed record goes, those settings are the good ones now" "0 no yes" \
	"$rc $([ -f "$F" ] && echo yes || echo no) $([ "$(cat "$GD/bcawl0/settings" 2>/dev/null)" = 'country=FR channel=44 width=40' ] && echo yes || echo no)"
# R4 guards: the same settings failing (nothing else to put back): the bounded retries
echo DISABLED > "$T/state-bcawl0"; at 3700; at 3701
check "R4 the good settings themselves fail: no restore, a failed record" "no yes" "$([ -f "$P0" ] && echo yes || echo no) $([ -f "$F" ] && echo yes || echo no)"
rm -f "$T/state-bcawl0"; at 3702; at 3703
# R5 guard: the previous settings' bridge is gone (their network deleted, another one instead): not put back
{ printf 'radio=5gl\nchannel=36\nwidth=20\n'; net 2 a sae password1 "2g 5gl" 2; } > "$T/nets"
echo '/gen/hostapd-bcawl0' > "$T/fail"; at 3800
check "R5 the previous settings' bridge gone: not put back (one ADD), a failed record" "1 no yes" \
	"$(echo "$cmds" | grep -c '^ADD bss_config=phy0') $([ -f "$P0" ] && echo yes || echo no) $([ -f "$F" ] && echo yes || echo no)"
rm -f "$T/fail"
# R6 a reload ends with the line, non-zero (the web UI shows the last line)
{ net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"; at 3900; at 3901; at 3902
sed -i '1i radio=5gl\nchannel=44\nwidth=40' "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"
RCS=started; : > "$T/out"; rc reload
check "R6 reload: non-zero, its last line the previous-settings line (an error)" "1 started|yes" \
	"$RC|$(tail -n1 "$T/out" | grep -q 'E radio bcawl0 (5gl): previous settings running' && echo yes || echo no)"
: > "$T/out"; rc reload
check "R6 the next reload (an unrelated apply): rc 0, the line as a warning, no error" "0 started|yes 0" \
	"$RC|$(tail -n1 "$T/out" | grep -q '! radio bcawl0 (5gl): previous settings running' && echo yes || echo no) $(grep -c ' E ' "$T/out")"
# R8 the one automatic retry, failing again: back on the previous settings, no further retry
rm -f "$T/fail"; at 4000; at 4001
sed -i 's/^channel=44$/channel=48/' "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"; at 4100
T8=$(grep '^since=' "$P0" | cut -d= -f2)
check "R8 control: restored at 4100 (a fresh baseline)" "4100 retry=pending" "$T8 $(grep '^retry=' "$P0")"
at $((T8 + 599))
check "R8 599 s after the restore: no retry yet" "0 -" "$rc -$cmds"
: > "$T/slog"; at $((T8 + 600))
check "R8 at +600: the saved settings retried once (REMOVE, ADD: FAIL), the previous ones back; rc 1" \
	"1 REMOVE bcawl0|ADD bss_config=phy0:$G/hostapd-bcawl0.conf|ADD bss_config=phy0:$GD/bcawl0/hostapd-bcawl0.conf" \
	"$rc $(echo "$cmds" | tr '\n' '|' | sed 's/|$//')"
check "R8: the record says the retry failed, no further one; both logged" "retry=failed retry_at= 1 1 1" \
	"$(grep -E '^retry(_at)?=' "$P0" | tr '\n' ' ')$(grep -c '^retry_note=the automatic retry failed too' "$P0") $(grep -c 'radio bcawl0: the automatic retry of its saved settings (once)' "$T/slog") $(grep -c 'radio bcawl0: the automatic retry of its saved settings failed .*no further retry' "$T/slog")"
at $((T8 + 1300)); at $((T8 + 5000))
check "R8: later: never retried again, rc 0" "0 -" "$rc -$cmds"
# R9 the retry works: the saved settings run, the record goes, they are the good ones then
sed -i 's/^channel=48$/channel=52/' "$T/nets"; at 6000
T9=$(grep '^since=' "$P0" | cut -d= -f2)
check "R9 another failing save (52): restored, retry pending" "6000 retry=pending" "$T9 $(grep '^retry=' "$P0")"
rm -f "$T/fail"; : > "$T/slog"; at 6600
check "R9 at +600: the retry (REMOVE + ADD of the saved settings, accepted), rc 0, record retry=running" \
	"0 REMOVE bcawl0|ADD bss_config=phy0:$G/hostapd-bcawl0.conf retry=running" \
	"$rc $(echo "$cmds" | tr '\n' '|' | sed 's/|$//') $(grep '^retry=' "$P0")"
at 6601
check "R9 ENABLED: the record goes, said; the saved settings are the good ones" "0 no 1 yes" \
	"$rc $([ -f "$P0" ] && echo yes || echo no) $(grep -c 'the automatic retry of its saved settings worked (ENABLED)' "$T/slog") $([ "$(cat "$GD/bcawl0/settings" 2>/dev/null)" = 'country=FR channel=52 width=40' ] && echo yes || echo no)"
# R10 the retry starts, then goes DISABLED: the previous settings back, no further retry
sed -i 's/^channel=52$/channel=56/' "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"; at 7000
rm -f "$T/fail"; at 7600
check "R10 control: the retry started" "retry=running" "$(grep '^retry=' "$P0")"
echo DISABLED > "$T/state-bcawl0"; at 7601; rm -f "$T/state-bcawl0"
check "R10 the retry DISABLED: REMOVE + the previous ADD, rc 1, retry=failed" \
	"1 REMOVE bcawl0|ADD bss_config=phy0:$GD/bcawl0/hostapd-bcawl0.conf retry=failed" \
	"$rc $(echo "$cmds" | tr '\n' '|' | sed 's/|$//') $(grep '^retry=' "$P0")"
at 8500; check "R10: no further retry" "0 -" "$rc -$cmds"
# H the lab fault hook: settings the generator takes, made invalid for hostapd on the named radio only
export WIFI_FAULT_FILE="$T/fault" GT_BE98_RELEASE_FILE="$T/release"; echo 'release-mode no' > "$T/release"
sed -i 's/^channel=56$/channel=36/' "$T/nets"; at 9000; at 9001; rm -f "$P0"
# another radio's fault line, matching this radio's config: nothing for this radio
echo 'bcawl3 channel=40' > "$T/fault"; sed -i 's/^channel=36$/channel=40/' "$T/nets"; at 9050
check "H control: a fault line naming another radio does not touch bcawl0 (accepted, no record)" "0 0 no" \
	"$rc $(grep -c 'gt_be98_fault_injected' "$G/hostapd-bcawl0.conf") $([ -f "$P0" ] && echo yes || echo no)"
sed -i 's/^channel=40$/channel=36/' "$T/nets"; at 9060; at 9061
printf 'bcawl3 channel=11
bcawl0 channel=40
' > "$T/fault"; sed -i 's/^channel=36$/channel=40/' "$T/nets"; : > "$T/slog"; at 9100
check "H lab image: the radio started with channel=40 made invalid, hostapd refuses it, the previous settings back; said" \
	"1 yes yes 1 0" \
	"$rc $(grep -qx 'gt_be98_fault_injected=1' "$G/hostapd-bcawl0.conf" && echo yes || echo no) $([ -f "$P0" ] && echo yes || echo no) $(grep -c 'radio bcawl0: LAB FAULT HOOK: its config made invalid (channel=40)' "$T/slog") $(grep -c 'gt_be98_fault_injected' "$G/hostapd-bcawl3.conf")"
check "H: the previous settings' copy never carries the fault line" "0" "$(cat "$GD"/bcawl0/*.conf | grep -c gt_be98_fault_injected)"
sed -i 's/^channel=40$/channel=36/' "$T/nets"; at 9200; rm -f "$P0"; at 9201
# a fault line both the saved and the previous settings hold: only the saved ones are hooked (the previous come back)
echo 'bcawl0 hw_mode=a' > "$T/fault"; sed -i 's/^channel=36$/channel=40/' "$T/nets"; at 9250
check "H: the hook applies to the saved settings only: the previous settings (same line) put back, running" "1 yes phy0 bcawl0" \
	"$rc $([ -f "$P0" ] && echo yes || echo no) $(hapd | grep '^phy0 ')"
sed -i 's/^channel=40$/channel=36/' "$T/nets"; rm -f "$T/fault"; at 9260; rm -f "$P0"; at 9261
echo 'release-mode yes' > "$T/release"; echo 'bcawl0 channel=40' > "$T/fault"; sed -i 's/^channel=36$/channel=40/' "$T/nets"; : > "$T/out"; at 9300
check "H release image: the hook ignored (said), the settings started, no record" "0 0 yes no" \
	"$rc $(grep -c 'gt_be98_fault_injected' "$G/hostapd-bcawl0.conf") $(grep -q 'fault ignored: a release image honours no fault hook\|gt-be98-wifi-fault ignored\|fault ignored' "$T/out" && echo yes || echo no) $([ -f "$P0" ] && echo yes || echo no)"
rm -f "$T/fault" "$T/release"; unset WIFI_FAULT_FILE GT_BE98_RELEASE_FILE
# R7 the radio leaves the plan: its record goes; stop: no record, the good copies kept
sed -i 's/^channel=40$/channel=44/' "$T/nets"; echo '/gen/hostapd-bcawl0' > "$T/fail"; at 9400
check "R7 control: bcawl0 runs its previous settings (a record)" "yes" "$([ -f "$P0" ] && echo yes || echo no)"
{ net 1 a sae password1 2g 1; } > "$T/nets"; rm -f "$T/fail"; at 9401
check "R7 5gl out of the plan: its record gone" "no" "$([ -f "$P0" ] && echo yes || echo no)"
( stop_hostapd ) >> "$T/out" 2>&1; RCS=stopped
check "R7 stop: no previous dir, no candidates, the good copies kept" "no no yes" \
	"$([ -d "$T/run/gt-be98-wifi/previous" ] && echo yes || echo no) $([ -d "$T/run/gt-be98-wifi/cand" ] && echo yes || echo no) $([ -d "$GD/bcawl3" ] && echo yes || echo no)"
unset GT_BE98_NOW GT_BE98_LOG; kill $(fakes pids) 2>/dev/null; rm -f "$T/fail" "$T"/state-*; : > "$T/nets"; apply

# 26. multicast (owner batch 1): the bridge's snooping/querier, multicast-to-
# unicast on the BSS ports only (never a trunk VLAN, never a station), on a
# fake sysfs; a port whose kernel has no such attribute is left alone
if command -v mcast_bridge > /dev/null 2>&1 && command -v mcast_ports > /dev/null 2>&1; then
	S9="$T/net"; mkdir -p "$S9/brwifi9/bridge" "$S9/brwifi9/brif"
	for f in multicast_snooping multicast_querier multicast_igmp_version multicast_mld_version multicast_query_use_ifaddr; do echo 0 > "$S9/brwifi9/bridge/$f"; done
	for p in bcawl0 rnr0.9 bcawl5 bcawl1-1; do
		mkdir -p "$S9/$p/brport"; echo 0 > "$S9/$p/brport/multicast_to_unicast"; ln -sfn "../../$p/brport" "$S9/brwifi9/brif/$p"
	done
	mkdir -p "$S9/bcawl2-2/brport"; ln -sfn "../../bcawl2-2/brport" "$S9/brwifi9/brif/bcawl2-2"	# no attribute
	mkdir -p "$STATE"; echo bcawl5 > "$STATE/stations"
	bv() { for f in multicast_snooping multicast_querier multicast_igmp_version multicast_mld_version multicast_query_use_ifaddr; do printf '%s ' "$(cat "$S9/brwifi9/bridge/$f")"; done; }
	pv() { for p in bcawl0 rnr0.9 bcawl5 bcawl1-1; do printf '%s=%s ' "$p" "$(cat "$S9/$p/brport/multicast_to_unicast")"; done; ls "$S9/bcawl2-2/brport" | tr '\n' ' '; }
	mcast_bridge brwifi9 0; check "mcast_bridge (VLAN bridge, querier 0): snooping 1, querier 0, versions untouched" "1 0 0 0 0 " "$(bv)"
	mcast_bridge brwifi9 1; check "mcast_bridge (routed, querier 1): snooping, querier, IGMPv3, MLDv2, query from the bridge address" "1 1 3 2 1 " "$(bv)"
	mcast_bridge brwifi9 0; check "mcast_bridge back to 0: querier off" "1 0" "$(bv | cut -d' ' -f1-2)"
	( unset WIFI_MCAST_TO_UNICAST; mcast_ports brwifi9 )
	check "mcast_ports (default 1): BSS ports 1, trunk VLAN 0, station 0, no attribute created" "bcawl0=1 rnr0.9=0 bcawl5=0 bcawl1-1=1 " "$(pv)"
	( WIFI_MCAST_TO_UNICAST=0; mcast_ports brwifi9 )
	check "mcast_ports WIFI_MCAST_TO_UNICAST=0: every port 0 (control)" "bcawl0=0 rnr0.9=0 bcawl5=0 bcawl1-1=0 " "$(pv)"
	( WIFI_MCAST_TO_UNICAST=yes; mcast_ports brwifi9 )
	check "mcast_ports WIFI_MCAST_TO_UNICAST=yes (not 0): on" "bcawl0=1 bcawl1-1=1" "$(pv | cut -d' ' -f1,4)"
	check "l2.conf value: 0 only for 0" "1 0 1" "$(WIFI_MCAST_TO_UNICAST=1 mcast_m2u) $(WIFI_MCAST_TO_UNICAST=0 mcast_m2u) $(WIFI_MCAST_TO_UNICAST= mcast_m2u)"
	check "querier: 1 only for 1 (default 0)" "1 0 0" "$(WIFI_MCAST_QUERIER=1 mcast_querier) $(WIFI_MCAST_QUERIER=0 mcast_querier) $(WIFI_MCAST_QUERIER= mcast_querier)"
	rm -rf "$S9/brwifi9" "$S9/bcawl0" "$S9/rnr0.9" "$S9/bcawl5" "$S9/bcawl1-1" "$S9/bcawl2-2" "$STATE/stations"
else
	check "multicast: mcast_bridge and mcast_ports exist" "yes" "no"
fi

# the VLAN bridges go through gt-be98-l2 (net_up/net_prune: this service is
# one user), never through br_create; the real net_up/net_prune with a fake
# gt-be98-l2 that logs its arguments
check "VLAN bridges: net_up with bridge, trunk, VLAN (gt-be98-l2)" "yes" "$(grep -q '^up brwifi30 rnr0 30$' "$T/l2log" && echo yes || echo no)"
check "the stop lets go of every VLAN bridge (net_prune of nothing)" "yes" "$(grep -qx 'prune ' "$T/l2log" && echo yes || echo no)"
# THE MESH (buildroot docs/MESH-BACKHAUL-DESIGN.md): a leaf (station trunk=1)
# bridges its networks on bhs, a root (backhaul=) runs the hostapd_cli hook
printf '#!/bin/sh\necho "$*" >> "%s/l2mesh"\n[ "$1" = trunks ] && [ -f "%s/l2bhs" ] && echo "bhs bcawl0 up -"\nexit 0\n' "$T" "$T" > "$T/bin/fake-l2m"
printf '#!/bin/sh\necho "$*" >> "%s/meshlog"\n' "$T" > "$T/bin/fake-mesh"
chmod +x "$T/bin/fake-l2m" "$T/bin/fake-mesh"
WIFI_L2="$T/bin/fake-l2m" WIFI_MESH="$T/bin/fake-mesh"
for p in 0:a4 1:a8 2:ac 3:a0; do	# the radios as at the start (earlier sections removed some)
	mkdir -p "$T/net/bcawl${p%%:*}/phy80211"; echo "phy${p%%:*}" > "$T/net/bcawl${p%%:*}/phy80211/name"
	echo "00:00:5e:00:53:${p#*:}" > "$T/net/bcawl${p%%:*}/address"
done
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; printf 'repeater=multiap\ntrunk=1\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
l0=$(wc -l < "$T/l2log"); : > "$T/l2mesh"; : > "$T/meshlog"; apply
check "leaf: rc 0, uplink bcawl0 (gt-be98-l2), the network bridged on bhs, l2.conf trunk bhs" "0 uplink bcawl0 yes yes" \
	"$rc $(grep '^uplink' "$T/l2mesh") $(tail -n +$((l0 + 1)) "$T/l2log" | grep -q '^up brwifi1 bhs 1$' && echo yes || echo no) $(grep -q '^WIFI_TRUNK="bhs"$' "$T/run/gt-be98-wifi/l2.conf" && echo yes || echo no)"
check "leaf: the management address on the management VLAN's bridge (gt-be98-mesh mgmt brwifi1)" yes "$(grep -qx 'mgmt brwifi1' "$T/meshlog" && echo yes || echo no)"
check "leaf: the station is no repeater bridge port (repeaters empty), no mesh hook" "|0" "$(cat "$T/run/gt-be98-wifi/repeaters")|$(grep -c '^action' "$T/meshlog")"
# [sta4addr G-B1] carry=: a VLAN with no SSID crosses the leaf's trunk (a bridge with no BSS on bhs)
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; printf 'repeater=multiap\ntrunk=1\ncarry=20\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
l0=$(wc -l < "$T/l2log"); : > "$T/l2mesh"; : > "$T/meshlog"; apply
check "leaf carry=20: rc 0, the SSID network AND brwifi200020 bridged on bhs" "0 yes yes" \
	"$rc $(tail -n +$((l0 + 1)) "$T/l2log" | grep -q '^up brwifi1 bhs 1$' && echo yes || echo no) $(tail -n +$((l0 + 1)) "$T/l2log" | grep -q '^up brwifi200020 bhs 20$' && echo yes || echo no)"
check "leaf carry=20: the carry bridge is listed with its VLAN in l2.conf (netguard reads it)" yes \
	"$(grep -q '^WIFI_VLANS=".*brwifi200020:20' "$T/run/gt-be98-wifi/l2.conf" && echo yes || echo no)"
# a pure bridge leaf: no network= block, every VLAN carried, the management on a carry VLAN
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; sta; printf 'repeater=multiap\ntrunk=1\ncarry=10,20\nmgmt_vid=20\n'; } > "$T/nets"
l0=$(wc -l < "$T/l2log"); : > "$T/l2mesh"; : > "$T/meshlog"; apply
check "pure bridge leaf: rc 0, brwifi200010 and brwifi200020 on bhs, mgmt on brwifi200020" "0 yes yes yes" \
	"$rc $(tail -n +$((l0 + 1)) "$T/l2log" | grep -q '^up brwifi200010 bhs 10$' && echo yes || echo no) $(tail -n +$((l0 + 1)) "$T/l2log" | grep -q '^up brwifi200020 bhs 20$' && echo yes || echo no) $(grep -qx 'mgmt brwifi200020' "$T/meshlog" && echo yes || echo no)"
touch "$T/l2bhs"
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; net 1 a sae password1 "2g 5gl" 1; printf 'backhaul=5gl\nssid=mesh-bh\npassphrase=meshpass12\nleaf=02:00:00:00:00:0a\n'; } > "$T/nets"
l0=$(wc -l < "$T/l2log"); : > "$T/l2mesh"; : > "$T/meshlog"; apply
check "root: rc 0, the backhaul BSS bcawl0-1 added, the network on rnr0 again" "0 yes yes" \
	"$rc $(echo "$cmds" | grep -q 'bcawl0' && echo yes || echo no) $(tail -n +$((l0 + 1)) "$T/l2log" | grep -q '^up brwifi1 rnr0 1$' && echo yes || echo no)"
check "root: hostapd_cli -B -r -a gt-be98-mesh on the backhaul BSS, then sync; the former leaf's uplink forgotten" \
	"action -B -r -P $T/run/gt-be98-mesh-bcawl0-1.pid -p $T/run/hostapd -i bcawl0-1 -a $T/bin/fake-mesh|sync|uplink -" \
	"$(grep -E '^(action|sync)' "$T/meshlog" | tr '\n' '|')$(grep '^uplink' "$T/l2mesh")"
check "root: the backhaul BSS's accept_mac_file names gen/ (not gen.new/), the file holds the leaf" "accept_mac_file=$G/accept-bcawl0-1 02:00:00:00:00:0a" \
	"$(grep -h '^accept_mac_file=' "$G"/bss-bcawl0-1.conf) $(cat "$G/accept-bcawl0-1")"
rm -f "$T/l2bhs"; : > "$T/meshlog"; apply
check "root unchanged: the hook kept (not started again), synced" "0|sync" "$(grep -c '^action' "$T/meshlog")|$(tr '\n' '|' < "$T/meshlog" | sed 's/|$//')"
# hostapd died in this start: the hook never attaches. The start ends all the same (rc 1), leaves no hostapd_cli behind, and the next one attaches it
kill "$(cat "$T/run/gt-be98-mesh-bcawl0-1.pid")"; rm -f "$T/run/gt-be98-mesh-bcawl0-1.pid"; : > "$T/noattach"; t0=$(date +%s); export GT_BE98_MESH_WAIT=1; apply; unset GT_BE98_MESH_WAIT
check "root, no hostapd to attach to: rc 1 in under 8 s, the waiting hostapd_cli ended" "1 yes yes" \
	"$rc $([ $(($(date +%s) - t0)) -lt 8 ] && echo yes || echo no) $(p=$(cat "$T/noattach"); [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null && echo yes || echo no)"
rm -f "$T/noattach"; : > "$T/meshlog"; apply
check "... the next reload starts the hook" "0 1" "$rc $(grep -c '^action' "$T/meshlog")"
{ printf 'radio=5gl\nchannel=36\nwidth=80\n'; net 1 a sae password1 "2g 5gl" 1; } > "$T/nets"
p=$(cat "$T/run/gt-be98-mesh-bcawl0-1.pid"); : > "$T/meshlog"; apply
check "backhaul removed: its hook stopped (pid file gone, process gone)" "no no" \
	"$([ -f "$T/run/gt-be98-mesh-bcawl0-1.pid" ] && echo yes || echo no) $(kill -0 "$p" 2>/dev/null && echo yes || echo no)"
WIFI_L2=/usr/sbin/gt-be98-l2 WIFI_MESH=/nonexistent
(
	unset -f net_up net_prune
	. "${SVC:-$here/../src/init.d/gt-be98-wifi}"
	printf '#!/bin/sh\necho "$*" >> "%s/l2real"\n[ "$3" != brwifi99 ]\n' "$T" > "$T/bin/fake-l2"; chmod +x "$T/bin/fake-l2"
	WIFI_L2="$T/bin/fake-l2"; STATE="$T/l2state"; rm -rf "$STATE"; mkdir -p "$STATE"
	net_up brwifi1 rnr0 921; net_up brwifi2 rnr0 30; net_up brwifi1 rnr0 921
	net_up brwifi99 rnr0 99 && echo "99 recorded"
	echo "list $(tr '\n' ' ' < "$STATE/l2nets")"
	net_prune "brwifi2"
	echo "after $(tr '\n' ' ' < "$STATE/l2nets")"
) > "$T/l2real.out" 2>&1
check "net_up/net_prune: users recorded once, a refused bridge never, the unlisted let go" \
	"list brwifi1 brwifi2 |after brwifi2 |up wifi brwifi1 rnr0 921|up wifi brwifi2 rnr0 30|up wifi brwifi1 rnr0 921|up wifi brwifi99 rnr0 99|down wifi brwifi1|" \
	"$(grep -v '^$' "$T/l2real.out" | tr '\n' '|')$(tr '\n' '|' < "$T/l2real")"

# N. one network, several SSIDs (owner 11-23): the SSIDs of a VLAN share the
# network object's bridge (GT_BE98_NETWORKS, passed as -L), listed ONCE in
# WIFI_BRIDGES / WIFI_VLANS (check_vlans refuses a bridge twice) and brought
# up once; isolation per SSID (a mixed bridge: the isolated SSID's BSS
# netdevs in WIFI_ISOLATE_BSS, the bridge NOT in WIFI_ISOLATE); a bridge
# whose SSIDs are all isolated is isolated whole (the one-SSID behaviour)
(
	rm -rf "$T/run/gt-be98-wifi"; : > "$T/l2log"
	printf 'network=1 name=Default vlan=1\nnetwork=7 name=lan vlan=10 subnet= mode=vlan isolate=0 mgmt=1\nnetwork=8 name=g vlan=30\n' > "$T/objs"
	{ net 10 home psk2sae "correct horse battery" "2g 5gl" 10; net 11 kids psk2 kidspass123 2g 10; echo isolate=1
	  net 30 guest psk2 guestpass12 2g 30; echo isolate=1; net 31 guest2 psk2 guestpass13 5gl 30; echo isolate=1; } > "$T/nets"
	apply
	echo "rc $rc"
	grep -v '^#' "$T/run/gt-be98-wifi/l2.conf" | grep -v MCAST
	echo "ups $(grep -c '^up ' "$T/l2log") $(sed -n 's/^up //p' "$T/l2log" | tr '\n' ',')"
	grep '^bss ' "$G/plan" | awk '{ print $3, $5, $8 }'
	# control: no network objects -> the first SSID's bridges (brwifi10, brwifi30)
	rm -f "$T/objs"; : > "$T/l2log"; apply
	echo "ctl $(sed -n 's/^WIFI_VLANS=//p' "$T/run/gt-be98-wifi/l2.conf") $(sed -n 's/^up //p' "$T/l2log" | tr '\n' ',')"
) > "$T/shared.out" 2>&1
check "shared network: rc 0" "rc 0" "$(sed -n 1p "$T/shared.out")"
check "shared network: each network bridge once, isolation per SSID" \
	'WIFI_TRUNK="rnr0"|WIFI_VLANS="brwifi100007:10 brwifi100008:30"|WIFI_ISOLATE="brwifi100008"|WIFI_ISOLATE_BSS="bcawl3-1"|' \
	"$(sed -n '2,5p' "$T/shared.out" | tr '\n' '|')"
check "shared network: one gt-be98-l2 up per network bridge" "ups 2 brwifi100007 rnr0 10,brwifi100008 rnr0 30," "$(grep '^ups ' "$T/shared.out")"
check "shared network: the BSSes (ifname ssid bridge)" "bcawl3 10 brwifi100007|bcawl3-1 11 brwifi100007|bcawl3-2 30 brwifi100008|bcawl0 10 brwifi100007|bcawl0-1 31 brwifi100008|" \
	"$(grep '^bcawl' "$T/shared.out" | tr '\n' '|')"
check "control (no network objects): the first SSID's bridges, still once each" 'ctl "brwifi10:10 brwifi30:30" brwifi10 rnr0 10,brwifi30 rnr0 30,' "$(grep '^ctl ' "$T/shared.out")"

# ---- [MLO] the AP MLD (gt-be98-wifi-gen mld_ap=1; open-wifi ledger MLD-RADIO-RESTART, MLO-PROD2 19) ----
# the MLO build: 2.4 GHz, 5 GHz-high and 6 GHz on ONE wiphy (phy9), its radios listed by iw
for d in bcawl1 bcawl2 bcawl3; do echo phy9 > "$T/net/$d/phy80211/name"; done
printf '\tSupported wiphy radios:\n\t\t* Idx 0:\n\t\t\tFrequency Range: 2400 MHz - 2500 MHz\n\t\t* Idx 1:\n\t\t\tFrequency Range: 5470 MHz - 5895 MHz\n\t\t* Idx 2:\n\t\t\tFrequency Range: 5925 MHz - 7125 MHz\n\tSupported commands:\n' > "$T/iw-phy9"
mlo_nets() {
	printf 'country=FR\nradio=6g\nchannel=%s\nwidth=160\nradio=5gh\nchannel=100\nwidth=80\n' "${1:-37}"
	printf 'network=1\nssid=home\nsecurity=sae\npassphrase=password1\nbands=2g 5gl 5gh 6g\nvlan=10\nmld_ap=%s\n' "${2:-1}"
}
hap_down_all() { hap_daemon_stop > /dev/null 2>&1; rm -rf "$T/run/gt-be98-wifi/applied" "$T/run/gt-be98-wifi/mld" "$T/run/gt-be98-wifi/mld.applied" "$T/net/mld0" "$T/net/mld1" "$T"/state-*; : > "$T/daemon"; }
hap_down_all; rm -f "$T/slots"; : > "$T/seq"; : > "$T/iwlog"
mlo_nets > "$T/nets"; apply
check "MLO start: rc" 0 $rc
L6=$(awk '$1 == "mld" { print $3 }' "$G/plan")
check "MLO start: mld0 created with the 6 GHz link address and the radio mask of 6g + 5gh (radios 2 and 1)" "phy phy9 interface add mld0 type __ap addr $L6 radios 0x6" "$(grep 'mld0' "$T/iwlog")"
check "MLO start: mld0 created before the first radio is added" "iw add mld0" "$(grep -m1 -E '^(iw add mld0|hapd ADD)' "$T/seq")"
check "MLO start: the radios added MAP first (6g), then 2g, then 5gh, then 5gl; keyed by netdev on the shared wiphy" \
	"ADD bss_config=bcawl2:$G/hostapd-bcawl2.conf|ADD bss_config=bcawl3:$G/hostapd-bcawl3.conf|ADD bss_config=bcawl1:$G/hostapd-bcawl1.conf|ADD bss_config=phy0:$G/hostapd-bcawl0.conf|" \
	"$(grep '^ADD' "$T/cmds" | tr '\n' '|')"
check "MLO start: the MLD state recorded" "yes yes" "$([ -f "$T/run/gt-be98-wifi/mld" ] && echo yes || echo no) $([ -f "$T/run/gt-be98-wifi/mld.applied" ] && echo yes || echo no)"
: > "$T/daemon"; apply
check "MLO unchanged: no command, no restart" "|" "$(printf '%s' "$cmds" | tr '\n' ' ')|$(cat "$T/daemon")"
# a blocked client on it: one list per link, each pushed to its own socket (hostapd refuses it there: no MAC ACL offload for an AP MLD)
mkdir -p "$T/run/hostapd"; : > "$T/run/hostapd/mld0_link0"; : > "$T/run/hostapd/mld0_link1"
{ mlo_nets; echo block=$B1; } > "$T/nets"; apply; c0=$cmds; dn
check "MLO block: no BSS changed; pushed on both links, on the two plain BSSes and on the two placeholders (they have its password)" \
	"- bcawl0 DENY_ACL ADD_MAC $B1|bcawl1 DENY_ACL ADD_MAC $B1|bcawl2 DENY_ACL ADD_MAC $B1|bcawl3 DENY_ACL ADD_MAC $B1|mld0_link0 DENY_ACL ADD_MAC $B1|mld0_link1 DENY_ACL ADD_MAC $B1|" \
	"-$c0 $(echo "$dcmds" | tr '|' '\n' | LC_ALL=C sort | grep . | tr '\n' '|')"
mlo_nets > "$T/nets"; apply; dn
check "MLO unblock: taken off both links" 2 "$(echo "$dcmds" | tr '|' '\n' | grep -c "^mld0_link[01] DENY_ACL DEL_MAC $B1$")"
rm -f "$T"/denyl-* "$T/run/hostapd/mld0_link0" "$T/run/hostapd/mld0_link1"
{ mlo_nets; echo allow=$B1; } > "$T/nets"; apply; mkdir -p "$T/run/hostapd"; : > "$T/run/hostapd/mld0_link0"; : > "$T/run/hostapd/mld0_link1"; an
check "MLO allow: on both links, the two plain BSSes and the two placeholders" "bcawl0 bcawl1 bcawl2 bcawl3 mld0_link0 mld0_link1 " "$(echo "$acmds" | tr '|' '\n' | sed -n "s/ ACCEPT_ACL ADD_MAC $B1\$//p" | LC_ALL=C sort | tr '\n' ' ')"
hap_down_all; rm -f "$T"/allowl-* "$T/run/hostapd/mld0_link0" "$T/run/hostapd/mld0_link1"; mlo_nets > "$T/nets"; apply
# a link radio's change (6 GHz channel): the whole hostapd, the old one awaited, mld0 made again, the MAP first
: > "$T/daemon"; : > "$T/iwlog"; mlo_nets 53 > "$T/nets"; apply
check "MLO 6 GHz change: rc" 0 $rc
check "MLO 6 GHz change: hostapd stopped and started again (full restart)" "stop|start" "$(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//')"
check "MLO 6 GHz change: no per-radio REMOVE (a re-added link would get a new link id)" "0" "$(grep -c '^REMOVE' "$T/cmds")"
check "MLO 6 GHz change: mld0 deleted and created again" "dev mld0 del|phy phy9 interface add mld0 type __ap addr $L6 radios 0x6|" "$(grep mld0 "$T/iwlog" | tr '\n' '|')"
check "MLO 6 GHz change: MAP first again" "ADD bss_config=bcawl2:$G/hostapd-bcawl2.conf" "$(grep -m1 '^ADD' "$T/cmds")"
check "MLO stop waits for the old hostapd (TERM 30 s, an MLD exit takes 12-15 s)" "yes" "$(grep -q 'TERM/${HOSTAPD_STOP_WAIT:-30}/KILL/5' "${SVC:-$here/../src/init.d/gt-be98-wifi}" && echo yes || echo no)"
# a link radio that failed late (DISABLED): recorded first (the bounded retry, 30 s), then at the retry never
# restarted alone: hostapd whole instead
: > "$T/daemon"; echo DISABLED > "$T/state-bcawl1"; at 1000
check "MLO link radio DISABLED: the first time recorded, no restart yet" "0 " "$(grep -c '^REMOVE' "$T/cmds") $(cat "$T/daemon")"
at 1031; rm -f "$T/state-bcawl1"
check "MLO link radio DISABLED, retry due: no REMOVE of it alone; a full restart" "0 stop|start" "$(grep -c '^REMOVE' "$T/cmds") $(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//')"
check "MLO link radio DISABLED, retry due: said so (MLD-RADIO-RESTART)" "yes" "$(grep -q 'MLD-RADIO-RESTART' "$T/out" && echo yes || echo no)"
check "MLO link radio DISABLED, retry due: the MAP first again" "ADD bss_config=bcawl2:$G/hostapd-bcawl2.conf" "$(grep -m1 '^ADD' "$T/cmds")"
unset GT_BE98_NOW; rm -rf "$T/run/gt-be98-wifi/failed"
# MLO turned off: hostapd whole again, mld0 gone, no MLD state
: > "$T/daemon"; : > "$T/iwlog"; mlo_nets 53 0 > "$T/nets"; apply
check "MLO off: full restart, mld0 deleted, no MLD state" "stop|start dev mld0 del no no" \
	"$(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//') $(grep mld0 "$T/iwlog" | tr '\n' ' ' | sed 's/ $//') $([ -e "$T/net/mld0" ] && echo yes || echo no) $([ -f "$T/run/gt-be98-wifi/mld" ] && echo yes || echo no)"
: > "$T/daemon"; apply
check "MLO off, unchanged: no restart" "" "$(cat "$T/daemon")"
# several AP MLDs (gt-be98-wifi-gen: up to MLDMAX mld_ap=1 networks, mld0 mld1 ... in network id order):
# EVERY MLD made before the first radio (the driver provisions the MLD addresses in the radios' core-down
# window: an MLD made later is refused), each with its 6 GHz link address; a change of the MLD SET = the
# full restart (MLD-RADIO-RESTART), every recorded MLD deleted, the planned ones made again
mlo2_nets() { mlo_nets "$@"; printf 'network=2\nssid=two\nsecurity=sae\npassphrase=password2\nbands=5gh 6g\nvlan=20\nmld_ap=1\n'; }
hap_down_all; rm -f "$T/slots" "$T/run/gt-be98-wifi/mld.load"; : > "$T/seq"; : > "$T/iwlog"; : > "$T/daemon"
mlo2_nets > "$T/nets"; apply
check "2 MLDs start: rc 0 (network 2, bands 5gh 6g only: its bridge listed, net line)" "0 net 2 brwifi2 20 0" "$rc $(grep '^net 2 ' "$G/plan")"
A0=$(awk '$1 == "mld" && $2 == "mld0" { print $3 }' "$G/plan"); A1=$(awk '$1 == "mld" && $2 == "mld1" { print $3 }' "$G/plan")
check "2 MLDs start: two plan lines, distinct addresses, each = its 6 GHz link BSSID" "2 yes $A0 $A1" \
	"$(grep -c '^mld ' "$G/plan") $([ -n "$A0" ] && [ "$A0" != "$A1" ] && echo yes || echo no) $(awk '$1 == "bss" && $2 == "bcawl2" && $3 == "mld0" { print $7 }' "$G/plan") $(awk '$1 == "bss" && $2 == "bcawl2" && $3 == "mld1" { print $7 }' "$G/plan")"
check "2 MLDs start: mld0 then mld1 made, each with its own address and the radio mask of 6g + 5gh" \
	"phy phy9 interface add mld0 type __ap addr $A0 radios 0x6|phy phy9 interface add mld1 type __ap addr $A1 radios 0x6|" "$(grep 'interface add mld' "$T/iwlog" | tr '\n' '|')"
check "2 MLDs start: both made before the first radio is added" "iw add mld0|iw add mld1|hapd ADD bss_config=bcawl2:$G/hostapd-bcawl2.conf|" \
	"$(grep -m3 -E '^(iw add mld|hapd ADD)' "$T/seq" | tr '\n' '|')"
check "2 MLDs start: both recorded (mld, mld.applied, the load's addresses)" "mld0 mld1 |yes|$A0 $A1 " \
	"$(cut -d' ' -f1 "$T/run/gt-be98-wifi/mld" | tr '\n' ' ')|$([ -f "$T/run/gt-be98-wifi/mld.applied" ] && echo yes || echo no)|$(tr '\n' ' ' < "$T/run/gt-be98-wifi/mld.load")"
check "2 MLDs: each link radio config carries bss=mld0 then bss=mld1" "bss=mld0 bss=mld1 |bss=mld0 bss=mld1 " \
	"$(grep '^bss=mld' "$G/hostapd-bcawl2.conf" | tr '\n' ' ')|$(grep '^bss=mld' "$G/hostapd-bcawl1.conf" | tr '\n' ' ')"
: > "$T/daemon"; apply
check "2 MLDs unchanged: no restart" "0 " "$rc $(cat "$T/daemon")"
# a lost MLD interface (mld1 only): the full restart, both made again
rm -rf "$T/net/mld1"; : > "$T/daemon"; : > "$T/iwlog"; apply
check "2 MLDs, mld1 lost: full restart, both made again" "stop|start 2" \
	"$(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//') $(grep -c 'interface add mld' "$T/iwlog")"
# the MLD set 2 -> 1: full restart, BOTH deleted, mld0 made again; mld1 gone with no state
: > "$T/daemon"; : > "$T/iwlog"; mlo_nets > "$T/nets"; apply
check "MLD set 2 -> 1: full restart, mld0 and mld1 deleted, mld0 made again, mld1 gone" \
	"0 stop|start dev mld0 del|dev mld1 del|phy phy9 interface add mld0 type __ap addr $A0 radios 0x6| no mld0" \
	"$rc $(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//') $(grep mld "$T/iwlog" | tr '\n' '|') $([ -e "$T/net/mld1" ] && echo yes || echo no) $(cut -d' ' -f1 "$T/run/gt-be98-wifi/mld" | tr '\n' ' ' | sed 's/ $//')"
# the MLD set 1 -> 2: full restart, both made
: > "$T/daemon"; : > "$T/iwlog"; mlo2_nets > "$T/nets"; apply
check "MLD set 1 -> 2: full restart, mld0 and mld1 made" "0 stop|start 2" \
	"$rc $(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//') $(grep -c 'interface add mld' "$T/iwlog")"
rm -f "$T/run/gt-be98-wifi/mld.load"; hap_down_all; rm -f "$T/slots"
# isolation (gt-be98-wifi-isolate-test.sh runs it down to the port flags): an MLO network alone on its bridge
# is isolated whole; on a bridge shared with an open SSID its netdevs are listed, its AP MLD once among them
# (the bss lines of mld0 name the link network 100001, not network 1)
{ mlo_nets; echo isolate=1; } > "$T/nets"; apply
check "MLO network isolated, alone on its bridge: the bridge whole" '0 "brwifi1" ""' \
	"$rc $(sed -n 's/^WIFI_ISOLATE=//p' "$T/run/gt-be98-wifi/l2.conf") $(sed -n 's/^WIFI_ISOLATE_BSS=//p' "$T/run/gt-be98-wifi/l2.conf")"
{ mlo_nets; echo isolate=1; net 5 open sae password5 2g 10; } > "$T/nets"; apply
check "MLO network isolated on a shared bridge: its plain BSSes, the placeholders and mld0, once" '0 "" "bcawl3 bcawl0 bcawl1 mld0 bcawl2"' \
	"$rc $(sed -n 's/^WIFI_ISOLATE=//p' "$T/run/gt-be98-wifi/l2.conf") $(sed -n 's/^WIFI_ISOLATE_BSS=//p' "$T/run/gt-be98-wifi/l2.conf")"
rm -f "$T/run/gt-be98-wifi/mld.load"; hap_down_all; rm -f "$T/slots"
# MLO-STALE-MLD-DELETE-TRAP: the last AP MLD of a module load gone -> the module reloaded (stop with
# it unloaded, then start), once; any other MLO change keeps the reload. Module fakes: $T/loaded, $T/modlog
wifi_loaded() { [ -f "$T/loaded" ]; }
rmmod() { echo "rmmod $*" >> "$T/modlog"; rm -f "$T/loaded"; }
modprobe() { echo "modprobe $1" >> "$T/modlog"; touch "$T/loaded"; }
WIFI_ARGS=	# the conf.d default
hap_down_all; rm -f "$T/slots" "$T/run/gt-be98-wifi/mld.load"; touch "$T/loaded"; : > "$T/modlog"; : > "$T/out"
mlo_nets > "$T/nets"; RCS=started; rc reload
L6=$(awk '$1 == "mld" { print $3 }' "$G/plan")
check "MLD-STALE: an MLO reload: rc 0, the MLD address recorded for the load, no module reload" "0 started|$L6|" "$RC|$(cat "$T/run/gt-be98-wifi/mld.load" 2>/dev/null)|$(cat "$T/modlog")"
: > "$T/daemon"; mlo_nets 53 > "$T/nets"; rc reload
check "MLD-STALE: an MLO change (6 GHz channel): the MLD-RADIO-RESTART reload, no module reload" "0 started|stop start|" "$RC|$(cut -d' ' -f1 "$T/daemon" | tr '\n' ' ' | sed 's/ $//')|$(cat "$T/modlog")"
mlo_nets 53 0 > "$T/nets"; : > "$T/out"; rc reload
check "MLD-STALE: the last MLO network gone: the module reloaded (rmmod, modprobe), said, record cleared" "0 started|rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|yes|no" \
	"$RC|$(tr '\n' '|' < "$T/modlog")$(grep -q 'the last MLO network is gone: reloading the Wi-Fi module' "$T/out" && echo yes || echo no)|$([ -s "$T/run/gt-be98-wifi/mld.load" ] && echo yes || echo no)"
check "MLD-STALE: the reload's own stop unloads the module (start finds it unloaded)" "no" "$(grep -q 'the loaded Wi-Fi module held an AP MLD' "$T/out" && echo yes || echo no)"
check "MLD-STALE: after the module reload hostapd runs the plain list, no mld0" "yes no" "$(hap_running && echo yes || echo no) $([ -e "$T/net/mld0" ] && echo yes || echo no)"
: > "$T/modlog"; rc reload
check "MLD-STALE: the next reload (no MLD): no module reload (once only)" "0 started|" "$RC|$(cat "$T/modlog")"
: > "$T/modlog"; printf 'network=5
ssid=other
security=psk2
passphrase=password5
bands=5gl
vlan=15
' > "$T/nets"; rc reload
check "MLD-STALE: a plain change without any MLD this load: no module reload" "0 started|" "$RC|$(cat "$T/modlog")"
# a stop that kept the module loaded (WIFI_UNLOAD_ON_STOP=no), the MLO network deleted meanwhile: start unloads it first
mlo_nets > "$T/nets"; rc reload; rc stop
mlo_nets 37 0 > "$T/nets"; : > "$T/modlog"; : > "$T/out"; rc start
check "MLD-STALE: start with a module that held an MLD the list no longer has: unloaded, loaded, record cleared" "0 started|rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|no" \
	"$RC|$(tr '\n' '|' < "$T/modlog")$([ -s "$T/run/gt-be98-wifi/mld.load" ] && echo yes || echo no)"
mlo_nets > "$T/nets"; rc reload; rc stop; : > "$T/modlog"; rc start
check "MLD-STALE control: start with the MLO network still listed: no unload" "0 started|" "$RC|$(cat "$T/modlog")"
# the address rule reaches the generator (-Z): a plain 6 GHz network never takes a recorded MLD address
rc stop; hap_down_all; rm -f "$T/slots" "$T/run/gt-be98-wifi/mld.load"
printf 'country=FR\nnetwork=2\nssid=plain\nsecurity=sae\npassphrase=password2\nbands=6g\nvlan=12\nnetwork=3\nssid=next\nsecurity=sae\npassphrase=password3\nbands=6g\nvlan=13\n' > "$T/nets"; apply
ZB=$(awk '$1 == "bss" && $2 == "bcawl2" && $3 == "bcawl2-1" { print $7 }' "$G/plan")
hap_down_all; rm -f "$T/slots"; echo "$ZB" > "$T/run/gt-be98-wifi/mld.load"; apply
check "MLD-STALE: the service passes the recorded MLD addresses (-Z): no BSS on $ZB" "0 no" "$rc $(awk -v a="$ZB" '$1 == "bss" && $7 == a' "$G/plan" | grep -q . && echo yes || echo no)"
rm -f "$T/run/gt-be98-wifi/mld.load"; hap_down_all
# RESTORE-LAST-GOOD on the MLO build: a link radio's new settings fail -> the whole hostapd, the plan's
# own MLD, both links on their previous settings (an unchanged link as wanted); never across an MLD change
GD="$T/run/gt-be98-wifi/good"; PV="$T/run/gt-be98-wifi/previous"
rm -rf "$GD" "$PV" "$T/run/gt-be98-wifi/cand" "$T/slots" "$T/fail"; touch "$T/loaded"; : > "$T/modlog"
mlo_nets > "$T/nets"; apply; apply
L6=$(awk '$1 == "mld" { print $3 }' "$G/plan")
check "MLO RLG control: rc 0, good copies of both links with the MLD line" "0 yes yes" \
	"$rc $([ -f "$GD/bcawl2/mld" ] && echo yes || echo no) $([ -f "$GD/bcawl1/mld" ] && echo yes || echo no)"
: > "$T/daemon"; : > "$T/iwlog"; : > "$T/seq"; echo '/gen/hostapd-bcawl2' > "$T/fail"; mlo_nets 53 > "$T/nets"; apply
check "MLO RLG 6 GHz new settings refused: rc 1, two full restarts (the MLD change, then the restore)" "1 stop|start|stop|start" \
	"$rc $(cut -d' ' -f1 "$T/daemon" | tr '\n' '|' | sed 's/|$//')"
check "MLO RLG: mld0 made again with the same address, the MAP first on its previous settings, the unchanged 5gh link as wanted" \
	"phy phy9 interface add mld0 type __ap addr $L6 radios 0x6|ADD bss_config=bcawl2:$GD/bcawl2/hostapd-bcawl2.conf|ADD bss_config=bcawl1:$G/hostapd-bcawl1.conf" \
	"$(grep 'interface add mld0' "$T/iwlog" | tail -n1)|$(awk '/^iw add mld0/ { l = "" ; next } /^hapd ADD bss_config=bcawl[12]:/ { sub(/^hapd /, ""); l = l (l == "" ? "" : "|") $0 } END { print l }' "$T/seq")"
check "MLO RLG: a record for the 6 GHz link only (ADD-FAILED, the saved channel 53)" "yes no yes" \
	"$([ -f "$PV/bcawl2" ] && echo yes || echo no) $([ -f "$PV/bcawl1" ] && echo yes || echo no) $(grep -q '^saved=country=FR channel=53 width=160$' "$PV/bcawl2" && echo yes || echo no)"
check "MLO RLG: no automatic retry for an AP MLD link, the record says why" "retry=skipped retry_at= 1" \
	"$(grep -E '^retry(_at)?=' "$PV/bcawl2" | tr '\n' ' ')$(grep -c '^retry_note=an AP MLD link radio: no automatic retry (it would restart the whole hostapd and drop the clients on the MLD)' "$PV/bcawl2")"
: > "$T/daemon"; GT_BE98_NOW=$(( $(grep '^since=' "$PV/bcawl2" | cut -d= -f2) + 700 )) apply
check "MLO RLG: 700 s later: no retry, no restart" "-|" "-$cmds|$(cat "$T/daemon")"
: > "$T/daemon"; apply
check "MLO RLG: the next apply: no restart, no command, rc 0 (a standing condition)" "0 -|" "$rc -$cmds|$(cat "$T/daemon")"
: > "$T/daemon"; rm -f "$T/fail"; mlo_nets > "$T/nets"; apply
check "MLO RLG revert: rc 0, the record gone" "0 no" "$rc $([ -f "$PV/bcawl2" ] && echo yes || echo no)"
apply; apply
# the lab fault hook on an MLD link: a line both its saved and its previous settings hold; only the saved ones
# hooked, so the links come back on their previous settings (the hook never touches a restore)
WIFI_FAULT_FILE="$T/fault" GT_BE98_RELEASE_FILE="$T/release"; export WIFI_FAULT_FILE GT_BE98_RELEASE_FILE
echo 'release-mode no' > "$T/release"; echo 'bcawl2 hw_mode=a' > "$T/fault"; mlo_nets 53 > "$T/nets"; apply
check "MLO RLG hook: the 6 GHz link's saved settings hooked, its previous settings put back unhooked, running" "1 yes 0 yes" \
	"$rc $([ -f "$PV/bcawl2" ] && echo yes || echo no) $(cat "$GD"/bcawl2/*.conf | grep -c gt_be98_fault_injected) $(hapd | grep -qw bcawl2 && echo yes || echo no)"
rm -f "$T/fault" "$T/release"; unset WIFI_FAULT_FILE GT_BE98_RELEASE_FILE; mlo_nets > "$T/nets"; apply; apply
# the FIRST save after a start (no reload in between that saw the radios run): they have settings to go back to
hap_down_all; rm -rf "$GD" "$PV" "$T/run/gt-be98-wifi/cand" "$T/run/gt-be98-wifi/failed"; mlo_nets > "$T/nets"; apply
echo '/gen/hostapd-bcawl2' > "$T/fail"; mlo_nets 53 > "$T/nets"; apply
check "MLO RLG: a refused first save after a start: the previous settings run" "1 yes yes" \
	"$rc $([ -f "$PV/bcawl2" ] && echo yes || echo no) $(hapd | grep -qw bcawl2 && echo yes || echo no)"
rm -f "$T/fail"; mlo_nets > "$T/nets"; apply; apply
# neither the saved nor the previous settings start: a record, so that somebody tries again
echo 'hostapd-bcawl2' > "$T/fail"; mlo_nets 53 > "$T/nets"; apply
check "MLO RLG: both refused: a failure record with a retry time, no previous record" "1 no 1 1" \
	"$rc $([ -f "$PV/bcawl2" ] && echo yes || echo no) $(grep -c '^next=[1-9]' "$T/run/gt-be98-wifi/failed/bcawl2" 2>/dev/null) $(grep -c '^given_up=0' "$T/run/gt-be98-wifi/failed/bcawl2" 2>/dev/null)"
rm -f "$T/fail"; mlo_nets > "$T/nets"; apply; apply
# RC16 interaction: the last MLO network deleted (the module reloaded) and the 5 GHz-high radio's new
# settings refused: its previous settings carried the MLD, so they are NOT put back (no MLD re-made)
echo '/gen/hostapd-bcawl1' > "$T/fail"; mlo_nets 37 0 > "$T/nets"; RCS=started; : > "$T/modlog"; : > "$T/iwlog"; rc reload
check "MLO RLG x MLD-STALE: module reloaded; 5gh refused: a failed record, no previous record, no mld0 made" \
	"rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|yes no 0" \
	"$(tr '\n' '|' < "$T/modlog")$([ -f "$T/run/gt-be98-wifi/failed/bcawl1" ] && echo yes || echo no) $([ -f "$PV/bcawl1" ] && echo yes || echo no) $(grep -c 'interface add mld0' "$T/iwlog")"
rm -f "$T/fail"; rc stop; rm -rf "$GD" "$PV"
rm -f "$T/run/gt-be98-wifi/mld.load"; hap_down_all
# [MLO-3LINK-2G4] mld_2g=1: the member file written before the module load, the record 3, a reload of the
# module when the set changes (the firmware fixes it per load), the file removed and 2 again when it goes
rc stop; : > "$T/modlog"; : > "$T/out"; rm -f "$T/loaded" "$MLO_MEMBERS_FILE"
{ mlo_nets; printf 'mld_2g=1
'; } > "$T/nets"; rc start
check "3LINK: start with mld_2g=1: member file '-1 1 0 2' before the load, record 3" "modprobe bca_pcie_ipc|wl_mlo_config=-1 1 0 2|3" \
	"$(tr '\n' '|' < "$T/modlog")$(cat "$MLO_MEMBERS_FILE" 2>/dev/null)|$(cat "$T/run/gt-be98-wifi/mlo.members" 2>/dev/null)"
: > "$T/modlog"; rc reload
check "3LINK: an unchanged reload: no module reload" "0 started|" "$RC|$(cat "$T/modlog")"
mlo_nets > "$T/nets"; : > "$T/modlog"; : > "$T/out"; rc reload
check "3LINK: mld_2g gone: the module reloaded, said, file removed, record 2" "0 started|rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|yes|no|2" \
	"$RC|$(tr '\n' '|' < "$T/modlog")$(grep -q "the MLO group's members change (mld_2g): reloading the Wi-Fi module" "$T/out" && echo yes || echo no)|$([ -e "$MLO_MEMBERS_FILE" ] && echo yes || echo no)|$(cat "$T/run/gt-be98-wifi/mlo.members" 2>/dev/null)"
{ mlo_nets; printf 'mld_2g=1
'; } > "$T/nets"; : > "$T/modlog"; rc reload
check "3LINK: mld_2g back: the module reloaded with the file, record 3" "0 started|rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|yes|3" \
	"$RC|$(tr '\n' '|' < "$T/modlog")$([ -s "$MLO_MEMBERS_FILE" ] && echo yes || echo no)|$(cat "$T/run/gt-be98-wifi/mlo.members" 2>/dev/null)"
# a module loaded without this service's record ran without the file: 2 members
rc stop; rm -f "$T/run/gt-be98-wifi/mlo.members"; touch "$T/loaded"; : > "$T/modlog"; : > "$T/out"
{ mlo_nets; printf 'mld_2g=1
'; } > "$T/nets"; rc start
check "3LINK: start on a module loaded without a record (2 members), mld_2g=1: unloaded and loaded with the file" "rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|3" \
	"$(tr '\n' '|' < "$T/modlog")$(cat "$T/run/gt-be98-wifi/mlo.members" 2>/dev/null)"
rc stop; rm -f "$MLO_MEMBERS_FILE" "$T/run/gt-be98-wifi/mlo.members"; hap_down_all
# [STA-MLO-MEMBER] an MLO image carries the single-radio build too: it is loaded for a list without an AP
# MLD (a station on 5gh/6g finds networks there), the MLO build for a list with one; a list that moves across
# that line reloads the module. Fakes: srcversion SINGLE (KO_SINGLE) / MLO (modprobe)
KO_SINGLE="$T/single.ko"; SYSMOD="$T/sysmod"; : > "$KO_SINGLE"; mkdir -p "$SYSMOD/bca_pcie_ipc"
modinfo() { [ "$1 $2 $3" = "-F srcversion $KO_SINGLE" ] && echo SINGLE; return 0; }
insmod() { echo "insmod $1" >> "$T/modlog"; touch "$T/loaded"; echo SINGLE > "$SYSMOD/bca_pcie_ipc/srcversion"; }
modprobe() { echo "modprobe $1" >> "$T/modlog"; touch "$T/loaded"; echo MLO > "$SYSMOD/bca_pcie_ipc/srcversion"; }
rc stop; echo MLO > "$SYSMOD/bca_pcie_ipc/srcversion"; touch "$T/loaded"
printf 'network=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=5gl\nvlan=10\n' > "$T/nets"; : > "$T/modlog"; : > "$T/out"; rc start
check "KO choice: start, the MLO build loaded, no AP MLD in the list: unloaded, the single-radio build loaded (insmod), said" \
	"0 started|rmmod bca_pcie_ipc|insmod $KO_SINGLE|yes" "$RC|$(tr '\n' '|' < "$T/modlog")$(grep -q 'not the build the network list needs' "$T/out" && echo yes || echo no)"
: > "$T/modlog"; rc reload
check "KO choice: a reload, same list: no module change" "0 started|" "$RC|$(cat "$T/modlog")"
mlo_nets > "$T/nets"; : > "$T/modlog"; : > "$T/out"; rc reload
check "KO choice: an AP MLD added: the module reloaded as the MLO build (modprobe), said" \
	"0 started|rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|yes" "$RC|$(tr '\n' '|' < "$T/modlog")$(grep -q 'needs the other Wi-Fi module build' "$T/out" && echo yes || echo no)"
: > "$T/modlog"; rc reload
check "KO choice: the MLO list again: no module change" "0 started|" "$RC|$(cat "$T/modlog")"
# [KO-LIST-PATH] as on the box: WIFI_NETWORKS only in the -ap file (the web UI's), unset in each fresh service run
# (start/reload decide the build before apply_hostapd's ap_override has read it): q623/q624 kept the single build.
# Scored on the module calls only (this minimal -ap file resets the harness's other -ap settings: rc 2 is not under test)
SAVE_NETS=$WIFI_NETWORKS; printf 'WIFI_NETWORKS="%s"\n' "$T/nets" > "$T/ap-conf"; WIFI_AP_CONF="$T/ap-conf"
printf 'network=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=5gl\nvlan=10\n' > "$T/nets"; unset WIFI_NETWORKS; : > "$T/modlog"; rc reload
check "KO-LIST-PATH: no AP MLD, list path only in the -ap file: the single-radio build loaded" "rmmod bca_pcie_ipc|insmod $KO_SINGLE|" "$(tr '\n' '|' < "$T/modlog")"
mlo_nets > "$T/nets"; unset WIFI_NETWORKS; : > "$T/modlog"; rc reload
check "KO-LIST-PATH: an AP MLD added, list path only in the -ap file: reloaded as the MLO build (modprobe)" "rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|" "$(tr '\n' '|' < "$T/modlog")"
unset WIFI_NETWORKS; check "KO-LIST-PATH: mlo_members_want reads the -ap file's list (2 for mld_ap=1 without mld_2g)" "2" "$(mlo_members_want)"
mlo_nets | sed 's/^mld_ap=1$/mld_ap=1\nmld_2g=1/' > "$T/nets"; unset WIFI_NETWORKS
check "KO-LIST-PATH: mlo_members_want reads the -ap file's list (3 with mld_2g=1)" "3" "$(mlo_members_want)"
# [MLD-STALE-LIST-PATH] mld_stale renders the list as apply will (the -ap file's path, ap_override): on the box (q48, 12-21)
# every web UI add beside an AP MLD read "the last MLO network is gone" and reloaded the Wi-Fi module: with WIFI_NETWORKS
# empty (conf.d: WIFI_NETWORKS= set but empty, as here) the render had no list at all. Scored on mld_stale itself, the MLD of this load recorded as on the box.
echo "02:00:00:00:00:01" > "$T/run/gt-be98-wifi/mld.load"
{ mlo_nets; printf 'network=2\nssid=guest\nsecurity=psk2\npassphrase=password2\nbands=2g 5gl\nvlan=20\n'; } > "$T/nets"; WIFI_NETWORKS=
check "MLD-STALE-LIST-PATH: a plain network added beside the AP MLD, list path only in the -ap file: not stale (no module reload)" "1" "$(mld_stale; echo $?)"
{ mlo_nets 37 0; printf 'network=2\nssid=guest\nsecurity=psk2\npassphrase=password2\nbands=2g 5gl\nvlan=20\n'; } > "$T/nets"; WIFI_NETWORKS=
check "MLD-STALE-LIST-PATH control: the MLD deleted, list path only in the -ap file: stale" "0" "$(mld_stale; echo $?)"
rm -f "$T/run/gt-be98-wifi/mld.load"
WIFI_NETWORKS=$SAVE_NETS; WIFI_AP_CONF=/nonexistent/gt-be98-wifi-ap
# [KO-IDENT] as on the box: no srcversion at all (no MODULE_SRCVERSION_ALL, no MODULE_VERSION); the loaded module
# is known by its GNU build-id note (sysfs notes), found among the module file's bytes (q626: srcversion read
# empty on both sides, ko_mismatch never fired and the single-radio build stayed loaded for an AP MLD)
printf 'xxSINGLE-BUILD-IDxx' > "$KO_SINGLE"; mkdir -p "$SYSMOD/bca_pcie_ipc/notes"
modinfo() { return 0; }
insmod() { echo "insmod $1" >> "$T/modlog"; touch "$T/loaded"; printf 'SINGLE-BUILD-ID' > "$SYSMOD/bca_pcie_ipc/notes/.note.gnu.build-id"; }
modprobe() { echo "modprobe $1" >> "$T/modlog"; touch "$T/loaded"; printf 'MLO-BUILD-ID' > "$SYSMOD/bca_pcie_ipc/notes/.note.gnu.build-id"; }
rm -f "$SYSMOD/bca_pcie_ipc/srcversion"; printf 'MLO-BUILD-ID' > "$SYSMOD/bca_pcie_ipc/notes/.note.gnu.build-id"
printf 'network=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=5gl\nvlan=10\n' > "$T/nets"; : > "$T/modlog"; rc reload
check "KO-IDENT: no srcversion, MLO build loaded (its note), no AP MLD: the single-radio build loaded" "rmmod bca_pcie_ipc|insmod $KO_SINGLE|" "$(tr '\n' '|' < "$T/modlog")"
: > "$T/modlog"; rc reload
check "KO-IDENT: same list, the single build's note in KO_SINGLE: no module change" "" "$(tr '\n' '|' < "$T/modlog")"
mlo_nets > "$T/nets"; : > "$T/modlog"; : > "$T/out"; rc reload
check "KO-IDENT: an AP MLD added on the single build (no srcversion): reloaded as the MLO build, said" "rmmod bca_pcie_ipc|modprobe bca_pcie_ipc|yes" \
	"$(tr '\n' '|' < "$T/modlog")$(grep -q 'needs the other Wi-Fi module build' "$T/out" && echo yes || echo no)"
: > "$T/modlog"; rc reload
check "KO-IDENT: the MLO list again: no module change" "" "$(tr '\n' '|' < "$T/modlog")"
rm -rf "$SYSMOD/bca_pcie_ipc/notes"; : > "$KO_SINGLE"; echo MLO > "$SYSMOD/bca_pcie_ipc/srcversion"	# the [STA-MLO-MEMBER] fakes back
modinfo() { [ "$1 $2 $3" = "-F srcversion $KO_SINGLE" ] && echo SINGLE; return 0; }
insmod() { echo "insmod $1" >> "$T/modlog"; touch "$T/loaded"; echo SINGLE > "$SYSMOD/bca_pcie_ipc/srcversion"; }
modprobe() { echo "modprobe $1" >> "$T/modlog"; touch "$T/loaded"; echo MLO > "$SYSMOD/bca_pcie_ipc/srcversion"; }
rc stop; WIFI_KO="$T/own.ko"; : > "$T/modlog"; printf 'network=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=5gl\nvlan=10\n' > "$T/nets"; rm -f "$T/loaded"; rc start
check "KO choice: WIFI_KO (conf.d) overrides both builds" "insmod $T/own.ko|" "$(tr '\n' '|' < "$T/modlog")"
# [BENCH STA-MLO] conf.d WIFI_BENCH_STA_MLO: the TEST module loaded instead of every build, the generator run with -W
rc stop; unset WIFI_KO; WIFI_BENCH_STA_MLO="$T/stamlo.ko"; : > "$WIFI_BENCH_STA_MLO"; rm -f "$T/loaded"; : > "$T/modlog"; : > "$T/out"
printf 'station=6g\nssid=up\nsecurity=sae\npassphrase=password9\nnetwork=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=5gl\nvlan=10\n' > "$T/nets"; rc start
check "BENCH STA-MLO: the TEST module loaded (insmod), the generator said -W" "insmod $T/stamlo.ko|yes" \
	"$(tr '\n' '|' < "$T/modlog")$(grep -q 'BENCH station MLO (-W)' "$T/out" && echo yes || echo no)"
rm -f "$WIFI_BENCH_STA_MLO"; rc stop; rm -f "$T/loaded"; : > "$T/modlog"; : > "$T/out"; rc start
check "BENCH STA-MLO: the file missing: ignored, warned, no -W" "yes|no" \
	"$(grep -q 'WIFI_BENCH_STA_MLO .*no such file' "$T/out" && echo yes || echo no)|$(grep -q 'BENCH station MLO (-W)' "$T/out" && echo yes || echo no)"
unset WIFI_BENCH_STA_MLO
rc stop; unset WIFI_KO; unset -f modinfo insmod; KO_SINGLE="$T/none.ko"; rm -rf "$SYSMOD"
rm -f "$T/run/gt-be98-wifi/mld.load"; hap_down_all
wifi_loaded() { return 0; }; unset -f rmmod modprobe 2>/dev/null; rm -f "$T/loaded"
# the MLO build's member radios (MLO-PROD2 20): every member netdev set up after the apply, configured or not
hap_down_all; : > "$T/iplog"
printf 'network=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=5gl\nvlan=10\n' > "$T/nets"; apply
check "MLO build, no network on 6g/5gh/2g: rc 0, each member netdev set up (6g, 5gh), 2g not (no member, MLO-TWO-MEMBERS)" "0 dev bcawl2 up|dev bcawl1 up|" \
	"$rc $(grep -E '^link set dev bcawl[123] up$' "$T/iplog" | sed 's/^link set //' | tr '\n' '|')"
# a member radio is never a monitor on the MLO build (the generator refuses it: its netdev must stay up)
hap_down_all; : > "$T/iwlog"
printf 'radio=6g\nmonitor=1\nchannel=37\nnetwork=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=5gl\nvlan=10\n' > "$T/nets"; apply
check "MLO build monitor on 6g: refused (no monitor created)" "1 0" "$rc $(grep -c 'type monitor' "$T/iwlog")"
# a monitor on the multi-radio wiphy names its radio (radios <mask>): 5gl, not a member
echo phy9 > "$T/net/bcawl0/phy80211/name"
printf '\tSupported wiphy radios:\n\t\t* Idx 0:\n\t\t\tFrequency Range: 2400 MHz - 2500 MHz\n\t\t* Idx 1:\n\t\t\tFrequency Range: 5470 MHz - 5895 MHz\n\t\t* Idx 2:\n\t\t\tFrequency Range: 5925 MHz - 7125 MHz\n\t\t* Idx 3:\n\t\t\tFrequency Range: 5150 MHz - 5350 MHz\n\tSupported commands:\n' > "$T/iw-phy9"
hap_down_all; : > "$T/iwlog"
printf 'radio=5gl\nmonitor=1\nchannel=36\nnetwork=1\nssid=home\nsecurity=psk2\npassphrase=password1\nbands=2g\nvlan=10\n' > "$T/nets"; apply
check "MLO build monitor: created with radios = the radio holding 5180 MHz (radio 3)" "phy phy9 interface add bcawl0mon type monitor radios 0x8" "$(grep 'type monitor' "$T/iwlog")"
hap_down_all; mon_prune "" > /dev/null 2>&1
for p in 0 1 2 3; do echo "phy$p" > "$T/net/bcawl$p/phy80211/name"; done
rm -f "$T/iw-phy9"

# RT-BE86U first-boot default (board/rt-be86u): one radio, 5gl=bcawl1, the
# client bridge (station 4-address on network 1's bridge). No error and no
# warning, scanning (no ssid) and joined; no other radio touched.
# [BOARD-GATE] a GT-BE98 image (no board line) with the RT-BE86U's radio set: the
# generator refuses the absent radios, as RC did (no plan, rc 1)
B86=$here/../src/board/rt-be86u
cp "$B86/gt-be98-networks.conf" "$T/objs"
WIFI_RADIO_DEVS="5gl=bcawl1"
rm -f "$T"/assoc-* "$T"/freq-*
printf 'release=x\n' > "$T/release86"; export GT_BE98_RELEASE_FILE="$T/release86"
cp "$B86/networks.conf" "$T/nets"; : > "$T/stalog"; : > "$T/brlog"; apply
check "GT-BE98 (no board line) with WIFI_RADIO_DEVS=5gl=bcawl1: the generator refuses the three absent radios 2g, 5gh, 6g (RC behaviour)" \
	"3" "$(grep -c 'no netdev for radio' "$T/out")"
# the RT-BE86U: its release file's board line
printf 'release=x\nboard RT-BE86U\n' > "$T/release86"
rm -f "$T"/assoc-* "$T"/freq-*
cp "$B86/networks.conf" "$T/nets"; : > "$T/stalog"; : > "$T/brlog"; apply
check "RT-BE86U default (no ssid): rc 0, no error or warning, the station on bcawl1, no AP" \
	"0 0 bcawl1 -" \
	"$rc $(grep -c '^  [E!] ' "$T/out") $(cat "$T/run/gt-be98-wifi/stations") -$(hapd | tr '\n' ' ')"
check "RT-BE86U default: the station 4-address on network 1's bridge (repeaters, plan)" "bcawl1 brwifi100001|bcawl1 brwifi100001" \
	"$(cat "$T/run/gt-be98-wifi/repeaters")|$(grep '^repeater ' "$G/plan" | cut -d' ' -f2,4)"
{ cat "$B86/networks.conf"; printf 'ssid=Upstream\nsecurity=psk2sae\npassphrase=correcthorse1\n'; } > "$T/nets"
apply
check "RT-BE86U default + upstream set: rc 0, no error or warning, SAE+PSK on the station" "0 0 1" \
	"$rc $(grep -c '^  [E!] ' "$T/out") $(grep -c '^	key_mgmt=WPA-PSK SAE$' "$G/sta-bcawl1.conf")"
check "RT-BE86U: no other radio in the plan (2g, 5gh, 6g absent, nothing on bcawl0/2/3)" "0" \
	"$(grep -cE 'bcawl[023]' "$G/plan")"
unset WIFI_RADIO_DEVS GT_BE98_RELEASE_FILE; rm -f "$T/release86"
# ---- rate limits (network rate_down/rate_up/rate_sta -> plan rate/ratesta -> tc, rate_apply) ----
hap_down_all; : > "$T/tclog"; rm -f "$T"/tc-*
{ net 1 home psk2 password1 2g 10; printf 'rate_down=20000\nrate_up=5000\nrate_sta=02:00:5e:00:53:01 4000 1000\nrate_sta=02:00:5e:00:53:02 30000 0\n'; } > "$T/nets"; apply
check "rate: apply rc 0, the tc commands in order (HTB cap + 2 station classes, the 2nd clamped to the cap; ingress: 1 station police, then the network's)" \
	"0 qdisc del dev bcawl3 root|qdisc del dev bcawl3 ingress|qdisc replace dev bcawl3 root handle 1: htb default ffff|class add dev bcawl3 parent 1: classid 1:1 htb rate 20000kbit ceil 20000kbit quantum 1514|class add dev bcawl3 parent 1:1 classid 1:ffff htb rate 20000kbit ceil 20000kbit quantum 1514|qdisc add dev bcawl3 parent 1:ffff fq_codel|class add dev bcawl3 parent 1:1 classid 1:11 htb rate 4000kbit ceil 4000kbit quantum 1514|qdisc add dev bcawl3 parent 1:11 fq_codel|filter add dev bcawl3 parent 1: protocol all prio 1 flower dst_mac 02:00:5e:00:53:01 classid 1:11|class add dev bcawl3 parent 1:1 classid 1:12 htb rate 20000kbit ceil 20000kbit quantum 1514|qdisc add dev bcawl3 parent 1:12 fq_codel|filter add dev bcawl3 parent 1: protocol all prio 1 flower dst_mac 02:00:5e:00:53:02 classid 1:12|qdisc add dev bcawl3 ingress|filter add dev bcawl3 parent ffff: protocol all prio 1 flower src_mac 02:00:5e:00:53:01 action police rate 1000kbit burst 16000 conform-exceed drop/continue|filter add dev bcawl3 parent ffff: protocol all prio 2 flower action police rate 5000kbit burst 31250 conform-exceed drop/ok|" \
	"$rc $(tr '\n' '|' < "$T/tclog")"
check "rate: the record = the plan lines" "rate bcawl3 20000 5000|ratesta bcawl3 02:00:5e:00:53:01 4000 1000|ratesta bcawl3 02:00:5e:00:53:02 30000 0|" \
	"$(tr '\n' '|' < "$T/run/gt-be98-wifi/rate/bcawl3")"
: > "$T/tclog"; apply
check "rate: unchanged + qdiscs present -> no tc command" "0 " "$rc $(cat "$T/tclog")"
rm -f "$T/tc-bcawl3"; : > "$T/tclog"; apply
check "rate: qdiscs gone (netdev re-created) -> set again" "0 yes" "$rc $(grep -q 'qdisc replace dev bcawl3 root' "$T/tclog" && echo yes || echo no)"
: > "$T/tclog"; echo 'police rate 5000kbit' > "$T/tcfail"
{ net 1 home psk2 password1 2g 10; printf 'rate_down=20000\nrate_up=5000\n'; } > "$T/nets"; apply
check "rate: a refused tc command -> rc 1, cleared again, no record" "1 qdisc del dev bcawl3 root|qdisc del dev bcawl3 ingress| no" \
	"$rc $(tail -n 2 "$T/tclog" | tr '\n' '|') $([ -f "$T/run/gt-be98-wifi/rate/bcawl3" ] && echo yes || echo no)"
rm -f "$T/tcfail"; : > "$T/tclog"
{ net 1 home psk2 password1 2g 10; printf 'rate_up=5000\n'; } > "$T/nets"; apply
check "rate: upload only -> no root qdisc, an ingress police" "0 no yes" \
	"$rc $(grep -q 'htb' "$T/tclog" && echo yes || echo no) $(grep -q 'prio 2 flower action police rate 5000kbit' "$T/tclog" && echo yes || echo no)"
: > "$T/tclog"; net 1 home psk2 password1 2g 10 > "$T/nets"; apply
check "rate: limits removed from the network -> cleared, record gone" "0 qdisc del dev bcawl3 root|qdisc del dev bcawl3 ingress| no" \
	"$rc $(tr '\n' '|' < "$T/tclog") $([ -f "$T/run/gt-be98-wifi/rate/bcawl3" ] && echo yes || echo no)"
{ net 1 home psk2 password1 2g 10; printf 'rate_down=1000\n'; } > "$T/nets"; apply; : > "$T/tclog"
rate_stop
check "rate: stop clears what was set" "qdisc del dev bcawl3 root|qdisc del dev bcawl3 ingress| no" \
	"$(tr '\n' '|' < "$T/tclog") $([ -f "$T/run/gt-be98-wifi/rate/bcawl3" ] && echo yes || echo no)"
hap_down_all; rm -f "$T"/tc-*

# [L2-VLAN-MOVE] the RT-BE86U leaf, 12-09: a reload that gave VLAN 10 a network
# (bridge brwifi100001) while the carry bridge brwifi200010 held bhs.10: gt-be98-l2
# refused the new bridge ("bhs.10 is bridged in brwifi200010 already") until a restart
cat > "$T/bin/fake-l2y" <<'X'
#!/bin/sh
echo "$*" >> "$FAKE/l2y"
case "$1 $2" in vid\ brwifi200010) echo 10 ;; vid\ brwifi200020) echo 20 ;; vid\ *) exit 1 ;; esac
exit 0
X
chmod +x "$T/bin/fake-l2y"; : > "$T/l2y"
mkdir -p "$T/run/gt-be98-wifi"; printf 'brwifi200010\nbrwifi200020\nbrwifi100003\n' > "$T/run/gt-be98-wifi/l2nets"
( WIFI_L2="$T/bin/fake-l2y" WIFI_BRIDGES=" brwifi100001 brwifi200020 brwifi100003" VLANS_OK=" brwifi100001:10 brwifi200020:20 brwifi100003:50"; net_yield )
check "VLAN 10 moves to brwifi100001: the old carry bridge lets go first; another VLAN's and the listed ones stay" \
	"down wifi brwifi200010|brwifi200020 brwifi100003" "$(grep '^down' "$T/l2y" | tr '\n' '|')$(tr '\n' ' ' < "$T/run/gt-be98-wifi/l2nets" | sed 's/ $//')"
: > "$T/l2y"; printf 'brwifi200010\n' > "$T/run/gt-be98-wifi/l2nets"
( WIFI_L2="$T/bin/fake-l2y" WIFI_BRIDGES=" brwifi100001" VLANS_OK=" brwifi100001:30"; net_yield )
check "control: no listed bridge wants its VLAN: kept (net_prune's, after the new ones)" "|brwifi200010" \
	"$(grep '^down' "$T/l2y" | tr '\n' '|')|$(cat "$T/run/gt-be98-wifi/l2nets")"
check "apply calls net_yield before the first net_up" yes \
	"$(awk '/^\tnet_yield$/ { y = NR } /net_up "\$b" "\$t" "\$v"/ && !u { u = NR } END { print (y && y < u) ? "yes" : "no" }' "$here/../src/init.d/gt-be98-wifi")"
rm -f "$T/run/gt-be98-wifi/l2nets"

# ---- 802.11r (ft=1): the bands of a network name one key holder; no key is kept ----
G=$T/run/gt-be98-wifi/gen
{ net 10 home sae "correct horse battery" "2g 5gl" 10; echo ft=1; } > "$T/nets"; apply
check "ft=1: rc 0, one key holder in the sections of both bands, no key file" "0 2 1 no" \
	"$rc $(grep -l '^nas_identifier=ft-' "$G"/sec-* | wc -l | tr -d ' ') $(grep -h '^nas_identifier=' "$G"/sec-* | sort -u | wc -l | tr -d ' ') $([ -e "$T/run/gt-be98-wifi/ft.key" ] && echo yes || echo no)"
apply; check "the next apply sends hostapd nothing" "0 " "$rc $cmds"

if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED"; cat "$T/out"; fi
exit $fail
