#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# hwsim test of ONE WI-FI NAME WITH SEVERAL PASSWORDS (wpa_psk_file with vlanid=, vlan_file): which client gets whose
# frames. mac80211 is the reference: our driver does the same separation by itself (open-wifi bca_vsta.c), and the
# router job netfeat-r1.sh asks it the same questions with the same configuration.
#   sudo sh test/multipsk-hwsim-test.sh HOSTAPD WPA_SUPPLICANT WORKDIR
# HOSTAPD, WPA_SUPPLICANT: host-native binaries of the OS's trees (ft-hwsim-test.sh builds them: hostapd-b/hostapd/
# hostapd, wpa_supplicant-b/wpa_supplicant/wpa_supplicant). WORKDIR: scratch, its last component contains "hwsim".
# hostapd needs CONFIG_FULL_DYNAMIC_VLAN as in the image (without it the VLAN's interface is in no bridge); the bridges are there
# before it, as gt-be98-wifi has them. One access point, two clients, 100 frames of each kind. About a minute.
#   A  client 1 password 5, client 2 the main one: nothing crosses; each gets its own network's broadcasts only
#   B  both password 5: broadcast and unicast arrive both ways
#   C  client 2 password 6: nothing crosses
#   D  client 1 the main password: it is on the main network again
#   F  hostapd stops and starts the access point by itself (radar): as A again
#   E  hostapd stopped: the bridges that it did not make are still there, its own interfaces are not
set -u
H=${1:?HOSTAPD}; S=${2:?WPA_SUPPLICANT}; w=${3:?WORKDIR}; here=$(cd "$(dirname "$0")" && pwd); PATH=$PATH:/sbin:/usr/sbin
[ "$(id -u)" = 0 ] || { echo "needs root (modprobe mac80211_hwsim, netns)"; exit 2; }
[ -x "$H" ] && [ -x "$S" ] && command -v iw > /dev/null || { echo "no $H, $S or iw"; exit 2; }
case "$w" in /*/*hwsim*) ;; *) echo "refusing WORKDIR '$w'"; exit 2 ;; esac
lsmod | grep -q '^mac80211_hwsim ' && { echo "mac80211_hwsim is loaded already (another test?): refusing"; exit 2; }
for n in mpap mpsta; do ip netns list | grep -qw "$n" && { echo "netns $n exists already: refusing"; exit 2; }; done
rm -rf "${w:?}"; mkdir -p "$w"; bad=0
cleanup() { for p in "$w"/*.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; sleep 0.5; for n in mpap mpsta; do ip netns del $n 2>/dev/null; done; modprobe -r mac80211_hwsim 2>/dev/null; }
trap cleanup EXIT; trap 'exit 143' TERM INT HUP
modprobe mac80211_hwsim radios=3 || exit 2
sleep 1; i=0; for p in /sys/class/ieee80211/*; do [ "$(basename "$(readlink -f "$p/device/driver" 2>/dev/null)")" = mac80211_hwsim ] || [ -d "$p/hwsim" ] || continue
	d=$(ls "$p/device/net" 2>/dev/null | head -n 1); [ -n "$d" ] || continue; i=$((i + 1)); eval "p$i=${p##*/} d$i=$d"; done
[ $i = 3 ] || { echo "$i hwsim radios of 3"; exit 2; }
ip netns add mpap; ip netns add mpsta; iw phy "$p1" set netns name mpap; iw phy "$p2" set netns name mpsta; iw phy "$p3" set netns name mpsta
A="ip netns exec mpap"; C="ip netns exec mpsta"
printf 'vlanid=5 00:00:00:00:00:00 password-five\nvlanid=6 00:00:00:00:00:00 password-six\n' > "$w/psk"; printf '5 nfv5 nfbr5\n6 nfv6 nfbr6\n' > "$w/vlan"
printf '%s\n' "interface=$d1" driver=nl80211 "ctrl_interface=$w/hctl" ssid=nf-one hw_mode=g channel=6 ieee80211n=1 wmm_enabled=1 wpa=2 wpa_key_mgmt=WPA-PSK rsn_pairwise=CCMP \
	wpa_passphrase=password-main "wpa_psk_file=$w/psk" "vlan_file=$w/vlan" > "$w/ap.conf"
