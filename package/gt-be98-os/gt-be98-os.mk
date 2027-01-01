################################################################################
#
# gt-be98-os
#
################################################################################

GT_BE98_OS_VERSION = 1.0
GT_BE98_OS_SITE = $(BR2_EXTERNAL_GT_BE98_PATH)/package/gt-be98-os/src
GT_BE98_OS_SITE_METHOD = local
GT_BE98_OS_LICENSE = GPL-2.0
GT_BE98_OS_INSTALL_IMAGES = YES
GT_BE98_OS_DEPENDENCIES = host-lzop host-dtc host-uboot-tools
GT_BE98_OS_LOCAL_CONF = $(call qstrip,$(BR2_PACKAGE_GT_BE98_OS_LOCAL_CONF))
# the board (Config.in): empty = the GT-BE98, "RT-BE86U"
GT_BE98_OS_BOARD = $(call qstrip,$(BR2_PACKAGE_GT_BE98_OS_BOARD))

GT_BE98_OS_SERVICES = gt-be98-watchdog gt-be98-netguard gt-be98-jffs gt-be98-drivers gt-be98-wifi gt-be98-leds \
	gt-be98-telnet gt-be98-boot-done gt-be98-persist gt-be98-autosave gt-be98-router gt-be98-lan gt-be98-netconsole \
	gt-be98-hostkeys gt-be98-wan gt-be98-gw gt-be98-net gt-be98-addr \
	gt-be98-coredump gt-be98-buttons sshd dhcpcd chronyd \
	syslogd dnsmasq

define GT_BE98_OS_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D) CC="$(TARGET_CC)" \
		CFLAGS="$(TARGET_CFLAGS)" LDFLAGS="$(TARGET_LDFLAGS)" devmem nandtool buttons
endef

