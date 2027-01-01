################################################################################
#
# gt-be98-open-ethernet
#
################################################################################

# branch oe-eth-lan-2026-11-02 = console-stall-2026-10-26 (95657d5: netconsole
# be98pc bootcon handover 0510, panic nbcon flush 0511, Runner netpoll-safe TX
# lock; PCIe 0906) + the RTL8372 read-only monitor (driver/rtl8372, off by
# default), DT patch 0309 (the switch's SMI node at MDIO 29, no reset) and
# 0602-0604 (BCM6813 pinctrl: MDC/MDIO on pins 54/55, so the BCM84891L at 21
# and the switch's SMI answer; rnr3's PHY attach -19 root cause), 0605 (the
# RTL8372 RESET#, GPIO 14 active low, on the switch node: held in reset until
# rtl8372 binds) and 0703 (a flashless BCM8489x no longer has autoneg off);
# rtl8372.ko owns the switch's RESET# (the MDIO core resets PHY devices only)
# console-stall-2026-10-26 2026-11-03 b3ca337 (box-verified: W2 leak watch - per-radio injected-but-unaccounted counter + notice log; on top of 3ce4816)
# console-stall-2026-10-26 2026-11-04 816dc90 (RUNNER-G2: secondary BSS netdevs join the Runner WLAN radio,
#  provider ABI 4 attach_bss/detach_bss - pairs with open-wifi e0f00e1a; flowcache: an IPv4/IPv6 L2 entry always
#  gets the tcp_pure_ack key variant; on top of b3ca337)
# oe-mlo-0907-2026-11-09 2026-11-09 a9960de (= console-stall 1968937 + PCIe 0907: BCM6813 run-time
#  peer-to-peer inbound windows, brcm_pcie_p2p_window_open/_close exported for the open-wifi MLO BRIDGE
#  step; inert unless a driver calls them - no register write at probe or resume; no Kconfig change).
#  The kernel series changed: an existing output tree needs linux-dirclean.
# oe-rc7-2026-11-14 2026-11-14 6d922a8 (img47: flow table 16384 offloaded directions / NAT-C 65536 buckets as
#  stock; ip -s link counts Runner-forwarded frames from the MAC MIB; a shaped egress is no longer bypassed by
#  the offload (a WiFi-egress flow under a shaper stays offloaded through its netdev's qdisc); a routed flow
#  through a VLAN WAN is offloaded by default (q216); driver/runner only, no kernel series change; on top of
#  a9960de)
# oe-rtl8372-landing-2026-11-14 2026-11-14 9e797fd (9b2903b merge + the landing-result docs; = origin/main + oe-rc7 6d922a8 + the RTL8372 configurator:
#  driver/rtl8372 replays the stock bring-up and starts the PHY poller again once the LAN PHYs are up, so the four
#  2.5G LAN jacks link and forward (q245 LANDING PASS: port 6 at 1G, 20/20 pings, 2 cold loads). Only driver/rtl8372,
#  tools/rtl8372 and docs differ from 6d922a8: the kernel series is unchanged, no linux-dirclean needed.)
# oe-rtl8372-vlan-2026-11-16 2026-11-16 6b8ec0b (on 9e797fd: driver/rtl8372 per-jack native VLANs - sysfs
#  jack_profiles / jack_block / l2_lookup / jack_status, debugfs vlan + vlan_all, docs/rtl8372-vlan.md, a host test
#  under tests/; no module parameter; only driver/rtl8372, tests and docs differ: no linux-dirclean needed)
# oe-runner-e2e-vlan-2026-11-16 2026-11-16 6e0222d (on 6b8ec0b: driver/runner only - the bridge
#  learner offloads a jack <-> trunk flow, rnr1.V <-> rnr0.V with one VID over two Runner ports, as the tagged frame it
#  arrived as (tagged L2 key + empty command list); every other Ethernet <-> Ethernet 802.1Q case is counted in
#  `flows`; no module parameter; the kernel series is unchanged, no linux-dirclean needed)
# oe-runner-rx8023-2026-11-16 2026-11-16 645237a (on 6e0222d: driver/runner only - RUNNER-RX-TAG-8023: the
#  XLMAC RXERR mask no longer carries the tag-unaware 802.3 frame-length check, so VLAN-tagged LLC frames (real
#  BPDUs among them) reach the stack; dropstat rx_flr; no module parameter; kernel series unchanged)
# oe-rtl8372-vlan-tagged-2026-11-16 2026-11-16 befea83 (on main 17e5dfc = 645237a + the RUNNER-RX-TAG-8023 bench
#  writer: driver/rtl8372 per-jack TAGGED VIDs - jack_profiles "<n>=<native>+<t>,..", a jack with tagged VIDs a
#  tagged member of each and accept-all with the ingress filter on, jack_status tagged=; host test and docs; no
#  module parameter; only driver/rtl8372, tests and docs differ from 17e5dfc: no linux-dirclean needed)
# oe rtl8372-rldp-portoff 2026-11-17 8bc950f (on befea83: driver/rtl8372 only - the switch's RLDP loop
#  detection on the jacks (jack_status loop= loop_pair=, re-armed when jack_block frees a jack), sysfs
#  jack_disabled (a jack's PHY powered down), debugfs rtl8372/loop; host test tests/rtl8372-jack; no module
#  parameter; only driver/rtl8372, tests and docs differ from befea83: no linux-dirclean needed)
# oe-int-2026-11-17 2026-11-17 9880e99 (integration: = 8bc950f + merges of oe-gw-offload-g6b-2026-11-17
#  80b3b9f (Runner G6b: a routed flow through an 802.1Q device of a Runner port under a gateway bridge is
#  offloaded, tag popped / pushed) and oe-eth-ports-2026-11-17-r c851e63 (E3: core-7 TX_TASK_DS_0/1 r9 as
#  stock on every load; G3: rnr2 reports its UNIMAC MIB in ip -s link / ethtool -S); no conflicts; only
#  driver/runner, driver/rtl8372, tests, tools and docs differ from befea83: no linux-dirclean needed)
# oe-int-2026-11-17 2026-11-17 bc4801d (imgint2: 9880e99 + merges of oe-eth-ports-g2-2026-11-17 afb30c3 (G2:
#  EXT_CFG1 MAX_PKT_SIZE 10272 as stock, W0 q286 read 1536), oe-pppoe-offload-2026-11-17 4f1feca (RUNNER-PPPOE:
#  routed IPv4 over the PPPoE WAN offloaded, stock length op) and oe-b2-pop-2026-11-17 2af4780 (RUNNER-E2E-ONETAG:
#  bare port <-> trunk VLAN pop/push; 6 additive conflict hunks, both behaviours kept, 87b53b9) + the flow
#  check's PPPoE cut (bc4801d); only driver/runner, tests, tools and docs differ from 9880e99: no linux-dirclean)
# oe-int-2026-11-17 2026-11-17 ea41e01 (imgint3: bc4801d + rtl8372-rldp-portoff 6681199: RLDP's live state from
#  LOOPED_STATE 0x1090 (LOOP_STATE 0x108c is a latch, q290 B/U STICKY), LOOPPAIR's nibble = the port, the re-arm
#  removed; driver/rtl8372 only, no conflict; no linux-dirclean)
# oe-int-2026-11-17 2026-11-17 199918f (imgint4: ea41e01 + oe-l3-fdb-2026-11-17 3e2c4da (RUNNER-L3-FDB: a routed entry
#  behind a bridge is re-checked against the FDB and the neighbour table; driver/runner + tools; no conflict; no
#  linux-dirclean). The rldp branch's own pin (6681199) is already inside oe-int (ea41e01).
# oe-int2-2026-11-17 2026-11-17 8a18fa5 (imgint8 / RC11: oe-int 199918f + oe-pppoe-push-bound 12183e8: the PPPoE push
#  max_pkt_len bound is MTU+L2+1+4 (stock's formula), so the uplink is offloaded; q303: LON 0.09 cores/Gbit vs LOFF 1.13,
#  bd_hw_max_ip 1492; driver/runner + tools only; no linux-dirclean)
# oe-tagrw-2026-11-18 2026-11-19 b367e51 (imgint10: main a9c80d1 + TAGRW 72c62cf/b367e51: D42 two-tag VLAN rewrite
#  + routed IPv6 offload (RT-IPV6 rebased), box-proven q322/q324; driver/runner + tools only; no linux-dirclean)
# oe-tagrw-clean-2026-11-19 2026-11-19 effa5fa (RC12: b367e51, box-tested on imgint10, + one tools-only cleanup (a test
#  fixture address to the documentation range); driver/ identical, the Runner ko byte-identical 7305bbc3)
# oe-pppoe-v6-2026-11-19 2026-11-19 c56b79b (imgint12 / RC13 candidate: effa5fa + RUNNER-PPPOE-V6 afe01f7..c56b79b: routed IPv6 over
#  the PPPoE WAN built (push + pull) instead of refused; box-proven with its bench ko q329/q330; driver/runner + tools only; no linux-dirclean)
# oe-detect-2026-11-23 2026-11-24 ba2aae8 (imgint14d: c56b79b = RC13 + RTL8372 jack_detect, a time-boxed Detect VLANs window per jack,
#  restored and read back; the LAB poke stays behind -DRTL8372_LAB; shipped rtl8372.ko 7010af97, 0 params; driver/rtl8372 + tests + docs)
# oe-cfg80211-monitor-radio-2026-11-25 65712bd (imgint17a, MLO: RC15 ba2aae8 + kernel patch 1200 in series.wifi: on a
#  multi-radio wiphy a monitor tunes its own radio; single-radio wiphys unchanged; KUnit 64/64 under UML on v7.2.9)
# oe-leds-2026-12-08 f3418a8 (65712bd + kernel series.leds 1300-1302: the front-panel LEDs as gpio-leds on their
#  active-low SoC GPIOs + pinctrl GPIO groups; rtl8372.ko LED trigger "rtl8372-jacks" = stock LAN LED (link incl. led_link_netdevs, activity blink); docs/front-panel-leds.md.
#  The kernel series changed: an existing output tree needs linux-dirclean. Not yet on silicon.)
# dev-int 2026-12-08 (imgdev1): oe-dev-int-2026-12-08 ba114cf = 65712bd + oe-g1-gphycal, oe-leds (f3418a8 above),
#  oe-ethtool-qos, oe-igmp, oe-rl-fill, oe-fc-rnr3 (fc_ports 0xe2), oe-fc-hairpin, oe-isa-audit (eth lane,
#  ~/be98/lab-tools/orch/coord/oe-dev-int-2026-12-08.md). Test image; not oe-rnr-txq / oe-rnr-rl.
# dev-int 2026-12-08 (imgdev3): oe-dev-int-2026-12-08 7337cde = ba114cf + oe-wan10g-link 1616174 (XPHY EEE/downshift
#  kernel patch), oe-fc-greesp 6008346, oe-mcast-os a31a238, oe-wfd e5adfae.
# oe-unified-2026-12-16 89cf9729 (be86u-bridge): oe-dev-int 7337cdef (above) + open-ethernet main 10c3d04
#  (the RT-BE86U line: Kauai quad PHY, 10G-QXGMII, RT-BE86U egress, D1/D2 load) merged; patch 1400
#  rebased over 0704. GT-BE98 egress rows identical to 7337cdef (tools/egress-board-check).
# oe-unified 9cfc14a0 (12-16): 89cf9729 + patch 1400 hunk 3 back to symmetric context (the
#  RT-BE86U build failed it at fuzz 0); GT-BE98 does not carry 1400.
# oe-unified-1400fix bafbcc36 (12-17, RT-BE86U product line): 9cfc14a0 + patch 1400's bcm54904_probe gives the
#  PHY a zeroed XPHY priv: 0704's read_status EEE hook dereferenced a NULL priv (kernel panic 177 s into every
#  RT-BE86U boot, lab twin qbrtwin2). series.rtbe86u only: a GT-BE98 kernel is unchanged. linux-dirclean needed.
# oe-rc17.4-int-2026-12-17 510ea8c2 (int lane, RC17.4): RC17.3 7337cdef + patch-header scrub (neutral author; image unchanged)
# oe-be86u-int-2026-12-22: RC17.4's 510ea8c2 (header scrub) + the RT-BE86U line bafbcc36 merged, no conflict
# D-LEAF-1 fix: oe-be86u-int-dleaf1fix-2026-12-23 ffb85795 = oe-be86u-int-2026-12-22 83f88fed + ONE commit (a8b1c23f picked):
#  the queue manager's token-fetch address and buffer base are written before the first queue enable, as the vendor does.
# oe-dleaf1-gt-2026-12-23 20ab7027 (LAB image imgint22e only, not for a release): 510ea8c2 + the D-LEAF-1 diagnosis print and
#  three lab-only load-time switches, all off by default
# D-LEAF-1 fix: oe-dleaf1-fix-gt-2026-12-23 1c546138 = 510ea8c2 + ONE commit: the queue manager's token-fetch address and
#  buffer base are written before the first queue enable, as the vendor does. It replaces the diagnosis pin 20ab7027 (print
#  and lab switches), which this commit does not contain. Tested on the RT-BE86U only; the pick applied here unchanged.
# imgint22f: oe-rc175-fixes-2026-12-23 847bc041 = 1c546138 + ONE commit: the flow cache's worker stays out while a station
#  flush frees entries (it holds the station-flush mutex around its passes). It closes a possible use-after-free when a
#  station leaves while its flows are being programmed or aged. Found by reading, never reproduced, not run on a router.
#  No new parameter. So this pin is the release pin 510ea8c2 plus two commits: the D-LEAF-1 fix and this one.
# oe-phyfix-2026-12-23 4c83a08f (imgint22h) = 847bc041 + two commits: a station flush finds routed download flows too
#  (0701e555, flow cache), and kernel patch 0705: an optional EEE query must not fail the open of the 10G port (hardening;
#  the suspected loss of that port was not reproduced on a router). Compiled by their author; not run on a router.
# 2026-12-29 b2254d5 (imgint22n) = 4c83a08f + a bound on the segments of a TSO frame, one skb could stop every port for good
#  (56ba0ad); a dropped frame's buffer could be posted twice (cad8fe9); a flow with the hardware key of another took it over
#  (8a1bbc8); of several networks on one radio only the first one's uploads use the chip (774073a); no routed flow from a port
#  with several tagged networks (5f53469); their tests. The kernel patches are the same. Not run on a router.
# 2026-12-30 ae89e21 (oe-img22o-2026-12-30, imgint22o) = b2254d5 + "full" (fc_wlan=2, built in by RUNNER_DOR=y, see below), the
#  split of the buffer pool, the queue limit per ring; interface number 9 (b2254d5: 5): only together with open-wifi c27e5885.
#  The kernel is the one of b2254d5: the patches 0908 and 0909 lie in the repository, for the bench series only.
# 2026-12-30 de75067 (oe-ringturn-2026-12-30, imgint22p) = ae89e21 + with "full" a ring beside a slow station keeps its rate
#  (24 ms of its own completions may be out, 12 before). Interface number 9 and the kernel as before.
# 2026-12-31 713abe4 (oe-wdsfull-2026-12-31, imgint22q) = de75067 + with "full" a client that is often away (de171eb), the link
#  to a mesh leaf, tagged networks too (6a69866, 30df4cf, 684a480), the backlog of a full ring follows its rate (ed21b2b, 713abe4)
#  + g2-static-oe 16f814a: a port whose frames do not leave stops no other (fdb2033), length of TCP/IPv6 with an extension
#  header (5618643), port counters of eth0 (7985a67), a buffer posted twice (d1eb5a1). The kernel patches are the same.
#  Interface number 10: only together with open-wifi 461ce2e3 or a child of it.
# 2026-12-31 28a4744 (oe-feat-2026-12-31, imgint24f) = 713abe4 + with "full" also PPPoE to and from stations, a tagged port to a
#  plain station, and marked flows. The kernel patches are the same. Interface number 10, as before.
# 2027-01-01 3e179a9 (oe-feat-2026-12-31, imgint24g) = 28a4744 + a frame that the chip does not forward goes back to the network it
#  came from (before, the sender's address decided). The kernel patches are the same. Number 10.
# 2027-01-01 a9c80b2 (oe-be86u-int8-2027-01-01, 86int8): 3e179a9 (the GT-BE98's imgint24g) + the RT-BE86U line ad72a49b merged: one
#  Runner driver for both boards. Interface number 10. The GT-BE98's kernel gets 0512 (post-codes) with it as well.
GT_BE98_OPEN_ETHERNET_VERSION = a9c80b2a59d9fe490312ed52a439db4bd3f90798
GT_BE98_OPEN_ETHERNET_SITE = git@github.com:nebuloss/gt-be98-open-ethernet.git
GT_BE98_OPEN_ETHERNET_SITE_METHOD = git
GT_BE98_OPEN_ETHERNET_LICENSE = GPL-2.0
GT_BE98_OPEN_ETHERNET_INSTALL_IMAGES = YES
GT_BE98_OPEN_ETHERNET_INSTALL_TARGET = YES

