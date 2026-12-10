#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Host test of src/sbin/gt-be98-boot-other-slot over a fake root (the slot
# metadata in the RT-BE86U's measured layout, 2026-12-10) and a fake devmem
# that records its arguments; then mutants of the script.
#   sh package/gt-be98-os/test/gt-be98-boot-other-slot-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
S0=$here/../src/sbin/gt-be98-boot-other-slot
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); echo "FAIL $*"; }
cat > "$T/devmem" <<'D'
#!/bin/sh
echo "$*" >> "$DM_LOG"
D
chmod +x "$T/devmem"
md() {	# file committed seq -> the metadata record as measured (binary head, \r checksum byte)
	printf '\000\001\000\000\000\001\000\000\351G.\rCOMMITTED=%s\000VALID=1,2\000SEQ=%s\000\000 00 000200 0 0 "brcmnand"' "$2" "$3" > "$1"
	head -c 1280 /dev/zero >> "$1"
}
fake() {	# src committed seq [seq2 for copy 2]
	rm -rf "$T/r"; mkdir -p "$T/r/etc" "$T/r/dev" "$T/r/sys/class/ubi/ubi0_1" "$T/r/sys/class/ubi/ubi0_2" "$T/r/sys/class/ubi/ubi0_13"
	echo "BOOT_T0=0" > "$T/r/etc/gt-be98-boot-info"; echo "BOOT_ROOT_SOURCE=$1" >> "$T/r/etc/gt-be98-boot-info"
	echo metadata1 > "$T/r/sys/class/ubi/ubi0_1/name"; echo metadata2 > "$T/r/sys/class/ubi/ubi0_2/name"
	echo jffs2 > "$T/r/sys/class/ubi/ubi0_13/name"; echo jffs > "$T/r/dev/ubi0_13"
	md "$T/r/dev/ubi0_1" "$2" "$3"; md "$T/r/dev/ubi0_2" "$2" "${4:-$3}"
	: > "$T/dm"
}
go() {	# args -> rc; output in $T/out, devmem calls in $T/dm
	GT_BE98_ROOT=$T/r GT_BE98_DEVMEM=$T/devmem DM_LOG=$T/dm sh "$S" "$@" > "$T/out" 2>&1
}
suite() {
	# armed: slot 1 booted, slot 2 newer
	fake ubi:rootfs1 1 3,4; go
	[ $? = 0 ] && [ "$(cat "$T/dm")" = "--boot-once" ] && ok || ko "slot1 3,4: rc/devmem '$(cat "$T/dm")' $(cat "$T/out")"
	grep -q 'booted slot 1, committed 1, sequence numbers 3,4' "$T/out" && ok || ko "slot1 3,4: summary $(cat "$T/out")"
	# --check: nothing written
	fake ubi:rootfs1 1 3,4; go --check
	[ $? = 0 ] && [ ! -s "$T/dm" ] && ok || ko "--check wrote or failed: $(cat "$T/dm") $(cat "$T/out")"
	# refused: slot 1 newer (the one-shot would boot slot 1 again)
	fake ubi:rootfs1 1 5,4; go
	[ $? = 1 ] && [ ! -s "$T/dm" ] && ok || ko "slot1 5,4 armed: $(cat "$T/out")"
	# refused: equal numbers
	fake ubi:rootfs1 1 4,4; go
	[ $? = 1 ] && [ ! -s "$T/dm" ] && ok || ko "slot1 4,4 armed"
	# booted from slot 2: needs slot 1 newer
	fake ubi:rootfs2 2 5,4; go
	[ $? = 0 ] && [ "$(cat "$T/dm")" = "--boot-once" ] && ok || ko "slot2 5,4 not armed: $(cat "$T/out")"
	fake ubi:rootfs2 2 3,4; go
	[ $? = 1 ] && [ ! -s "$T/dm" ] && ok || ko "slot2 3,4 armed"
	# refused: not booted from flash
	for s in usb: http: ''; do
		fake "$s" 1 3,4; go
		[ $? = 1 ] && [ ! -s "$T/dm" ] && ok || ko "boot source '$s' armed"
	done
	# refused: the two copies differ
	fake ubi:rootfs1 1 3,4 5,4; go
	[ $? = 1 ] && [ ! -s "$T/dm" ] && ok || ko "differing copies armed"
	# refused: metadata unreadable
	fake ubi:rootfs1 1 3,4; rm "$T/r/dev/ubi0_1" "$T/r/dev/ubi0_2"; go
	[ $? = 1 ] && [ ! -s "$T/dm" ] && ok || ko "no metadata armed"
	# multi-digit sequence numbers compare as numbers
	fake ubi:rootfs1 1 9,10; go
	[ $? = 0 ] && [ "$(cat "$T/dm")" = "--boot-once" ] && ok || ko "9,10 not armed: $(cat "$T/out")"
	fake ubi:rootfs1 1 10,9; go
	[ $? = 1 ] && [ ! -s "$T/dm" ] && ok || ko "10,9 armed"
	# usage
	fake ubi:rootfs1 1 3,4; go --now
	[ $? = 2 ] && [ ! -s "$T/dm" ] && ok || ko "unknown option not refused"
}
S=$S0; suite
echo "gt-be98-boot-other-slot test: $pass passed, $fail failed"
[ $fail = 0 ] || exit 1
killed=0 n=0
for m in 's/\[ "\$so" -gt "\$sm" \]/[ "$so" -ge "$sm" ]/' \
	's/\[ "\$so" -gt "\$sm" \]/true/' \
	's/if \[ \$me = 1 \]; then sm=\$s1 so=\$s2; else sm=\$s2 so=\$s1; fi/sm=$s1 so=$s2/' \
	's/\[ "\$m1" = "\$m2" \] ||/true ||/' \
	's/\[ \$check = 1 \] \&\& {/[ $check = 9 ] \&\& {/' \
	's/^\*) no "booted from/*) me=1 other=2 ;; x) no "booted from/' \
	's/"\$DEVMEM" --boot-once/"$DEVMEM" 0xff802628 32 1/'; do
	n=$((n + 1)); sed "$m" "$S0" > "$T/mut"
	cmp -s "$T/mut" "$S0" && { echo "MUTANT $n NOT APPLIED: $m"; continue; }
	pass=0 fail=0; S=$T/mut; suite > /dev/null
	[ $fail -gt 0 ] && killed=$((killed + 1)) || echo "MUTANT $n SURVIVED: $m"
done
echo "gt-be98-boot-other-slot mutants: $killed/$n killed"
[ $killed = $n ]