define GT_BE98_OS_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/devmem $(TARGET_DIR)/usr/sbin/devmem
	$(INSTALL) -D -m 0755 $(@D)/nandtool $(TARGET_DIR)/usr/sbin/gt-be98-nandtool
	$(INSTALL) -D -m 0755 $(@D)/buttons $(TARGET_DIR)/usr/sbin/gt-be98-buttons
	for f in gt-be98-postcode gt-be98-health gt-be98-wdtd gt-be98-status \
		gt-be98-macaddr gt-be98-macalloc gt-be98-netguard gt-be98-save gt-be98-nandcheck \
		gt-be98-nandpage gt-be98-autosave gt-be98-wifi-gen gt-be98-wifi-sched \
		gt-be98-leds gt-be98-wifi-sta gt-be98-wifi-reprobe gt-be98-wan \
		gt-be98-wps gt-be98-wifi-steer gt-be98-wifi-dpp gt-be98-wifi-accel gt-be98-l2 gt-be98-fwd gt-be98-gw gt-be98-mesh \
		gt-be98-net gt-be98-addr gt-be98-rfscan gt-be98-capture gt-be98-lan gt-be98-coredump \
		gt-be98-boot-other-slot; do \
		$(INSTALL) -D -m 0755 $(@D)/sbin/$$f $(TARGET_DIR)/usr/sbin/$$f || exit 1; \
	done
	for s in $(GT_BE98_OS_SERVICES); do \
		$(INSTALL) -D -m 0755 $(@D)/init.d/$$s $(TARGET_DIR)/etc/init.d/$$s || exit 1; \
	done
	for c in $(@D)/conf.d/*; do \
		$(INSTALL) -D -m 0644 $$c $(TARGET_DIR)/etc/conf.d/`basename $$c` || exit 1; \
	done
	$(INSTALL) -D -m 0644 $(@D)/dhcpcd-hooks/05-gt-be98-mac \
		$(TARGET_DIR)/lib/dhcpcd/dhcpcd-hooks/05-gt-be98-mac
	$(INSTALL) -D -m 0644 $(@D)/dhcpcd-hooks/06-gt-be98-router \
		$(TARGET_DIR)/lib/dhcpcd/dhcpcd-hooks/06-gt-be98-router
	$(INSTALL) -D -m 0644 $(@D)/dhcpcd-hooks/07-gt-be98-wan \
		$(TARGET_DIR)/lib/dhcpcd/dhcpcd-hooks/07-gt-be98-wan
	$(INSTALL) -D -m 0644 $(@D)/dhcpcd-hooks/08-gt-be98-lan \
		$(TARGET_DIR)/lib/dhcpcd/dhcpcd-hooks/08-gt-be98-lan
	$(INSTALL) -D -m 0644 $(@D)/dhcpcd-hooks/09-gt-be98-gw \
		$(TARGET_DIR)/lib/dhcpcd/dhcpcd-hooks/09-gt-be98-gw
	$(INSTALL) -D -m 0644 $(@D)/dhcpcd-hooks/09-gt-be98-addr \
		$(TARGET_DIR)/lib/dhcpcd/dhcpcd-hooks/09-gt-be98-addr
	$(INSTALL) -D -m 0644 $(@D)/dhcpcd-hooks/10-gt-be98-leds \
		$(TARGET_DIR)/lib/dhcpcd/dhcpcd-hooks/10-gt-be98-leds
	mkdir -p $(TARGET_DIR)/etc/gt-be98-wan && chmod 0700 $(TARGET_DIR)/etc/gt-be98-wan
	mkdir -p $(TARGET_DIR)/rom $(TARGET_DIR)/overlay $(TARGET_DIR)/data \
		$(TARGET_DIR)/etc/ssh/authorized_keys $(TARGET_DIR)/etc/syslog.d
endef

define GT_BE98_OS_INSTALL_IMAGES_CMDS
	$(INSTALL) -D -m 0755 $(@D)/rescue/init $(BINARIES_DIR)/rescue/init
	$(INSTALL) -D -m 0755 $(@D)/rescue/udhcpc.script $(BINARIES_DIR)/rescue/udhcpc.script
endef

# Runs after every package is installed: replace the SysV S* scripts the
# packages install with the OpenRC services above, set the runlevels, and
# apply the lab-specific values of the local configuration file.
define GT_BE98_OS_FINALIZE
	# our /etc files win over the package defaults (sshd_config, dhcpcd.conf,
	# chrony.conf, syslog.conf, dnsmasq.conf, fstab, ...)
	cd $(GT_BE98_OS_DIR)/etc && find . -type f | while read f; do \
		$(INSTALL) -D -m 0644 $$f $(TARGET_DIR)/etc/$$f || exit 1; \
	done
	# pppd (the WAN's PPPoE): only the pppoe plugin is used
	if [ -d $(TARGET_DIR)/usr/lib/pppd ]; then \
		find $(TARGET_DIR)/usr/lib/pppd -name '*.so' ! -name pppoe.so -delete; fi
	# the bench-only Wi-Fi RE module is never shipped
	find $(TARGET_DIR)/lib/modules -name bca_barpeek.ko -delete
	# no NAND writing tools in the image, whatever pulled them in
	rm -f $(addprefix $(TARGET_DIR)/usr/sbin/,flash_erase flash_eraseall nandwrite \
		nandtest ubiformat ubimkvol ubirmvol ubirsvol ubiupdatevol ubirename \
		flashcp flash_lock flash_unlock mtd_debug ubiblock)
	# no RTC on the board: hwclock would only fail at every boot
	rm -f $(TARGET_DIR)/etc/runlevels/boot/hwclock
	# no block filesystems to check (the root is squashfs + overlay): fsck
	# -A would fail on the overlay entry and abort the boot runlevel
	rm -f $(TARGET_DIR)/etc/runlevels/boot/fsck
	# no console getty (no UART, no root password)
	rm -f $(TARGET_DIR)/etc/runlevels/default/agetty.*
	rm -f $(TARGET_DIR)/etc/init.d/S[0-9][0-9]* $(TARGET_DIR)/etc/init.d/rcS \
		$(TARGET_DIR)/etc/init.d/rcK
	rm -f $(TARGET_DIR)/etc/runlevels/*/sysv-rcs
	# /var/log: a real directory (the skeleton links it to /tmp)
	if [ -L $(TARGET_DIR)/var/log ]; then rm -f $(TARGET_DIR)/var/log; fi
	mkdir -p $(TARGET_DIR)/var/log
	mkdir -p $(TARGET_DIR)/etc/runlevels/boot $(TARGET_DIR)/etc/runlevels/default
	for s in gt-be98-watchdog gt-be98-netguard gt-be98-persist gt-be98-jffs gt-be98-hostkeys syslogd; do \
		ln -sfn /etc/init.d/$$s $(TARGET_DIR)/etc/runlevels/boot/$$s; done
	# gt-be98-netconsole does nothing until /etc/conf.d/gt-be98-netconsole
	# names a target
	# gt-be98-leds changes nothing until a LED exists (none yet)
	# gt-be98-wan does nothing without /etc/gt-be98-wan/wan.conf (DHCP on rnr0)
	# gt-be98-lan (D41) does nothing until /etc/conf.d/gt-be98-lan names a
	# VLAN jack (LAN_PORT_<port>) or LAN_PORTS: the switch stays in reset
	# gt-be98-gw does nothing until /etc/gt-be98-networks.conf has a
	# mode=gateway line
	# gt-be98-net does nothing until /etc/gt-be98-networks.conf lists a
	# network (VLAN 2..4094): then each one's bridge exists (owner 11-23)
	# gt-be98-addr does nothing until /etc/gt-be98-addresses.conf lists an
	# address: the image's management (DHCP on rnr0, no filter) stays
	# gt-be98-coredump writes nothing until a device crashed (devcoredump)
	# gt-be98-buttons only runs gt-be98-wps pbc on a press of the WPS
	# button, which the helper refuses unless a network sets wps=1
	for s in dhcpcd sshd chronyd gt-be98-drivers gt-be98-netconsole gt-be98-autosave gt-be98-coredump \
		gt-be98-buttons gt-be98-boot-done gt-be98-leds gt-be98-wan \
		gt-be98-lan gt-be98-gw gt-be98-net gt-be98-addr; do \
		ln -sfn /etc/init.d/$$s $(TARGET_DIR)/etc/runlevels/default/$$s; done
	$(GT_BE98_OS_BOARD_FINALIZE)
	GT_BE98_LOCAL_CONF="$(GT_BE98_OS_LOCAL_CONF)" TARGET_DIR="$(TARGET_DIR)" \
		GT_BE98_RELEASE="$(BR2_PACKAGE_GT_BE98_OS_RELEASE)" \
		GT_BE98_BOARD="$(if $(BR2_PACKAGE_GT_BE98_OS_BOARD_RT_BE86U),$(GT_BE98_OS_BOARD))" \
		HOST_DIR="$(HOST_DIR)" \
		$(BR2_EXTERNAL_GT_BE98_PATH)/package/gt-be98-os/apply-local-conf.sh
	{ echo "GT-BE98 mainline OS $(GT_BE98_OS_VERSION) (Buildroot $(BR2_VERSION_FULL), Linux $(LINUX_VERSION))"; \
	  echo "open-ethernet $(GT_BE98_OPEN_ETHERNET_VERSION)"; \
	  echo "open-wifi $(GT_BE98_OPEN_WIFI_VERSION)"; \
	  echo "built $$(date -u +%Y-%m-%dT%H:%MZ)"; \
	  echo "release-mode $(if $(BR2_PACKAGE_GT_BE98_OS_RELEASE),yes,no)"; \
	  $(if $(BR2_PACKAGE_GT_BE98_OS_BOARD_RT_BE86U),echo "board $(GT_BE98_OS_BOARD)";) \
	} > $(TARGET_DIR)/etc/gt-be98-release
	# last: an owner's own files (none without PRIVATE_OVERLAY; refused in a release)
	GT_BE98_LOCAL_CONF="$(GT_BE98_OS_LOCAL_CONF)" TARGET_DIR="$(TARGET_DIR)" BUILD_DIR="$(BUILD_DIR)" \
		GT_BE98_RELEASE="$(BR2_PACKAGE_GT_BE98_OS_RELEASE)" \
		$(BR2_EXTERNAL_GT_BE98_PATH)/package/gt-be98-os/apply-private-overlay.sh
