#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# hwsim test of Wi-Fi Easy Connect (network dpp=1): sbin/gt-be98-wifi-gen's files, the dpp functions of the REAL
# init.d/gt-be98-wifi and sbin/gt-be98-wifi-dpp against hostapd, a wpa_supplicant as the phone or the plug that joins.
# On a Linux BUILD host with mac80211_hwsim, as root; everything runs in two network namespaces, the radios are virtual.
# hwsim is own-MLME (mac80211): never our driver or its firmware.
#   sudo sh test/dpp-hwsim-test.sh HOSTAPD_SRC WPAS_SRC WORKDIR     (as ft-hwsim-test.sh; about a minute after the builds)
# AKM=1: with the login by Connector, which gt-be98-wifi-gen leaves out in every system (dpp_akm=); without it as shipped.
# Networks: 1 "dpp-one" (WPA3, 2.4 + 5 GHz), 2 "dpp-two" (WPA2/WPA3 with dpp_akm=1 and a PKEX code, 2.4 GHz). Cells:
#   Q  the client scans network 1's code (the URI the service wrote): it gets the password and joins, ping
#   G  the same with network 2's code, sent to all and then to network 1's BSS by name: network 2's credentials, never the
#      ones of the BSS that answers (hostapd patch 0030; a guest would read the main network's password from it)
#   C  the client shows its own code, it is added to network 2 and announces itself: it joins network 2, not network 1,
#      although network 1's BSS hears it first
#   B  the same with a client that only listens, on the channel of the router: the router asks at once ("OK asking")
#   P  PKEX: the code word of network 2
#   A  after hostapd was started again: the same codes, and the Connector P gave is still good
#   F  a client of network 2 asks for a new configuration (Reconfig Announcement, a broadcast): it gets no other network
#   K  hostapd's log at its normal level holds no private key and no password (patch 0031)
#   U  control: a client whose code was not added announces itself: it gets nothing
#   N  `new`: another code in force at once, the old one is worth nothing, an added device stays, and it lasts over a restart
#   R  what `add` refuses; a device added twice is kept once
#   M  a code replaced and a reload while the router is asking (hostapd patch 0028; hostapd is built with AddressSanitizer)
set -u
AKM=${AKM:-0}; K2=SAE; [ "$AKM" = 0 ] || { K2=DPP; export GT_BE98_GEN_DPP_AKM=1; }
hsrc=${1:?HOSTAPD_SRC}; wsrc=${2:?WPAS_SRC}; w=${3:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
S=$here/../src
PATH=$PATH:/sbin:/usr/sbin
[ "$(id -u)" = 0 ] || { echo "needs root (modprobe mac80211_hwsim, netns)"; exit 2; }
[ -f "$hsrc/hostapd/main.c" ] && [ -f "$wsrc/wpa_supplicant/main.c" ] || { echo "no hostapd/wpa_supplicant tree at $hsrc / $wsrc"; exit 2; }
modinfo mac80211_hwsim > /dev/null 2>&1 && command -v iw > /dev/null || { echo "no mac80211_hwsim or no iw"; exit 2; }
case "$w" in /*/*hwsim*) ;; *) echo "refusing WORKDIR '$w': an absolute path that contains 'hwsim'"; exit 2 ;; esac
lsmod | grep -q '^mac80211_hwsim ' && { echo "mac80211_hwsim is loaded already (another test?): refusing"; exit 2; }
NS="dppap dppsta"
for n in $NS; do ip netns list | grep -qw "$n" && { echo "netns $n exists already: refusing"; exit 2; }; done
rm -rf "${w:?}"; mkdir -p "$w/lib" "$w/bin" "$w/run/gt-be98-wifi"
[ -e /usr/lib/x86_64-linux-gnu/libnl-genl-3.so ] || ln -sf /usr/lib/x86_64-linux-gnu/libnl-genl-3.so.200 "$w/lib/libnl-genl-3.so"
nl=${LIBNL_PREFIX:-/usr}
kills() { [ -f "$w/$1.pid" ] && kill "$(cat "$w/$1.pid")" 2>/dev/null && sleep 0.5; rm -f "${w:?}/$1.pid"; }
cleanup() { kills hapd; kills wpas; for n in $NS; do ip netns del "$n" 2>/dev/null; done; modprobe -r mac80211_hwsim 2>/dev/null; }
trap cleanup EXIT
# BUILT=DIR (its name contains "hwsim"): the builds are kept there and used again while the sources and this script are the same
build() {	# build SRC NAME TARGETS...
	s=$1 n=$2; shift 2
	id=$( (cd "$s" && find src "${n%-*}" -name '*.[ch]' -exec md5sum {} + | sort; sed -n '/^build() {/,/^}/p' "$0") | md5sum | cut -c1-32)
	[ -n "${BUILT:-}" ] && [ "$(cat "$BUILT/$n.id" 2>/dev/null)" = "$id" ] && { cp -a "$BUILT/$n" "$w/$n"; return 0; }
	cp -a "$s" "$w/$n"
	(cd "$w/$n/${n%-*}" && make -s clean > /dev/null 2>&1
		printf '%s\n' CONFIG_DRIVER_NL80211=y CONFIG_LIBNL32=y CONFIG_IEEE80211N=y CONFIG_IEEE80211AC=y CONFIG_IEEE80211AX=y \
			CONFIG_SAE=y CONFIG_CTRL_IFACE=y CONFIG_WNM=y CONFIG_OCV=y CONFIG_DEBUG_FILE=y CONFIG_NO_RANDOM_POOL=y \
			CONFIG_DPP=y CONFIG_DPP2=y CONFIG_DPP3=y CONFIG_IEEE8021X_EAPOL=y > .config &&
		san=; [ "$n" = hostapd-b ] && san=-fsanitize=address	# a use of freed memory ends hostapd, with a report in WORKDIR/asan.*
		CFLAGS="-g -O1 $san -I$nl/include/libnl3 -MMD" LDFLAGS="$san -L$w/lib -L$nl/lib -Wl,-rpath,$nl/lib" make -s -j8 "$@" > ../make.log 2>&1) ||
		{ grep -m5 error "$w/$n/make.log" || tail -5 "$w/$n/make.log"; return 1; }
	case "${BUILT:-}" in /*/*hwsim*) mkdir -p "$BUILT"; rm -rf "${BUILT:?}/$n" "$BUILT/$n.id"; cp -a "$w/$n" "$BUILT/$n" && echo "$id" > "$BUILT/$n.id" ;; esac
}
build "$hsrc" hostapd-b hostapd hostapd_cli & b1=$!
build "$wsrc" wpa_supplicant-b wpa_supplicant wpa_cli & b2=$!
wait $b1 || { echo "hostapd build failed"; exit 1; }
wait $b2 || { echo "wpa_supplicant build failed"; exit 1; }
WD=$w/wpa_supplicant-b/wpa_supplicant
fail=0 n=0
check() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi; }
until_() { _n=$(( $1 * 5 )); shift; while [ $_n -gt 0 ]; do "$@" > /dev/null 2>&1 && return 0; sleep 0.2; _n=$((_n - 1)); done; return 1; }
modprobe mac80211_hwsim radios=3 regtest=5 || { echo "modprobe failed"; exit 1; }
sleep 1
A() { ip netns exec dppap "$@"; }
C() { ip netns exec dppsta "$@"; }
for x in $NS; do ip netns add "$x"; ip netns exec "$x" sh -c 'sysctl -qw net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1; ip link set lo up'; done
# shellcheck disable=SC2046 # one word per phy
set -- $(for p in /sys/class/ieee80211/*; do [ -d "$p/device/net" ] && ls "$p/device/net" | grep -q '^wlan' && basename "$p"; done | head -3)
[ $# = 3 ] || { echo "hwsim: 3 phys expected, got '$*'"; exit 1; }
mv_phy() { d=$(ls "/sys/class/ieee80211/$1/device/net" | grep -m1 '^wlan'); iw phy "$1" set netns name "$2" && ip netns exec "$2" ip link set "$d" name "$3"; }
mv_phy "$1" dppap bcawl3 && mv_phy "$2" dppap bcawl0 && mv_phy "$3" dppsta wlan0 || { echo "phy move failed"; exit 1; }
for i in 1 2; do A ip link add brwifi$i type bridge; A ip link set brwifi$i up; A ip addr add 10.77.$i.1/24 dev brwifi$i; C ip addr add 10.77.$i.2/24 dev wlan0; done
M2=$(A cat /sys/class/net/bcawl3/address) M5=$(A cat /sys/class/net/bcawl0/address)
# the service: its dpp functions as they are, hostapd_cli and the plan are the real ones
printf '#!/bin/sh\nASAN_OPTIONS=detect_leaks=0 exec ip netns exec dppap "%s" "$@"\n' "$w/hostapd-b/hostapd/hostapd_cli" > "$w/bin/hostapd_cli"; printf '#!/bin/sh\n:\n' > "$w/bin/logger"; chmod +x "$w/bin/"*
{
	printf 'RUNDIR=%s/run SYSNET=%s/sys STATE=%s/run/gt-be98-wifi GT_BE98_DPP_DIR=%s/keys\n' "$w" "$w" "$w" "$w"
	printf 'slog() { echo "$*" >&2; }\newarn() { echo "WARN $*" >&2; }\nin_list() { case "$1" in *" $2 "*) return 0 ;; esac; return 1; }\nhap_live() { echo " $(for s in $RUNDIR/hostapd/*; do basename "$s"; done | tr "\\n" " ") "; }\n'
	sed -n '/^hap_bss() {/,/^}/p; /^DPP_DIR=/p; /^dpp_[a-z]*() {/,/^}/p' "$S/init.d/gt-be98-wifi"
	echo 'wifi_networks_path() { echo "'"$w"'/list"; }'
	echo dpp_apply
} > "$w/svc.sh"
svc() { PATH=$w/bin:$PATH sh "$w/svc.sh"; }
D() { GT_BE98_DPP_DIR=$w/keys GT_BE98_SYSNET=$w/sys GT_BE98_RUN=$w/run PATH=$w/bin:$PATH sh "$S/sbin/gt-be98-wifi-dpp" "$@"; }
G=$w/run/gt-be98-wifi/gen
ap() {
	kills hapd; rm -rf "$w/run/hostapd"
	{ printf 'radio=2g\nchannel=6\nax=0\nradio=5gl\nchannel=36\nwidth=20\nax=0\nnetwork=1\nssid=dpp-one\nsecurity=sae\npassphrase=password1\nbands=2g 5gl\nvlan=1\ndpp=1\n'
		printf 'network=2\nssid=dpp-two\nsecurity=psk2sae\npassphrase=password2\nbands=2g\nvlan=2\ndpp=1\ndpp_akm=1\ndpp_pkex=Code1234\n'; } > "$w/list"
	sh "$S/sbin/gt-be98-wifi-gen" -n "$w/list" -o "$G" -s "$w/slots" -C 4 -d "2g=bcawl3 5gl=bcawl0 5gh=bcawl91 6g=bcawl92" -m "2g=$M2 5gl=$M5" -x "$w/run/hostapd" 2> "$w/gen.err" || { cat "$w/gen.err"; return 1; }
	sed -i '/^vht_capab=/d' "$G/hostapd-bcawl0.conf"
	A env ASAN_OPTIONS="detect_leaks=0:log_path=$w/asan" "$w/hostapd-b/hostapd/hostapd" -B -P "$w/hapd.pid" -t -dd -f "$w/hapd.log" "$G/hostapd-bcawl3.conf" "$G/hostapd-bcawl0.conf" || { tail -5 "$w/hapd.log"; return 1; }
	until_ 15 test -S "$w/run/hostapd/bcawl0" && until_ 15 sh -c "PATH='$w/bin:$PATH' hostapd_cli -p '$w/run/hostapd' -i bcawl0 status | grep -q state=ENABLED" || return 1
	for i in $(awk '$1 == "dpp" { print $2 }' "$G/plan"); do mkdir -p "$w/sys/$i"; A cat "/sys/class/net/$i/address" > "$w/sys/$i/address"; done
	svc > "$w/svc.out" 2>&1; cat "$w/svc.out" >> "$w/svc.all"
}
W() { C "$WD/wpa_cli" -p "$w/wpas" -i wlan0 "$@"; }
sv() { W status 2>/dev/null | sed -n "s/^$1=//p"; }
new() {	# a client out of the box
	kills wpas; C ip link set wlan0 up; printf 'ctrl_interface=%s/wpas\nupdate_config=0\nsae_pwe=2\npmf=1\ndpp_config_processing=2\n' "$w" > "$w/wpas.conf"; : > "$w/wpas.log"
	C "$WD/wpa_supplicant" -B -P "$w/wpas.pid" -i wlan0 -D nl80211 -c "$w/wpas.conf" -t -dd -f "$w/wpas.log"; until_ 5 W ping
}
joined() {	# joined NETWORK [SECS]: SSID, key, ping
	# Both networks of the router hear a plug and invite it. A plug that was given its network by the first still
	# answers the second once it has joined, off its channel, for up to a second: three pings again then, four times
	# at most. A link that keeps losing some, or all, still fails
	until_ "${2:-12}" sh -c "'$WD/wpa_cli' -p '$w/wpas' -i wlan0 status | grep -q wpa_state=COMPLETED"; sleep 0.5
	for _i in 1 2 3 4; do _p=$(C ping -q -c 3 -i 0.2 -W 1 "10.77.$1.1" 2>/dev/null | sed -n 's/.* \([0-9]*\) received.*/\1/p'); [ "$_p" != 3 ] || break; done
	echo "$(sv ssid) $(sv key_mgmt) ping=$_p"
}
mycode() { W dpp_bootstrap_get_uri "$(W dpp_bootstrap_gen type=qrcode mac="$(C cat /sys/class/net/wlan0/address)" "$@" | tail -1)" | tail -1; }
ap || { echo "FAIL the access point does not come up"; exit 1; }
check "the service: both networks have a code, no warning" "2 0" "$(ls "$w/run/gt-be98-wifi/dpp/"*.uri | wc -l) $(grep -c WARN "$w/svc.out")"
U1=$(cat "$w/run/gt-be98-wifi/dpp/1.uri")
new; p=$(W dpp_qr_code "$U1" | tail -1); W dpp_auth_init "peer=$p role=enrollee" > /dev/null
check "Q a phone scans the router's code: joins network 1" "dpp-one SAE ping=3" "$(joined 1)"
U2=$(cat "$w/run/gt-be98-wifi/dpp/2.uri")
for v in "to all:s/M:[^;]*;//" "to network 1's BSS:s/M:[^;]*;/M:$(echo "$M2" | tr -d :);/"; do
	new; p=$(W dpp_qr_code "$(echo "$U2" | sed "${v#*:}")" | tail -1); W dpp_auth_init "peer=$p role=enrollee" > /dev/null
	check "G network 2's code sent ${v%%:*}: network 2's credentials" "dpp-two $K2 ping=3 0" "$(joined 2) $(grep -ac 'DPP: Config Object.*dpp-one\|DPP-CONFOBJ-SSID dpp-one' "$w/wpas.log")"
done
new; u=$(mycode chan=81/6)
check "C a plug's code added to network 2: waiting or asked" "OK asking" "$(D add 2 "$u")"
W dpp_listen 2437 role=enrollee > /dev/null
check "B the plug only listens, on our channel: asked, joins network 2" "dpp-two $K2 ping=3" "$(joined 2)"
new; u=$(mycode chan=81/1)
check "C another plug's code (channel 1), from stdin: waiting" "OK waiting" "$(echo "$u" | D add 2)"
W dpp_chirp own=1 iter=3 > /dev/null
check "C it announces itself: joins network 2, not the BSS that heard it first" "dpp-two $K2 ping=3" "$(joined 2 20)"
new; u=$(mycode)
D add 2 "$u" > /dev/null; check "R added again, to network 1: kept once" "OK 1 1" "$(D add 1 "$u" | cut -d' ' -f1) $(D list | grep -c "$(echo "$u" | sed 's/.*K:[^;]*\(.\{16\}\);;$/\1/')") $(D list | tail -1 | cut -d' ' -f1)"
W dpp_chirp own=1 iter=3 > /dev/null
check "R and it joins network 1" "dpp-one SAE ping=3" "$(joined 1 20)"
new; u=$(mycode chan=81/6); D add 2 "$u" > /dev/null; D add 1 "$u" > /dev/null; svc 2>> "$w/svc.all"; sleep 3	# nobody listens: the router goes on asking
check "M a code replaced, then a reload, while the router asks: hostapd uses no freed memory" "0 yes" "$(find "$w" -maxdepth 1 -name 'asan.*' | wc -l) $(kill -0 "$(cat "$w/hapd.pid")" && echo yes)"
new; mycode > /dev/null; W dpp_chirp own=1 iter=2 > /dev/null
check "U a plug nobody added gets nothing" "  ping=0 heard" "$(joined 1 8 | sed 's/ping=$/ping=0/') $(grep -aq 'DPP: No matching bootstrapping information found' "$w/hapd.log" && echo heard)"
new; i=$(W dpp_bootstrap_gen type=pkex | tail -1); W dpp_pkex_add own="$i" init=1 role=enrollee code=Code1234 > /dev/null
check "P the code word: joins network 2" "dpp-two $K2 ping=3" "$(joined 2 15)"
l=$(D list | wc -l)
check "N a new code for network 1: another URI, the devices added stay" "OK yes $l" "$(D new 1) $([ "$(cat "$w/run/gt-be98-wifi/dpp/1.uri")" != "$U1" ] && echo yes) $(D list | wc -l)"
new; p=$(W dpp_qr_code "$U1" | tail -1); W dpp_auth_init "peer=$p role=enrollee" > /dev/null
check "N the old code is worth nothing" "  ping=0" "$(joined 1 6 | sed 's/ping=$/ping=0/')"
U1=$(cat "$w/run/gt-be98-wifi/dpp/1.uri")
new; p=$(W dpp_qr_code "$U1" | tail -1); W dpp_auth_init "peer=$p role=enrollee" > /dev/null
check "N the new one joins network 1" "dpp-one SAE ping=3" "$(joined 1)"
check "N refused: a network that has none" "ERR network ERR network" "$(D new 7) $(D new x)"
new; i=$(W dpp_bootstrap_gen type=pkex | tail -1); W dpp_pkex_add own="$i" init=1 role=enrollee code=Code1234 > /dev/null; joined 2 15 > /dev/null	# for the cells below
check "K no private key and no password in hostapd's log" "0" "$(grep -acE 'DPP-(NET-ACCESS-KEY|CONFOBJ-PASS|CONFOBJ-PSK)' "$w/hapd.log")"
k1=$(cat "$w/keys/"*.key | md5sum); ap || echo "FAIL the access point does not come up again"
check "A hostapd started again: the same codes and keys" "$U1 $k1" "$(cat "$w/run/gt-be98-wifi/dpp/1.uri") $(cat "$w/keys/"*.key | md5sum)"
# the client keeps its old key for good (header of gt-be98-wifi-gen, dpp_akm=): it is made to forget it
W pmksa_flush > /dev/null; W reassociate > /dev/null
check "A what it was given before (AKM=1: its Connector) is still good" "dpp-two $K2 ping=3" "$(joined 2 15)"
if [ "$AKM" != 0 ]; then	# only a client with a Connector can ask
: > "$w/wpas.log"; h=$(grep -ac 'DPP: Reconfig Announcement from' "$w/hapd.log")
W raw DPP_RECONFIG "$(W list_networks | awk '/CURRENT/ { print $1 }')" iter=2 > "$w/reconfig.out"; sleep 9
check "F a client of network 2 asks for a new configuration: heard, and no other network's" "OK yes 0" \
	"$(tail -1 "$w/reconfig.out") $([ "$(grep -ac 'DPP: Reconfig Announcement from' "$w/hapd.log")" -gt "$h" ] && echo yes) $(W list_networks | grep -c dpp-one)"
fi
for x in "2 http://x" "2 DPP:C:81/1;;" "2 DPP:K:MDkw;" "2 DPP:K:MD kw;;" "7 $u" "x $u" "1 DPP:K:MDkwEwYH;;"; do
	check "R refused: add $(echo "$x" | cut -c1-24)" "$(case "$x" in 7*|x*) echo "ERR network" ;; *YH*) echo "ERR refused" ;; *) echo "ERR uri" ;; esac) 1" "$(D add "${x%% *}" "${x#* }" | tr '\n' ' '; D add "${x%% *}" "${x#* }" > /dev/null; echo $?)"
done
if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo FAILED; fi
exit $fail
