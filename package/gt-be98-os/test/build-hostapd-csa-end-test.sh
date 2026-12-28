#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Build and run hostapd-csa-end-test (test/hostapd-csa-end-test.c) on the BUILD host from a hostapd tree that
# carries the board patches (0001-0014, 0016-0022), the way build-hostapd-dfs-bg-test.sh builds its test (the
# target's .config, no libnl, driver "none", the driver and beacon calls wrapped).
#   sh test/build-hostapd-csa-end-test.sh HOSTAPD_SRC WORKDIR
#   sh test/build-hostapd-csa-end-test.sh --selftest HOSTAPD_SRC WORKDIR
# --selftest: also builds the tree without 0021 (its C checks must be RED) and without 0020 and 0021 (the E
# and S checks too). WORKDIR is scratch. Exit 0 GREEN (selftest: GREEN + both controls RED), 1 RED.
set -eu
st=0; [ "${1:-}" = --selftest ] && { st=1; shift; }
src=${1:?HOSTAPD_SRC}; w=${2:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
pd=$here/../../../board/gt-be98-mainline/patches/hostapd
mkdir -p "$w"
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
	  { echo '#define CSA_END_TEST_DRIVERS 1'; cat "$here/hostapd-csa-end-test.c"; } > csaend.c
	  cat > csaend.mk <<'MK'
CSAE := csaend.o
_OBJS_VAR := CSAE
include ../src/objs.mk
CE_OBJS = $(filter-out %/hostapd/main.o %/src/drivers/drivers.o,$(OBJS)) $(CSAE)
CE_WRAP = hostapd_start_dfs_cac hostapd_switch_channel hostapd_disable_iface hostapd_enable_iface \
	eloop_register_timeout eloop_cancel_timeout eloop_is_timeout_registered ieee802_11_set_beacon \
	hostapd_neighbor_set_own_report hostapd_refresh_all_iface_beacons hostapd_logger wpa_msg
hostapd-csa-end-test: $(CE_OBJS)
	$(Q)$(LDO) $(LDFLAGS) $(addprefix -Wl$(comma)--wrap=,$(CE_WRAP)) -o $@ $(CE_OBJS) $(LIBS)
comma := ,
MK
	  make -s -j"$(nproc)" -f Makefile -f csaend.mk hostapd-csa-end-test CC="${HOSTCC:-gcc}" >/dev/null )
	cp "$w/b/hostapd/hostapd-csa-end-test" "$2"
}
grep -q 'AP_CSA_FAILED' "$src/src/ap/drv_callbacks.c" || { echo "$src: no 0020 in this tree" >&2; exit 1; }
build "$src" "$w/t-given"
echo "=== the given tree"
rc=0; "$w/t-given" || rc=$?
[ "$st" = 1 ] || exit $rc
[ $rc = 0 ] || { echo "RED (selftest: the given tree is RED)"; exit 1; }
fail=0
rm -rf "$w/cb"; cp -a "$src" "$w/cb"
# 0022 sits on top of 0021's code: off first
(cd "$w/cb" && patch -p1 -R -s < "$pd/0022-dfs-start-narrower-during-a-non-occupancy-period.patch")
for k in 0021-dfs-background-chain-after-any-switch 0020-csa-ends-where-the-radio-is; do
	(cd "$w/cb" && patch -p1 -R -s < "$pd/$k.patch")
	build "$w/cb" "$w/t-cb"
	echo "=== control: without $k (must be RED)"
	if "$w/t-cb" > "$w/cb.out" 2>&1; then echo "  BLIND: GREEN"; fail=1
	else echo "  ok: RED ($(grep -c '^RED ' "$w/cb.out") checks: $(grep '^RED ' "$w/cb.out" | cut -c6-7 | sort -u | tr '\n' ' '))"; fi
done
[ $fail = 0 ] && { echo "GREEN (selftest)"; exit 0; }
echo "RED (selftest)"; exit 1
