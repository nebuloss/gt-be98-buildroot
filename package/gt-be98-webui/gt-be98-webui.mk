################################################################################
#
# gt-be98-webui
#
################################################################################

# Hook for the webui-go port (separate repository and build): installs a
# prebuilt delivery from a local directory; nothing is downloaded or built.
# www-portal/, www-captive/ and scripts/ are never installed.
#
# Web UI pin of the build (the delivery is chosen by WEBUI_DIR in the build conf, built on the build host with
# gt-be98-webui-go tools/build-delivery.sh; nothing in this file selects it):
# dev-int 2026-12-08 (imgdev2+): wu-features-2026-12-08 2e8e4e3df83dff8216510c6bfa6774978400fcad,
#  --version gt-be98-rc16-20-g2e8e4e3, delivery webui.dev-int-2e8e4e3,
#  webui sha256 6177d6e296400324b4af5cce901f2c92a3e5b0fcf16060993b5d9a0f2831e244 (RC17: 5c69a41, 5efeaba6...)
# dev-int 2026-12-08 (imgdev3): wu-dev-int-2026-12-08 1804186f5b1c6b61469973f2a78de726b3e19266 = wu-features 2e8e4e3
#  + wu-stastats d999a48 + wu-wifisched 0ef4352, --version gt-be98-rc16-25-g1804186, delivery webui.dev-int3-1804186,
#  webui sha256 c269021578268016a1bef462884ab3ac54471798a24c260cf7ecacc829055b54
GT_BE98_WEBUI_SOURCE =
GT_BE98_WEBUI_LICENSE = see gt-be98-webui-go
GT_BE98_WEBUI_DIR_SRC = $(call qstrip,$(BR2_PACKAGE_GT_BE98_WEBUI_DIR))

# The version is a digest of the delivery: a new binary, www/ or service
# file gives a new version, so Buildroot reinstalls the package by itself
# (no dirclean needed).
ifneq ($(GT_BE98_WEBUI_DIR_SRC),)
GT_BE98_WEBUI_VERSION = $(shell cd $(GT_BE98_WEBUI_DIR_SRC) 2>/dev/null && \
	find webui www openrc platform.conf.example -type f 2>/dev/null | LC_ALL=C sort | \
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
	$(INSTALL) -D -m 0755 $$S/openrc/webui $(TARGET_DIR)/etc/init.d/webui; \
	$(INSTALL) -D -m 0644 $$S/openrc/webui.confd $(TARGET_DIR)/etc/conf.d/webui; \
	$(INSTALL) -D -m 0600 $$S/platform.conf.example $(TARGET_DIR)/etc/webui/platform.conf; \
	$(GT_BE98_WEBUI_PKGDIR)/platform-defaults.sh $(TARGET_DIR)/etc/webui/platform.conf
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