GT_BE98_OPEN_ETHERNET_PATCH_DIR = $(GT_BE98_OPEN_ETHERNET_DIR)/kernel-patches/mainline
# kernel-patches/mainline/README, "Apply order"
GT_BE98_OPEN_ETHERNET_SERIES = series.pmb series series.phy series.phylink \
	series.postcode series.usb series.mdio series.mdio-debug series.rxfcs \
	series.mpm series.pcie series.wifi series.leds
# the RT-BE86U board's own patches (the Kauai PHY in bcm84881, its device tree), last
ifeq ($(BR2_PACKAGE_GT_BE98_OS_BOARD_RT_BE86U),y)
GT_BE98_OPEN_ETHERNET_SERIES += series.rtbe86u
endif

GT_BE98_OPEN_ETHERNET_MODULE_SUBDIRS =
ifeq ($(BR2_PACKAGE_GT_BE98_OPEN_ETHERNET_RUNNER),y)
GT_BE98_OPEN_ETHERNET_MODULE_SUBDIRS += driver/runner
endif
# "full" (fc_wlan=2); package/gt-be98-open-wifi reads the same option
ifeq ($(BR2_PACKAGE_GT_BE98_OPEN_ETHERNET_WLAN_FULL),y)
GT_BE98_OPEN_ETHERNET_MODULE_MAKE_OPTS += RUNNER_DOR=y
endif
# the RTL8372 LAN switch read-only monitor (off by default)
ifeq ($(BR2_PACKAGE_GT_BE98_OPEN_ETHERNET_RTL8372),y)
GT_BE98_OPEN_ETHERNET_MODULE_SUBDIRS += driver/rtl8372
endif
ifneq ($(strip $(GT_BE98_OPEN_ETHERNET_MODULE_SUBDIRS)),)
$(eval $(kernel-module))
endif

