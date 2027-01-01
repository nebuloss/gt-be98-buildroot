#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-coredump (no device, no root):
#   sh test/gt-be98-coredump-test.sh
# /sys/class/devcoredump, /proc/mounts, /jffs, df, logger, sleep and the uptime clock are
# fakes. A fake devcdN/data released by the tool (it writes "1" into it) is detected as the
# file holding "1".
set -u
here=$(cd "$(dirname "$0")" && pwd)
S="$here/../src/sbin/gt-be98-coredump"
SH=${SH:-sh}
T=$(mktemp -d)
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
fail=0 n=0
check() {
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
mkdir -p "$T/bin" "$T/cd" "$T/jffs" "$T/run" "$T/pci/0001:01:00.0" "$T/pci/0003:01:00.0" "$T/drv/bca_pcie_ipc" "$T/drv/other"
ln -s "$T/drv/bca_pcie_ipc" "$T/pci/0001:01:00.0/driver"
export GT_BE98_SYSCD="$T/cd" GT_BE98_JFFS="$T/jffs" GT_BE98_MOUNTS="$T/mounts" GT_BE98_RUN="$T/run" \
	GT_BE98_UPTIME="$T/uptime" GT_BE98_LOGGER="$T/bin/logger" GT_BE98_SLEEP=true GT_BE98_DF="$T/bin/df" FAKE="$T"
printf '#!/bin/sh\nshift 4\necho "$*" >> "$FAKE/log"\n' > "$T/bin/logger"
printf '#!/bin/sh\necho "Filesystem 1K-blocks Used Available Use%% Mounted"\necho "ubi0:jffs2 40000 1 $(cat "$FAKE/free") 1%% /jffs"\n' > "$T/bin/df"
chmod +x "$T/bin/"*
echo 100000 > "$T/free"
echo "1234.56 0.00" > "$T/uptime"
rw() { echo "ubi0:jffs2 $T/jffs ubifs rw,relatime 0 0" > "$T/mounts"; }
ro() { echo "ubi0:jffs2 $T/jffs ubifs ro,relatime 0 0" > "$T/mounts"; }
# devcd <n> <pci> <payload-kind> : a pending dump
devcd() {
	mkdir -p "$T/cd/devcd$1"; ln -sfn "$T/pci/$2" "$T/cd/devcd$1/failing_device"
	if [ "$3" = bca ]; then { printf 'BCACORE1'; printf '\001\000\000\000\060\000\000\000'; head -c 32 /dev/zero; printf '\001\000\000\000'; head -c 12 /dev/zero
		printf 'why=fw-trap\nreason=1\npci=%s\ntrap=0x23f000\nram_window=0x0+0x480000\n' "$2"; head -c 20000 /dev/urandom; } > "$T/cd/devcd$1/data"
	else head -c 3000 /dev/urandom > "$T/cd/devcd$1/data"; fi
}
D=$T/jffs/mainline-os/coredump

# T1 nothing pending: nothing written, no directory created
rw
$SH "$S" save; rc=$?
check "T1 no dump: exit 0, nothing created" "0 no" "$rc $([ -e "$D" ] && echo yes || echo no)"

# T2 a Wi-Fi firmware dump: gzip on /jffs, named driver-pci-date-boot.bcacore.gz, released, logged
devcd 0 0001:01:00.0 bca
cp "$T/cd/devcd0/data" "$T/orig0"
$SH "$S" save
f=$(ls "$D" 2>/dev/null)
check "T2 one file on /jffs, Wi-Fi name: seq-driver-pci-date-boot" "1 000001-bca_pcie_ipc-0001:01:00.0 1234.bcacore.gz" \
	"$(echo "$f" | wc -l | tr -d ' ') $(echo "$f" | cut -d- -f1-3) $(echo "$f" | sed 's/.*-//')"
check "T2 content: the exact bytes, gzip" "same" "$(gzip -dc < "$D/$f" | cmp -s - "$T/orig0" && echo same || echo differ)"
check "T2 released (the tool wrote 1 into data)" "1" "$(cat "$T/cd/devcd0/data")"
check "T2 directory mode 0700" "drwx------" "$(ls -ld "$D" | cut -c1-10)"
check "T2 logged at crit with the path" "1" "$(grep -c "saved devcd0 (bca_pcie_ipc 0001:01:00.0, bcacore) to $D/" "$T/log")"
rm -rf "$T/cd/devcd0"

# T3 list: the INFO of a Wi-Fi dump
check "T3 list shows why / trap / window" "1" "$($SH "$S" list | grep -c 'why=fw-trap reason=1 pci=0001:01:00.0 trap=0x23f000 ram_window=0x0+0x480000')"

# T4 a dump of another device (no driver bound, not BCACORE1): kept as .bin, "unknown" driver
devcd 1 0003:01:00.0 other
$SH "$S" save
check "T4 other device: unknown-0003:01:00.0-…bin.gz" "1" "$(ls "$D" | grep -c '^000002-unknown-0003:01:00.0-.*\.bin\.gz$')"
rm -rf "$T/cd/devcd1"

# T5 rotation: KEEP 4 — after 6 dumps the 4 newest stay
i=0
while [ $i -lt 6 ]; do
	i=$((i + 1)); echo "$((2000 + i)).00 0.00" > "$T/uptime"; devcd 2 0001:01:00.0 bca; $SH "$S" save; rm -rf "$T/cd/devcd2"
done
check "T5 rotation keeps the 4 newest by sequence (5..8 = boot s 2003..2006), whatever the clock" "000005:2003 000006:2004 000007:2005 000008:2006" \
	"$(ls "$D" | sed -n 's/^\([0-9]*\)-.*-\([0-9]*\)\.bcacore\.gz$/\1:\2/p' | sort | tr '\n' ' ' | sed 's/ $//')"
check "T5 rotation logged" "1" "$([ "$(grep -c 'rotated out' "$T/log")" -ge 3 ] && echo 1 || echo 0)"

# T6 /jffs read-only: the dump goes to /run, said at crit
ro
devcd 3 0001:01:00.0 bca
$SH "$S" save
check "T6 ro /jffs: stored in /run, said" "1 1" "$(ls "$T/run/gt-be98-coredump" | grep -c bcacore) $(grep -c 'not read-write' "$T/log")"
rm -rf "$T/cd/devcd3"

# T7 /jffs too full: /run instead, said
rw; echo 100 > "$T/free"
devcd 4 0001:01:00.0 bca
$SH "$S" save
check "T7 low free space: /run, said; /jffs not grown" "2 1 4" \
	"$(ls "$T/run/gt-be98-coredump" | grep -c bcacore) $(grep -c 'KB free' "$T/log") $(ls "$D" | wc -l | tr -d ' ')"
rm -rf "$T/cd/devcd4"; echo 100000 > "$T/free"

# T8 an unreadable dump is left for the kernel (not released), said
mkdir -p "$T/cd/devcd5"; ln -sfn "$T/pci/0001:01:00.0" "$T/cd/devcd5/failing_device"; : > "$T/cd/devcd5/data"
$SH "$S" save
check "T8 empty/unreadable data: not released, nothing stored, logged" "0 4 1" "$(wc -c < "$T/cd/devcd5/data" | tr -d ' ') $(ls "$D" | wc -l | tr -d ' ') $(grep -c 'left for the kernel' "$T/log")"
rm -rf "$T/cd/devcd5"

# T9 the daemon: one tick saves, no temp file left
devcd 6 0001:01:00.0 bca
GT_BE98_TICKS=1 $SH "$S" run
check "T9 run: one tick saved it, no .incoming left" "1 0" \
	"$(cat "$T/cd/devcd6/data") $(ls -a "$D" "$T/run/gt-be98-coredump" | grep -c incoming)"

# T10 the package installs the tool and the service, default runlevel
M=$here/../gt-be98-os.mk
check "T10 gt-be98-os.mk: tool, service, default runlevel" "1 1 1" \
	"$(sed -n '/^[[:space:]]*for f in gt-be98-postcode /,/; do/p' "$M" | grep -cE '[[:space:]]gt-be98-coredump([[:space:]]|;)') $(sed -n '/^GT_BE98_OS_SERVICES =/,/[^\\]$/p' "$M" | grep -cE '[[:space:]]gt-be98-coredump([[:space:]]|\\)') $(grep -c 'gt-be98-autosave gt-be98-coredump \\' "$M")"

# T11 usage
$SH "$S" bogus 2> /dev/null; check "T11 usage: exit 2" 2 "$?"

echo "$n checks"
if [ $fail = 0 ]; then echo PASS; else echo FAIL; fi
exit $fail
