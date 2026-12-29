#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Build and run hostapd-dfs-wide-test (test/hostapd-dfs-wide-test.c) on the
# BUILD host from a hostapd tree that carries the board patches (0001-0007 + 0010),
# the way build-hostapd-dfs-bg-test.sh builds its test (the target's .config,
# no libnl, driver "none", the driver calls wrapped).
#   sh test/build-hostapd-dfs-wide-test.sh HOSTAPD_SRC WORKDIR
#   sh test/build-hostapd-dfs-wide-test.sh --selftest HOSTAPD_SRC WORKDIR
# --selftest: also builds two controls: the tree with 0022 reversed (the start
# during a non-occupancy period, nop1..nop7: all but nop3 must be RED) and the
# tree with 0010 reversed (RED on both radios); GREEN on the given tree. WORKDIR is
# scratch. Exit 0 GREEN (selftest: GREEN + the control RED), 1 RED.
set -eu
st=0; [ "${1:-}" = --selftest ] && { st=1; shift; }
src=${1:?HOSTAPD_SRC}; w=${2:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
pd=$here/../../../board/gt-be98-mainline/patches/hostapd
p8=$pd/0010-dfs-zero-wait-at-the-configured-width.patch
mkdir -p "$w"
common='driver=nl80211\nssid=t\ncountry_code=US\nieee80211d=1\nieee80211h=1\nhw_mode=a\nenable_background_radar=1\nieee80211n=1\nht_capab=[HT40+]\nieee80211ac=1\nvht_capab=[VHT160]\nvht_oper_chwidth=2\n'
printf "interface=bcawl0\n${common}channel=36\nvht_oper_centr_freq_seg0_idx=50\n" > "$w/lo.conf"
printf "interface=bcawl1\n${common}channel=100\nvht_oper_centr_freq_seg0_idx=114\n" > "$w/hi.conf"
nop='driver=nl80211\nssid=t\ncountry_code=DE\nieee80211d=1\nieee80211h=1\nhw_mode=a\nchannel=100\nchanlist=100-112 132-136\nieee80211n=1\nht_capab=[HT40+]\nieee80211ac=1\nvht_oper_chwidth=1\nvht_oper_centr_freq_seg0_idx=106\n'
printf "interface=bcawl1\n${nop}" > "$w/nop.conf"
printf "interface=bcawl1\n${nop}enable_background_radar=1\n" > "$w/nop5.conf"
nopconf() { [ "$1" = 5 ] || [ "$1" = 7 ] && echo "$w/nop5.conf" || echo "$w/nop.conf"; }
build() {	# build <tree> <out>
	rm -rf "$w/b"; cp -a "$1" "$w/b"
	( cd "$w/b/hostapd"
	  make -s clean >/dev/null 2>&1 || true
	  find .. \( -name '*.o' -o -name '*.d' \) -exec rm -f {} +
	  if [ -f .config ]; then cp .config .config.target; else cp defconfig .config.target; fi
	  sed -e 's/^CONFIG_DRIVER_NL80211=y/# CONFIG_DRIVER_NL80211 is not set/' \
	      -e 's/^CONFIG_LIBNL32=y/# CONFIG_LIBNL32 is not set/' \
	      -e 's/^CONFIG_VLAN_NETLINK=y/# CONFIG_VLAN_NETLINK is not set/' \
	      -e '/^CONFIG_DRIVER_NONE/d' .config.target > .config
	  echo CONFIG_DRIVER_NONE=y >> .config
	  cp "$here/hostapd-dfs-wide-test.c" dfswide.c
	  cat > dfswide.mk <<'MK'
DFSW := dfswide.o
_OBJS_VAR := DFSW
include ../src/objs.mk
DW_OBJS = $(filter-out %/hostapd/main.o %/src/drivers/drivers.o,$(OBJS)) $(DFSW)
hostapd-dfs-wide-test: $(DW_OBJS)
	$(Q)$(LDO) $(LDFLAGS) -Wl,--wrap=hostapd_start_dfs_cac -Wl,--wrap=hostapd_switch_channel -Wl,--wrap=hostapd_disable_iface -Wl,--wrap=hostapd_enable_iface -Wl,--wrap=eloop_register_timeout -Wl,--wrap=eloop_cancel_timeout -Wl,--wrap=hostapd_setup_interface_complete -o $@ $(DW_OBJS) $(LIBS)
MK
	  make -s -j"$(nproc)" -f Makefile -f dfswide.mk hostapd-dfs-wide-test CC="${HOSTCC:-gcc}" >/dev/null )
	cp "$w/b/hostapd/hostapd-dfs-wide-test" "$2"
}
run() {	# run <binary>: both radios, rc 0 only when both are GREEN
	rc=0
	echo "--- 5 GHz-low, 36/160"; "$1" lo "$w/lo.conf" || rc=1
	echo "--- 5 GHz-high, 100/160"; "$1" hi "$w/hi.conf" || rc=1
	echo "--- 5 GHz-high, 100/80 in its non-occupancy period"
	for k in 1 2 3 4 5 6 7; do "$1" nop$k "$(nopconf $k)" || rc=1; done
	return $rc
}
grep -q 'dfs_narrow_serving' "$src/src/ap/dfs.c" || { echo "$src: no 0010 in this tree" >&2; exit 1; }
build "$src" "$w/t-given"
echo "=== the given tree"
rc=0; run "$w/t-given" || rc=$?
[ "$st" = 1 ] || exit $rc
[ $rc = 0 ] || { echo "RED (selftest: the given tree is RED)"; exit 1; }
echo "=== control: the same tree with 0022 reversed (nop1-2 and nop4-7 must be RED)"
rm -rf "$w/ca"; cp -a "$src" "$w/ca"
(cd "$w/ca" && patch -p1 -R -s < "$pd/0022-dfs-start-narrower-during-a-non-occupancy-period.patch")
build "$w/ca" "$w/t-ca"
blind=0
for k in 1 2 4 5 6 7; do
	if "$w/t-ca" nop$k "$(nopconf $k)" > "$w/ca-$k.out" 2>&1; then echo "  nop$k: BLIND-GREEN"; blind=1
	else echo "  nop$k: RED ($(grep '^RED ' "$w/ca-$k.out" | head -1 | cut -c5-120))"; fi
done
[ $blind = 0 ] || { echo "RED (selftest)"; exit 1; }
echo "=== control: the same tree with 0010 reversed (must be RED on both radios)"
rm -rf "$w/cb"; cp -a "$src" "$w/cb"
# 0022, 0021 and 0020 sit on top of 0010's code: off first
for k in 0022-dfs-start-narrower-during-a-non-occupancy-period 0021-dfs-background-chain-after-any-switch 0020-csa-ends-where-the-radio-is; do
	[ ! -f "$pd/$k.patch" ] || (cd "$w/cb" && patch -p1 -R -s < "$pd/$k.patch")
done
(cd "$w/cb" && patch -p1 -R -s < "$p8")
build "$w/cb" "$w/t-cb"
lo=0; hi=0
"$w/t-cb" lo "$w/lo.conf" > "$w/cb-lo.out" 2>&1 || lo=1
"$w/t-cb" hi "$w/hi.conf" > "$w/cb-hi.out" 2>&1 || hi=1
echo "  lo: $([ $lo = 1 ] && echo RED || echo BLIND-GREEN) ($(grep -c '^RED ' "$w/cb-lo.out") checks)"
echo "  hi: $([ $hi = 1 ] && echo RED || echo BLIND-GREEN) ($(grep -c '^RED ' "$w/cb-hi.out") checks)"
[ $lo = 1 ] && [ $hi = 1 ] && { echo "GREEN (selftest)"; exit 0; }
echo "RED (selftest)"; exit 1
