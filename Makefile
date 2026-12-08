# Agent2API → OpenWrt
#
#   make                    .apk for aarch64_cortex-a53 + LuCI page
#   make VERSION=3.6.4      pin the upstream release
#   make apk                .apk only (OpenWrt 24.10+ / ImmortalWrt 25.x)
#   make ipk                .ipk only (23.05 and older, opkg)
#   make all-arches         every aarch64 target
#   make luci               only luci-app-agent2api
#   make clean
#
# Build host: aarch64 glibc Linux (the bundled private glibc comes from it).

PKG_VERSION ?= 3.6.1
ARCH ?= aarch64_cortex-a53
OUT ?= $(CURDIR)/dist

.PHONY: all apk ipk luci all-arches clean dist clean-dist

all: apk

apk:
	./scripts/build-apk.sh --version $(PKG_VERSION) --arch $(ARCH) --luci --out $(OUT)

ipk:
	./scripts/build-ipk.sh --version $(PKG_VERSION) --arch $(ARCH) --luci --out $(OUT)

luci:
	./scripts/build-apk.sh --version $(PKG_VERSION) --luci --out $(OUT)

all-arches:
	./scripts/build-apk.sh --version $(PKG_VERSION) --all --out $(OUT)

clean:
	rm -rf build

distclean: clean
	rm -rf dist _dl _tool
