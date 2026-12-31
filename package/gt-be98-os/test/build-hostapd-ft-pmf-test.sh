#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Build and run hostapd-ft-pmf-test (test/hostapd-ft-pmf-test.c: patches 0024 and 0025, 802.11r with a driver that
# owns the login, PMF stations) on the BUILD host from a hostapd tree that carries the board patches (0001-0025).
# No radio, no root, no libnl; address and undefined-behaviour checks of the compiler are on.
#   sh test/build-hostapd-ft-pmf-test.sh HOSTAPD_SRC WORKDIR
#   sh test/build-hostapd-ft-pmf-test.sh --selftest HOSTAPD_SRC WORKDIR
# --selftest: the given tree GREEN, and RED with each rule taken out (the list `mut` below).
# Exit 0 GREEN, 1 RED.
set -eu
st=0; [ "${1:-}" = --selftest ] && { st=1; shift; }
src=${1:?HOSTAPD_SRC}; w=${2:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$w"
grep -q 'ap_sta_ft_auth_sm' "$src/src/ap/sta_info.c" || { echo "$src: no 0024 in this tree" >&2; exit 1; }
prep() {
	rm -rf "$w/b"; cp -a "$src" "$w/b"
	( cd "$w/b/hostapd"
	  make -s clean >/dev/null 2>&1 || true
	  find .. \( -name '*.o' -o -name '*.d' \) -exec rm -f {} +
	  printf '%s\n' CONFIG_DRIVER_NONE=y CONFIG_IEEE80211N=y CONFIG_IEEE80211AC=y CONFIG_IEEE80211AX=y \
		CONFIG_IEEE80211BE=y CONFIG_SAE=y CONFIG_IEEE80211R=y CONFIG_OCV=y CONFIG_CTRL_IFACE=y \
		CONFIG_NO_RANDOM_POOL=y > .config
	  cat > ftpmf.mk <<'MK'
FTPMF := ftpmf.o
_OBJS_VAR := FTPMF
include ../src/objs.mk
FP_OBJS = $(filter-out %/hostapd/main.o %/src/drivers/drivers.o,$(OBJS)) $(FTPMF)
hostapd-ft-pmf-test: $(FP_OBJS)
	$(Q)$(LDO) $(LDFLAGS) -o $@ $(FP_OBJS) $(LIBS)
MK
	)
}
run() {	# run NAME: build what is in $w/b, run it
	cp "$here/hostapd-ft-pmf-test.c" "$w/b/hostapd/ftpmf.c"
	( cd "$w/b/hostapd"
	  CFLAGS="-g -O1 -MMD -fsanitize=address,undefined -fno-sanitize=alignment" LDFLAGS="-fsanitize=address,undefined" \
	  make -s -j"$(nproc)" -f Makefile -f ftpmf.mk hostapd-ft-pmf-test CC="${HOSTCC:-gcc}" > "$w/$1.make" 2>&1 ) ||
		{ grep -m5 "error" "$w/$1.make" || tail -5 "$w/$1.make"; echo "does not build"; return 2; }
	ASAN_OPTIONS=detect_leaks=0 UBSAN_OPTIONS=halt_on_error=1 "$w/b/hostapd/hostapd-ft-pmf-test" "$w/ft.conf" ${FT_DEBUG:+-d} > "$w/$1.out" 2>&1
}
prep
rc=0; run given || rc=$?
[ $rc = 2 ] || cat "$w/given.out"
[ $rc = 0 ] || { echo "RED"; exit 1; }
[ $st = 1 ] || exit 0
n=0; miss=0
mut() {	# mut NAME FILE OLD NEW (python: OLD must be there exactly once)
	f=$w/b/src/ap/$2; cp -p "$f" "$w/keep"
	python3 -I -c 'import sys
p, a, b = sys.argv[1:4]; s = open(p).read()
sys.exit("the text is there %d times" % s.count(a)) if s.count(a) != 1 else open(p, "w").write(s.replace(a, b))' "$f" "$3" "$4" ||
		{ echo "RED (selftest: $1 not applied)"; exit 1; }
	n=$((n + 1)); m=0; run "$1" || m=$?
	if [ $m = 1 ]; then echo "found    $1: $(grep -c '^RED ' "$w/$1.out") red"; else miss=$((miss + 1)); echo "NOT FOUND $1 (rc $m)"; fi
	cp "$w/keep" "$f"; touch "$f"
}
mut old-sm sta_info.c 'if ((sta->flags & WLAN_STA_MFP) && ap_sta_is_authorized(sta)) {' 'if (0) {'
mut upstream-only sta_info.c 'if ((sta->flags & WLAN_STA_MFP) && ap_sta_is_authorized(sta)) {' \
	'if ((hapd->iface->drv_flags2 & WPA_DRIVER_FLAGS2_AP_SME) && (sta->flags & WLAN_STA_MFP) && ap_sta_is_authorized(sta)) {'
mut answer-from-old ieee802_11.c 'wpa_ft_fbt_send(sta->ft_wpa_sm ? sta->ft_wpa_sm :' 'wpa_ft_fbt_send(0 ? sta->ft_wpa_sm :'
mut alg-at-auth ieee802_11.c 'if (ft_sm != sta->ft_wpa_sm)' 'if (1)'
mut no-mic drv_callbacks.c 'req_ies_len) ==
		    WLAN_STATUS_SUCCESS &&' 'req_ies_len) !=
		    0xffff &&'
mut no-replace drv_callbacks.c 'if (fte && wpa_ft_auth_completed(sta->ft_wpa_sm) &&' 'if (0 && fte &&'
mut ft-skips-saquery drv_callbacks.c '	if (!sta->sa_query_timed_out) {' '	if (!sta->sa_query_timed_out && (sta->auth_alg != WLAN_AUTH_FT)) {'
mut saquery-stays ieee802_11.c '	ap_sta_stop_sa_query(hapd, sta);

	if (FULL_AP' '
	if (FULL_AP'
mut gtk-too-early wpa_auth_ft.c '	if (status == WLAN_STATUS_SUCCESS)
		wpa_auth_ensure_group_init(sm);' ''
mut rrb-open wpa_auth_ft.c '	if (!wpa_auth->conf.ft_over_ds) {
		wpa_printf(MSG_DEBUG, "FT: Over-DS option disabled - discard");' '	if (0) {
		wpa_printf(MSG_DEBUG, "FT: Over-DS option disabled - discard");'
[ $miss = 0 ] && { echo "GREEN (selftest: given GREEN, $n of $n faults found)"; exit 0; }
echo "RED (selftest: $miss of $n faults not found)"; exit 1
