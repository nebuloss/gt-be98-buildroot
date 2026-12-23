#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# GT-BE98 mainline OS: build the bootfs FIT (Buildroot post-image script).
#
# IMAGE=netroot (default, local configuration):
#   ml-bootfs.itb       stock FIT structure (mkbootfs.py: ATF, U-Boot, vendor
#                       DTBs unchanged) with our kernel and DTB only. The
#                       kernel's built-in initramfs holds /init + a static
#                       BusyBox; /init gets the OS from a GTBE98-ROOT USB
#                       partition or over HTTP (ROOTFS_URL), see
#                       package/gt-be98-os/src/rescue/init.
#   rootfs.squashfs     the OS, to serve at ROOTFS_URL (or copy to a USB
#   rootfs.squashfs.sha256   partition labelled GTBE98-ROOT)
#   ml-bootfs-pad30.itb the same FIT plus an unreferenced padding image,
#                       PAD_TOTAL_MB (default 30) MiB in total: a probe of
#                       the bootfs size the boot chain accepts (the kernel
#                       is the same, so post-codes c0.. prove it started)
# IMAGE=initrd: the rootfs squashfs as an unreferenced "rootfs" image of the
#   FIT, named to the kernel by /chosen/linux,initrd-start/-end (needs a boot
#   chain that loads a ~46 MB bootfs, which the box did NOT on 2026-10-08).
#
# Steps: 1. initramfs list + kernel relink (the exact Buildroot make
# command, captured by the gt-be98-os LINUX_PRE_BUILD hook); 2. DTB from
# open-ethernet tools/mainline-boot/gt-be98-mlboot.dts (ML_USB, ML_PCIE,
# ML_PCIE_ALL, 256 MB MPM, bootargs = the forced CONFIG_CMDLINE); 3. FITs;
# 4. size checks and ml-bootfs.info.
set -eu

BR_CONFIG=${BR2_CONFIG:?run from Buildroot}
. "$BUILD_DIR/gt-be98-linux.env"	# LINUX_DIR, LINUX_VERSION (pre-build hook)
LOCAL_CONF=$(sed -n 's/^BR2_PACKAGE_GT_BE98_OS_LOCAL_CONF="\(.*\)"$/\1/p' "$BR_CONFIG")
RELEASE_MODE=no
grep -q '^BR2_PACKAGE_GT_BE98_OS_RELEASE=y' "$BR_CONFIG" && RELEASE_MODE=yes
# the board (gt-be98-os Config.in): GT-BE98 when the .config names none
BOARD=$(sed -n 's/^BR2_PACKAGE_GT_BE98_OS_BOARD="\(.*\)"$/\1/p' "$BR_CONFIG")
BOARD=${BOARD:-GT-BE98}
STOCK_BOOTFS=
RESCUE=0
WDT_MAX=600
IMAGE=netroot
ROOTFS_URL=
PAD_TOTAL_MB=30
NAND=off
# the FIT header signature (the STIF record the Broadcom TPL checks on a
# secure unit, fithdrsig.py): an RSA private key, kept outside git (the
# PUBLIC Broadcom demo key Krot-fld.pem, local.conf.example); empty: unsigned
BOOTFS_SIGN_KEY=
[ -n "$LOCAL_CONF" ] && . "$LOCAL_CONF"
SHARE=$HOST_DIR/share/gt-be98-mainline/mainline-boot
HERE=$(cd "$(dirname "$0")" && pwd)
B=$BINARIES_DIR
export PATH="$HOST_DIR/bin:$HOST_DIR/sbin:$PATH"