endef
GT_BE98_OS_TARGET_FINALIZE_HOOKS += GT_BE98_OS_FINALIZE

# RT-BE86U (docs/RT-BE86U-DAY1.md): the board's own defaults, applied before
# the local configuration (which may still override a conf.d value). Nothing
# here runs for the GT-BE98 (board-only line, br-rtbe86u-board-a: the GT-BE98
# image is byte-for-byte the same).
#  - its LEDs (the board device tree's, GPIOs of ASUS rc/init.c) with their
#    own map (board/rt-be86u/gt-be98-leds); the GT-BE98's map must never
#    reach this board (its GPIO 43 = the GT-BE98's red WAN LED is the
#    RT-BE86U's 2.4 GHz radio supply). Its buttons (WPS, LED, reset held
#    5 s = reboot): board/rt-be86u/gt-be98-buttons replaces the GT-BE98's
#    WPS-only helper (src/buttons.c) on this board;
#  - one radio: the 5 GHz BCM6726 on PCI domain 1, bcawl1 (the Wi-Fi
#    driver's board table: wl1), the OS's "5gl" radio;
#  - the first-boot network list board/rt-be86u/networks.conf and its
#    network objects, all four jacks (labelled 4..1 = rnr3..rnr6) in
#    network 1 (VLAN 10).
ifeq ($(BR2_PACKAGE_GT_BE98_OS_BOARD_RT_BE86U),y)
define GT_BE98_OS_BOARD_FINALIZE
	$(INSTALL) -D -m 0644 $(GT_BE98_OS_DIR)/board/rt-be86u/gt-be98-leds $(TARGET_DIR)/etc/conf.d/gt-be98-leds
	$(INSTALL) -D -m 0755 $(GT_BE98_OS_DIR)/board/rt-be86u/gt-be98-buttons $(TARGET_DIR)/usr/sbin/gt-be98-buttons
	$(INSTALL) -D -m 0755 $(GT_BE98_OS_DIR)/board/rt-be86u/gt-be98-buttons.initd $(TARGET_DIR)/etc/init.d/gt-be98-buttons
	sed -i 's/^WIFI_RADIO_DEVS=$$/WIFI_RADIO_DEVS="5gl=bcawl1"/' $(TARGET_DIR)/etc/conf.d/gt-be98-wifi
	grep -qx 'WIFI_RADIO_DEVS="5gl=bcawl1"' $(TARGET_DIR)/etc/conf.d/gt-be98-wifi
	$(INSTALL) -D -m 0600 $(GT_BE98_OS_DIR)/board/rt-be86u/networks.conf $(TARGET_DIR)/etc/hostapd/networks.conf
	$(INSTALL) -D -m 0644 $(GT_BE98_OS_DIR)/board/rt-be86u/gt-be98-networks.conf $(TARGET_DIR)/etc/gt-be98-networks.conf
	sed -i 's#^WIFI_NETWORKS=$$#WIFI_NETWORKS=/etc/hostapd/networks.conf#' $(TARGET_DIR)/etc/conf.d/gt-be98-wifi
	grep -qx 'WIFI_NETWORKS=/etc/hostapd/networks.conf' $(TARGET_DIR)/etc/conf.d/gt-be98-wifi
	sed -i 's/^LAN_PORT_rnr3=""$$/LAN_PORT_rnr3="native=10 tagged=none enabled=1"/' $(TARGET_DIR)/etc/conf.d/gt-be98-lan
	# idempotent (target-finalize runs again on an incremental build)
	sed -i -e '/^# RT-BE86U: its jacks labelled 3, 2, 1/d' -e '/^# jack 4 (rnr3); first boot: all four/d' \
		-e '/^LAN_PORT_rnr[456]=/d' $(TARGET_DIR)/etc/conf.d/gt-be98-lan
	printf '%s\n' '# RT-BE86U: its jacks labelled 3, 2, 1 (rnr4, rnr5, rnr6), bare ports as' \
		'# jack 4 (rnr3); first boot: all four on the client bridge (network 1)' \
		'LAN_PORT_rnr4="native=10 tagged=none enabled=1"' \
		'LAN_PORT_rnr5="native=10 tagged=none enabled=1"' \
		'LAN_PORT_rnr6="native=10 tagged=none enabled=1"' >> $(TARGET_DIR)/etc/conf.d/gt-be98-lan
	for p in rnr3 rnr4 rnr5 rnr6; do \
		test "$$(grep -c "^LAN_PORT_$$p=\"native=10 tagged=none enabled=1\"$$" $(TARGET_DIR)/etc/conf.d/gt-be98-lan)" = 1 || exit 1; done
	for s in gt-be98-wifi gt-be98-buttons; do \
		ln -sfn /etc/init.d/$$s $(TARGET_DIR)/etc/runlevels/default/$$s; done
