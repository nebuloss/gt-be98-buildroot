#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Build and run hostapd-owe-group-test (test/hostapd-owe-group-test.c: patch 0026, CVE-2026-151535) on the BUILD host
# from a hostapd tree that carries the board patches. No radio, no root, no libnl; address and undefined-behaviour
# checks of the compiler are on.
#   sh test/build-hostapd-owe-group-test.sh HOSTAPD_SRC WORKDIR
#   sh test/build-hostapd-owe-group-test.sh --selftest HOSTAPD_SRC WORKDIR
# --selftest: the given tree GREEN; without 0026 the address check stops it; RED with each half of 0026 taken out.
# Exit 0 GREEN, 1 RED.
set -eu
st=0; [ "${1:-}" = --selftest ] && { st=1; shift; }
src=${1:?HOSTAPD_SRC}; w=${2:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$w"
rm -rf "$w/b"; cp -a "$src" "$w/b"
( cd "$w/b/hostapd"
  make -s clean >/dev/null 2>&1 || true
  find .. \( -name '*.o' -o -name '*.d' \) -exec rm -f {} +
  printf '%s\n' CONFIG_DRIVER_NONE=y CONFIG_IEEE80211N=y CONFIG_IEEE80211AC=y CONFIG_IEEE80211AX=y \
	CONFIG_IEEE80211BE=y CONFIG_SAE=y CONFIG_OWE=y CONFIG_CTRL_IFACE=y CONFIG_NO_RANDOM_POOL=y > .config
  cat > owegrp.mk <<'MK'
OWEGRP := owegrp.o
_OBJS_VAR := OWEGRP
include ../src/objs.mk
OG_OBJS = $(filter-out %/hostapd/main.o %/src/drivers/drivers.o,$(OBJS)) $(OWEGRP)
hostapd-owe-group-test: $(OG_OBJS)
	$(Q)$(LDO) $(LDFLAGS) -o $@ $(OG_OBJS) $(LIBS)
MK
)
run() {	# run NAME: build what is in $w/b, run it. 0 GREEN, 1 RED, 3 stopped by the address check, 2 does not build
	cp "$here/hostapd-owe-group-test.c" "$w/b/hostapd/owegrp.c"
	( cd "$w/b/hostapd"
	  CFLAGS="-g -O1 -MMD -fsanitize=address,undefined -fno-sanitize=alignment" LDFLAGS="-fsanitize=address,undefined" \
	  make -s -j"$(nproc)" -f Makefile -f owegrp.mk hostapd-owe-group-test CC="${HOSTCC:-gcc}" > "$w/$1.make" 2>&1 ) ||
		{ grep -m5 "error" "$w/$1.make" || tail -5 "$w/$1.make"; echo "does not build"; return 2; }
	r=0
	ASAN_OPTIONS=detect_leaks=0 UBSAN_OPTIONS=halt_on_error=1 "$w/b/hostapd/hostapd-owe-group-test" "$w/owe.conf" \
		${OWE_DEBUG:+-d} > "$w/$1.out" 2>&1 || r=$?
	grep -q 'ERROR: AddressSanitizer: heap-buffer-overflow' "$w/$1.out" && return 3
	return $r
}
rc=0; run given || rc=$?
[ $rc = 2 ] || cat "$w/given.out"
[ $rc = 0 ] || { echo "RED"; exit 1; }
[ $st = 1 ] || exit 0
n=0; miss=0; f=$w/b/src/ap/wpa_auth.c; cp -p "$f" "$w/keep"
L='	if (mic_len > sizeof(mic) ||
	    data_len < sizeof(*hdr) + sizeof(*key) + mic_len)'
O='	if (data_len < sizeof(*hdr) + sizeof(*key))'
C='		sm->hash_alg = RSN_HASH_NOT_SPECIFIED;
'
mut() {	# mut NAME WANTED_RC OLD NEW [OLD NEW] (python: OLD must be there exactly once)
	m=$1; want=$2; shift 2
	python3 -I -c 'import sys
p, r = sys.argv[1], sys.argv[2:]; s = open(p).read()
for a, b in zip(r[::2], r[1::2]):
    if s.count(a) != 1: sys.exit("the text is there %d times" % s.count(a))
    s = s.replace(a, b)
open(p, "w").write(s)' "$f" "$@" || { echo "RED (selftest: $m not applied)"; exit 1; }
	n=$((n + 1)); g=0; run "$m" || g=$?
	if [ $g = "$want" ]; then echo "found    $m (rc $g): $(grep -m1 -o 'WRITE of size [0-9]*\|READ of size [0-9]*\|^RED  .*' "$w/$m.out")"
	else miss=$((miss + 1)); echo "NOT FOUND $m (rc $g, wanted $want)"; fi
	cp "$w/keep" "$f"; touch "$f"
}
mut without-0026 3 "$L" "$O" "$C" ''
mut no-length-check 3 "$L" "$O"
mut hash-kept 1 "$C" ''
[ $miss = 0 ] && { echo "GREEN (selftest: given GREEN, $n of $n faults found)"; exit 0; }
echo "RED (selftest: $miss of $n faults not found)"; exit 1