die() { echo "post-image: $*" >&2; exit 1; }
[ -f "$B/rootfs.squashfs" ] || die "rootfs.squashfs missing (BR2_TARGET_ROOTFS_SQUASHFS)"
[ -x "$B/rescue/busybox" ] || die "rescue busybox missing (gt-be98-rescue-busybox)"
[ -f "$B/rescue/init" ] || die "rescue init missing (gt-be98-os)"
[ -f "$SHARE/mkbootfs.py" ] || die "$SHARE missing (gt-be98-open-ethernet)"
[ -n "$STOCK_BOOTFS" ] || die "STOCK_BOOTFS not set in the local configuration ($LOCAL_CONF)"
[ -f "$STOCK_BOOTFS" ] || die "STOCK_BOOTFS $STOCK_BOOTFS missing"
if [ -n "$BOOTFS_SIGN_KEY" ]; then
	[ -f "$BOOTFS_SIGN_KEY" ] || die "BOOTFS_SIGN_KEY $BOOTFS_SIGN_KEY missing"
	[ -f "$SHARE/fithdrsig.py" ] || die "$SHARE/fithdrsig.py missing (gt-be98-open-ethernet too old)"
	# a pinned.sha256 next to the key (the fetched input's pin): must match
	k=$(dirname "$BOOTFS_SIGN_KEY")/pinned.sha256
	if [ -f "$k" ]; then
		(cd "$(dirname "$BOOTFS_SIGN_KEY")" && grep " \*\{0,1\}$(basename "$BOOTFS_SIGN_KEY")\$" pinned.sha256 | sha256sum -c --status) ||
			die "BOOTFS_SIGN_KEY $BOOTFS_SIGN_KEY does not match $k"
	fi
fi
case "$RESCUE" in 0|1) ;; *) die "RESCUE must be 0 or 1" ;; esac
case "$IMAGE" in netroot|initrd) ;; *) die "IMAGE must be netroot or initrd" ;; esac
case "$NAND" in off|ro|rw-jffs) ;; *) die "NAND must be off, ro or rw-jffs" ;; esac
case "$ROOTFS_URL" in ''|http://*) ;; *) die "ROOTFS_URL: http:// only (BusyBox wget)" ;; esac
case "$ROOTFS_URL" in *[!A-Za-z0-9:/._~%+@-]*) die "ROOTFS_URL: unexpected characters" ;; esac
# the board: its dts (open-ethernet tools/mainline-boot), its MPM pool, and the
# stock FIT configurations that boot it (mkbootfs.py --board)
case "$BOARD" in
GT-BE98)
	BOARD_DTS=gt-be98-mlboot.dts MPM_SIZE=0x10000000 MKBOOTFS_BOARD= NAND_CRASHLOG=
	# stock mtdparts: 2097152(loader),265289728@2097152(image), crashlog after
	NAND_IMAGE_SIZE=0xfd00000 ;;
RT-BE86U)
	# 1 GiB: stock's own MPM buffer pool (dt_reserved_bufmem, 128 MB)
	BOARD_DTS=rt-be86u-mlboot.dts MPM_SIZE=0x8000000 MKBOOTFS_BOARD="--board RT-BE86U"
	# NAND, as measured on the unit (2026-12-09, stock 39125): a 256 MiB chip
	# (2 KiB pages, 128 KiB blocks), stock's mtdparts =
	# 2097152(loader),264241152@2097152(image),524288@266338304(crashlog).
	# The env file's IMAGE=NAND:2M,1024M is NOT what the unit runs. UBI volume
	# ids/names are SDK constants, as on the GT-BE98; LEB 126976 (measured),
	# which UBI_VID_OFFSET=2048 and gt-be98-flash.sh's check assume.
	# /jffs read on the unit (2026-12-10, our OS, read-only): UBI vol 13
	# "jffs2", 413 LEBs, ubifs, 42 MB free; vol ids 1,2,3,4,5,6,10,11,13 as
	# on the GT-BE98. NAND=rw-jffs (owner, 2026-12-10): the same write fence
	# as the GT-BE98 (FENCE_VOLUMES=jffs2, NAND-PHASE2.md): only vol 13 and
	# free PEBs are ever written; slots, metadata and loader never.
	NAND_IMAGE_SIZE=0xfc00000 NAND_CRASHLOG=0xfe00000
	;;
*) die "unknown board '$BOARD'" ;;
esac
[ -f "$SHARE/$BOARD_DTS" ] || die "$SHARE/$BOARD_DTS missing (open-ethernet too old for board $BOARD)"
# a release image carries no lab address: no HTTP rootfs fallback (the
# initramfs then boots a GTBE98-ROOT USB partition or slot 1's vol 4 only)
[ "$RELEASE_MODE" = no ] || [ -z "$ROOTFS_URL" ] ||
	die "RELEASE=1: ROOTFS_URL must be empty (it is written into the initramfs)"
