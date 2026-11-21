# ytbest-helper — один Go-бинарник (utlscurl + ytsniff). Собирается заранее (CGO_ENABLED=0,
# -s -w) скриптом openwrt/prepare.sh в files/<GOARCH>/ytbest-helper; пакет только раскладывает его.
# Отдельный пакет на каждое имя архитектуры (aarch64_cortex-a53, aarch64_generic, ...): opkg
# сверяет только поле Architecture, содержимое для одного GOARCH одинаковое.
include $(TOPDIR)/rules.mk

PKG_NAME:=ytbest-helper
PKG_VERSION:=1.4.1
PKG_RELEASE:=1
PKG_MAINTAINER:=pDDsh

# Go-бинарник уже без символов; strip/sstrip из SDK его не трогает
STRIP:=:
RSTRIP:=:

include $(INCLUDE_DIR)/package.mk

ifeq ($(ARCH),aarch64)
  HELPER_GOARCH:=arm64
else ifeq ($(ARCH),arm)
  HELPER_GOARCH:=arm
else ifeq ($(ARCH),mipsel)
  HELPER_GOARCH:=mipsle
else ifeq ($(ARCH),mips)
  HELPER_GOARCH:=mips
else ifeq ($(ARCH),x86_64)
  HELPER_GOARCH:=amd64
else ifeq ($(ARCH),i386)
  HELPER_GOARCH:=386
endif

define Package/ytbest-helper
  SECTION:=net
  CATEGORY:=Network
  TITLE:=ytbest helper: utlscurl (uTLS Chrome) + ytsniff (SNI sniffer)
  URL:=https://github.com/pDDsh/ytbest
  DEPENDS:=@(aarch64||arm||mipsel||mips||x86_64||i386)
endef

define Package/ytbest-helper/description
  One static Go binary with two programs, chosen by the link name:
  utlscurl (curl shim with a Chrome TLS fingerprint, used by blockcheck2 and ytbest check)
  and ytsniff (passive SNI sniffer, AF_PACKET).
endef

define Build/Compile
	@[ -n "$(HELPER_GOARCH)" ] || { echo "ytbest-helper: архитектура $(ARCH) не поддерживается"; exit 1; }
	@[ -x ./files/$(HELPER_GOARCH)/ytbest-helper ] || { echo "ytbest-helper: нет files/$(HELPER_GOARCH)/ytbest-helper — запустите openwrt/prepare.sh"; exit 1; }
endef

define Package/ytbest-helper/install
	$(INSTALL_DIR) $(1)/usr/libexec/ytbest
	$(INSTALL_BIN) ./files/$(HELPER_GOARCH)/ytbest-helper $(1)/usr/libexec/ytbest/ytbest-helper
	$(LN) ytbest-helper $(1)/usr/libexec/ytbest/utlscurl
	$(LN) ytbest-helper $(1)/usr/libexec/ytbest/ytsniff
endef

$(eval $(call BuildPackage,ytbest-helper))
