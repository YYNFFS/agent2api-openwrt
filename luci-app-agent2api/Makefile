# SPDX-License-Identifier: AGPL-3.0-only
#
# Agent2API 的 LuCI 管理界面：状态卡片 + UCI 配置表单。
# 只依赖 luci-base 与 agent2api 本体，前端是纯 JS 视图（LuCI 21.02+ 均可）。

include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for Agent2API gateway
LUCI_DESCRIPTION:=Status, start/stop and UCI configuration for the Agent2API AI routing gateway
LUCI_DEPENDS:=+luci-base +agent2api
LUCI_PKGARCH:=all
LUCI_URL:=https://github.com/aimod-cc/Agent2API

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