# nor an owner's private files (package/gt-be98-os/apply-private-overlay.sh),
# whatever put them into the target directory
PRIVATE=no
[ ! -e "$TARGET_DIR/etc/gt-be98-private-overlay" ] || PRIVATE=yes
[ "$RELEASE_MODE" = no ] || [ "$PRIVATE" = no ] ||
	die "RELEASE=1: the rootfs carries a private overlay (/etc/gt-be98-private-overlay)"
[ "$IMAGE" = netroot ] && [ -z "$ROOTFS_URL" ] && [ "$NAND" = off ] &&
	echo "post-image: WARNING: IMAGE=netroot without ROOTFS_URL and NAND=off: only a GTBE98-ROOT USB root can boot"

# ---- 1. initramfs + kernel relink ---------------------------------------------------
# the rootfs for HTTP / USB / slot 1 (UBI vol 4 "rootfs1"): its sha256 and
# size go into the initramfs, so this kernel boots from vol 4 only the
# rootfs it was built with
(cd "$B" && sha256sum rootfs.squashfs > rootfs.squashfs.sha256)
ROOTFS_SHA256=$(cut -d' ' -f1 "$B/rootfs.squashfs.sha256")
ROOTFS_SIZE=$(stat -c %s "$B/rootfs.squashfs")
LEB=126976
ROOTFS_LEBS=$(( (ROOTFS_SIZE + LEB - 1) / LEB ))
{
	printf 'WDT_MAX=%s\nRESCUE=%s\n' "$WDT_MAX" "$RESCUE"
	printf 'ROOTFS_URL=%s\n' "$ROOTFS_URL"
	if [ "$NAND" != off ]; then
		printf 'UBI_MTD=image\nUBI_ROOT_VOL=rootfs1\nUBI_VID_OFFSET=2048\n'
		printf 'ROOTFS_SHA256=%s\nROOTFS_SIZE=%s\n' "$ROOTFS_SHA256" "$ROOTFS_SIZE"
	fi
} > "$B/rescue/ml-defaults"
cat > "$B/gt-be98-initramfs.list" <<EOF
# generated by board/gt-be98-mainline/post-image.sh
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
nod /dev/null 0666 0 0 c 1 3
nod /dev/kmsg 0644 0 0 c 1 11
dir /proc 0755 0 0
dir /sys 0755 0 0
dir /tmp 1777 0 0
dir /root 0700 0 0
dir /etc 0755 0 0
dir /bin 0755 0 0
dir /sbin 0755 0 0
dir /usr 0755 0 0
dir /usr/bin 0755 0 0
dir /usr/sbin 0755 0 0
dir /mnt 0755 0 0
dir /lib 0755 0 0
file /bin/busybox $B/rescue/busybox 0755 0 0
slink /bin/sh busybox 0777 0 0
file /init $B/rescue/init 0755 0 0
file /etc/udhcpc.script $B/rescue/udhcpc.script 0755 0 0
file /etc/ml-defaults $B/rescue/ml-defaults 0644 0 0
EOF
# cfg80211 is built in and loads regulatory.db at late_initcall, from this
# initramfs (the rootfs is not mounted yet). Without the files here that
# load failed, cfg80211 kept the failure and every later regulatory hint
# went to CRDA, which the OS does not ship (gt-be98-os.config).
if grep -q '^BR2_PACKAGE_WIRELESS_REGDB=y' "$BR_CONFIG"; then
	for f in regulatory.db regulatory.db.p7s; do
		[ -s "$TARGET_DIR/lib/firmware/$f" ] || die "$TARGET_DIR/lib/firmware/$f missing (wireless-regdb)"
	done
	cat >> "$B/gt-be98-initramfs.list" <<EOF
dir /lib/firmware 0755 0 0
file /lib/firmware/regulatory.db $TARGET_DIR/lib/firmware/regulatory.db 0644 0 0
file /lib/firmware/regulatory.db.p7s $TARGET_DIR/lib/firmware/regulatory.db.p7s 0644 0 0
EOF
fi
echo "post-image: relinking the kernel with the rescue initramfs"
(
	unset MAKEFLAGS MAKEOVERRIDES MAKELEVEL MFLAGS
	sh "$BUILD_DIR/gt-be98-linux-relink.sh"
)
cp "$LINUX_DIR/arch/arm64/boot/Image" "$B/Image"
lzop -f -c "$B/Image" > "$B/Image.lzo"