endef
endif

$(eval $(generic-package))

# The kernel's CONFIG_INITRAMFS_SOURCE is ${BR_BINARIES_DIR}/gt-be98-initramfs.list
# (board/gt-be98-mainline/linux/linux.config). The first kernel build gets a
# placeholder; post-image.sh writes the real list (rescue BusyBox, /init,
# rootfs.squashfs) and relinks with the exact command saved here.
ifeq ($(BR2_PACKAGE_GT_BE98_OS),y)
define GT_BE98_OS_LINUX_PREPARE_INITRAMFS
	mkdir -p $(BINARIES_DIR)
	test -f $(BINARIES_DIR)/gt-be98-initramfs.list || \
		printf 'dir /dev 0755 0 0\nnod /dev/console 0600 0 0 c 5 1\n' \
			> $(BINARIES_DIR)/gt-be98-initramfs.list
	$(file >$(BUILD_DIR)/gt-be98-linux-relink.sh,$(LINUX_MAKE_ENV) $(BR2_MAKE) -j$(PARALLEL_JOBS) $(LINUX_MAKE_FLAGS) -C $(LINUX_DIR) $(LINUX_TARGET_NAME))
	printf 'LINUX_DIR=%s\nLINUX_VERSION=%s\n' $(LINUX_DIR) $(LINUX_VERSION) \
		> $(BUILD_DIR)/gt-be98-linux.env
