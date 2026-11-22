# luci-app-ytbest — веб-интерфейс ytbest (Службы → YouTube (ytbest)), arch all.
# Обычный пакет без luci.mk: JS-страницы, rpcd-плагин, ACL и меню кладутся как есть.
# luci-base и rpcd — зависимости только установки (EXTRA_DEPENDS), в SDK их собирать не нужно. Версия (>=0) обязательна для SDK 25.12 (apk).
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-ytbest
PKG_VERSION:=1.4.2
PKG_RELEASE:=4
PKG_MAINTAINER:=pDDsh

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-ytbest
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI support for ytbest
  URL:=https://github.com/pDDsh/ytbest
  DEPENDS:=+ytbest
  EXTRA_DEPENDS:=luci-base (>=0), rpcd (>=0)
  PKGARCH:=all
endef

define Package/luci-app-ytbest/description
  Web interface for ytbest: overview with the next-step banner, strategy search,
  block test / apply / undo with backups, settings and googlevideo nodes.
endef

define Build/Compile
endef

define Package/luci-app-ytbest/install
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/ytbest $(1)/www/luci-static/resources/ytbest
	$(INSTALL_DATA) ./htdocs/luci-static/resources/view/ytbest/*.js $(1)/www/luci-static/resources/view/ytbest/
	$(INSTALL_DATA) ./htdocs/luci-static/resources/ytbest/*.js $(1)/www/luci-static/resources/ytbest/
	$(INSTALL_DIR) $(1)/usr/libexec/rpcd $(1)/usr/share/rpcd/acl.d $(1)/usr/share/luci/menu.d
	$(INSTALL_BIN) ./root/usr/libexec/rpcd/luci.ytbest $(1)/usr/libexec/rpcd/luci.ytbest
	$(INSTALL_DATA) ./root/usr/share/rpcd/acl.d/luci-app-ytbest.json $(1)/usr/share/rpcd/acl.d/
	$(INSTALL_DATA) ./root/usr/share/luci/menu.d/luci-app-ytbest.json $(1)/usr/share/luci/menu.d/
endef

define Package/luci-app-ytbest/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -f /tmp/luci-indexcache /tmp/luci-indexcache.*
rm -rf /tmp/luci-modulecache
killall -HUP rpcd 2>/dev/null
exit 0
endef

define Package/luci-app-ytbest/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -f /tmp/luci-indexcache /tmp/luci-indexcache.*
killall -HUP rpcd 2>/dev/null
exit 0
endef

$(eval $(call BuildPackage,luci-app-ytbest))
