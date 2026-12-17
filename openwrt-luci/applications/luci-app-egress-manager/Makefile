# SPDX-License-Identifier: MIT

include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for Egress Manager
LUCI_DEPENDS:=+luci-base +egress-manager
LUCI_PKGARCH:=all
PKG_VERSION:=1.2.2
PKG_RELEASE:=5

PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE

include ../../luci.mk

# call BuildPackage - OpenWrt buildroot signature