endef
LINUX_PRE_BUILD_HOOKS += GT_BE98_OS_LINUX_PREPARE_INITRAMFS
endif

# Release image (BR2_PACKAGE_GT_BE98_OS_RELEASE): the build host's identity
# stays out of the binaries. Measured on a lab image (release-check.sh): the
# kernel banner carries user@host of the builder (scripts/mkcompile_h), and
# lsof's version.h the host name, login name, user and `uname -a` (lsof
# Makefile: an empty LSOF_HOST/LSOF_LOGNAME/LSOF_SYSINFO/LSOF_USER means
# "ask the build host", "none" means empty; the variables come from the
# environment of lsof's make). The other leaks of that image are absolute
# paths under the builder's home (compiler paths in lsof/procan/perf/gawkbug,
# libstdc++'s gdb.py, __FILE__ of kernel headers in the external modules):
# build.sh refuses a release OUT under /home or named after the user.
ifeq ($(BR2_PACKAGE_GT_BE98_OS_RELEASE),y)
LINUX_MAKE_ENV += KBUILD_BUILD_USER=gt-be98 KBUILD_BUILD_HOST=release
TARGET_MAKE_ENV += LSOF_HOST=none LSOF_LOGNAME=none LSOF_SYSINFO=none LSOF_USER=none
endif

