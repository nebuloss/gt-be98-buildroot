#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Build and run hostapd-acl-allow-test (test/hostapd-acl-allow-test.c) on the BUILD host from a hostapd tree that
# carries the board patches (driver "none", no libnl), as build-hostapd-link-sta-test.sh does.
#   sh test/build-hostapd-acl-allow-test.sh [--selftest] HOSTAPD_SRC WORKDIR
# --selftest: the given tree GREEN, and three controls RED, built side by side: without 0034, without its login half
# (ieee802_11.c), without its association half (drv_callbacks.c). Exit 0 GREEN, 1 RED.
set -eu
st=0; [ "${1:-}" = --selftest ] && { st=1; shift; }
src=${1:?HOSTAPD_SRC}; w=${2:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
p=$here/../../../board/gt-be98-mainline/patches/hostapd/0034-acl-accept-list-is-hostapds-too.patch
mkdir -p "$w"
build() {	# build NAME [FILE...]: the tree with 0034 taken back (in these files only)
	t=$w/$1; shift
	rm -rf "$t"; cp -a "$src" "$t"
	if [ $# -gt 0 ]; then
		cp -a "$t/src/ap" "$t/ap.given"
		(cd "$t" && patch -p1 -R -s < "$p")
		mv "$t/src/ap" "$t/ap.old"; mv "$t/ap.given" "$t/src/ap"
		for f; do cp "$t/ap.old/$f" "$t/src/ap/$f"; done
	fi
	( cd "$t/hostapd"
	  make -s clean >/dev/null 2>&1 || true
	  find .. \( -name '*.o' -o -name '*.d' \) -exec rm -f {} +
	  printf '%s\n' CONFIG_DRIVER_NONE=y CONFIG_IEEE80211N=y CONFIG_IEEE80211AC=y CONFIG_IEEE80211AX=y \
		CONFIG_IEEE80211BE=y CONFIG_SAE=y CONFIG_CTRL_IFACE=y CONFIG_NO_RANDOM_POOL=y > .config
	  cp "$here/hostapd-acl-allow-test.c" aclallow.c
	  cat > aclallow.mk <<'MK'
ACLALLOW := aclallow.o
_OBJS_VAR := ACLALLOW
include ../src/objs.mk
AA_OBJS = $(filter-out %/hostapd/main.o %/src/drivers/drivers.o,$(OBJS)) $(ACLALLOW)
hostapd-acl-allow-test: $(AA_OBJS)
	$(Q)$(LDO) $(LDFLAGS) -Wl,--wrap=hostapd_drv_send_mlme -o $@ $(AA_OBJS) $(LIBS)
MK
	  make -s -j4 -f Makefile -f aclallow.mk hostapd-acl-allow-test CC="${HOSTCC:-gcc}" ) > "$t.log" 2>&1 || { echo "does not build" > "$t.out"; echo 2 > "$t.rc"; return 0; }
	r=0; timeout 20 "$t/hostapd/hostapd-acl-allow-test" > "$t.out" 2>&1 || r=$?; echo $r > "$t.rc"
}
build given &
if [ $st = 1 ]; then
	build none ieee802_11.c drv_callbacks.c &
	build nologin ieee802_11.c &
	build noassoc drv_callbacks.c &
fi
wait
cat "$w/given.out"; rc=$(cat "$w/given.rc")
[ "$rc" = 0 ] || { tail -5 "$w/given.log"; echo "RED"; exit 1; }
[ $st = 1 ] || exit 0
for c in none nologin noassoc; do
	echo "control $c: rc $(cat "$w/$c.rc"), red: $(sed -n 's/^RED  \([A-Z][0-9]\).*/\1/p' "$w/$c.out" | tr '\n' ' ')"
	[ "$(cat "$w/$c.rc")" = 1 ] || { echo "RED (selftest: control $c is not RED by behaviour)"; exit 1; }
done
echo "GREEN (selftest: given GREEN, the controls RED)"
