#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# hwsim test of board/gt-be98-mainline/patches/hostapd/0002-mld-failed-add-keeps-the-process.patch
# and 0023-mld-first-link-refused-keeps-the-process.patch (a failed AP MLD ADD must not kill a -g hostapd and every interface it runs). On a Linux BUILD host with
# mac80211_hwsim, as root; touches no real radio and no network (hwsim radios are virtual):
#   sudo sh test/hostapd-mld-hwsim-test.sh HOSTAPD_SRC WORKDIR   (WORKDIR: e.g. <lane dir>/hwsim-0002, removed first)
# HOSTAPD_SRC: the OS's hostapd-2.12 tree (<buildroot output>/build/hostapd-2.12) with or without the two: it is
# copied three times to WORKDIR (scratch, delete it afterwards) and built host-native without both ("before"), with
# 0002 only ("mid") and with both ("after"). Needs iw, OpenSSL headers and libnl-3/libnl-genl-3 with headers on the
# host (LIBNL_PREFIX=<dir>: a private libnl installed there):
#   A  mac80211_hwsim mlo=0: a plain AP runs, then ADD of an AP MLD on the same wiphy (driver without MLO)
#   B  mac80211_hwsim mlo=1 channels=1: a plain AP on ch 1, an MLD's first link on ch 1, then its non-first link on
#      ch 6 (one channel context: mac80211 refuses that link at start)
#   C  mac80211_hwsim mlo=0, two radios: a plain AP on the first, then on the second ONE config with a plain BSS and
#      the AP MLD as its later bss= (how gt-be98-wifi-gen writes it), its interface not there yet
# Expected: "before" DIES in A and B, "mid" DIES in C; "after" answers FAIL to the bad ADD and keeps the process
# and the plain AP (ENABLED). Exit 0 only when all six cells are as expected.
set -u
src=${1:?HOSTAPD_SRC}; w=${2:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
pd=$here/../../../board/gt-be98-mainline/patches/hostapd
patch=$pd/0002-mld-failed-add-keeps-the-process.patch
patch23=$pd/0023-mld-first-link-refused-keeps-the-process.patch
nl=${LIBNL_PREFIX:-/usr}
[ "$(id -u)" = 0 ] || { echo "needs root (modprobe mac80211_hwsim)"; exit 2; }
[ -f "$src/hostapd/main.c" ] && [ -f "$patch" ] && [ -f "$patch23" ] || { echo "no hostapd tree at $src or no patch at $patch, $patch23"; exit 2; }
modinfo mac80211_hwsim > /dev/null 2>&1 || /sbin/modinfo mac80211_hwsim > /dev/null 2>&1 || { echo "no mac80211_hwsim"; exit 2; }
PATH=$PATH:/sbin:/usr/sbin
command -v iw > /dev/null || { echo "no iw"; exit 2; }
# WORKDIR is removed and rebuilt: refuse anything but an absolute, dedicated
# scratch path (its last component must name this test)
case "$w" in /*/*hwsim*) ;; *) echo "refusing WORKDIR '$w': give an absolute scratch path whose last component contains 'hwsim'"; exit 2 ;; esac
case "${w##*/}" in *hwsim*) ;; *) echo "refusing WORKDIR '$w': the last component must contain 'hwsim'"; exit 2 ;; esac
rm -rf "$w"; mkdir -p "$w/lib"
[ -e /usr/lib/x86_64-linux-gnu/libnl-genl-3.so ] || ln -sf /usr/lib/x86_64-linux-gnu/libnl-genl-3.so.200 "$w/lib/libnl-genl-3.so"
build() {	# build NAME 0002(0|1) 0023(0|1)
	cp -a "$src" "$w/$1"
	cd "$w/$1"
	find . \( -name '*.o' -o -name '*.d' \) -exec rm -f {} +
	rm -rf build
	if grep -q 'Not on the list: never added' src/ap/hostapd.c; then
		[ "$2" = 1 ] || patch -s -R -p1 < "$patch" || return 1
	else
		[ "$2" = 0 ] || patch -s -p1 < "$patch" || return 1
	fi
	if grep -q 'no link ever set flink->ctx' src/drivers/driver_nl80211.c; then
		[ "$3" = 1 ] || patch -s -R -p1 < "$patch23" || return 1
	else
		[ "$3" = 0 ] || patch -s -p1 < "$patch23" || return 1
	fi
	cd hostapd
	printf '%s\n' CONFIG_DRIVER_NL80211=y CONFIG_LIBNL32=y CONFIG_IEEE80211N=y CONFIG_IEEE80211AC=y \
		CONFIG_IEEE80211AX=y CONFIG_IEEE80211BE=y CONFIG_SAE=y CONFIG_CTRL_IFACE=y CONFIG_DEBUG_FILE=y \
		CONFIG_NO_RANDOM_POOL=y > .config
	CFLAGS="-g -O1 -I$nl/include/libnl3 -MMD" LDFLAGS="-L$w/lib -L$nl/lib -Wl,-rpath,$nl/lib" make -s -j"$(nproc)" hostapd hostapd_cli > ../make.log 2>&1 ||
		{ tail -5 ../make.log; return 1; }
	cd "$here"
}
conf() {	# conf FILE IFACE SSID CHANNEL [mld]
	{ printf 'interface=%s\ndriver=nl80211\nctrl_interface=%s/ctrl\nssid=%s\nhw_mode=g\nchannel=%s\n' "$2" "$D" "$3" "$4"
	  printf 'ieee80211n=1\nieee80211ax=1\nieee80211be=1\nwpa=2\nwpa_key_mgmt=SAE\nrsn_pairwise=CCMP\nieee80211w=2\nsae_password=hwsim-pass-1\nsae_pwe=1\n'
	  [ -n "${5:-}" ] && echo mld_ap=1; } > "$1"
}
run() {	# run NAME SCENARIO -> "DIED|ALIVE <bad ADD reply> <plain state>"
	H=$w/$1/hostapd/hostapd; HC=$w/$1/hostapd/hostapd_cli; D=/run/hostapd-mld-hwsim; rm -rf $D; mkdir -p $D
	modprobe -r mac80211_hwsim 2>/dev/null
	case "$2" in
	A) modprobe mac80211_hwsim radios=1 mlo=0 ;;
	B) modprobe mac80211_hwsim radios=1 mlo=1 channels=1 ;;
	C) modprobe mac80211_hwsim radios=2 mlo=0 ;;
	esac || { echo "MODPROBE-FAILED"; return; }
	sleep 1
	W=$(ls /sys/class/ieee80211/*/device/net 2>/dev/null | grep -m1 '^wlan')
	P=$(basename "$(readlink -f /sys/class/net/$W/phy80211)")
	W2=$(ls /sys/class/ieee80211/*/device/net 2>/dev/null | grep '^wlan' | grep -vx "$W" | head -n1)
	[ "$2" = C ] || iw phy "$P" interface add hwmld0 type __ap
	conf $D/plain.conf "$W" hw-plain 1
	conf $D/l0.conf hwmld0 hw-mld 1 mld; conf $D/l1.conf hwmld0 hw-mld 6 mld
	if [ "$2" = C ]; then
		conf $D/two.conf "$W2" hw-plain2 1
		conf $D/bss.conf hwmld0 hw-mld 1 mld
		sed -e '/^driver=/d; /^hw_mode=/d; /^channel=/d; /^ieee80211[a-v]*=/d' -e 's/^interface=/bss=/' $D/bss.conf |
			sed '/^bss=/a bssid=02:00:00:00:77:01' >> $D/two.conf
		P2=$(basename "$(readlink -f /sys/class/net/$W2/phy80211)")
	fi
	$H -B -P $D/pid -t -f $D/hostapd.log -g $D/global
	sleep 1
	$HC -p $D -i global raw ADD bss_config=$P:$D/plain.conf > /dev/null; sleep 2
	if [ "$2" = C ]; then r=$($HC -p $D -i global raw ADD bss_config=$P2:$D/two.conf 2>&1 | tail -n1)
	elif [ "$2" = A ]; then r=$($HC -p $D -i global raw ADD bss_config=hwmld0:$D/l0.conf 2>&1 | tail -n1)
	else $HC -p $D -i global raw ADD bss_config=$P:$D/l0.conf > /dev/null; sleep 2
	     r=$($HC -p $D -i global raw ADD bss_config=$P:$D/l1.conf 2>&1 | tail -n1); fi
	sleep 3
	p=$(cat $D/pid 2>/dev/null)
	if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then a=ALIVE; else a=DIED; fi
	s=$($HC -p $D/ctrl -i "$W" status 2>/dev/null | sed -n 's/^state=//p')
	[ -n "$p" ] && kill "$p" 2>/dev/null; sleep 1
	modprobe -r mac80211_hwsim
	case "$r" in *timed\ out*) r=TIMEOUT ;; esac
	echo "$a ${r:-none} ${s:--}"
}
build before 0 0 || { echo "build (before) failed"; exit 1; }
build mid 1 0 || { echo "build (mid) failed"; exit 1; }
build after 1 1 || { echo "build (after) failed"; exit 1; }
fail=0
for c in "before A DIED" "before B DIED" "mid C DIED" "after C ALIVE FAIL ENABLED" "after A ALIVE FAIL ENABLED" "after B ALIVE FAIL ENABLED"; do
	set -- $c; got=$(run "$1" "$2")
	case "$3" in
	DIED) want="DIED"; case "$got" in DIED*) ok=1 ;; *) ok=0 ;; esac ;;
	*) want="$3 $4 $5"; [ "$got" = "$want" ] && ok=1 || ok=0 ;;
	esac
	if [ $ok = 1 ]; then echo "ok   $1 $2: $got"; else echo "FAIL $1 $2: want [$want] got [$got]"; fail=1; fi
done
if [ $fail = 0 ]; then echo "ALL OK (6 checks)"; else echo FAILED; fi
exit $fail
