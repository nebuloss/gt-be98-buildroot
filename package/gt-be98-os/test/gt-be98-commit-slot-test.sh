#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Host test of src/sbin/gt-be98-commit-slot over a fake root; the kernel's part (debugfs slot_record) is the
# script $T/kernel, put in place of the write to it. Then the line of init.d/gt-be98-jffs about a changed record, and
# mutants.   sh package/gt-be98-os/test/gt-be98-commit-slot-test.sh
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
case " ${KWRONG:-} " in *" $1 "*) cp "$KT/rec3" "$KR/dev/ubi0_$1"; exit 0;; esac
case " ${KGONE:-} " in *" $1 "*) : > "$KR/dev/ubi0_$1"; exit 1;; esac
cp "$KT/rec$2" "$KR/dev/ubi0_$1"
case " ${KMORE:-} " in *" $1 "*) cp "$KT/more$2" "$KR/dev/ubi0_$1";; esac
exit 0
K
chmod +x "$T/kernel"
python3 - "$T" <<'P' || exit 1
import struct, sys, zlib	# rec0..3: the record as measured on the GT-BE98, committed 0..3; the others: wrong in one thing each
def put(name, text, n=256, n2=256, crc=None, size=1280):
    t = ((text + b'\0\x0020000 "brcmnand.0"\nmtd1: 00200000').ljust(252, b' ') + b'mtd2').ljust(1268, b'\0')[:size - 12]
    open('%s/%s' % (sys.argv[1], name), 'wb').write(struct.pack('<III', n, n2, zlib.crc32(t[:n - 4]) if crc is None else crc) + t)
for c in b'0123':
    for name, seq in (('rec', b'122,119'), ('more', b'122,118')): put(name + chr(c), b'COMMITTED=%c\0VALID=1,2\0SEQ=%s' % (c, seq))
T = b'COMMITTED=%d\0VALID=1,2\0SEQ=122,119'
put('crc', T % 2, crc=1); put('crc1', T % 1, crc=1); put('onevalid', b'COMMITTED=2\0VALID=2\0SEQ=122,119'); put('order', b'VALID=1,2\0COMMITTED=2\0SEQ=122,119'); put('digits', b'COMMITTED=22\0VALID=1,2\0SEQ=122,119')
put('lengths', T % 2, n2=260); put('long', T % 2, n=1276, n2=1276); put('tiny', T % 2, n=40, n2=40); put('short', T % 2, n=100, n2=100, size=200); open(sys.argv[1] + '/none', 'w')
P
md() { cp "$T/rec$2" "$1"; }	# file committed
fake() {	# src copy1 copy2
	rm -rf "$T/r"; mkdir -p "$T/r/etc" "$T/r/dev" "$T/r/sys/class/ubi/ubi0_1" "$T/r/sys/class/ubi/ubi0_2" "$T/r/sys/class/ubi/ubi0_13" "$T/r/sys/kernel/debug/ubi/ubi0"
	echo "BOOT_ROOT_SOURCE=$1" > "$T/r/etc/gt-be98-boot-info"; echo jffs2 > "$T/r/sys/class/ubi/ubi0_13/name"; echo x > "$T/r/dev/ubi0_13"; : > "$T/r/sys/kernel/debug/ubi/ubi0/slot_record"
	echo metadata1 > "$T/r/sys/class/ubi/ubi0_1/name"; echo metadata2 > "$T/r/sys/class/ubi/ubi0_2/name"; md "$T/r/dev/ubi0_1" "$2"; md "$T/r/dev/ubi0_2" "$3"; : > "$T/k"; }
