#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Host test of src/sbin/gt-be98-commit-slot over a fake root; the kernel's part (debugfs slot_record) is the
# script $T/kernel, put in place of the write to it. Then mutants.   sh package/gt-be98-os/test/gt-be98-commit-slot-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd); S0=$here/../src/sbin/gt-be98-commit-slot
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
pass=0 fail=0
ck() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: $(tr '\n' '|' < "$T/out")"; fi; }
cat > "$T/kernel" <<'K'
#!/bin/sh
# kernel COPY SLOT: changes the digit (byte 23) and the checksum (bytes 9 to 12)
echo "$1 $2" >> "$KLOG"
case " ${KFAIL:-} " in *" $1 "*) exit 1;; esac
case " ${KLIE:-} " in *" $1 "*) exit 0;; esac
printf 'CRC%s' "$2" | dd of="$KR/dev/ubi0_$1" bs=1 seek=8 conv=notrunc 2>/dev/null
printf '%s' "$2" | dd of="$KR/dev/ubi0_$1" bs=1 seek=22 conv=notrunc 2>/dev/null
case " ${KMORE:-} " in *" $1 "*) printf 'Z' | dd of="$KR/dev/ubi0_$1" bs=1 seek=40 conv=notrunc 2>/dev/null;; esac
exit 0
K
chmod +x "$T/kernel"
md() {	# file committed: the record as measured on the GT-BE98
	printf '\000\001\000\000\000\001\000\000\351G.\rCOMMITTED=%s\000VALID=1,2\000SEQ=122,119\000\000 00 000200 0 0 "brcmnand"' "$2" > "$1"; head -c 1205 /dev/zero >> "$1"; }
fake() {	# src copy1 copy2
	rm -rf "$T/r"; mkdir -p "$T/r/etc" "$T/r/dev" "$T/r/sys/class/ubi/ubi0_1" "$T/r/sys/class/ubi/ubi0_2" "$T/r/sys/class/ubi/ubi0_13" "$T/r/sys/kernel/debug/ubi/ubi0"
	echo "BOOT_ROOT_SOURCE=$1" > "$T/r/etc/gt-be98-boot-info"; echo jffs2 > "$T/r/sys/class/ubi/ubi0_13/name"; echo x > "$T/r/dev/ubi0_13"; : > "$T/r/sys/kernel/debug/ubi/ubi0/slot_record"
	echo metadata1 > "$T/r/sys/class/ubi/ubi0_1/name"; echo metadata2 > "$T/r/sys/class/ubi/ubi0_2/name"; md "$T/r/dev/ubi0_1" "$2"; md "$T/r/dev/ubi0_2" "$3"; : > "$T/k"; }
go() { KR=$T/r KLOG=$T/k GT_BE98_ROOT=$T/r sh "$T/s" "$@" > "$T/out" 2>&1; rc=$?; log=$(tr '\n' ';' < "$T/k"); }
rec() { for i in 1 2; do dd if="$T/r/dev/ubi0_$i" bs=1 skip=22 count=1 2>/dev/null; done; }
suite() {
	fake ubi:rootfs1 2 2; go; ck commit '[ $rc = 0 ] && [ "$log" = "1 1;2 1;" ] && [ "$(rec)" = 11 ] && grep -q "^committed: slot 1" "$T/out"'
	go; ck again-writes-nothing '[ $rc = 0 ] && [ "$log" = "1 1;2 1;" ]'
	fake ubi:rootfs2 1 1; go; ck other-slot '[ $rc = 0 ] && [ "$(rec)" = 22 ]'
	fake ubi:rootfs1 1 2; go; ck half-is-finished '[ $rc = 0 ] && [ "$log" = "2 1;" ] && [ "$(rec)" = 11 ]'
	fake ubi:rootfs1 2 2; go --check; ck check-writes-nothing '[ $rc = 0 ] && [ -z "$log" ] && grep -q "copy 2 would be changed from 2 to 1" "$T/out"'
	fake ubi:rootfs1 2 2; go --copy1; ck copy1 '[ $rc = 3 ] && [ "$log" = "1 1;" ] && [ "$(rec)" = 12 ]'
	fake ubi:rootfs1 2 2; KFAIL=1; export KFAIL; go; ck first-refused '[ $rc = 1 ] && [ "$log" = "1 1;" ] && [ "$(rec)" = 22 ]'
	fake ubi:rootfs1 2 2; KFAIL=2; go; ck second-refused '[ $rc = 3 ] && [ "$(rec)" = 12 ] && ! grep -q "^committed" "$T/out"'; unset KFAIL
	fake ubi:rootfs1 2 2; KLIE=1; export KLIE; go; ck first-not-written '[ $rc = 1 ] && [ "$log" = "1 1;" ]'; fake ubi:rootfs1 2 2; KLIE=2; go; ck second-not-written '[ $rc = 3 ]'; unset KLIE
	fake ubi:rootfs1 2 2; KMORE=1; export KMORE; go; ck more-changed '[ $rc = 1 ] && [ "$log" = "1 1;" ] && grep -q "more than the digit" "$T/out"'; unset KMORE
	fake usb 2 2; go; ck not-from-flash '[ $rc = 1 ] && [ -z "$log" ]'; fake ubi:rootfs1 2 2; rm "$T/r/sys/kernel/debug/ubi/ubi0/slot_record"; go; ck old-kernel '[ $rc = 1 ] && [ -z "$log" ] && grep -q "this kernel cannot" "$T/out"'
	fake ubi:rootfs1 1 1; rm "$T/r/sys/kernel/debug/ubi/ubi0/slot_record"; go; ck old-kernel-nothing-to-do '[ $rc = 0 ]'; fake ubi:rootfs1 2 2; : > "$T/r/dev/ubi0_1"; go; ck unreadable '[ $rc = 1 ] && [ -z "$log" ]'; fake ubi:rootfs1 2 2; go --x; ck usage '[ $rc = 2 ] && [ -z "$log" ]'; }
use() { sed "s#{ echo \"\$1 \$me\" > \"\$CTL\"; }#\"$T/kernel\" \"\$1\" \"\$me\"#" "$1" > "$T/s"; grep -qF "$T/kernel" "$T/s" || { echo "FAIL the write was not found in the script"; exit 1; }; }
use "$S0"; suite; echo "gt-be98-commit-slot test: $pass passed, $fail failed"; [ $fail = 0 ] || exit 1
n=0 killed=0
m() { n=$((n + 1)); sed "$2" "$S0" > "$T/m"; cmp -s "$S0" "$T/m" && { echo "VOID $1"; return; }; use "$T/m"; fail=0; suite > /dev/null; [ $fail != 0 ] && killed=$((killed + 1)) || echo "SURVIVED $1"; }
m second-first 's/^\[ "$c1" = "$me" \] || put 1 || exit 1$/[ "$c2" = "$me" ] || put 2 || exit 3/'
m go-on-after-a-failed-first 's/|| put 1 || exit 1$/|| put 1/'
m second-failure-not-said 's/|| put 2 || exit 3$/|| put 2/'
m no-read-back '/after the write" >&2; return 1; }$/d'
m more-not-seen '/more than the digit/d'
m check-writes 's/^	exit 0$/	:/'
m copy1-ignored '/^\[ $only1 = 0 \]/d'
m any-source 's/^\*) no "booted from/*) me=1; : "booted from/'
m old-kernel-not-said '/this kernel cannot/d'
m unreadable-taken '/|| no "copy 1 is unreadable"/d'
echo "gt-be98-commit-slot mutants: $killed/$n killed"; [ $killed = $n ]
