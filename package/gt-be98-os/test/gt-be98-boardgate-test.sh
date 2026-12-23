#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# [BOARD-GATE] the GT-BE98's side of the RT-BE86U leaf-line gates: an image whose
# release file has no "board RT-BE86U" line (the GT-BE98's, or none at all) keeps
# its RC behaviour. The RT-BE86U's side is in the feature tests (they write the
# board line). Desk-only, no root.
#   sh gt-be98-boardgate-test.sh            the checks
#   sh gt-be98-boardgate-test.sh --mutants  each gate removed must fail a check
set -u
here=$(cd "$(dirname "$0")" && pwd)
SRC=$here/../src
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
n=0; fail=0
check() {	# name want got
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=$((fail + 1)); fi
}

# the gated scripts, and how many gate sites each carries (a removed gate
# drops the count: this check names the file)
GATED="sbin/gt-be98-lan:6 init.d/gt-be98-lan:7 init.d/gt-be98-drivers:1 sbin/gt-be98-rfscan:4
sbin/gt-be98-wan:4 sbin/gt-be98-l2:5 sbin/gt-be98-netguard:6 sbin/gt-be98-wifi-sta:7
init.d/gt-be98-wifi:2 sbin/gt-be98-wifi-gen:8 sbin/gt-be98-macaddr:5"

run() {	# <src dir>: the checks against that tree
	S=$1
	printf 'release=test\n' > "$T/rel-gt"
	printf 'release=test\nboard RT-BE86U\n' > "$T/rel-86"
	# a mesh leaf's configuration: a station block with trunk=1, LAN_PORT_rnr0 enabled
	printf 'station=bcawl1\nssid=Up\ntrunk=1\n' > "$T/nets"
	printf 'WIFI_NETWORKS="%s"\n' "$T/nets" > "$T/wifi"
	printf 'LAN_PORT_rnr0="native=none tagged=20 enabled=1"\n' > "$T/lan"
	lan() { GT_BE98_RELEASE_FILE=$1 GT_BE98_WIFI_CONFS="$T/wifi" LAN_CONF_FILE="$T/lan" \
		GT_BE98_LAN_RUN="$T/run" sh "$S/sbin/gt-be98-lan" "$2" "${3:-}" 2>/dev/null; }
	check "GT-BE98: a leaf configuration is no mesh leaf (gt-be98-lan leaf)" no "$(lan "$T/rel-gt" leaf)"
	check "GT-BE98: rnr0 stays the uplink (rnr0-role)" uplink "$(lan "$T/rel-gt" rnr0-role)"
	check "no release file: rnr0 stays the uplink" uplink "$(lan "$T/nonexistent" rnr0-role)"
	check "RT-BE86U (control): the same configuration is a leaf, rnr0 its LAN port" "yes lan" \
		"$(lan "$T/rel-86" leaf) $(lan "$T/rel-86" rnr0-role)"
	mkdir -p "$T/run"
	check "GT-BE98: detect rnr4 refused, the RC port list" 1 \
		"$(lan "$T/rel-gt" detect rnr4 | grep -c 'port must be a jack 4..7 or rnr0, rnr2, rnr3"')"
	check "GT-BE98: detect-status rnr4 is a usage error (rc 2)" 2 \
		"$(lan "$T/rel-gt" detect-status rnr4 > /dev/null; echo $?)"
	check "GT-BE98: no detect-rnr4 result file" no "$([ -e "$T/run/detect-rnr4.json" ] && echo yes || echo no)"
	[ -n "${NOCOUNT:-}" ] || for g in $GATED; do
		f=${g%:*}; k=${g#*:}
		check "gate sites in $f" "$k" "$(grep -c "board_rtbe86u\|board_alloc\|board RT-BE86U\|board86" "$S/$f")"
	done
}

if [ "${1:-}" = --mutants ]; then
	k=0
	for m in "s/^\tboard_rtbe86u || return 1\t# \[BOARD-GATE\].*$//" \
		 "s/case \"\$port\" in rnr\[4-6\]) board_rtbe86u || fail_json/case \"\$port\" in rnr[4-6]) true || fail_json/"; do
		rm -rf "$T/m"; cp -a "$SRC" "$T/m"
		sed -i "$m" "$T/m/sbin/gt-be98-lan"
		if cmp -s "$SRC/sbin/gt-be98-lan" "$T/m/sbin/gt-be98-lan"; then echo "FAIL mutant did not apply: $m"; fail=$((fail + 1)); continue; fi
		o=$(NOCOUNT=1 run "$T/m")
		if echo "$o" | grep -q '^FAIL'; then echo "ok   mutant killed: $m"; k=$((k + 1)); else echo "FAIL mutant survived: $m"; fail=$((fail + 1)); fi
	done
	echo "mutants: $k killed, $fail failed"
	[ $fail = 0 ]; exit
fi
run "$SRC"
echo "boardgate: $((n - fail))/$n ok"
[ $fail = 0 ]