go() { KR=$T/r KT=$T KLOG=$T/k GT_BE98_ROOT=$T/r sh "$T/s" "$@" > "$T/out" 2>&1; rc=$?; log=$(tr '\n' ';' < "$T/k"); }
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
	fake ubi:rootfs1 2 2; KMORE=1; export KMORE; go; ck more-changed '[ $rc = 4 ] && [ "$log" = "1 1;" ] && grep -q "more than the digit" "$T/out"'
	fake ubi:rootfs1 2 2; KMORE=2; go; ck more-changed-in-copy-2 '[ $rc = 3 ] && [ "$log" = "1 1;2 1;" ]'; unset KMORE
	fake ubi:rootfs1 2 2; KWRONG=1; export KWRONG; go; ck first-is-another-slot '[ $rc = 4 ] && [ "$log" = "1 1;" ]'; unset KWRONG
	fake ubi:rootfs1 2 2; KGONE=1; export KGONE; go; ck first-gone '[ $rc = 4 ] && [ "$log" = "1 1;" ]'; fake ubi:rootfs1 2 2; KGONE=2; go; ck second-gone '[ $rc = 3 ]'; unset KGONE
	# a copy that the kernel would not change: known BEFORE the first write, whichever copy it is
	for b in crc onevalid order digits lengths long tiny short none rec0 rec3; do
		w=damaged; case $b in none) w=unreadable;; rec?) w=${b#rec};; esac
		fake ubi:rootfs1 2 2; cp "$T/$b" "$T/r/dev/ubi0_2"; go; ck "copy-2-$b" '[ $rc = 1 ] && [ -z "$log" ] && grep -q "refused: copy 2 is $w" "$T/out" && grep -qx "booted slot 1, committed: copy 1 2, copy 2 $w" "$T/out"'
		go --check; ck "check-copy-2-$b" '[ $rc = 1 ] && [ -z "$log" ]'
		fake ubi:rootfs1 2 2; cp "$T/$b" "$T/r/dev/ubi0_1"; go; ck "copy-1-$b" '[ $rc = 1 ] && [ -z "$log" ] && grep -q "refused: copy 1 is $w" "$T/out"'
		fake ubi:rootfs1 1 1; cp "$T/$b" "$T/r/dev/ubi0_2"; go; ck "half-for-good-$b" '[ $rc = 3 ] && [ -z "$log" ] && grep -q "copy 2 is $w and cannot" "$T/out"'
	done
	fake ubi:rootfs1 1 1; cp "$T/crc1" "$T/r/dev/ubi0_1"; go; ck names-the-slot-but-damaged '[ $rc = 1 ] && [ -z "$log" ] && grep -q "copy 1 is damaged" "$T/out"'
	fake ubi:rootfs1 2 2; rm -r "$T/r/sys/class/ubi/ubi0_2"; go; ck copy-2-has-no-volume '[ $rc = 1 ] && [ -z "$log" ] && grep -q "copy 2 is unreadable" "$T/out"'
	fake usb 2 2; go; ck not-from-flash '[ $rc = 1 ] && [ -z "$log" ]'; fake ubi:rootfs1 2 2; rm "$T/r/sys/kernel/debug/ubi/ubi0/slot_record"; go; ck old-kernel '[ $rc = 1 ] && [ -z "$log" ] && grep -q "this kernel cannot" "$T/out"'
	fake ubi:rootfs1 1 1; rm "$T/r/sys/kernel/debug/ubi/ubi0/slot_record"; go; ck old-kernel-nothing-to-do '[ $rc = 0 ]'; fake ubi:rootfs1 2 2; : > "$T/r/dev/ubi0_1"; go; ck unreadable '[ $rc = 1 ] && [ -z "$log" ]'; fake ubi:rootfs1 2 2; go --x; ck usage '[ $rc = 2 ] && [ -z "$log" ]'; }
