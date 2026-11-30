# SPDX-License-Identifier: AGPL-3.0-only
#
# Agent2API —— AI 路由网关（无界面网关本体 + 面板静态资源）
#
# ── 为什么必须在本机按 musl 重编，不能直接套官方发行包 ──────────
# GitHub Release 里的 agent2api-server-linux-arm64 是 glibc 构建：
#   readelf -d  → NEEDED libc.so.6 / libm.so.6 / libgcc_s.so.1
#   readelf -V  → libc 要 GLIBC_2.34、libm 要 GLIBC_2.35
# OpenWrt 用 musl；gcompat 只覆盖到 glibc 2.2x 那一段，装上去必然卡在
# "version `GLIBC_2.32' not found"。所以这里从源码按目标 musl 重编。
#
# ── 架构限制 ────────────────────────────────────────────────
# 网关内置 wasmtime（Cranelift JIT），后端只有 x86_64 / aarch64 / riscv64 /
# s390x。mips、mipsel、armv7 没有 JIT 后端，编不过也没意义，DEPENDS 只放
# aarch64 与 x86_64。
#
# ── 体积 ────────────────────────────────────────────────────
# 二进制 45~60MB + 面板 15MB。128MB 闪存的机器基本装不下，先看
# `df -h /overlay`；空间紧就用 U 盘 extroot，并把 data_dir 指到 U 盘。

include $(TOPDIR)/rules.mk

PKG_NAME:=agent2api
PKG_VERSION:=3.6.1
PKG_RELEASE:=1

PKG_LICENSE:=AGPL-3.0-only
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=Agent2API

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/aimod-cc/Agent2API.git
PKG_SOURCE_VERSION:=v$(PKG_VERSION)
PKG_MIRROR_HASH:=skip

# rust/host 提供 host 侧 cargo/rustc 与目标 musl 的 std
PKG_BUILD_DEPENDS:=rust/host
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

# rust 打包基础设施在 packages feed 里；没装 feed 时直接报错，别让 cargo
# 用宿主工具链编出一个 x86_64 的二进制塞进 aarch64 包。
RUST_PACKAGE_DIR:=$(TOPDIR)/feeds/packages/lang/rust
ifeq ($(wildcard $(RUST_PACKAGE_DIR)/rust-package.mk),)
  $(error 缺少 $(RUST_PACKAGE_DIR)/rust-package.mk：先 ./scripts/feeds update -a && ./scripts/feeds install -a)
endif
include $(RUST_PACKAGE_DIR)/rust-package.mk

RUST_TRIPLE_UPPER:=$(subst -,_,$(RUSTC_TARGET_ARCH))

define Package/agent2api
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Web Servers/Proxies
  TITLE:=Agent2API AI routing gateway (OpenAI/Anthropic compatible)
  URL:=https://github.com/aimod-cc/Agent2API
  DEPENDS:=@(aarch64||x86_64) +libc
endef

define Package/agent2api/description
 Agent2API 是 AI 路由网关：把多家上游（自定义 OpenAI 兼容提供商、各家
 Agent 客户端账号）统一暴露成 OpenAI Chat/Responses/Images 与 Anthropic
 Messages 接口，带模型映射、账号优先级、负载均衡、会话亲和、网关 Key
 与请求报表。本包是它的无界面服务形态（agent2api-server）+ 面板静态
 资源，procd 托管，配置走 /etc/config/agent2api，面板由 LuCI 应用
 luci-app-agent2api 管理。

 仅支持 aarch64 / x86_64（wasmtime 的 Cranelift 没有 mips、armv7 后端）；
 装完约 60MB，建议 512MB 以上内存，否则开 zram 或换机器。
endef

# 复用 rust-package.mk 的变量集（CARGO_BUILD_TARGET、目标链接器、CARGO_HOME），
# 只把 LTO/opt-level 换回项目自己的口径：OpenWrt 默认的 fat LTO + opt-level=z
# 编 wasmtime 这棵树会把链接时间拖到小时级；thin + s 与上游 release 一致。
# CC_/AR_/CXX_ 按 rust triple 显式钉死，保证 sqlite3、ring、quickjs、jemalloc
# 这些带 C 源码的 crate 走 OpenWrt 的交叉工具链而不是宿主 gcc。
define Build/Compile
	+$(CARGO_PKG_VARS) \
		CARGO_PROFILE_RELEASE_LTO=thin \
		CARGO_PROFILE_RELEASE_OPT_LEVEL=s \
		CARGO_NET_GIT_FETCH_WITH_CLI=true \
		CC_$(RUST_TRIPLE_UPPER)=$(TARGET_CC_NOCACHE) \
		AR_$(RUST_TRIPLE_UPPER)=$(TARGET_AR) \
		$(if $(TARGET_CXX),CXX_$(RUST_TRIPLE_UPPER)=$(TARGET_CXX),) \
		cargo install -v --locked \
			--path "$(PKG_BUILD_DIR)/desktop-tauri/src-tauri/server" \
			--root "$(PKG_INSTALL_DIR)" \
			--target $(RUSTC_TARGET_ARCH) \
			$(if $(filter --jobserver%,$(PKG_JOBS)),,-j$(shell nproc 2>/dev/null || echo 2))
endef

define Package/agent2api/conffiles
/etc/config/agent2api
endef

define Package/agent2api/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/bin/agent2api-server $(1)/usr/bin/agent2api-server

	$(INSTALL_DIR) $(1)/usr/share/agent2api
	$(CP) $(PKG_BUILD_DIR)/desktop-tauri/ui $(1)/usr/share/agent2api/
	echo "$(PKG_VERSION)" > $(1)/usr/share/agent2api/VERSION

	$(INSTALL_DIR) $(1)/etc/init.d $(1)/etc/config $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/agent2api.init $(1)/etc/init.d/agent2api
	$(INSTALL_CONF) ./files/agent2api.config $(1)/etc/config/agent2api
	$(INSTALL_BIN) ./files/uci-defaults $(1)/etc/uci-defaults/90-agent2api

	$(INSTALL_DIR) $(1)/usr/libexec/agent2api
	$(INSTALL_BIN) ./files/status $(1)/usr/libexec/agent2api/status
	$(INSTALL_BIN) ./files/postinst $(1)/usr/libexec/agent2api/postinst
	$(INSTALL_BIN) ./files/prerm $(1)/usr/libexec/agent2api/prerm
endef

define Package/agent2api/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ -x /usr/libexec/agent2api/postinst ] && /usr/libexec/agent2api/postinst
exit 0
endef

define Package/agent2api/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ -x /usr/libexec/agent2api/prerm ] && /usr/libexec/agent2api/prerm
exit 0
endef

$(eval $(call BuildPackage,agent2api))
