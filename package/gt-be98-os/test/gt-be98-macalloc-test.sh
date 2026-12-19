#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# [MAC-ALLOC] Unit + whole-unit test of sbin/gt-be98-macalloc, the one
# allocator of the derived addresses: sh test/gt-be98-macalloc-test.sh
#   1. the allocator alone (fixed / addr / block, the remap order, determinism)
#   2. a GT-BE98-shaped unit whose base MAC ends in ..1c: the Runner ports
#      (gt-be98-macaddr --claims, LA(base)+n) and the 6 GHz anchor's LA block
#      (gt-be98-wifi-gen -K 1: LA(base+8) & ~7) overlap unless the generator is
#      given the ports' addresses (-E); with them the block moves
#   3. a sweep over all 256 low bytes of the base: every address of the unit
#      (ports, radios, every BSSID of 8 networks on 4 radios) distinct, the
#      firmware's mbss8 rule kept, the same result twice; and a control run
#      without -E that must find overlaps (the sweep can see what it tests)
# Addresses are RFC 7042 documentation MACs (00:00:5e:00:53:xx). Dev host,
# no device, no root.
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [BOARD-GATE] these checks exercise the RT-BE86U leaf line (mesh leaf, its jacks
# rnr3..rnr6, ...): its image's release file says "board RT-BE86U". The GT-BE98's
# side of each gate: gt-be98-boardgate-test.sh
BG86=$(mktemp); printf 'release=test\nboard RT-BE86U\n' > "$BG86"; export GT_BE98_RELEASE_FILE="$BG86"
A="$here/../src/sbin/gt-be98-macalloc"
MA="$here/../src/sbin/gt-be98-macaddr"
G="$here/../src/sbin/gt-be98-wifi-gen"
export GT_BE98_MACALLOC="$A"
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() {	# name expected actual
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
al() { printf '%s\n' "$@" | $SH "$A" 2> "$T/aerr" | tr '\n' '|'; }

# ---- 1. the allocator alone ----
check "fixed + free addr kept" "p0 00:00:5e:00:53:10|p1 02:00:5e:00:53:11|" \
	"$(al 'fixed p0 00:00:5e:00:53:10' 'addr p1 02:00:5e:00:53:11')"
check "addr taken -> octet 5 + 0x40" "p0 02:00:5e:00:53:11|p1 02:00:5e:00:53:51|" \
	"$(al 'fixed p0 02:00:5e:00:53:11' 'addr p1 02:00:5e:00:53:11')"
check "... reported" 1 "$(grep -c 'p1: 02:00:5e:00:53:11 is taken (p0): allocated 02:00:5e:00:53:51' "$T/aerr")"
check "addr: +0x40, +0x80, +0xc0, then +1" "a 02:00:5e:00:53:11|b 02:00:5e:00:53:51|c 02:00:5e:00:53:91|d 02:00:5e:00:53:d1|e 02:00:5e:00:53:12|" \
	"$(al 'addr a 02:00:5e:00:53:11' 'addr b 02:00:5e:00:53:11' 'addr c 02:00:5e:00:53:11' 'addr d 02:00:5e:00:53:11' 'addr e 02:00:5e:00:53:11')"
check "addr wraps octet 5 without a carry" "a 02:00:5e:00:53:f0|b 02:00:5e:00:53:30|" \
	"$(al 'addr a 02:00:5e:00:53:f0' 'addr b 02:00:5e:00:53:f0')"
check "block free: kept (low bits kept)" "b 02:00:5e:00:53:23|" "$(al 'block b 02:00:5e:00:53:23')"
check "block with one taken address -> next block of 8" "p 02:00:5e:00:53:22|b 02:00:5e:00:53:28|" \
	"$(al 'fixed p 02:00:5e:00:53:22' 'block b 02:00:5e:00:53:20')"
check "pfx block -> next stock LA prefix (6a -> 72), octets 1-5 kept" "p 6a:00:5e:00:53:05|b 72:00:5e:00:53:01|" \
	"$(al 'fixed p 6a:00:5e:00:53:05' 'block b 6a:00:5e:00:53:01 pfx')"
check "pfx ring wraps (d2 -> 62)" "p d2:00:5e:00:53:05|b 62:00:5e:00:53:01|" \
	"$(al 'fixed p d2:00:5e:00:53:05' 'block b d2:00:5e:00:53:01 pfx')"
check "a block owns its own addresses (same owner: no move)" "r 02:00:5e:00:53:21|r 02:00:5e:00:53:20|" \
	"$(al 'fixed r 02:00:5e:00:53:21' 'block r 02:00:5e:00:53:20')"
check "fixed clash: kept, warned" "a 00:00:5e:00:53:10|b 00:00:5e:00:53:10|1" \
	"$(al 'fixed a 00:00:5e:00:53:10' 'fixed b 00:00:5e:00:53:10')$(grep -c 'is also a' "$T/aerr")"
check "malformed: -, upper case normalised" "a -|b 02:00:5e:00:53:aa|" "$(al 'addr a 02:00:5e:00:53' 'addr b 02:00:5E:00:53:AA')"
check "all 256 of a /40 taken: none free, said so" "x -|1" \
	"$( { i=0; while [ $i -lt 256 ]; do printf 'fixed f%d 02:00:5e:00:53:%02x\n' $i $i; i=$((i + 1)); done; echo 'addr x 02:00:5e:00:53:00'; } |
		$SH "$A" 2> "$T/aerr" | tail -n1)|$(grep -c 'no free address' "$T/aerr")"
check "--awk prints the library" 1 "$($SH "$A" --awk | grep -c '^function ma_block(')"

# ---- a GT-BE98-shaped unit of base B ----
# ports: rnr0 = B (factory, from the DT), rnr1..rnr6 derived LA(B)+n
# radios (open-wifi MAC-FROM-BOARD): 5gl B+0x0c, 6g B+0x08, 5gh B+0x04 (a
# 24-bit add), 2g LA(B)
unit() {	# low byte of B (0..255)
	U=$T/u; rm -rf "$U"; mkdir -p "$U/net" "$U/conf.d" "$U/run"
	B=$(printf '00:00:5e:00:53:%02x' "$1")
	for p in 0 1 2 3 4 5 6; do
		mkdir -p "$U/net/rnr$p"
		if [ $p = 0 ]; then echo "$B" > "$U/net/rnr$p/address"; echo 0 > "$U/net/rnr$p/addr_assign_type"
		else printf '4e:aa:bb:cc:dd:%02x\n' $p > "$U/net/rnr$p/address"; echo 1 > "$U/net/rnr$p/addr_assign_type"; fi
	done
	printf 'ethaddr=%s\0' "$B" > "$U/uboot_env"
	GT_BE98_SYSNET="$U/net" GT_BE98_CONFD="$U/conf.d" GT_BE98_UBOOT_ENV="$U/uboot_env" GT_BE98_MAC_RUN="$U/run" \
		$SH "$MA" --claims > "$U/claims"
	M=$(awk -v x="$1" 'function a(v) { v += 0x5e0053 * 256 + x
		return sprintf("00:%02x:%02x:%02x:%02x:%02x", int(v / 2^32) % 256, int(v / 2^24) % 256, int(v / 65536) % 256, int(v / 256) % 256, v % 256) }
		BEGIN { printf "2g=02:00:5e:00:53:%02x 5gl=%s 5gh=%s 6g=%s\n", x, a(12), a(4), a(8) }')
}
nets() { i=1; while [ $i -le 8 ]; do printf 'network=%d\nssid=n%d\nsecurity=sae\npassphrase=password%d\nbands=2g 5gl 5gh 6g\nvlan=%d\n' $i $i $i $((10 + i)); i=$((i + 1)); done; }
nets > "$T/n8"
mkdir -p "$T/nosys"
ugen() {	# [extra gen options]
	rm -rf "$U/o"
	GT_BE98_SYSNET="$T/nosys" $SH "$G" -n "$T/n8" -o "$U/o" -s "$U/slots" -m "$M" -C 8 -K 1 "$@" 2> "$U/err"
}
# twice-used addresses: the ports, every BSSID, and each radio address that
# is not its own radio's anchor BSSID (an anchor = its radio: counted once)
dups() {
	{ awk '{ print $2 }' "$U/claims"; awk '$1 == "bss" { print $7 }' "$U/o/plan"
	  echo "$M" | tr ' ' '\n' | awk -F= -v plan="$U/o/plan" '
		BEGIN { while ((getline l < plan) > 0) { split(l, f, " "); if (f[1] == "bss" && f[6] == 0) an[f[7]] = 1 } }
		!($2 in an) { print $2 }'; } | sort | uniq -d | tr '\n' ' '
}
# the mbss8 rule: per radio one block (octets 0-4, octet 5 & 0xf8) for the
# secondaries, indices (octet 5 & 7) distinct and never the anchor's
mbss8() {
	awk '$1 == "bss" { d = $2; a = $7; s = $6
		i = index("0123456789abcdef", substr(a, 17, 1)) - 1 + (index("0123456789abcdef", substr(a, 16, 1)) - 1) * 16
		if (s == 0) { anc[d] = i % 8; next }
		blk = substr(a, 1, 15) ":" int(i / 8)
		if ((d in b) && b[d] != blk) print d ":block"
		b[d] = blk
		if ((d, i % 8) in seen) print d ":index-twice"
		seen[d, i % 8] = 1; idx[d, i % 8] = 1 }
		END { for (k in idx) { split(k, p, SUBSEP); if (p[2] == anc[p[1]]) print p[1] ":anchor-index" } }' "$U/o/plan" | sort -u | tr '\n' ' '
}

# ---- 2. the ..1c base ----
unit 28
check "..1c: ports LA(B)+n" "rnr0 00:00:5e:00:53:1c|rnr1 02:00:5e:00:53:1d|rnr2 02:00:5e:00:53:1e|rnr3 02:00:5e:00:53:1f|rnr4 02:00:5e:00:53:20|rnr5 02:00:5e:00:53:21|rnr6 02:00:5e:00:53:22|" \
	"$(tr '\n' '|' < "$U/claims")"
ugen; check "..1c without -E (control): accepted" 0 $?
check "..1c without -E: the 6 GHz anchor block 02:..:20-27 takes rnr4-6 (the overlap)" "02:00:5e:00:53:20 02:00:5e:00:53:21 02:00:5e:00:53:22 " "$(dups)"
ugen -E "$U/claims"; check "..1c with -E: accepted" 0 $?
check "..1c with -E: the anchor block moved to the next block of 8" "02:00:5e:00:53:28" \
	"$(awk '$1 == "bss" && $2 == "bcawl2" && $6 == 0 { print $7 }' "$U/o/plan")"
check "..1c with -E: the move was reported" 1 "$(grep -c 'radio 6g: 02:00:5e:00:53:20 is taken (rnr4): allocated 02:00:5e:00:53:28' "$U/err")"
check "..1c with -E: no address twice" "" "$(dups)"
check "..1c with -E: mbss8 rule" "" "$(mbss8)"
check "..1c with -E: 32 BSSes" 32 "$(awk '$1 == "bss"' "$U/o/plan" | wc -l | tr -d ' ')"

# ---- 3. all 256 low bytes ----
bad='' ctl=0 x=0
while [ $x -lt 256 ]; do
	unit $x
	ugen; [ -n "$(dups)" ] && ctl=$((ctl + 1))
	ugen -E "$U/claims"; r=$?
	cp "$U/o/plan" "$U/plan1"
	d=$(dups); m=$(mbss8); nb=$(awk '$1 == "bss"' "$U/o/plan" | wc -l | tr -d ' ')
	rm -f "$U/slots"; ugen -E "$U/claims"
	cmp -s "$U/o/plan" "$U/plan1" || m="$m not-deterministic"
	[ "$r $nb $d$m" = "0 32 " ] || bad="$bad $(printf %02x $x):[$r $nb $d$m]"
	x=$((x + 1))
done
check "sweep: all 256 bases accepted, 32 BSSes, no address twice, mbss8, deterministic" "" "$bad"
check "sweep control: without -E some bases overlap (the sweep can see an overlap)" yes "$([ $ctl -gt 0 ] && echo yes || echo no)"
echo "(control: $ctl of 256 bases overlap without the allocation)"

[ $fail = 0 ] && echo "ALL OK ($n checks)" || echo FAILED
exit $fail
