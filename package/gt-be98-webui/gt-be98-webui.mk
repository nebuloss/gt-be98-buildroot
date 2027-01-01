################################################################################
#
# gt-be98-webui
#
################################################################################

# Hook for the webui-go port (separate repository and build): installs a
# prebuilt delivery from a local directory; nothing is downloaded or built.
# scripts/ is never installed. www-portal/ and www-captive/ (the guest
# portals' pages, served on a guest network only: gt-be98-gw portal=) are
# installed to /usr/share/webui when the delivery carries them (a delivery
# older than the guest portal port has none: nothing installed).
#
# platform.conf is installed twice: /etc/webui is kept over a restart and a
# flash, so the image's lines are read from /usr/share/webui/platform.conf; the
# web UI makes the one in /etc/webui from them and the owner's lines
# (/etc/webui/platform.local.conf) at every start. An older web UI reads the
# one in /etc/webui as it always did.
#
# Web UI pin of the build (the delivery is chosen by WEBUI_DIR in the build conf, built on the build host with
# gt-be98-webui-go tools/build-delivery.sh; nothing in this file selects it):
# dev-int 2026-12-08 (imgdev2+): wu-features-2026-12-08 2e8e4e3df83dff8216510c6bfa6774978400fcad,
#  --version gt-be98-rc16-20-g2e8e4e3, delivery webui.dev-int-2e8e4e3,
#  webui sha256 6177d6e296400324b4af5cce901f2c92a3e5b0fcf16060993b5d9a0f2831e244 (RC17: 5c69a41, 5efeaba6...)
# dev-int 2026-12-08 (imgdev3): wu-dev-int-2026-12-08 ebe35cef57985c0b53c9825e58a0ed8709669dc3 = wu-features 2e8e4e3
#  + wu-stastats d999a48 + wu-wifisched 0ef4352 + wu-thermal bd38023, --version gt-be98-rc16-27-gebe35ce,
#  delivery webui.dev-int3-ebe35ce, webui sha256 53fc443e2ea29e4d81698db8d83a8f5c33b2829c05267fc16d6eef7e4b4c4e62
# imgdev9 2026-12-14: webui-acs-auto-2026-12-14 c42db291b6715c4b6c67a2d629671ab10d5dddf4 = dev-int5 444b77a + channel=auto
#  reaches the generator (ACS), --version gt-be98-rc17.1-24-gc42db29, delivery webui.dev-int6-c42db29,
#  webui sha256 9982104ccf074fba74382c70eb4ad9791182d8fca74c3cc8d9bbabfa7b0b0d43
GT_BE98_WEBUI_SOURCE =
GT_BE98_WEBUI_LICENSE = see gt-be98-webui-go
GT_BE98_WEBUI_DIR_SRC = $(call qstrip,$(BR2_PACKAGE_GT_BE98_WEBUI_DIR))

# The version is a digest of the delivery: a new binary, www/ or service
# file gives a new version, so Buildroot reinstalls the package by itself
# (no dirclean needed).
ifneq ($(GT_BE98_WEBUI_DIR_SRC),)
GT_BE98_WEBUI_VERSION = $(shell cd $(GT_BE98_WEBUI_DIR_SRC) 2>/dev/null && \
	find webui www www-portal www-captive openrc platform.conf.example -type f 2>/dev/null | LC_ALL=C sort | \
	xargs -r sha256sum | sha256sum | cut -c1-12)
else
GT_BE98_WEBUI_VERSION = none
endif

ifneq ($(GT_BE98_WEBUI_DIR_SRC),)
define GT_BE98_WEBUI_INSTALL_DELIVERY
	set -e; S=$(GT_BE98_WEBUI_DIR_SRC); \
	for f in webui www/ openrc/webui openrc/webui.confd platform.conf.example; do \
		test -e $$S/$$f || { echo "gt-be98-webui: $$S/$$f missing"; exit 1; }; done; \
	if [ -f $$S/webui.sha256 ]; then \
		(cd $$S && sha256sum -c --quiet webui.sha256) || \
		{ echo "gt-be98-webui: webui sha256 mismatch"; exit 1; }; fi; \
	$(INSTALL) -D -m 0755 $$S/webui $(TARGET_DIR)/usr/sbin/webui; \
	rm -rf $(TARGET_DIR)/usr/share/webui/www; \
	mkdir -p $(TARGET_DIR)/usr/share/webui/www; \
	cp -R $$S/www/. $(TARGET_DIR)/usr/share/webui/www/; \
	find $(TARGET_DIR)/usr/share/webui/www -type d -exec chmod 0755 {} +; \
	find $(TARGET_DIR)/usr/share/webui/www -type f -exec chmod 0644 {} +; \
	for d in www-portal www-captive; do \
		rm -rf $(TARGET_DIR)/usr/share/webui/$$d; \
		if [ -d $$S/$$d ]; then \
			mkdir -p $(TARGET_DIR)/usr/share/webui/$$d; \
			cp -R $$S/$$d/. $(TARGET_DIR)/usr/share/webui/$$d/; \
			find $(TARGET_DIR)/usr/share/webui/$$d -type d -exec chmod 0755 {} +; \
			find $(TARGET_DIR)/usr/share/webui/$$d -type f -exec chmod 0644 {} +; \
		fi; \
	done; \
	$(INSTALL) -D -m 0755 $$S/openrc/webui $(TARGET_DIR)/etc/init.d/webui; \
	$(INSTALL) -D -m 0644 $$S/openrc/webui.confd $(TARGET_DIR)/etc/conf.d/webui; \
	$(INSTALL) -D -m 0600 $$S/platform.conf.example $(TARGET_DIR)/etc/webui/platform.conf; \
	$(GT_BE98_WEBUI_PKGDIR)/platform-defaults.sh $(TARGET_DIR)/etc/webui/platform.conf; \
	$(INSTALL) -D -m 0644 $(TARGET_DIR)/etc/webui/platform.conf $(TARGET_DIR)/usr/share/webui/platform.conf
endef
else
define GT_BE98_WEBUI_INSTALL_DELIVERY
	$(INSTALL) -D -m 0755 $(GT_BE98_WEBUI_PKGDIR)/webui.init $(TARGET_DIR)/etc/init.d/webui
	$(INSTALL) -D -m 0644 $(GT_BE98_WEBUI_PKGDIR)/webui.confd $(TARGET_DIR)/etc/conf.d/webui
endef
endif

define GT_BE98_WEBUI_INSTALL_TARGET_CMDS
	mkdir -p $(TARGET_DIR)/etc/webui
	$(GT_BE98_WEBUI_INSTALL_DELIVERY)
	# the webui only starts with a provisioned password (never first-run
	# open setup on the LAN): gt-be98-webui-guard, needed by webui
	$(INSTALL) -D -m 0755 $(GT_BE98_WEBUI_PKGDIR)/gt-be98-webui-guard.init \
		$(TARGET_DIR)/etc/init.d/gt-be98-webui-guard
	grep -q '^rc_need=.*gt-be98-webui-guard' $(TARGET_DIR)/etc/conf.d/webui || \
		printf '\n# added by gt-be98-webui: refuse to start without a password\nrc_need="gt-be98-webui-guard"\n' \
			>> $(TARGET_DIR)/etc/conf.d/webui
	chmod 0700 $(TARGET_DIR)/etc/webui
	# enabled only by gt-be98-os (apply-local-conf.sh) when a password is
	# provisioned in the local configuration
	rm -f $(TARGET_DIR)/etc/runlevels/*/webui
endef

$(eval $(generic-package))
