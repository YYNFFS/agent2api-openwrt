# Changelog

## v3.6.1 — 2026-11-30（首个版本）

Port Agent2API 3.6.1 to OpenWrt as a native package.

### 新增

- `agent2api` 包：`agent2api-server`（musl 静态构建）+ 面板静态资源，
  procd 托管，配置走 `/etc/config/agent2api`。
- `luci-app-agent2api`：服务 → Agent2API，运行状态卡片（服务/版本/监听/进程内存/可用内存/面板地址）、
  启动 / 重启 / 停止、UCI 表单（端口、面板独立端口、数据目录、运行用户、鉴权、预置 Key、附加环境变量）。
- `scripts/build-musl-static.sh`：rustup + musl.cc 交叉工具链，直出 aarch64 / x86_64 静态二进制。
- `scripts/make_ipk.py`：纯标准库打 opkg 包（ar + control.tar.gz + data.tar.gz），可复现时间戳。
- `scripts/install-on-router.sh`：不走 opkg，直接把文件铺到路由器。
- `scripts/router-preflight.sh`：在路由器上预检架构、overlay 余量、内存、端口占用。
- `scripts/publish.sh`：建仓库 / 推分支与 tag / 建 release 一条龙。
- GitHub Actions：tag 触发后交叉编译 aarch64 与 x86_64 两个 ipk，并自动挂到 Release。

### 设计决定

- 官方 glibc 发行包不能直接用（`readelf -V` 显示需要 `GLIBC_2.35`，OpenWrt 是 musl），
  所以按目标 musl 重编；musl 目标默认 crt-static，产物不依赖目标机 libc 版本。
- `DEPENDS:=@(aarch64||x86_64)`：网关内置 wasmtime，Cranelift 没有 mips / armv7 后端。
- `AGENT2API_SELF_UPDATE=0`：面板的原地更新要写 `/usr/bin`，squashfs 只读根上必然失败，
  OpenWrt 上升级只走 opkg/apk。
- 日志默认只进 syslog，不写闪存；需要落盘时由 UCI `log_file` 指到 `/var/log` 或 U 盘。
- 默认 `extra_env` 把图片缓存压到 32MB / 16MB，适配 256MB 内存的 MT7981 机型（Cudy TR3000 v1 等）。

### 修复（2026-12-01）

- ipk 外层容器从 `ar` 改成 **gzip 的 tar**（`./debian-binary` + `./data.tar.gz` + `./control.tar.gz`）。
  OpenWrt 22.03 起官方 ipk 就是这个格式，24.10 的 opkg 按 tar 读；喂 ar 会报
  `pkg_init_from_file: Malformed package file`（ImmortalWrt 实测踩到）。
- `Depends` 为空时整行省略，避免空值走依赖解析。
- 内层 tar 固定 GNU 格式，避免 PAX 扩展头（opkg 的 tar 解析器不认）。

### 验证

- 所有 shell 脚本 `sh -n` / `bash -n`，LuCI 视图 `node --check`，menu/acl JSON 解析。
- ipk 拆包核对：`./usr/bin/agent2api-server` 0755、目录 0755、`/etc/config/agent2api` 0600、
  control 字段与 conffiles 齐全。
- init 脚本用桩 UCI 实跑：环境变量逐个成参（密码含空格与 `=` 也不拆）、`run_user=root` 不塞 user/group。
