#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# test-gt-be98-flash.sh - host-side test of gt-be98-flash.sh against a fake
# stock system (GT_BE98_FLASH_ROOT: /proc, /sys/class/ubi, /dev/ubi0_N files;
# fake bcm_bootstate, devmem, ubirsvol, ubiupdatevol first in PATH). Every
# refusal case has its accepted twin, so a script that refuses everything (or
# nothing) fails. No device, no root, nothing outside a temp directory.
#
#   SH="busybox sh" sh board/gt-be98-mainline/flash/test-gt-be98-flash.sh
#
# SH: the shell that runs gt-be98-flash.sh (default sh; the box runs busybox
# ash). Prints one line per case and "FLASH-TEST: PASS n/n" at the end; a
# shell that runs its own devmem applet whatever PATH says (Debian busybox)
# skips the 4 register cases and says so.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
LEB=126976

# ---- fake tools ------------------------------------------------------------------
B=$T/bin
mkdir -p "$B"
cat > "$B/bcm_bootstate" <<'EOF'
#!/bin/sh
F=$GT_BE98_FLASH_ROOT
if [ $# = 0 ]; then
	echo "committed $(cat "$F/committed") valid 1,2 seq $(cat "$F/seq" 2>/dev/null || echo 50,51)"
	exit 0
fi
# the RT-BE86U's 39444 keeps the previous reason byte above the current one ("3434" -> "3401")
echo "$1" >> "$F/bootstate-args"
case "$1" in 3 | 6) ;; *) exit 0 ;; esac
[ ! -e "$F/bootstate-noop" ] && { if [ -e "$F/bootstate-86u" ]; then echo 3401; else echo 1; fi; } > "$F/proc/bootstate/reset_reason"
exit 0
EOF
cat > "$B/devmem" <<'EOF'
#!/bin/sh
F=$GT_BE98_FLASH_ROOT
[ "$1" = 0xff802628 ] || { echo "devmem: unexpected address $1" >&2; exit 1; }
if [ $# -ge 3 ]; then
	if [ -e "$F/devmem-corrupt" ]; then
		printf '0x%08X\n' $(( $3 ^ 1 )) > "$F/bsr"
	else
		printf '0x%08X\n' $(( $3 )) > "$F/bsr"
	fi
	echo "$3" >> "$F/devmem-writes"
else
	cat "$F/bsr"
fi
EOF
cat > "$B/ubirsvol" <<'EOF'
#!/bin/sh
F=$GT_BE98_FLASH_ROOT
[ "$1" = "$F/dev/ubi0" ] && [ "$2" = -n ] && [ "$4" = -S ] || { echo "ubirsvol: bad args $*" >&2; exit 1; }
v=$F/sys/class/ubi/ubi0_$3
old=$(cat "$v/reserved_ebs"); a=$(cat "$F/sys/class/ubi/ubi0/avail_eraseblocks")
echo $(( a - ($5 - old) )) > "$F/sys/class/ubi/ubi0/avail_eraseblocks"
echo "$5" > "$v/reserved_ebs"
echo "ubirsvol $3 $5" >> "$F/writes"
EOF
cat > "$B/ubiupdatevol" <<'EOF'
#!/bin/sh
F=$GT_BE98_FLASH_ROOT
case "$1" in "$F"/dev/ubi0_[34]) ;; *) echo "ubiupdatevol: bad volume $1" >&2; exit 1 ;; esac
cp "$2" "$1"
[ -e "$F/vol-corrupt" ] && printf X | dd of="$1" bs=1 seek=100 conv=notrunc 2>/dev/null
n=${1##*_}
wc -c < "$2" > "$F/sys/class/ubi/ubi0_$n/data_bytes"
echo "ubiupdatevol $n" >> "$F/writes"
EOF
chmod +x "$B"/*

# ---- inputs ----------------------------------------------------------------------
I=$T/in
mkdir -p "$I"
{ printf hsqs; head -c 400000 /dev/urandom; } > "$I/rootfs.squashfs"
{ printf '\320\015\376\355'; head -c 300000 /dev/urandom; } > "$I/ml-bootfs.itb"
{ printf xxxx; head -c 1000 /dev/urandom; } > "$I/not-squashfs"
RSHA=$(sha256sum "$I/rootfs.squashfs" | cut -d' ' -f1)
ISHA=$(sha256sum "$I/ml-bootfs.itb" | cut -d' ' -f1)
NSHA=$(sha256sum "$I/not-squashfs" | cut -d' ' -f1)

# a fresh fake stock system: slot 2 booted + committed, reset reason 34
mkroot() {
	F=$T/root
	rm -rf "$F"
	mkdir -p "$F/proc/bootstate" "$F/dev" "$F/data" "$F/sys/class/ubi/ubi0"
	echo "console=ttyAMA0 ubi.block=0,6 root=/dev/ubiblock0_6" > "$F/proc/cmdline"
	echo "/dev/ubiblock0_6 / squashfs ro 0 0" > "$F/proc/mounts"
	echo 34 > "$F/proc/bootstate/reset_reason"
	echo 2 > "$F/committed"
	echo 0xFB210034 > "$F/bsr"
	echo 306 > "$F/sys/class/ubi/ubi0/avail_eraseblocks"
	echo $LEB > "$F/sys/class/ubi/ubi0/eraseblock_size"
	for n in 3 4; do
		d=$F/sys/class/ubi/ubi0_$n
		mkdir -p "$d"
		echo 0 > "$d/corrupted"; echo 0 > "$d/upd_marker"
	done
	echo bootfs1 > "$F/sys/class/ubi/ubi0_3/name"; echo static > "$F/sys/class/ubi/ubi0_3/type"
	echo 397 > "$F/sys/class/ubi/ubi0_3/reserved_ebs"; echo 0 > "$F/sys/class/ubi/ubi0_3/data_bytes"
	echo rootfs1 > "$F/sys/class/ubi/ubi0_4/name"; echo dynamic > "$F/sys/class/ubi/ubi0_4/type"
	echo 9 > "$F/sys/class/ubi/ubi0_4/reserved_ebs"; echo 4096 > "$F/sys/class/ubi/ubi0_4/data_bytes"
	head -c 4096 /dev/zero > "$F/dev/ubi0_3"
	head -c 4096 /dev/zero > "$F/dev/ubi0_4"
	: > "$F/writes"
}

pass=0 fail=0 skip=0
# a shell that prefers its own applets (Debian's busybox) runs its real devmem,
# not the fake: the cases that need the fake register are then skipped, loudly
mkroot
if [ "$(GT_BE98_FLASH_ROOT=$F PATH="$B:$PATH" $SH -c 'devmem 0xff802628 32' 2>/dev/null)" = 0xFB210034 ]; then
	FAKE_DEVMEM=1
else
	FAKE_DEVMEM=0; echo "note: $SH runs its own devmem applet, not the fake: register cases skipped"
fi
skipped() { echo "skip $1 (devmem fake shadowed)"; skip=$((skip + 1)); }
# run NAME WANT_RC WANT_TEXT -- args...   (output must contain WANT_TEXT)
run() {
	name=$1 want=$2 text=$3; shift 4
	out=$(GT_BE98_FLASH_ROOT=$F PATH="$B:$PATH" $SH "$HERE/gt-be98-flash.sh" "$@" 2>&1); rc=$?
	if [ "$rc" = "$want" ] && printf '%s\n' "$out" | grep -qF -- "$text"; then
		echo "ok   $name (rc $rc)"; pass=$((pass + 1)); return 0
	fi
	echo "FAIL $name: rc $rc (want $want), want text '$text'; output:"
	printf '%s\n' "$out" | sed 's/^/     | /'
	fail=$((fail + 1)); return 1
}
# check NAME CONDITION...: an extra assertion about the fake system afterwards
check() {
	name=$1; shift
	if "$@"; then echo "ok   $name"; pass=$((pass + 1)); else echo "FAIL $name"; fail=$((fail + 1)); fi
}
nowrites() { [ ! -s "$F/writes" ]; }
rr_is() { [ "$(cat "$F/proc/bootstate/reset_reason")" = "$1" ]; }
FL="$I/rootfs.squashfs $RSHA $I/ml-bootfs.itb $ISHA"

# ---- status ------------------------------------------------------------------------
mkroot; run status-stock 0 "booted slot 2" -- status
mkroot; echo "console=ttyAMA0" > "$F/proc/cmdline"; run status-not-stock 0 "not the stock firmware" -- status

# ---- flash: accepted -----------------------------------------------------------------
mkroot; run flash-check-ok 0 "check only: nothing written" -- flash --check $FL
check flash-check-wrote-nothing nowrites
mkroot; run flash-ok 0 "FLASH-OK" -- flash $FL
check flash-vol4-content [ "$(head -c "$(wc -c < "$I/rootfs.squashfs")" "$F/dev/ubi0_4" | sha256sum | cut -d' ' -f1)" = "$RSHA" ]
check flash-vol3-content [ "$(sha256sum < "$F/dev/ubi0_3" | cut -d' ' -f1)" = "$ISHA" ]
check flash-vol4-resized [ "$(cat "$F/sys/class/ubi/ubi0_4/reserved_ebs")" = 265 ]
check flash-order [ "$(tr '\n' ' ' < "$F/writes")" = "ubirsvol 4 265 ubiupdatevol 4 ubiupdatevol 3 " ]
check flash-no-arm rr_is 34
mkroot; echo 265 > "$F/sys/class/ubi/ubi0_4/reserved_ebs"; run flash-ok-no-resize 0 "FLASH-OK" -- flash $FL
check flash-no-resize-order [ "$(tr '\n' ' ' < "$F/writes")" = "ubiupdatevol 4 ubiupdatevol 3 " ]
mkroot; echo 2 > "$F/sys/class/ubi/ubi0_3/reserved_ebs"; run flash-grows-vol3 0 "FLASH-OK" -- flash $FL
check flash-vol3-grown [ "$(cat "$F/sys/class/ubi/ubi0_3/reserved_ebs")" = 3 ]

# ---- flash: refused (nothing written) --------------------------------------------------
mkroot; run flash-bad-rootfs-sha 1 "sha256 mismatch" -- flash "$I/rootfs.squashfs" "$ISHA" "$I/ml-bootfs.itb" "$ISHA"
check flash-bad-sha-wrote-nothing nowrites
mkroot; run flash-bad-itb-sha 1 "sha256 mismatch" -- flash "$I/rootfs.squashfs" "$RSHA" "$I/ml-bootfs.itb" "$RSHA"
mkroot; run flash-not-squashfs 1 "is not a squashfs" -- flash "$I/not-squashfs" "$NSHA" "$I/ml-bootfs.itb" "$ISHA"
mkroot; run flash-not-fit 1 "is not a FIT image" -- flash "$I/rootfs.squashfs" "$RSHA" "$I/rootfs.squashfs" "$RSHA"
mkroot; echo "console=ttyAMA0 ubi.block=0,4" > "$F/proc/cmdline"; run flash-booted-slot1 1 "running from slot 1" -- flash $FL
check flash-slot1-wrote-nothing nowrites
mkroot; echo 1 > "$F/committed"; run flash-committed-1 1 "committed slot is '1'" -- flash $FL
mkroot; echo "console=ttyAMA0 root=/dev/sda" > "$F/proc/cmdline"; run flash-not-stock 1 "not the stock firmware" -- flash $FL
mkroot; : > "$F/dev/ubiblock0_4"; run flash-vol4-in-use 1 "vol 4 is in use" -- flash $FL
mkroot; echo "ubi0:rootfs1 /mnt ubifs ro 0 0" >> "$F/proc/mounts"; run flash-vol4-mounted 1 "vol 4 is mounted" -- flash $FL
mkroot; echo rootfs2 > "$F/sys/class/ubi/ubi0_4/name"; run flash-wrong-names 1 "are not bootfs1/rootfs1" -- flash $FL
mkroot; echo 100 > "$F/sys/class/ubi/ubi0/avail_eraseblocks"; run flash-no-space 1 "not enough free LEBs" -- flash $FL
check flash-no-space-wrote-nothing nowrites
mkroot; echo 131072 > "$F/sys/class/ubi/ubi0/eraseblock_size"; run flash-wrong-leb 1 "LEB size 131072" -- flash $FL
mkroot; run flash-vol4-too-small 1 "VOL4_LEBS 2 <" -- flash $FL 2
mkroot; run flash-usage 2 "flash --check" -- flash "$I/rootfs.squashfs" "$RSHA"

# ---- the board guard (the kit's ml-bootfs.info "board:" vs the box's U-Boot board id) ----
# an RT-BE86U kit: the helper in a kit directory with an ml-bootfs.info naming the board
KIT86=$T/kit86
mkdir -p "$KIT86"
cp "$HERE/gt-be98-flash.sh" "$KIT86/"
printf 'GT-BE98 mainline OS image (IMAGE=netroot)\nboard: RT-BE86U (rt-be86u-mlboot.dts, MPM 0x8000000)\n' > "$KIT86/ml-bootfs.info"
run86() {	# as run, with the RT-BE86U kit's copy of the helper
	name=$1 want=$2 text=$3; shift 4
	out=$(GT_BE98_FLASH_ROOT=$F PATH="$B:$PATH" $SH "$KIT86/gt-be98-flash.sh" "$@" 2>&1); rc=$?
	if [ "$rc" = "$want" ] && printf '%s\n' "$out" | grep -qF -- "$text"; then
		echo "ok   $name (rc $rc)"; pass=$((pass + 1)); return 0
	fi
	echo "FAIL $name: rc $rc (want $want), want text '$text'; output:"
	printf '%s\n' "$out" | sed 's/^/     | /'
	fail=$((fail + 1)); return 1
}
boardid() { mkdir -p "$F/proc/environment"; printf '%s' "$1" > "$F/proc/environment/boardid"; }
mkroot; boardid GT-BE98; run board-gtbe98-ok 0 "check only: nothing written" -- flash --check $FL
mkroot; boardid GT-BE98_ICP; run board-gtbe98-variant-ok 0 "check only: nothing written" -- flash --check $FL
mkroot; boardid RT-BE86U; run board-gtbe98-kit-on-86u 1 "this kit is for the GT-BE98; the box's board id is 'RT-BE86U'" -- flash --check $FL
check board-refused-wrote-nothing nowrites
mkroot; boardid GT-BE98PRO; run board-gtbe98-kit-on-pro 1 "board id is 'GT-BE98PRO'" -- flash --check $FL
mkroot; boardid RT-BE86U; run86 board-86u-ok 0 "check only: nothing written" -- flash --check $FL
mkroot; boardid RT-BE86U_2666; run86 board-86u-2666-ok 0 "check only: nothing written" -- flash --check $FL
mkroot; boardid GT-BE98; run86 board-86u-kit-on-gtbe98 1 "this kit is for the RT-BE86U; the box's board id is 'GT-BE98'" -- flash --check $FL
mkroot; run86 board-86u-kit-unreadable 1 "board id is unreadable" -- flash --check $FL
mkroot; mkdir -p "$F/proc/nvram"; printf 'RT-BE86U' > "$F/proc/nvram/boardid"; run86 board-86u-nvram-path-ok 0 "check only: nothing written" -- flash --check $FL
mkroot; run86 board-86u-status 0 "this kit: RT-BE86U" -- status
mkroot; : > "$F/vol-corrupt"; run flash-readback-mismatch 1 "vol 4 read back" -- flash $FL

# ---- boot: accepted ------------------------------------------------------------------------
mkroot; GT_BE98_FLASH_ROOT=$F PATH="$B:$PATH" $SH "$HERE/gt-be98-flash.sh" flash $FL > /dev/null 2>&1
cp -a "$F" "$T/flashed"
reflashed() { rm -rf "$F"; cp -a "$T/flashed" "$F"; }
reflashed; run boot-check-ok 0 "preconditions OK" -- boot --check
check boot-check-no-arm rr_is 34
reflashed; run boot-ok 0 "BOOT-ARMED" -- boot
check boot-armed rr_is 1
check boot-no-register-write [ ! -e "$F/devmem-writes" ]
if [ $FAKE_DEVMEM = 1 ]; then
	reflashed; run boot-clear-postcode 0 "post-code byte cleared (0xFB210034 -> 0x00210034)" -- boot --clear-postcode
	check boot-clear-armed rr_is 1
else
	skipped boot-clear-postcode; skipped boot-clear-armed
fi

# ---- boot: refused (not armed) ----------------------------------------------------------------
mkroot; run boot-not-flashed 1 "flash first" -- boot
check boot-not-flashed-no-arm rr_is 34
reflashed; echo ffffffff > "$F/proc/bootstate/reset_reason"; run boot-after-power-on 1 "expected 34" -- boot
reflashed; echo 1 > "$F/proc/bootstate/reset_reason"; run boot-already-armed 1 "already armed" -- boot
reflashed; : > "$F/data/open_enet"; run boot-lab-marker 1 "/data/open_enet exists" -- boot
check boot-marker-no-arm rr_is 34
reflashed; echo "console=ttyAMA0 ubi.block=0,4" > "$F/proc/cmdline"; run boot-booted-slot1 1 "running from slot 1" -- boot
reflashed; echo 1 > "$F/committed"; run boot-committed-1 1 "committed slot is '1'" -- boot
reflashed; : > "$F/bootstate-noop"; run boot-arm-not-taken 1 "did not arm" -- boot
if [ $FAKE_DEVMEM = 1 ]; then
	reflashed; : > "$F/devmem-corrupt"; run boot-register-guard 1 "bits [23:0] changed" -- boot --clear-postcode
	check boot-register-guard-no-arm rr_is 34
else
	skipped boot-register-guard; skipped boot-register-guard-no-arm
fi
reflashed; run boot-usage 2 "boot [--check]" -- boot --bogus
reflashed; boardid RT-BE86U; run boot-board-mismatch 1 "this kit is for the GT-BE98" -- boot
check boot-board-mismatch-no-arm rr_is 34
reflashed; boardid RT-BE86U; run86 boot-board-86u-check-ok 0 "preconditions OK" -- boot --check
# the one-shot request: 6 (PART1_IMAGE_ONCE) when slot 2's sequence number is higher, else 3
args_are() { [ "$(cat "$F/bootstate-args" 2>/dev/null | tr '\n' ' ')" = "$1" ]; }
reflashed; rm -f "$F/bootstate-args"; echo 4,3 > "$F/seq"; run boot-seq-slot1-newer 0 "arming with bcm_bootstate 3" -- boot
check boot-seq-slot1-newer-arg args_are "3 "
reflashed; rm -f "$F/bootstate-args"; echo 3,4 > "$F/seq"; run boot-seq-slot2-newer 0 "arming with bcm_bootstate 6" -- boot
check boot-seq-slot2-newer-arg args_are "6 "
reflashed; rm -f "$F/bootstate-args"; echo 3,4 > "$F/seq"; run boot-seq-check 0 "arming with bcm_bootstate 6" -- boot --check
check boot-seq-check-no-arm [ ! -e "$F/bootstate-args" ]
# the RT-BE86U's reset_reason format (39444: previous reason byte above the current one)
rr_raw() { [ "$(cat "$F/proc/bootstate/reset_reason")" = "$1" ]; }
reflashed; boardid RT-BE86U; echo 3434 > "$F/proc/bootstate/reset_reason"; : > "$F/bootstate-86u"; run86 boot-86u-3434-ok 0 "BOOT-ARMED" -- boot
check boot-86u-3434-armed rr_raw 3401
reflashed; boardid RT-BE86U; echo 134 > "$F/proc/bootstate/reset_reason"; run86 boot-86u-134-check-ok 0 "preconditions OK" -- boot --check
reflashed; boardid RT-BE86U; echo 3401 > "$F/proc/bootstate/reset_reason"; run86 boot-86u-already-armed 1 "already armed" -- boot
reflashed; boardid RT-BE86U; echo 3400 > "$F/proc/bootstate/reset_reason"; run86 boot-86u-reason-0 1 "expected 34" -- boot
check boot-86u-reason-0-no-arm rr_raw 3400
reflashed; boardid RT-BE86U; echo 13434 > "$F/proc/bootstate/reset_reason"; run86 boot-86u-5-digits 1 "expected 34" -- boot
reflashed; boardid RT-BE86U; echo 34zz > "$F/proc/bootstate/reset_reason"; run86 boot-86u-not-hex 1 "expected 34" -- boot

echo "FLASH-TEST: $([ $fail = 0 ] && echo PASS || echo FAIL) $pass/$((pass + fail))$([ $skip = 0 ] || echo ", $skip skipped") (shell: $SH)"
[ $fail = 0 ]