for d in nfbr5 nfbr6; do $A ip link add $d type bridge; $A ip link set $d up; done
$A "$H" -B -t -f "$w/hapd.log" -P "$w/hapd.pid" "$w/ap.conf" > /dev/null; sleep 2; grep -q AP-ENABLED "$w/hapd.log" || { echo "no access point"; tail -5 "$w/hapd.log"; exit 1; }
for v in 5 6; do $A ip -o link show nfv$v 2>/dev/null | grep -q " master nfbr$v " || { echo "nfv$v is not in nfbr$v: a hostapd without CONFIG_FULL_DYNAMIC_VLAN?"; exit 1; }; done
n=0; for d in "$d1" nfbr5 nfbr6; do a=10.78.$((n ? n + 4 : 0)); $A ip addr add $a.1/30 dev $d; $A ip neigh replace $a.2 lladdr ff:ff:ff:ff:ff:ff nud permanent dev $d; n=$((n + 1)); done
one() {	# one N DEV PASSWORD
	[ -f "$w/s$1.pid" ] && { kill "$(cat "$w/s$1.pid")"; sleep 1; }; $C ip link set "$2" up
	printf 'ctrl_interface=%s/c%s\nnetwork={\n ssid="nf-one"\n key_mgmt=WPA-PSK\n proto=RSN\n psk="%s"\n scan_freq=2437\n}\n' "$w" "$1" "$3" > "$w/s$1.conf"
	: > "$w/s$1.log"; $C "$S" -B -t -i "$2" -c "$w/s$1.conf" -P "$w/s$1.pid" -f "$w/s$1.log" > /dev/null; j=0; while [ $j -lt 40 ] && ! grep -q CTRL-EVENT-CONNECTED "$w/s$1.log"; do sleep 0.5; j=$((j + 1)); done; sleep 0.5; [ $j -lt 40 ] || echo "client $1 did not join with $3"; }
cross() { $C python3 -I "$here/multipsk-frames.py" cross "$d2" "$d3" 100 | paste -sd' ' -; }
casts() { $C python3 -I "$here/multipsk-frames.py" casts "$d2" "$d3" 5 main=10.78.0.2 five=10.78.5.2 six=10.78.6.2 > "$w/casts" & v=$!; sleep 1
	for a in 0 5 6; do $A python3 -I -c 'import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for i in range(100): s.sendto(b"x" * 64, (sys.argv[1], 9000)); time.sleep(0.01)' 10.78.$a.2; done; wait $v; grep -v ready "$w/casts" | paste -sd' ' -; }
want() { [ "$2" = "$3" ] && echo "PASS $1: $2" || { bad=1; echo "FAIL $1: $2, wanted $3"; }; }
N="b12=0 b21=0 u12=0 u21=0"; F="b12=100 b21=100 u12=100 u21=100"
one 1 "$d2" password-five; one 2 "$d3" password-main
want "A clients" "$(cross)" "$N"; want "A broadcasts" "$(casts)" "main1=0 main2=100 five1=100 five2=0 six1=0 six2=0"
one 2 "$d3" password-five; want "B clients" "$(cross)" "$F"
one 2 "$d3" password-six; want "C clients" "$(cross)" "$N"; want "C broadcasts" "$(casts)" "main1=0 main2=0 five1=100 five2=0 six1=0 six2=100"
one 1 "$d2" password-main; want "D clients" "$(cross)" "$N"; want "D broadcasts" "$(casts)" "main1=100 main2=0 five1=0 five2=0 six1=0 six2=100"
# F: hostapd stops and starts the access point by itself (a radar, a failed channel switch: the same two steps)
ctl() { $A python3 -I -c 'import os, socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM); p = sys.argv[1] + "-t"; s.bind(p); s.settimeout(10); s.connect(sys.argv[1]); s.send(sys.argv[2].encode()); print(s.recv(99).decode().strip()); os.unlink(p)' "$w/hctl/$d1" "$1"; }
want "F stopped and started" "$(ctl DISABLE) $(ctl ENABLE)" "OK OK"; sleep 1
n=0; for d in "$d1" nfbr5 nfbr6; do $A ip neigh replace 10.78.$((n ? n + 4 : 0)).2 lladdr ff:ff:ff:ff:ff:ff nud permanent dev $d; n=$((n + 1)); done	# (a link that went down lost them)
one 1 "$d2" password-five; one 2 "$d3" password-main
want "F clients" "$(cross)" "$N"; want "F broadcasts" "$(casts)" "main1=0 main2=100 five1=100 five2=0 six1=0 six2=0"
kill "$(cat "$w/hapd.pid")"; j=0; while [ $j -lt 20 ] && kill -0 "$(cat "$w/hapd.pid" 2>/dev/null)" 2>/dev/null; do sleep 0.3; j=$((j + 1)); done
want "E bridges after its stop" "$(for d in nfbr5 nfbr6 nfv5 nfv6; do $A ip link show $d > /dev/null 2>&1 && printf "$d "; done)" "nfbr5 nfbr6 "
exit $bad
