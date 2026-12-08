# Agent2API for OpenWrt

把 [Agent2API](https://github.com/aimod-cc/Agent2API) 的官方 headless 服务端打包成 **OpenWrt 原生包**：
`apk`（24.10+ / ImmortalWrt 25.x）与 `.ipk`（23.05 及更早）两种格式，配 **LuCI 管理页**，procd 托管。

装完路由器上多一个 `服务 → Agent2API` 页面：看状态、改配置、翻日志、一键启停；
它自己那套完整的 Web 面板（账号池、路由、网关 Key、报表）照常在 `http://<路由器IP>:3065/` 用。

```sh
apk add --allow-untrusted agent2api_3.6.1-r0_aarch64_cortex-a53.apk
apk add --allow-untrusted luci-app-agent2api_0.1.0-r0_noarch.apk
```

## 为什么不是"直接丢个二进制上去"

官方 `agent2api-server-linux-arm64` 是**动态链接 glibc** 的（`libc.so.6` ≥ GLIBC_2.35、`libm`、`libgcc_s`），
而 OpenWrt 用 musl，直接放上去 `not found`。这里不重编 Rust（它带 jemalloc，交叉编译链很重），而是：

1. 下载官方 tarball，用发布页的 SHA-256 校验；
2. `patchelf` 把解释器改成包内私有 loader，RPATH 指向包内 glibc；
3. 私有 glibc（`ld-linux` / `libc` / `libm` / `libgcc_s` + DNS 用的 `libnss_dns` / `libnss_files` / `libresolv`）一起进包；
4. 结果自包含，不碰系统 musl，任何 aarch64 OpenWrt 都能跑。

```
interpreter = /usr/lib/agent2api/glibc/ld-linux-aarch64.so.1
rpath       = /usr/lib/agent2api/glibc
```

实测（Cudy TR3000 v1 / MT7981 / ImmortalWrt 25.12-SNAPSHOT / apk-tools 3.0.5）：

| 项 | 值 |
|---|---|
| 常驻内存 | **~55 MiB RSS** |
| 安装体积 | 23 MiB 包 → 装完约 **60 MiB** |
| `/health` | `{"status":"ok"}` |
| 面板 | `http://<路由器IP>:3065/` 200 |

## 包内容

| 包 | 装到哪 | 说明 |
|---|---|---|
| `agent2api` | `/usr/bin/agent2api-server`、`/usr/lib/agent2api/{glibc,run.sh}`、`/usr/share/agent2api/ui`、`/etc/init.d/agent2api`、`/etc/config/agent2api` | 服务端 + procd + UCI |
| `luci-app-agent2api` | `/www/luci-static/resources/view/agent2api/*.js`、`/usr/share/luci/{menu.d,rpcd/acl.d}` | 三个页面：运行状态 / 设置 / 日志 |

数据落 `/overlay/agent2api`（SQLite 库 + `account.key`），闪存小的机器在 LuCI 里改成 `/mnt/sda1/agent2api`。

## 构建

构建机要求 **aarch64 + glibc**（Ubuntu 24.04 arm64 验证过）：包里的 glibc 取自构建机，所以越老的构建机兼容面越宽。

```sh
apt-get install -y build-essential meson ninja-build pkg-config \
                   libssl-dev libzstd-dev zlib1g-dev patchelf curl tar
```

```sh
make                 # 默认 aarch64_cortex-a53，带 LuCI 页 → dist/
make VERSION=3.6.4   # 换上游版本
make all-arches      # 所有 aarch64 目标
make luci            # 只打 LuCI 页
make ipk             # 老格式（23.05 及更早的 opkg）
make clean
```

`apk` 需要带 `mkpkg` 的 apk-tools 3——发行版自带的通常没有，Alpine 的 abuild 产物又是 v2 格式。
`scripts/get-mkpkg.sh` 会自己拉源码编一个到 `_tool/`，首次构建慢一次，之后走缓存。

单独调脚本：

```sh
./scripts/build-apk.sh --version 3.6.1 --luci
./scripts/build-apk.sh --from-local          # 用已下载的 _dl/pkg，不联网
./scripts/build-ipk.sh --version 3.6.1 --luci
```

## 安装

```sh
scp dist/*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1
cd /tmp && apk add --allow-untrusted ./agent2api_*.apk ./luci-app-agent2api_*.apk
```

装完自动 `enable` + `start`，日志在 `/tmp/log/agent2api.log`。

老格式（opkg）：

```sh
opkg install /tmp/agent2api_*.ipk /tmp/luci-app-agent2api_*.ipk
```

## 用法

1. 浏览器开 `http://<路由器IP>:3065/`，第一次进去注册管理员；
2. 面板「网关 Key」页建一把 Key；
3. 客户端填 `BASE_URL = http://<路由器IP>:3065/v1`，`API_KEY = 那把 Key`。

没建 Key 之前 `/v1/*` 一律拒绝（fail-closed），这是官方行为，不是坏了。

LuCI 页面里能改的：开关、监听地址/端口、面板独立端口、数据目录、日志路径、管理员预置、网关 Key、无 Key 放行、
人机验证、图片缓存上限、任意 `KEY=VALUE` 额外环境变量。

## 配置项（UCI）

`/etc/config/agent2api` 的 `main` 段：

| 选项 | 默认 | 映射到 |
|---|---|---|
| `enabled` | `1` | 是否开机自启 |
| `host` / `port` | `0.0.0.0` / `3065` | `AGENT2API_HOST` / `AGENT2API_PROXY_PORT` |
| `panel_port` | 空 | `AGENT2API_PANEL_PORT` |
| `data_dir` | `/overlay/agent2api` | `AGENT2API_PROXY_HOME` |
| `log_file` | `/tmp/log/agent2api.log` | 由 `run.sh` 重定向 |
| `admin_user` / `admin_password` / `admin_hash` | 空 | `AGENT2API_ADMIN_*` |
| `proxy_key` | 空 | `AGENT2API_PROXY_API_KEY` |
| `allow_no_key` | `0` | `AGENT2API_ALLOW_NO_KEY` |
| `captcha` | `1` | `AGENT2API_CAPTCHA_ENABLED` |
| `verbose` | `0` | `AGENT2API_VERBOSE` |
| `image_cache_mb` / `image_compress_cache_mb` | `32` | `AGENT2API_IMAGE*_CACHE_MB` |
| `extra_env` | 空 | 一行一个 `KEY=VALUE` 透传 |

## 已知行为

- **日志时间戳是 UTC**：服务自己的日志格式写死了 UTC，`TZ` 只影响它其它地方的时间。日志页显示的就是原始时间。
- **`AGENT2API_LOG_FILE` 服务端不读**（只有 updater 用它）。所以用 `run.sh` 把 stdout 重定向到文件，再 `exec` 成服务进程，pid 不变，procd 照样管得住。
- 启动时会打几行 `[Update] EasyClash 出口不可用` —— 它在探测上游代理配置，没配就是直连，无害。
- **别把 3065 映射到公网**：管理面就在同一个端口上，OpenWrt 默认防火墙只放行 LAN，保持原样。
- 面板的「一键更新」在路由器上已关闭（`AGENT2API_SELF_UPDATE=0`），升级走 `apk`/`opkg`。

## 许可

- 本仓库的打包脚本与 LuCI 页面：MIT。
- 打进包里的 Agent2API 二进制：**AGPL-3.0-only**（见 [LICENSE](./LICENSE) 与上游仓库）。分发本包即分发其二进制，须遵守 AGPL 的源码提供义务。

上游版权归 [aimod-cc/Agent2API](https://github.com/aimod-cc/Agent2API) 所有；本项目只是打包，不是官方发行版。