use() { sed "s#{ echo \"\$1 \$me\" > \"\$CTL\"; }#\"$T/kernel\" \"\$1\" \"\$me\"#" "$1" > "$T/s"; grep -qF "$T/kernel" "$T/s" || { echo "FAIL the write was not found in the script"; exit 1; }; }
use "$S0"; suite; echo "gt-be98-commit-slot test: $pass passed, $fail failed"; [ $fail = 0 ] || exit 1
# init.d/gt-be98-jffs, nandcheck_run: a changed slot record is a notice while both copies are whole and alike, else the alarm, with the old and the new sum
alarm() {	# what gt-be98-boot-other-slot says -> what is logged
	mkdir -p "$T/a/bin" "$T/a/jffs/st"; sed -n '/^nandcheck_run() {/,/^}/p' "${J:-$here/../src/init.d/gt-be98-jffs}" | sed "s#/jffs/#$T/a/jffs/#g; s#/run/#$T/a/#g" > "$T/a/f"
	printf 'build B\nvol metadata1 OLDSUM\nvol metadata2 SAME\n' > "$T/a/jffs/st/nandcheck.last"
	printf '#!/bin/sh\necho "build B"; echo "vol metadata1 NEWSUM"; echo "vol metadata2 SAME"\n' > "$T/a/bin/gt-be98-nandcheck"; printf '#!/bin/sh\n%s\n' "$1" > "$T/a/bin/gt-be98-boot-other-slot"; printf '#!/bin/sh\necho "$*" >> "%s"\n' "$T/out" > "$T/a/bin/logger"
	chmod +x "$T"/a/bin/*; : > "$T/out"; PATH=$T/a/bin:$PATH sh -c "STATE_DIR=st; . $T/a/f; nandcheck_run" 2>/dev/null; }
alarms() {
	alarm 'echo "booted slot 1, committed 1, sequence numbers 122,119"'; ck record-changed-by-a-commit 'grep -q "slot record metadata1 changed: booted slot 1, committed 1," "$T/out" && ! grep -q daemon.crit "$T/out"'
	alarm 'echo "refused: the two metadata copies differ" >&2; exit 1'; ck record-alarm-has-both-sums 'grep -q "daemon.crit .*metadata1 CHANGED (OLDSUM -> NEWSUM)" "$T/out"'; }
alarms; echo "changed-record line: $pass passed in all, $fail failed"; [ $fail = 0 ] || exit 1
sed 's/rec=$(gt-be98-boot-other-slot/old=$(gt-be98-boot-other-slot/; s/\[ -n "$rec" \]/[ -n "$old" ]/' "$here/../src/init.d/gt-be98-jffs" > "$T/j"; cmp -s "$T/j" "$here/../src/init.d/gt-be98-jffs" && { echo "VOID alarm mutant"; exit 1; }
J=$T/j; alarms > /dev/null; J=; [ $fail != 0 ] || { echo "SURVIVED old-sum-lost"; exit 1; }
n=0
m() {	# name, sed script: in its own directory, all at once
	n=$((n + 1)); ( T=$T/m$n; mkdir "$T"; cp "$T"/../kernel "$T"/../[clmnordst]* "$T/" 2>/dev/null; sed "$2" "$S0" > "$T/m"; cmp -s "$S0" "$T/m" && { echo "VOID $1"; exit; }
	use "$T/m"; fail=0; suite > /dev/null; [ $fail != 0 ] && echo killed || echo "SURVIVED $1" ) > "$T/res$n" & }
m control 's/^set -u$/set -u	# the same script: it must pass in its own directory/'
m second-first 's/^\[ "$c1" = "$me" \] || put 1 || exit $?$/[ "$c2" = "$me" ] || put 2 || exit 3/'
m go-on-after-a-failed-first 's/|| put 1 || exit $?$/|| put 1/'
m second-failure-not-said 's/|| put 2 || exit 3$/|| put 2/'
m no-read-back '/after the write$said" >&2; return 4; }$/d'
m unchanged-not-seen '/^	! cmp -s/d'
m first-failure-always-1 's/|| put 1 || exit $?$/|| put 1 || exit 1/'
m more-not-seen '/more than the digit/d'
m check-writes 's/^	exit 0$/	:/'
m copy1-ignored '/^\[ $only1 = 0 \]/d'
m any-source 's/^\*) no "booted from/*) me=1; : "booted from/'
m old-kernel-not-said '/this kernel cannot/d'
m copy-1-not-asked '/no "copy 1 is $c1/d'
m copy-2-not-asked 's/^\*) no "copy 2 is .*/*) ;;/'
m half-for-good-not-said '/^$me\*) echo/d'
m checksum-not-asked 's/^	   \[ "$(tail -c +13.*/	   true/'
m text-not-asked 's/^	   \[ "$(dd if="$f" bs=1 skip=12.*/	   true \&\&/'
m lengths-not-compared 's/\[ "$1.$2.$3.$4" = "$5.$6.$7.$8" \]/true/'
m length-not-bounded 's/ \&\& \[ $n -le $((len - 8)) \]//'
m tiny-taken 's/ \&\& \[ $n -ge 64 \]//'
m short-taken 's/\[ "$len" -ge 256 \] \&\&/true \&\&/'
wait; killed=$(cat "$T"/res* | grep -c '^killed$'); cat "$T"/res* | grep -vxE 'killed|SURVIVED control'
echo "gt-be98-commit-slot mutants: $killed/$((n - 1)) killed"; [ $killed = $((n - 1)) ] && grep -qx 'SURVIVED control' "$T"/res1
