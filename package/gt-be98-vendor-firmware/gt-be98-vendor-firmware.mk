################################################################################
#
# gt-be98-vendor-firmware
#
################################################################################

# Nothing to download: the files come from local directories named in the
# local configuration file (not in git). Origins and versions:
# open-ethernet docs/userspace-versions.md, "Vendor firmware".
GT_BE98_VENDOR_FIRMWARE_SOURCE =
GT_BE98_VENDOR_FIRMWARE_LICENSE = PROPRIETARY
GT_BE98_VENDOR_FIRMWARE_REDISTRIBUTE = NO

# <group>:<source path relative to the group dir>:<path under /lib/firmware>:<sha256>
# The SoC's files (both boards: BCM4916): the Runner microcode, the SerDes
# firmware, the on-die 10G PHY, and the 6726b0 dongle firmware every radio
# of both boards runs (the driver is built against exactly this build).
GT_BE98_VENDOR_FIRMWARE_FILES = \
	RUNNER:bcm4916-runner-microcode.bin:brcm/bcm4916-runner-microcode.bin:b48ce349122a428e87fc54d57ad4aad399b5da89186f54fb0b6afea361daebe0 \
	RUNNER:merlin16-shortfin.bin:brcm/merlin16-shortfin.bin:d79d3db80b0c7c1d8b6a2c100d8a76a26565faedbbae03a81be93484660868cd \
	PHY:xphy_firmware.bin:brcm/bcm4916-xphy.bin:204238e182dc054380a7b00a4b5e1bcf6c7895cae45915cee7b2f89e4f477496 \
	WIFI:dhd/6726b0/release/rtecdc.bin:brcm/bca/6726b0/rtecdc.bin:ad6f9433ed9c900f2545af9ffc8c4fb2ae12d00e28629e9117139cc9efc8a687

ifeq ($(BR2_PACKAGE_GT_BE98_OS_BOARD_RT_BE86U),y)
# RT-BE86U: its board calibration file, from the official ASUS RT-BE86U
# 3.0.0.6.102_39444 image (FW_RT-BE86U_300610239444.zip, sha256 = ASUS's
# published 94bf2d0c...a23cd6), /rom/etc/wlan/nvram/RT-BE86U.nvm. Its
# RT-BE86U_2666.nvm is byte-identical; RT-BE86U_67263.nvm (HwId=B) differs
# only in bl_version and HwId. No BCM84891L (no 10G copper PHY on SerDes 1)
# and no 6717a0 radio on this board.
# kauai_a0_firmware.bin: the BCM54904EL ("Kauai") quad 2.5G PHY of LAN jacks 1-4, stock
# /rom/etc/fw/ of the same image; byte-identical in GT-BE98 39274 and in the GPL tree
# gnuton/asuswrt-merlin.ng@ad42d5e8 bcmdrivers/opensource/phy/firmware/. Loaded by the
# kernel's bcm84881 driver (open-ethernet patch 1300, series.rtbe86u) at the first attach.
GT_BE98_VENDOR_FIRMWARE_FILES += \
	WIFI:nvram/RT-BE86U.nvm:brcm/bca/RT-BE86U.nvm:d579e4a5b8923501b290bc8c66f010c8589e84707f4f752375fe3d7abf860a68 \
	PHY:kauai_a0_firmware.bin:brcm/bcm54904el-kauai-a0.bin:0e394670990f49779c5af25aaf6754c21abce2c09e5fac648320abfc4b4d5848
ifeq ($(BR2_PACKAGE_GT_BE98_VENDOR_FIRMWARE_RT_BE86U_WIFI),y)
# the RT-BE86U's own 6726b0 build (CLM RT-BE86U_240927, "disable AVS for 67263"), from the GPL tree
# gnuton/asuswrt-merlin.ng@ad42d5e8 .../dongle/sysdeps/RT-BE86U/6726b0/rtecdc.bin; open-wifi tries
# this name first on the RT-BE86U and identifies the build from its bytes (bca_fwbuild.c)
GT_BE98_VENDOR_FIRMWARE_FILES += \
	WIFI:dhd-rt-be86u/6726b0/release/rtecdc.bin:brcm/bca/6726b0/rtecdc-rt-be86u.bin:f3a49c0d964eee23d0cb53345105c7b4183c798d3a24493844d6b79506df035e
endif
else
GT_BE98_VENDOR_FIRMWARE_FILES += \
	PHY:blackfin_b0_firmware.bin:brcm/bcm84891l-b0.bin:c63351f36034ceeeb77ad25679039b25df4d2c476667c7ed8e381194a7996fce \
	WIFI:dhd/6717a0/release/rtecdc.bin:brcm/bca/6717a0/rtecdc.bin:886ef632b567ab48028fad31a85302cf5344719811bdc6b124219caf0d21c8d5 \
	WIFI:nvram/GT-BE98.nvm:brcm/bca/GT-BE98.nvm:8c08afb7175103f2bf2b4abee2877122fdb80446e83f4397b4828f540261b66d
endif

GT_BE98_VENDOR_FIRMWARE_LOCAL_CONF = $(call qstrip,$(BR2_PACKAGE_GT_BE98_OS_LOCAL_CONF))

define GT_BE98_VENDOR_FIRMWARE_INSTALL_TARGET_CMDS
	set -e; \
	FW_RUNNER_DIR=; FW_PHY_DIR=; FW_WIFI_DIR=; \
	if [ -n "$(GT_BE98_VENDOR_FIRMWARE_LOCAL_CONF)" ]; then \
		. $(GT_BE98_VENDOR_FIRMWARE_LOCAL_CONF); fi; \
	for e in $(GT_BE98_VENDOR_FIRMWARE_FILES); do \
		g=$${e%%:*}; r=$${e#*:}; src=$${r%%:*}; r=$${r#*:}; \
		dst=$${r%%:*}; sum=$${r#*:}; \
		eval d=\$${FW_$${g}_DIR}; \
		if [ -z "$$d" ]; then \
			echo "gt-be98-vendor-firmware: FW_$${g}_DIR not set, skipping $$dst" >&2; \
			continue; fi; \
		f=$$d/$$src; \
		[ -f "$$f" ] || { echo "missing firmware $$f" >&2; exit 1; }; \
		echo "$$sum  $$f" | sha256sum -c --quiet - || \
			{ echo "sha256 mismatch: $$f" >&2; exit 1; }; \
		$(INSTALL) -D -m 0644 $$f $(TARGET_DIR)/lib/firmware/$$dst; \
	done
endef

$(eval $(generic-package))