# perf: the build host has a host rustc, so perf's feature check enables the
# Rust test workload and tries to cross-build it without a target std.
ifeq ($(BR2_PACKAGE_GT_BE98_OS)$(BR2_PACKAGE_LINUX_TOOLS_PERF),yy)
PERF_MAKE_FLAGS += NO_RUST=1
endif

# hostapd: CONFIG_MBO, which Buildroot's hostapd package has no switch for.
# HOSTAPD_CONFIG_ENABLE is expanded only when hostapd's configure step runs,
# so appending here (external.mk is read after package/*/*.mk) uncomments
# #CONFIG_MBO=y in hostapd/defconfig like the package's own options.
ifeq ($(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_MBO),y)
HOSTAPD_CONFIG_ENABLE += CONFIG_MBO
endif

# hostapd: CONFIG_SUITEB192 (WPA-EAP-SUITE-B-192, gt-be98-wifi-gen security
# wpa3-eap-192), same mechanism as MBO. hostapd/defconfig has no such line, so
# the configure step appends CONFIG_SUITEB192=y (it pulls in CONFIG_SHA384).
ifeq ($(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_SUITEB192),y)
HOSTAPD_CONFIG_ENABLE += CONFIG_SUITEB192
endif

# hostapd: CONFIG_FILS (6 GHz FILS discovery frames), same mechanism as MBO.
# The prefix-matching enable also uncomments #CONFIG_FILS_SK_PFS=y: comment it
# back out (FILS authentication is not wanted, only the discovery frame).
ifeq ($(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_FILS),y)
HOSTAPD_CONFIG_ENABLE += CONFIG_FILS
HOSTAPD_CONFIG_DISABLE += CONFIG_FILS_SK_PFS
endif

# hostapd: CONFIG_WNM (-> CONFIG_WNM_AP: bss_transition=, for the
# generator's 802.11k/v kv=1), same mechanism as MBO; off by default. No
# other #CONFIG_WNM* line in hostapd/defconfig shares the prefix.
ifeq ($(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_WNM),y)
HOSTAPD_CONFIG_ENABLE += CONFIG_WNM
endif

# hostapd: CONFIG_AIRTIME_POLICY (airtime_mode and the per-station airtime
# weights), same mechanism as MBO. No other option shares the prefix.
ifeq ($(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_AIRTIME_POLICY),y)
HOSTAPD_CONFIG_ENABLE += CONFIG_AIRTIME_POLICY
endif

# hostapd: CONFIG_OCV (ocv=, the generator's network key ocv=1), same
# mechanism as MBO. No other #CONFIG_OCV* line in hostapd/defconfig.
ifeq ($(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_OCV),y)
HOSTAPD_CONFIG_ENABLE += CONFIG_OCV
endif

# hostapd: CONFIG_AFC (the AFC client of 6 GHz standard power; pulls in
# hostapd's JSON code, needs CONFIG_IEEE80211AX which the package enables),
# same mechanism as MBO. #CONFIG_AFC=y is the only line with the prefix.
ifeq ($(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_AFC),y)
HOSTAPD_CONFIG_ENABLE += CONFIG_AFC
endif

# hostapd WPS: Buildroot enables CONFIG_WPS with a prefix-matching sed, which
# also uncomments #CONFIG_WPS_UPNP=y and #CONFIG_WPS_NFC=y. Only the WPS
# element / push-button is wanted: comment those two back out (the DISABLE
# expressions run after the ENABLE ones on each line).
ifeq ($(BR2_PACKAGE_GT_BE98_OS)$(BR2_PACKAGE_HOSTAPD_WPS),yy)
HOSTAPD_CONFIG_DISABLE += CONFIG_WPS_UPNP CONFIG_WPS_NFC
endif
