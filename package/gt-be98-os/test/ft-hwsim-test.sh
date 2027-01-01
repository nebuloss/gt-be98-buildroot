#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# hwsim test of 802.11r (network ft=1) as sbin/gt-be98-wifi-gen writes it: one hostapd with a network on two radios,
# and a client that moves between them. On a Linux BUILD host with mac80211_hwsim, as root; everything runs in two
# network namespaces, the radios are virtual. hwsim is own-MLME (mac80211): this checks the generator's lines and the
# exchange of the login keys inside hostapd (FT-SAE), never our driver or its firmware.
#   sudo sh test/ft-hwsim-test.sh HOSTAPD_SRC WPAS_SRC WORKDIR
# HOSTAPD_SRC / WPAS_SRC: the OS's hostapd-2.12 (board patches in) and wpa_supplicant-2.12 trees, copied to WORKDIR
# (scratch, removed first; an absolute path whose last component contains "hwsim") and built host-native.
# ON A BUSY HOST hostapd answers an FT Authentication late (it removes the client's old entry first, and the virtual
# radio's driver waits up to 150 ms for that), the client sends it again after 200 ms, hostapd makes a new key for the
# second one while the client uses the first answer: status 55 and a full login. That is hostapd's own behaviour (2.12
# and master), not of the lines tested here. A move with both signs, two "authentication OK (FT)" and the status 55, is
# LATE: it is made again, twice at most, and said; late three times is red. Any other full login is red at once.
# Cells, about a minute after the builds:
#   S  security=sae: joins with FT-SAE, moves 2.4 -> 5 -> 2.4 GHz -> 5 by FT (no SAE, no 4-way handshake on the way),
#      ping and broadcast after each move; then its FT Authentication is repeated while it is connected (CVE-2026-156772,
#      test/ft-replay.py): the connection has to stay. Red with a hostapd without patch 0024
#   P  security=psk2: the same with FT-PSK
#   M  security=psk2sae: an FT-SAE client moves by FT; a WPA2 client is offered none and logs in again in full
#   K  control: the two bands are different key holders: the other band refuses FT, the client ends connected
set -u
hsrc=${1:?HOSTAPD_SRC}; wsrc=${2:?WPAS_SRC}; w=${3:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
G=$here/../src/sbin/gt-be98-wifi-gen
PATH=$PATH:/sbin:/usr/sbin
[ "$(id -u)" = 0 ] || { echo "needs root (modprobe mac80211_hwsim, netns)"; exit 2; }
[ -f "$hsrc/hostapd/main.c" ] && [ -f "$wsrc/wpa_supplicant/main.c" ] || { echo "no hostapd/wpa_supplicant tree at $hsrc / $wsrc"; exit 2; }
modinfo mac80211_hwsim > /dev/null 2>&1 || { echo "no mac80211_hwsim"; exit 2; }
command -v iw > /dev/null || { echo "no iw on this host"; exit 2; }
case "${w##*/}" in *hwsim*) ;; *) echo "refusing WORKDIR '$w': the last component must contain 'hwsim'"; exit 2 ;; esac
case "$w" in /*/*) ;; *) echo "refusing WORKDIR '$w': an absolute path"; exit 2 ;; esac
lsmod | grep -q '^mac80211_hwsim ' && { echo "mac80211_hwsim is loaded already (another test?): refusing"; exit 2; }
NS="ftap ftsta"
for n in $NS; do ip netns list | grep -qw "$n" && { echo "netns $n exists already: refusing"; exit 2; }; done
rm -rf "${w:?}"; mkdir -p "$w/lib"
[ -e /usr/lib/x86_64-linux-gnu/libnl-genl-3.so ] || ln -sf /usr/lib/x86_64-linux-gnu/libnl-genl-3.so.200 "$w/lib/libnl-genl-3.so"
nl=${LIBNL_PREFIX:-/usr}
stop() {
	for p in hapd wpas; do [ -f "$w/$p.pid" ] && kill "$(cat "$w/$p.pid")" 2>/dev/null; done
	sleep 0.5; rm -f "${w:?}/hapd.pid" "${w:?}/wpas.pid"
}
cleanup() { stop; for n in $NS; do ip netns del "$n" 2>/dev/null; done; modprobe -r mac80211_hwsim 2>/dev/null; }
trap cleanup EXIT
build() {	# build SRC NAME TARGETS...
	s=$1 n=$2; shift 2
	cp -a "$s" "$w/$n"
	(cd "$w/$n/${n%-*}" && make -s clean > /dev/null 2>&1
		printf '%s\n' CONFIG_DRIVER_NL80211=y CONFIG_LIBNL32=y CONFIG_IEEE80211N=y CONFIG_IEEE80211AC=y \
			CONFIG_IEEE80211AX=y CONFIG_IEEE80211BE=y CONFIG_IEEE80211R=y CONFIG_SAE=y CONFIG_CTRL_IFACE=y CONFIG_FULL_DYNAMIC_VLAN=y \
			CONFIG_WNM=y CONFIG_OCV=y CONFIG_DEBUG_FILE=y CONFIG_NO_RANDOM_POOL=y > .config &&
		CFLAGS="-g -O1 -I$nl/include/libnl3 -MMD" LDFLAGS="-L$w/lib -L$nl/lib -Wl,-rpath,$nl/lib" make -s -j8 "$@" > ../make.log 2>&1) ||
		{ grep -m5 error "$w/$n/make.log" || tail -5 "$w/$n/make.log"; return 1; }
}
build "$hsrc" hostapd-b hostapd hostapd_cli & b1=$!
build "$wsrc" wpa_supplicant-b wpa_supplicant wpa_cli & b2=$!
wait $b1 || { echo "hostapd build failed"; exit 1; }
wait $b2 || { echo "wpa_supplicant build failed"; exit 1; }
HAPD=$w/hostapd-b/hostapd/hostapd
WPAS=$w/wpa_supplicant-b/wpa_supplicant/wpa_supplicant WCLI=$w/wpa_supplicant-b/wpa_supplicant/wpa_cli
fail=0 n=0
check() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi; }
until_() { _n=$(( $1 * 5 )); shift; while [ $_n -gt 0 ]; do "$@" > /dev/null 2>&1 && return 0; sleep 0.2; _n=$((_n - 1)); done; return 1; }
# regtest=5: a custom world domain in which channel 36 may be used (no regulatory database needed)
modprobe mac80211_hwsim radios=3 regtest=5 || { echo "modprobe failed"; exit 1; }
sleep 1
A() { ip netns exec ftap "$@"; }
C() { ip netns exec ftsta "$@"; }
for x in $NS; do ip netns add "$x"; ip netns exec "$x" sh -c 'sysctl -qw net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1; ip link set lo up'; done
# shellcheck disable=SC2046 # one word per phy
set -- $(for p in /sys/class/ieee80211/*; do [ -d "$p/device/net" ] && ls "$p/device/net" | grep -q '^wlan' && basename "$p"; done | head -3)
[ $# = 3 ] || { echo "hwsim: 3 phys expected, got '$*'"; exit 1; }
mv_phy() { d=$(ls "/sys/class/ieee80211/$1/device/net" | grep -m1 '^wlan'); iw phy "$1" set netns name "$2" && ip netns exec "$2" ip link set "$d" name "$3"; }
mv_phy "$1" ftap bcawl3 && mv_phy "$2" ftap bcawl0 && mv_phy "$3" ftsta wlan0 || { echo "phy move failed"; exit 1; }
A ip link add brwifi1 type bridge; A ip link set brwifi1 up; A ip addr add 10.77.0.1/24 brd + dev brwifi1; C ip addr add 10.77.0.2/24 brd + dev wlan0; C sysctl -qw net.ipv4.icmp_echo_ignore_broadcasts=0
M2=$(A cat /sys/class/net/bcawl3/address) M5=$(A cat /sys/class/net/bcawl0/address)
ap() {	# ap SECURITY [generator option...]
	sec=$1; shift; stop; rm -rf "${w:?}/gen"
	printf 'radio=2g\nchannel=6\nax=0\nradio=5gl\nchannel=36\nwidth=20\nax=0\nnetwork=1\nssid=ft-hwsim\nsecurity=%s\npassphrase=password1\nbands=2g 5gl\nvlan=1\nft=1\n' "$sec" > "$w/list"
	sh "$G" -n "$w/list" -o "$w/gen" -d "2g=bcawl3 5gl=bcawl0 5gh=bcawl91 6g=bcawl92" -m "2g=$M2 5gl=$M5" -x "$w/hapd" "$@" 2> "$w/gen.err" || { cat "$w/gen.err"; return 1; }
	sed -i '/^vht_capab=/d' "$w/gen/hostapd-bcawl0.conf"	# the virtual radio has no beamforming
	[ -z "${OTHERID:-}" ] || sed -i "s/^nas_identifier=.*/&x/" "$w/gen/sec-bcawl0" "$w/gen/hostapd-bcawl0.conf"
	: > "$w/hapd.log"
	A "$HAPD" -B -P "$w/hapd.pid" -t -dd -f "$w/hapd.log" "$w/gen/hostapd-bcawl3.conf" "$w/gen/hostapd-bcawl0.conf" || { tail -5 "$w/hapd.log"; return 1; }
	until_ 15 sh -c "[ \$(grep -c AP-ENABLED '$w/hapd.log') = 2 ]" || { grep -a 'bcawl.*\(fail\|rror\|not allowed\)' "$w/hapd.log" | tail -5; return 1; }
	B2=$(sed -n 's/^bssid=//p' "$w/gen/sec-bcawl3") B5=$(sed -n 's/^bssid=//p' "$w/gen/sec-bcawl0")
}
sta() {	# sta KEY_MGMT EXTRA: join on 2.4 GHz
	[ -f "$w/wpas.pid" ] && { kill "$(cat "$w/wpas.pid")"; sleep 0.5; rm -f "${w:?}/wpas.pid"; }
	printf 'ctrl_interface=%s/wpas\nsae_pwe=2\nnetwork={\n\tssid="ft-hwsim"\n\tkey_mgmt=%s\n\tpsk="password1"\n\t%s\n\tscan_freq=2437 5180\n}\n' "$w" "$1" "$2" > "$w/wpas.conf"
	: > "$w/wpas.log"
	C "$WPAS" -B -P "$w/wpas.pid" -i wlan0 -D nl80211 -c "$w/wpas.conf" -t -dd -f "$w/wpas.log"
	until_ 15 st wpa_state COMPLETED || { echo "(not connected)"; return 1; }
	[ "$(sv bssid)" = "$B2" ] || { W roam "$B2" > /dev/null; until_ 5 at "$B2"; }
}
W() { C "$WCLI" -p "$w/wpas" -i wlan0 "$@"; }
sv() { W status 2>/dev/null | sed -n "s/^$1=//p"; }
st() { [ "$(sv "$1")" = "$2" ]; }
at() { [ "$(sv bssid)" = "$1" ] && [ "$(sv wpa_state)" = COMPLETED ]; }
seen() { W scan_results | grep -q "^$1"; }
move() {	# move BSSID: how it logged in, connected, ping, broadcast; a late answer (head of this file): once more
	for mv_t in 1 2 3; do
		mv_r=$(move_once "$1")
		case "$mv_r" in LATE*) ;; *) break ;; esac
		echo "late $1 try $mv_t: $mv_r" | tee -a "$w/late" >&2
		[ $mv_t = 3 ] && break
		mv_o=$B2; [ "$1" = "$B2" ] && mv_o=$B5
		at "$mv_o" || { W scan freq=2437,5180 > /dev/null; until_ 5 seen "$mv_o"; W roam "$mv_o" > /dev/null; until_ 8 at "$mv_o"; }
	done
	echo "$mv_r"
}
move_once() {
	lh=$(wc -l < "$w/hapd.log") lw=$(wc -l < "$w/wpas.log")
	W scan freq=2437,5180 > /dev/null; until_ 5 seen "$1"
	W roam "$1" > /dev/null; r=no; until_ 8 at "$1" && r=yes
	tail -n +$((lh + 1)) "$w/hapd.log" > "$w/h.new"
	# the logs of every move are kept: WORKDIR/move-<n>.hapd and .wpas
	mv_n=$(($(cat "$w/moves" 2>/dev/null || echo 0) + 1)); echo $mv_n > "$w/moves"
	cp "$w/h.new" "$w/move-$mv_n.hapd"; tail -n +$((lw + 1)) "$w/wpas.log" > "$w/move-$mv_n.wpas"
	how=
	grep -aq 'authentication OK (FT)' "$w/h.new" && how=FT
	grep -aq 'SAE: State .* -> Accepted' "$w/h.new" && how=$how+SAE
	grep -aq 'pairwise key handshake completed' "$w/h.new" && how=$how+4WAY
	[ "$(grep -ac 'authentication OK (FT)' "$w/h.new")" -ge 2 ] && grep -aq 'CTRL-EVENT-ASSOC-REJECT .*status_code=55' "$w/move-$mv_n.wpas" && how="LATE $how"
	p=$(C ping -q -c 3 -i 0.2 -W 1 10.77.0.1 2>/dev/null | sed -n 's/.* \([0-9]*\) received.*/\1/p')
	# a broadcast frame from the bridge has to reach the client (the group key of the new band)
	b=$(A ping -b -c 3 -i 0.2 -W 1 10.77.0.255 2>/dev/null | grep -c 'bytes from 10.77.0.2:')
	echo "${how#+} $r ping=$p bcast=$b"
}
again() {	# again replay|open: the frame, then is the client still connected
	d0=$(grep -ac CTRL-EVENT-DISCONNECTED "$w/wpas.log") a0=$(grep -ac 'authentication: STA=' "$w/hapd.log")
	r=$(C python3 -I "$here/ft-replay.py" wlan0 "$(sv bssid)" "$(sv freq)" "$w/wpas.log" "$1" 2>&1 | tail -1); sleep 1
	echo "$r ping=$(C ping -q -c 5 -i 0.2 -W 1 10.77.0.1 2>/dev/null | sed -n 's/.* \([0-9]*\) received.*/\1/p') dis=$(($(grep -ac CTRL-EVENT-DISCONNECTED "$w/wpas.log") - d0)) ap=$(($(grep -ac 'authentication: STA=' "$w/hapd.log") - a0))"
}
OK="FT yes ping=3 bcast=3"
if ap sae && sta FT-SAE "ieee80211w=2"; then
	check "S joined with FT-SAE and PMF" "FT-SAE 2" "$(sv key_mgmt) $(sv pmf)"
	check "S 2.4 -> 5 GHz by FT" "$OK" "$(move "$B5")"; check "S back" "$OK" "$(move "$B2")"; check "S and again" "$OK" "$(move "$B5")"
	check "S still FT-SAE" "FT-SAE" "$(sv key_mgmt)"
	check "S the key came from the other band's BSS, without a message" "yes 0" "$(grep -aq 'PMK-R0 taken from another BSS' "$w/hapd.log" && echo yes) $(grep -ac 'PMK-R1 pull\|SEQ_REQ' "$w/hapd.log")"
	# CVE-2026-156772: the client's own FT Authentication once more, while it is connected with PMF
	check "S control: an Open Authentication leaves the connection alone" "sent=1 ack=1 ies=0 ping=5 dis=0 ap=1" "$(again open)"
	check "S its last FT Authentication again leaves the connection alone" "ping=5 dis=0 ap=1" "$(again replay | sed 's/.*ies=[0-9]* //')"
	check "S ... and it can still move by FT" "$OK" "$(move "$B2")"
