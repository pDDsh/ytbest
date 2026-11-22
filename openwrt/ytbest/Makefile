# ytbest — подбор блока circular Zapret2 для YouTube (скрипт, arch all).
# ytbest.sh и candidates*.txt из корня репозитория кладёт в files/ скрипт openwrt/prepare.sh.
include $(TOPDIR)/rules.mk

PKG_NAME:=ytbest
PKG_VERSION:=1.4.7
PKG_RELEASE:=1
PKG_MAINTAINER:=pDDsh

include $(INCLUDE_DIR)/package.mk

define Package/ytbest
  SECTION:=net
  CATEGORY:=Network
  TITLE:=YouTube circular strategy finder for Zapret2
  URL:=https://github.com/pDDsh/ytbest
  PKGARCH:=all
endef

define Package/ytbest/description
  ytbest finds and maintains a Zapret2 circular strategy block for YouTube:
  check (is the strategy alive), fix (emergency search with blockcheck2),
  blocktest, apply/undo with config backups, crash recovery of Zapret2.
  The helper (uTLS Chrome fingerprint, SNI sniffer) is optional: install
  ytbest-helper to keep it on flash, otherwise ytbest downloads it from the
  GitHub release into RAM (/tmp) and verifies the SHA-256 shipped here.
endef

define Package/ytbest/conffiles
/etc/config/ytbest
endef

define Build/Compile
endef

define Package/ytbest/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/usr/share/ytbest $(1)/etc/config $(1)/etc/init.d $(1)/lib/upgrade/keep.d
	$(INSTALL_BIN) ./files/ytbest.sh $(1)/usr/bin/ytbest
	$(INSTALL_DATA) ./files/candidates.txt $(1)/usr/share/ytbest/candidates.txt
	$(INSTALL_DATA) ./files/candidates.extra.txt $(1)/usr/share/ytbest/candidates.extra.txt
	$(INSTALL_DATA) ./files/candidates.wide.txt $(1)/usr/share/ytbest/candidates.wide.txt
	$(INSTALL_DATA) ./files/helpers.sha256 $(1)/usr/share/ytbest/helpers.sha256
	$(INSTALL_CONF) ./files/ytbest.config $(1)/etc/config/ytbest
	$(INSTALL_BIN) ./files/ytbest.init $(1)/etc/init.d/ytbest
	$(INSTALL_DATA) ./files/ytbest.keep $(1)/lib/upgrade/keep.d/ytbest
endef

define Package/ytbest/preinst
#!/bin/sh
# ручная установка 1.3: /usr/bin/ytbest — симлинк на /root/ytbest/ytbest.sh; пакет ставит свой файл
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ -L /usr/bin/ytbest ] && rm -f /usr/bin/ytbest
exit 0
endef

define Package/ytbest/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
mkdir -p /etc/ytbest && chmod 700 /etc/ytbest
# данные 1.3 из /root/ytbest -> /etc/ytbest (ничего не перезаписывает; старые файлы удаляет только ytbest cleanup-old)
/usr/bin/ytbest _migrate
exit 0
endef

define Package/ytbest/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
# идёт подбор — остановить (SIGTERM, до 60 с, затем kill -9) и вернуть Zapret2
[ -x /usr/bin/ytbest ] && /usr/bin/ytbest _prerm
exit 0
endef

define Package/ytbest/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
# при обновлении новый /usr/bin/ytbest уже на месте — ничего не делаем
[ -x /usr/bin/ytbest ] && exit 0
if [ -f /etc/crontabs/root ] && grep -qE '# ytbest-(watchdog|check)$$' /etc/crontabs/root; then
	grep -vE '# ytbest-(watchdog|check)$$' /etc/crontabs/root > /etc/crontabs/root.ytbest && mv -f /etc/crontabs/root.ytbest /etc/crontabs/root
	/etc/init.d/cron restart >/dev/null 2>&1
fi
echo "ytbest удалён. Данные остались в /etc/ytbest (их можно удалить вручную). Конфиг Zapret2 не менялся."
exit 0
endef

$(eval $(call BuildPackage,ytbest))