# ---- 2. device tree ---------------------------------------------------------------
FIT_LOAD=0x2000000
CMDLINE=$(sed -n 's/^CONFIG_CMDLINE="\(.*\)"$/\1/p' "$LINUX_DIR/.config")
[ -n "$CMDLINE" ] || die "no CONFIG_CMDLINE in $LINUX_DIR/.config"
grep -q '^CONFIG_CMDLINE_FORCE=y' "$LINUX_DIR/.config" || die "CONFIG_CMDLINE_FORCE off"
D=$B/dt
mkdir -p "$D"
printf '#define ML_BOOTARGS "%s"\n' "$CMDLINE" > "$D/mlboot-bootargs.h"
printf '/* GT-BE98 mainline OS: the diagnostic board dts (+ the rootfs initrd), board %s */\n#include "%s"\n' \
	"$BOARD" "$BOARD_DTS" > "$D/gt-be98-os.dts"
cat >> "$D/gt-be98-os.dts" <<'EOF'

/*
 * NAND=ro (PHASE 1, read-only): the BCM4916 NAND controller (mainline
 * bcm6813.dtsi nand-controller@1800, bcmbca glue). ECC strength, step size
 * and spare area come from the boot straps, as the stock driver does
 * (brcm,nand-ecc-use-strap: read back from ACC_CONTROL, programmed by the
 * boot ROM / loader). On-flash BBT as stock. Partitions as stock's
 * mtdparts=brcmnand.0:2097152(loader),265289728@2097152(image), both
 * read-only: no MTD_WRITEABLE, UBI attaches in read-only mode; the kernel
 * patch 0001 (board/gt-be98-mainline/patches/linux) makes brcmnand refuse
 * program/erase without brcmnand.allow_write=1 on top of that.
 */
#ifdef ML_NAND_RO
&nand_controller {
	status = "okay";
};

&nandcs {
	nand-on-flash-bbt;
	brcm,nand-ecc-use-strap;

	partitions {
		compatible = "fixed-partitions";
		#address-cells = <1>;
		#size-cells = <1>;

		partition@0 {
			label = "loader";
			reg = <0x0 0x200000>;
			read-only;
		};

		partition@200000 {
			label = "image";
			reg = <0x200000 ML_NAND_IMAGE_SIZE>;
#ifndef ML_NAND_RW_JFFS
			read-only;
#endif
		};
#ifdef ML_NAND_CRASHLOG
		/* stock's crashlog (RT-BE86U): its own partition, never in UBI's */
		partition@ML_NAND_CRASHLOG_AT {
			label = "crashlog";
			reg = <ML_NAND_CRASHLOG 0x80000>;
			read-only;
		};
#endif
	};
};
#endif

/*
 * The WPS push button: SoC GPIO 12, active low (stock nvram btn_wps_gpio=4108
 * = the 0x1000 active-low flag + pin 12; the reset button, btn_rst_gpio=4109
 * = GPIO 13, is not declared: nothing here acts on it). Polled: the
 * bcm6345-gpio banks have no interrupt. The stock device tree muxes neither
 * pin, so the boot default is taken to be the GPIO function (unmeasured;
 * TEST-BACKLOG WPS-BTN). gt-be98-buttons runs gt-be98-wps pbc on a press.
 */
#include <dt-bindings/input/input.h>
/ {
	gpio-keys-polled {
		compatible = "gpio-keys-polled";
		poll-interval = <50>;

		button-wps {
			label = "wps";
			linux,code = <KEY_WPS_BUTTON>;
			gpios = <&gpio0 12 GPIO_ACTIVE_LOW>;
			debounce-interval = <50>;
		};
	};
};

/* build id of this image (gt-be98-nandcheck --sha-list: tells a flash of a
 * new mainline image from an unexplained change of bootfs1) */
#ifdef ML_BUILD_ID
/ {
	gt-be98,build-id = ML_BUILD_ID;
};
#endif