# tools/mainline-boot for post-image.sh: mkbootfs.py (FIT), the board dts
# wrapper and the config fragments / command line gen-linux-config.sh uses.
define GT_BE98_OPEN_ETHERNET_INSTALL_IMAGES_CMDS
	mkdir -p $(HOST_DIR)/share/gt-be98-mainline
	rm -rf $(HOST_DIR)/share/gt-be98-mainline/mainline-boot
	cp -a $(@D)/tools/mainline-boot $(HOST_DIR)/share/gt-be98-mainline/mainline-boot
	echo $(GT_BE98_OPEN_ETHERNET_VERSION) > \
		$(HOST_DIR)/share/gt-be98-mainline/open-ethernet.version
endef

$(eval $(generic-package))

# The kernel patch series. The kernel is patched after this package is
# extracted (an order-only prerequisite: Buildroot's PATCH_DEPENDENCIES cannot
# be set from an external tree, linux.mk is parsed first), then every series
# file is applied in README order with Buildroot's apply-patches.sh.
ifeq ($(BR2_PACKAGE_GT_BE98_OPEN_ETHERNET_KERNEL_PATCHES),y)
$(LINUX_TARGET_PATCH): | gt-be98-open-ethernet-extract

# apply-patches.sh applies a directory's own "series" file and ignores any
# file pattern, and kernel-patches/mainline/series is only one of the
# lists: so build a directory with one combined series (README order) and
# links to the patches, and let apply-patches.sh apply that (patch -F0).
GT_BE98_KSERIES_DIR = $(BUILD_DIR)/gt-be98-kernel-series
define GT_BE98_LINUX_APPLY_SERIES
	@$(call MESSAGE,"Applying the GT-BE98 kernel series ($(GT_BE98_OPEN_ETHERNET_VERSION))")
	$(Q)rm -rf $(GT_BE98_KSERIES_DIR) && mkdir -p $(GT_BE98_KSERIES_DIR)
	$(Q)set -e; for s in $(GT_BE98_OPEN_ETHERNET_SERIES); do \
		f=$(GT_BE98_OPEN_ETHERNET_PATCH_DIR)/$$s; \
		test -f $$f || { echo "missing $$f"; exit 1; }; \
		for p in `grep -Ev '^(#|$$)' $$f | cut -d' ' -f1`; do \
			ln -s $(GT_BE98_OPEN_ETHERNET_PATCH_DIR)/$$p $(GT_BE98_KSERIES_DIR)/$$p; \
			echo $$p >> $(GT_BE98_KSERIES_DIR)/series; \
		done; \
	done
	$(Q)echo "GT-BE98 kernel series: `wc -l < $(GT_BE98_KSERIES_DIR)/series` patches"
	$(APPLY_PATCHES) $(@D) $(GT_BE98_KSERIES_DIR)
endef
LINUX_POST_PATCH_HOOKS += GT_BE98_LINUX_APPLY_SERIES
endif
