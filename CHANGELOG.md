# Changelog

## v0.1.0 — 2026-12-08

首个版本。把 Agent2API 官方 headless 服务端做成 OpenWrt 原生包。

- `agent2api` 包：官方 arm64 二进制 + 私有 glibc（patchelf 改 interpreter/RPATH），
  procd 托管，UCI 配置，数据落 `/overlay/agent2api`。
- `luci-app-agent2api`：LuCI 三页 —— 运行状态（启停/自启/面板入口）、设置、日志。
- 打包成 **apk-tools 3** 格式（`.apk`），适配 OpenWrt 24.10 / ImmortalWrt 25.x；
  同时保留 `.ipk` 打包脚本给 23.05 及更早。
- `scripts/get-mkpkg.sh`：发行版不带 `mkpkg` 时自动编译 apk-tools 3。
- 实测 Cudy TR3000 v1 / ImmortalWrt 25.12-SNAPSHOT：RSS ~55 MiB，面板 200，`/health` ok。

上游版本：Agent2API **3.6.1**。