else check "S set up" up "not up"; fi
if ap psk2 && sta FT-PSK "ieee80211w=0"; then
	check "P joined with FT-PSK" "FT-PSK" "$(sv key_mgmt)"
	check "P 2.4 -> 5 GHz by FT" "$OK" "$(move "$B5")"; check "P back" "$OK" "$(move "$B2")"
else check "P set up" up "not up"; fi
if ap psk2sae; then
	sta "FT-SAE" "ieee80211w=2"; check "M WPA2/WPA3 network, FT-SAE client: by FT" "$OK" "$(move "$B5")"
	sta "WPA-PSK FT-PSK" "ieee80211w=1"; check "M ... WPA2 client: no FT offered, it moves with a full login" "WPA2-PSK 4WAY yes ping=3 bcast=3" "$(sv key_mgmt) $(move "$B5")"
else check "M set up" up "not up"; fi
OTHERID=1
if ap sae; then
	sta "FT-SAE" "ieee80211w=2" > /dev/null; until_ 15 st wpa_state COMPLETED; b=$B5; [ "$(sv bssid)" = "$B5" ] && b=$B2	# from where the client is
	move "$b" > /dev/null; until_ 15 st wpa_state COMPLETED
	check "K control, the other band is another key holder: no FT there (status 53), the client is connected in the end" "0 yes COMPLETED" \
		"$(grep -ac 'PMK-R0 taken from another BSS' "$w/h.new") $(grep -aq 'AUTH-REJECT .*auth_type=2 .*status_code=53' "$w/wpas.log" && echo yes) $(sv wpa_state)"
else check "K set up" up "not up"; fi
if [ $fail = 0 ]; then echo "ALL OK ($n checks$([ ! -s "$w/late" ] || echo ", $(wc -l < "$w/late") late answer(s), made again"))"; else echo FAILED; fi
exit $fail
