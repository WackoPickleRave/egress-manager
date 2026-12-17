# SPDX-License-Identifier: MIT

include $(TOPDIR)/rules.mk

PKG_NAME:=egress-manager
PKG_VERSION:=1.2.2
PKG_RELEASE:=5
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/egress-manager
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Routing and Redirection
  TITLE:=Policy-based egress routing manager
  PKGARCH:=all
  DEPENDS:=+ip-full +nftables-json +kmod-nft-fib +curl +ca-bundle +flock +jsonfilter +resolveip +conntrack
endef

define Package/egress-manager/description
 A standalone service for routing IPv4/CIDR and domain Lists through reusable
 Egress Groups with shared health state.
endef

define Package/egress-manager/conffiles
/etc/config/egress-manager
endef

define Build/Compile
endef

define Package/egress-manager/install
	$(INSTALL_DIR) $(1)/etc/egress-manager \
		$(1)/etc/egress-manager/sources \
		$(1)/etc/egress-manager/downloads \
		$(1)/etc/egress-manager/materialized \
		$(1)/etc/egress-manager/domain-cache \
		$(1)/etc/egress-manager/list-status
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/egress-manager $(1)/etc/config/egress-manager
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/egress-manager $(1)/etc/init.d/egress-manager
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./files/lib/upgrade/keep.d/egress-manager $(1)/lib/upgrade/keep.d/egress-manager
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/etc/uci-defaults/50-egress-manager $(1)/etc/uci-defaults/50-egress-manager
	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_DATA) ./files/etc/hotplug.d/iface/99-egress-manager $(1)/etc/hotplug.d/iface/99-egress-manager
	$(INSTALL_DIR) $(1)/usr/lib/egress-manager
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/apply.sh $(1)/usr/lib/egress-manager/apply.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/routing.sh $(1)/usr/lib/egress-manager/routing.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/cleanup.sh $(1)/usr/lib/egress-manager/cleanup.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/common.sh $(1)/usr/lib/egress-manager/common.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/model.sh $(1)/usr/lib/egress-manager/model.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/migrate.sh $(1)/usr/lib/egress-manager/migrate.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/health.sh $(1)/usr/lib/egress-manager/health.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/source.sh $(1)/usr/lib/egress-manager/source.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/resolve.sh $(1)/usr/lib/egress-manager/resolve.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/update.sh $(1)/usr/lib/egress-manager/update.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/cron.sh $(1)/usr/lib/egress-manager/cron.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/fetch.sh $(1)/usr/lib/egress-manager/fetch.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/validate.sh $(1)/usr/lib/egress-manager/validate.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/wan-health.sh $(1)/usr/lib/egress-manager/wan-health.sh
	$(INSTALL_BIN) ./files/usr/lib/egress-manager/job.sh $(1)/usr/lib/egress-manager/job.sh
endef

define Package/egress-manager/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$$1" = "upgrade" ] && exit 0
if [ -x /etc/init.d/egress-manager ]; then
	/etc/init.d/egress-manager stop >/dev/null 2>&1 || true
	/etc/init.d/egress-manager disable >/dev/null 2>&1 || true
fi
if [ -f /etc/crontabs/root ]; then
	sed -i '\#/usr/lib/egress-manager/cron.sh#d' /etc/crontabs/root
	if [ -x /etc/init.d/cron ] && /etc/init.d/cron running >/dev/null 2>&1; then
		/etc/init.d/cron restart >/dev/null 2>&1 || true
	fi
fi
exit 0
endef

$(eval $(call BuildPackage,egress-manager))