#ifdef ML_INITRD_START
/ {
	chosen {
		linux,initrd-start = /bits/ 64 <ML_INITRD_START>;
		linux,initrd-end = /bits/ 64 <ML_INITRD_END>;
	};
};
#endif
EOF
BUILD_ID="$(date -u +%Y%m%dT%H%M%SZ)-$(sha256sum "$B/Image.lzo" | cut -c1-12)-$NAND"
mkdtb() {	# [initrd start, initrd end]
	set -- ${1:+-DML_INITRD_START=$1 -DML_INITRD_END=$2} "-DML_BUILD_ID=\"$BUILD_ID\""
	case "$NAND" in
	ro) set -- "$@" -DML_NAND_RO -DML_NAND_IMAGE_SIZE=$NAND_IMAGE_SIZE ${NAND_CRASHLOG:+-DML_NAND_CRASHLOG=$NAND_CRASHLOG -DML_NAND_CRASHLOG_AT=${NAND_CRASHLOG#0x}} ;;
	rw-jffs) set -- "$@" -DML_NAND_RO -DML_NAND_RW_JFFS -DML_NAND_IMAGE_SIZE=$NAND_IMAGE_SIZE ${NAND_CRASHLOG:+-DML_NAND_CRASHLOG=$NAND_CRASHLOG -DML_NAND_CRASHLOG_AT=${NAND_CRASHLOG#0x}} ;;
	esac
	cpp -nostdinc -undef -D__DTS__ -DML_USB -DML_PCIE -DML_PCIE_ALL \
		-DML_MPM_SIZE=$MPM_SIZE "$@" -x assembler-with-cpp \
		-I "$D" -I "$SHARE" -I "$LINUX_DIR/arch/arm64/boot/dts/broadcom/bcmbca" \
		-I "$LINUX_DIR/scripts/dtc/include-prefixes" -I "$LINUX_DIR/include" \
		"$D/gt-be98-os.dts" > "$D/gt-be98-os.dts.pre"
	dtc -q -I dts -O dtb -o "$B/gt-be98-os.dtb" "$D/gt-be98-os.dts.pre"
}

# ---- 3. FITs ------------------------------------------------------------------------
BASE=$(python3 "$HERE/fit-rootfs.py" base "$STOCK_BOOTFS")
# $1 out.itb, then optional extra images: name file type ...
mkfit() {
	out=$1; shift
	rm -rf "$B/fit"
	# shellcheck disable=SC2086 # MKBOOTFS_BOARD: empty or "--board <board>"
	python3 "$SHARE/mkbootfs.py" $MKBOOTFS_BOARD "$STOCK_BOOTFS" "$B/Image.lzo" "$B/gt-be98-os.dtb" \
		"$out" "$B/fit" >/dev/null
	its=$B/fit/bootfs.its
	n=0
	while [ $# -ge 3 ]; do
		n=$((n + 1))
		python3 "$HERE/fit-rootfs.py" add "$its" "$2" "$B/fit/extra$n.its" "$1" "$3"
		its=$B/fit/extra$n.its
		shift 3
	done
	[ $n = 0 ] || mkimage -E -p "$BASE" -f "$its" "$out" >/dev/null
	# last: any mkimage run rewrites the padding the record lives in
	if [ -n "$BOOTFS_SIGN_KEY" ]; then
		python3 "$SHARE/fithdrsig.py" sign "$BOOTFS_SIGN_KEY" "$out" >/dev/null || die "$out: FIT header not signed"
		python3 "$SHARE/fithdrsig.py" verify "$BOOTFS_SIGN_KEY" "$out" >/dev/null || die "$out: FIT header signature does not verify"
	fi
	return 0
}

rm -f "$B/ml-bootfs.itb" "$B/ml-bootfs-pad30.itb" "$B/ml-bootfs-pad"*.itb
if [ "$IMAGE" = netroot ]; then
	mkdtb
	mkfit "$B/ml-bootfs.itb"
	# size probe: same FIT + padding up to PAD_TOTAL_MB MiB
	base=$(stat -c %s "$B/ml-bootfs.itb")
	padsz=$((PAD_TOTAL_MB * 1048576 - base - 4096))
	[ "$padsz" -gt 0 ] || die "PAD_TOTAL_MB=$PAD_TOTAL_MB is below the FIT size"
	head -c "$padsz" /dev/urandom > "$B/pad.bin"
	mkfit "$B/ml-bootfs-pad$PAD_TOTAL_MB.itb" pad "$B/pad.bin" firmware
	rm -f "$B/pad.bin"
else
	printf 'file /rootfs.squashfs %s 0644 0 0\n' "$B/rootfs.squashfs" > "$B/rootfs.cpio.list"
	"$LINUX_DIR/usr/gen_init_cpio" "$B/rootfs.cpio.list" > "$B/rootfs.cpio"
	# pass 1: placeholder addresses (64-bit cells: same DTB size)
	mkdtb 0x0 0x0
	mkfit "$B/ml-bootfs.itb" rootfs "$B/rootfs.cpio" ramdisk
	set -- $(python3 "$HERE/fit-rootfs.py" pos "$B/ml-bootfs.itb" rootfs)
	POS=$1 LEN=$2
	START=$(printf '0x%x' $((FIT_LOAD + POS)))
	END=$(printf '0x%x' $((FIT_LOAD + POS + LEN)))
	# pass 2: the real addresses; the layout must not move
	mkdtb "$START" "$END"
	mkfit "$B/ml-bootfs.itb" rootfs "$B/rootfs.cpio" ramdisk
	set -- $(python3 "$HERE/fit-rootfs.py" pos "$B/ml-bootfs.itb" rootfs)
	[ "$1 $2" = "$POS $LEN" ] || die "FIT layout moved between the passes"
	magic=$(dd if="$B/ml-bootfs.itb" bs=1 skip="$POS" count=6 2>/dev/null)
	[ "$magic" = 070701 ] || die "no newc cpio at FIT offset $POS"
fi
dumpimage -l "$B/ml-bootfs.itb" > "$B/ml-bootfs.layout"
dtc -q -I dtb -O dts "$B/gt-be98-os.dtb" > "$D/gt-be98-os.dtb.dts"
grep -q 'brcm,bcm6345-wdt' "$D/gt-be98-os.dtb.dts" || die "DTB has no watchdog node"
grep -q 'gpio-keys-polled' "$D/gt-be98-os.dtb.dts" || die "DTB has no WPS button node"
grep -q "gt-be98,build-id = \"$BUILD_ID\"" "$D/gt-be98-os.dtb.dts" || die "DTB has no build id"
if [ "$NAND" != off ]; then
	# NAND=ro: every partition read-only; NAND=rw-jffs: only "image" (UBI)
	# writable, and only through the UBI write fence (NAND-PHASE2.md)
	awk '/partition@/{p=1; ro=0; lab=""} p&&/label/{lab=$3} p&&/read-only/{ro=1} p&&/^\t*};/{if(!ro) print lab; p=0}' \
		"$D/gt-be98-os.dtb.dts" > "$D/rw-partitions"
	case "$NAND" in
	ro) [ ! -s "$D/rw-partitions" ] || die "a NAND partition is not read-only" ;;
	rw-jffs) [ "$(cat "$D/rw-partitions")" = '"image";' ] || die "NAND=rw-jffs: only \"image\" may be writable" ;;
	esac
	grep -q 'brcm,nand-ecc-use-strap' "$D/gt-be98-os.dtb.dts" || die "NAND node missing"
	grep -q "reg = <0x200000 $NAND_IMAGE_SIZE>;" "$D/gt-be98-os.dtb.dts" || die "NAND \"image\" partition is not 0x200000+$NAND_IMAGE_SIZE ($BOARD)"
	[ -z "$NAND_CRASHLOG" ] || grep -q "reg = <$NAND_CRASHLOG 0x80000>;" "$D/gt-be98-os.dtb.dts" || die "NAND \"crashlog\" partition is not $NAND_CRASHLOG+0x80000 ($BOARD)"
fi

# minimal squashfs for slot 1's rootfs volume (vol 4): U-Boot only checks
# its squashfs magic before booting slot 1 (README.md, "Flash space")
rm -rf "$B/rootfs1-stub.d" "$B/rootfs1-stub.squashfs"
mkdir -p "$B/rootfs1-stub.d"
echo "GT-BE98 mainline OS: slot 1 rootfs placeholder (the OS is elsewhere)" \
	> "$B/rootfs1-stub.d/README"
mksquashfs "$B/rootfs1-stub.d" "$B/rootfs1-stub.squashfs" -noappend -all-root \
	-mkfs-time 0 -all-time 0 -no-progress >/dev/null

# ---- 4. size checks ---------------------------------------------------------------
# README.md, "Size limits": the kernel (image_size incl. BSS, le64 at
# offset 16) must end below the FIT at 0x2000000; the bootfs itself: the
# TPL loads the whole bootfs volume (ubispl, CONFIG_SPL_UBI_MAX_VOL_LEBS
# 256, bcm96813.h; the compiled 6813 TPL: cmp w4,#0xff) and refuses LEB
# 256 and up: at most 256 LEBs of 126 976 B = 32 505 856 B (the 46 MB
# image of 2026-10-08 = 363 LEBs did not boot). The RT-BE86U's TPL is not
# dumped: the same config and LEB size assumed (a 256 KiB-block NAND would
# double it). The netroot FIT stays under 16 MiB (its own margin).
isz=$(od -A n -t u8 -j 16 -N 8 "$B/Image" | tr -d ' ')
lim=$((0x2000000 - 0x200000))
fsz=$(stat -c %s "$B/ml-bootfs.itb")
FIT_MAX=$((256 * 126976))
ssz=$(stat -c %s "$STOCK_BOOTFS")
sha() { sha256sum "$1" | cut -d' ' -f1; }
{
	echo "GT-BE98 mainline OS image (IMAGE=$IMAGE)"
	[ "$BOARD" = GT-BE98 ] || echo "board: $BOARD ($BOARD_DTS, MPM $MPM_SIZE)"
	echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "kernel: $LINUX_VERSION"
	sed 's/^/release: /' "$TARGET_DIR/etc/gt-be98-release" 2>/dev/null || true
	echo "Image file: $(stat -c %s "$B/Image") B, image_size (incl. BSS) $isz B (limit $lim B)"
	echo "Image.lzo: $(stat -c %s "$B/Image.lzo") B"
	if [ "$BOARD" = GT-BE98 ] && [ -z "$BOOTFS_SIGN_KEY" ]; then
		# the GT-BE98's info file as before the board line (byte-for-byte)
		echo "ml-bootfs.itb: $fsz B (stock bootfs $ssz B) sha256 $(sha "$B/ml-bootfs.itb")"
	else
		echo "ml-bootfs.itb: $fsz B (stock bootfs $ssz B, TPL limit $FIT_MAX B) sha256 $(sha "$B/ml-bootfs.itb")"
		if [ -n "$BOOTFS_SIGN_KEY" ]; then
			echo "FIT header signature (STIF): signed, key sha256 $(sha "$BOOTFS_SIGN_KEY")"
		else
			echo "FIT header signature (STIF): none"
		fi
	fi
	[ ! -f "$B/ml-bootfs-pad$PAD_TOTAL_MB.itb" ] ||
		echo "ml-bootfs-pad$PAD_TOTAL_MB.itb: $(stat -c %s "$B/ml-bootfs-pad$PAD_TOTAL_MB.itb") B sha256 $(sha "$B/ml-bootfs-pad$PAD_TOTAL_MB.itb")"
	echo "rootfs.squashfs: $(stat -c %s "$B/rootfs.squashfs") B sha256 $(sha "$B/rootfs.squashfs")"
	[ "$NAND" = off ] || echo "rootfs in slot 1: UBI vol 4 rootfs1 needs >= $ROOTFS_LEBS LEBs of $LEB B (boot order: USB, vol 4, HTTP)"
	[ "$IMAGE" = netroot ] || echo "rootfs initrd in RAM: $START..$END"
	echo "rootfs1-stub.squashfs: $(stat -c %s "$B/rootfs1-stub.squashfs") B sha256 $(sha "$B/rootfs1-stub.squashfs")"
	echo "stock bootfs sha256: $(sha "$STOCK_BOOTFS")"
	echo "boot: RESCUE=$RESCUE WDT_MAX=$WDT_MAX ROOTFS_URL=${ROOTFS_URL:-<none>} NAND=$NAND"
	echo "release mode: $RELEASE_MODE"
	[ "$PRIVATE" = no ] || echo "private overlay: yes, never publish this image or a kit made from it"
	echo "build id (DT): $BUILD_ID"
	echo "cmdline: $CMDLINE"
} > "$B/ml-bootfs.info"
cat "$B/ml-bootfs.info"
[ "$isz" -lt "$lim" ] || die "Image image_size $isz B >= $lim B: does not fit below the FIT"
[ "$fsz" -le "$FIT_MAX" ] || die "ml-bootfs.itb $fsz B > $FIT_MAX B (256 LEBs): the TPL refuses it"
if [ "$IMAGE" = netroot ]; then
	[ "$fsz" -le $((16 * 1048576)) ] || die "netroot FIT $fsz B > 16 MiB"
fi
exit 0
