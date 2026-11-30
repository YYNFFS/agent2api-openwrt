# Agent2API for OpenWrt

把 [aimod-cc/Agent2API](https://github.com/aimod-cc/Agent2API)（AI 路由网关）做成 OpenWrt 可用的软件包：
procd 托管 + UCI 配置 + LuCI 界面 + 可直接 `opkg install` 的 ipk。

```
openwrt-agent2api/
├── agent2api/                     # 主包（源码在 OpenWrt SDK 里编）
│   ├── Makefile
│   └── files/
│       ├── agent2api.init         # procd：UCI → 环境变量 → 降权启动
│       ├── agent2api.config       # /etc/config/agent2api 默认值
│       ├── status                 # LuCI 状态卡片的数据源（只读 JSON）
│       ├── postinst / prerm       # 建账号、数据目录、开机自启
│       └── uci-defaults           # 首次开机补齐（刷固件那条路）
├── luci-app-agent2api/            # LuCI：服务 → Agent2API
│   ├── htdocs/.../view/agent2api/overview.js
│   └── root/usr/share/{luci/menu.d,rpcd/acl.d}/
├── scripts/
│   ├── build-musl-static.sh       # 上游源码 → 静态 musl 二进制（aarch64/x86_64）
│   ├── make_ipk.py                # 二进制 + 面板 + 脚本 → .ipk
│   ├── install-on-router.sh       # 不打包，直接铺到路由器
│   └── router-preflight.sh        # 在路由器上预检：架构/空间/内存/端口
└── .github/workflows/build-ipk.yml
```

## 一、先看清两条硬约束

**1. 官方的 Linux 包不能直接装在 OpenWrt 上。** Release 里的
`agent2api-server-linux-arm64.tar.gz` 是 glibc 构建，实测：

```
$ readelf -d agent2api-server | grep NEEDED
 (NEEDED)  Shared library: [libgcc_s.so.1]
 (NEEDED)  Shared library: [libm.so.6]
 (NEEDED)  Shared library: [libc.so.6]

$ readelf -V agent2api-server | grep -A2 'libm.so.6'
 File: libm.so.6   Cnt: 4
   Name: GLIBC_2.35   ← 需要 glibc ≥ 2.35
```

OpenWrt 是 musl，`gcompat` 只覆盖到 glibc 2.2x，装上去会卡在
`version 'GLIBC_2.32' not found`。**必须按 musl 目标重编** —— 本包就是这么做的。

**2. 只有 aarch64 与 x86_64。** 网关内置 wasmtime（Cranelift JIT），
后端只有 x86_64 / aarch64 / riscv64 / s390x。mips、mipsel、armv7 没有 JIT 后端，
编不过也没意义，所以 `DEPENDS` 里只有 `@(aarch64||x86_64)`。
（ARM 路由：Filogic 820/830、IPQ807x、MT7622、BCM4908 这类 aarch64 机器都可以。）

**体积与内存**：二进制 45~60MB + 面板 15MB，装完约 60MB（未压缩）；进程常驻 100~150MB。
256MB 内存的机器（MT7981 那一票）能跑，配 `zram-swap` 就够；64MB ubi 的机器也能塞下，
因为 UBIFS 会把二进制压到 15~18MB。具体见下面「Cudy TR3000 v1」一节，或直接在路由器上跑
`scripts/router-preflight.sh` 让它算。

## 二、路线 A：交叉编译出 ipk（推荐，不需要 OpenWrt SDK）

在 x86_64 Linux（或 `rust:1-bookworm` 容器）上：

```bash
# 依赖：git curl tar make perl + rustup
# 工具链用 OpenWrt 官方的 openwrt-toolchain-*.tar.zst（与路由器同源 musl），脚本下到 .build/ 缓存
./scripts/build-musl-static.sh --target aarch64          # 默认就是 v3.6.1
# x86 软路由：./scripts/build-musl-static.sh --target x86_64

python3 scripts/make_ipk.py --dist dist --arch aarch64_cortex-a53
# 产物：agent2api_3.6.1_aarch64_cortex-a53.ipk
```

拷到路由器：

```bash
scp agent2api_3.6.1_aarch64_cortex-a53.ipk root@192.168.1.1:/tmp/
ssh root@192.168.1.1
opkg install /tmp/agent2api_3.6.1_aarch64_cortex-a53.ipk
/etc/init.d/agent2api start
```

`--arch` 要和机器的 opkg 架构对齐，查法：

```bash
opkg print-architecture | awk '$1=="arch"{print $2}'
# 常见：aarch64_cortex-a53 / aarch64_cortex-a72 / aarch64_generic / x86_64
```

对不上会报 `incompatible with the architectures configured`；实在懒得对，`--arch all` 也能装（架构检查就放行了）。

版本差异：
- **23.05 / 22.03**：走这条路（或路线 C）就行 —— 它不依赖 OpenWrt 的 rust，用的是你本机 rustup 的 stable。
  SDK 路线在 23.05 上会失败：那套 feed 的 rust 只有 1.85，低于上游要求的 1.88。
- **25.x / SNAPSHOT**：包管理换成了 apk，`.ipk` 不能直接装；省事就走路线 C 铺文件，
  或者按 apk 格式重打（`apk` 包 = tar.gz + `.PKGINFO`，把 `data-root` 里的树原样塞进去即可）。

没有 GitHub Actions 也能用：仓库里 `.github/workflows/build-ipk.yml` 手动触发一次，
直接下载两个 ipk。

## 三、路线 B：OpenWrt SDK 里出正式包（含 LuCI）

只有这条路会编出 `luci-app-agent2api`（路线 A 只打主包）。

```bash
# 1. 下 SDK（以 24.10 / armsr armv8 = aarch64_cortex-a53 为例）
wget https://downloads.openwrt.org/releases/24.10.0/targets/armsr/armv8/\
openwrt-sdk-24.10.0-armsr-armv8_gcc-13.3.0_musl.Linux-x86_64.tar.zst
tar --zstd -xf openwrt-sdk-24.10.0-*.tar.zst && cd openwrt-sdk-24.10.0-*

# 2. 把本目录挂成一个 feed
./scripts/feeds update -a
echo "src-link agent2api $(pwd)/../openwrt-agent2api" >> feeds.conf.default
./scripts/feeds update agent2api
./scripts/feeds install agent2api luci-app-agent2api

# 3. 选包并编译（首次会先编 rust/host，1 小时起，之后有缓存）
make menuconfig      # Network → Web Servers/Proxies → agent2api
                     # LuCI → Applications → luci-app-agent2api
make package/agent2api/compile V=s -j$(nproc)
make package/luci-app-agent2api/compile V=s -j$(nproc)

# 4. 产物
ls bin/packages/*/agent2api/
```

说明：
- 24.10 的 packages feed 带 `rust 1.94`，满足上游 `rust-version = 1.88`；23.05 的 rust 1.85 不够，会把编译挡在 MSRV 上。
- 编译依赖 GitHub 上的 `ProvidersPlugin/Agent2Providers`（按 tag `v3.4.0` 的 git 依赖），构建机要能出网；`CARGO_NET_GIT_FETCH_WITH_CLI=true` 已经写进 Makefile。
- 包里已经调过 LTO/opt-level（thin + s）。用 OpenWrt 默认的 fat LTO + `opt-level=z` 编 wasmtime 这棵树，链接会拖到小时级。

## 四、路线 C：不打包，直接铺到路由器

```bash
./scripts/build-musl-static.sh --target aarch64
scp -r dist openwrt-agent2api root@192.168.1.1:/tmp/
ssh root@192.168.1.1
sh /tmp/openwrt-agent2api/scripts/install-on-router.sh --dist /tmp/dist
```

脚本会检查架构、腾出旧实例、装二进制/面板/启动脚本、建 `agent2api` 账号、拉起服务。
已有的 `/etc/config/agent2api` 不会被覆盖（新版配置留在 `.new`）。

## 五、用起来

浏览器开 `http://<路由器IP>:3065/`（LuCI 里也有入口：**服务 → Agent2API**，带状态卡片和启停按钮）。

1. 首次打开 → 注册管理员（这个窗口期只存在到注册完成为止；介意的话在 UCI 里预置
   `admin_user` + `admin_password`，或用 `scripts/install-on-router.sh` 之前先把
   `/etc/config/agent2api` 填好）。
2. 「网关 Key」页创建一把 Key（`sk-a2a-...`）。
3. 客户端 `base_url = http://<路由器IP>:3065/v1`，`api_key = 刚建的那把`。
4. 验证：

```bash
curl -s http://192.168.1.1:3065/health
curl -s -H "Authorization: Bearer sk-a2a-你的key" \
     http://192.168.1.1:3065/v1/models | head
```

**没建 Key 之前 `/v1/*` 是 fail-closed（拒绝服务）**，这是上游的刻意设计，不是坏了。

局域网默认就能访问；要暴露到 WAN 请自己加防火墙规则，并且把 `panel_port` 拆出去：

```bash
uci set agent2api.main.panel_port='3066'
uci commit agent2api
/etc/init.d/agent2api restart
# 只放行 3065，面板留在内网
uci add firewall rule
uci set firewall.@rule[-1].name='Allow-Agent2API'
uci set firewall.@rule[-1].src='wan'
uci set firewall.@rule[-1].dest_port='3065'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].target='ACCEPT'
uci commit firewall && /etc/init.d/firewall reload
```

## 六、Cudy TR3000 v1（MT7981B / Filogic 820）

这台是 `mediatek/filogic`，双核 Cortex-A53 1.3GHz，**aarch64_cortex-a53**，256MiB 内存。
OpenWrt 24.10 里有两个 profile，区别只在闪存：

| profile | 闪存 | 支持的机器串 | 说明 |
| --- | --- | --- | --- |
| `cudy_tr3000-v1` | 64MiB ubi（IMAGE_SIZE 65536k） | `R47` | 老批次，空间紧 |
| `cudy_tr3000-256mb-v1` | 230MiB（IMAGE_SIZE 235520k） | `R103` | 256MB 闪存批次 |

**装 ipk 不用区分这两个版本** —— 架构一样，只看 overlay 剩多少。先在路由器上跑预检：

```bash
scp scripts/router-preflight.sh root@192.168.1.1:/tmp/
ssh root@192.168.1.1 sh /tmp/router-preflight.sh
# 输出：设备/系统/架构/内存/overlay 余量/opkg 架构 + 该用哪个 arch 串、空间够不够
```

拿到 `aarch64_cortex-a53` 之后：

```bash
# 电脑上（交叉编，不用 SDK）
./scripts/build-musl-static.sh --target aarch64
python3 scripts/make_ipk.py --dist dist --arch aarch64_cortex-a53

# 路由器上
scp agent2api_3.6.1_aarch64_cortex-a53.ipk root@192.168.1.1:/tmp/
ssh root@192.168.1.1
opkg install /tmp/agent2api_3.6.1_aarch64_cortex-a53.ipk
opkg install zram-swap          # 默认给 MemTotal/2048 = 128MiB zram
rm -f /tmp/agent2api_*.ipk      # /tmp 是内存，装完删掉
/etc/init.d/agent2api start
```

**空间账**（64MiB ubi 那版）：未压缩 60MB，UBIFS 压缩后实际吃 30~35MiB
（二进制 45MB 文本压到 15~18MB，面板 15MB 里多是压过的图片，压不动）。
干净刷完 24.10.8 的 overlay 大约剩 45MiB，装得下，但升级前先 `df -h /overlay` 清一清。

**内存账**：常驻 100~150MiB，加上 zram 128MiB，256MiB 机器刚好；
别同时开一堆 wasm 提供商插件（每个插件首次加载时 wasmtime 要 JIT 编译，会顶一波峰值）。
UCI 里已经按这台机器把图片缓存压到 32MB / 16MB，见 `/etc/config/agent2api` 的 `extra_env`。

闪存实在紧，就把包编进固件（走 squashfs，比 overlay 省）：

```bash
# SDK 24.10.8 / mediatek filogic
wget https://downloads.openwrt.org/releases/24.10.8/targets/mediatek/filogic/\
openwrt-sdk-24.10.8-mediatek-filogic_gcc-13.3.0_musl.Linux-x86_64.tar.zst
tar --zstd -xf openwrt-sdk-24.10.8-mediatek-filogic_*.tar.zst
cd openwrt-sdk-24.10.8-mediatek-filogic_*/
./scripts/feeds update -a && ./scripts/feeds install -a
echo "src-link agent2api $(pwd)/../openwrt-agent2api" >> feeds.conf.default
./scripts/feeds update agent2api && ./scripts/feeds install agent2api luci-app-agent2api
make menuconfig   # Target Profile 选 Cudy TR3000 v1；Network → agent2api；LuCI → luci-app-agent2api
make -j$(nproc) image
```

固件产物在 `bin/targets/mediatek/filogic/`，刷完开机就带网关，`/etc/config/agent2api` 直接可用。

## 七、UCI 选项（`/etc/config/agent2api`，section `main`）

| 选项 | 默认 | 作用 |
| --- | --- | --- |
| `enabled` | `1` | 开关；0 时开机也不拉起 |
| `host` | `0.0.0.0` | 监听地址；`127.0.0.1` = 只本机（前面挂反代） |
| `port` | `3065` | 网关端口，`/v1` 与面板默认都在这 |
| `panel_port` | 空 | 面板独立端口；填了主端口只剩 `/v1` |
| `data_dir` | `/etc/agent2api` | SQLite `agent2api.db` 所在，必须持久化 |
| `ui_dir` | `/usr/share/agent2api/ui` | 面板静态目录 |
| `log_file` | 空 | 空 = 只进 syslog（`logread -e agent2api`） |
| `captcha` | `1` | 登录页 ALTCHA 人机验证（本地计算） |
| `allow_no_key` | `0` | 1 = 关掉 `/v1` 鉴权闸门（危险） |
| `admin_user` / `admin_password` | 空 | 预置管理员，跳过首次注册 |
| `admin_password_hash` | 空 | bcrypt 哈希，优先于明文 |
| `api_key` | 空 | 预置一把网关 Key |
| `run_user` / `run_group` | `agent2api` | 降权运行；留空 = root |
| `nice` | `0` | 进程优先级 −20..19 |
| `verbose` | `0` | debug 日志 |
| `extra_env` | 空 | UCI list，每项一条 `KEY=VALUE`，直接进进程环境 |

改完：`/etc/init.d/agent2api restart`（LuCI 里点保存并应用会通过 procd 的 reload trigger 自动重启）。

## 八、升级 / 卸载 / 备份

```bash
# 升级：配置与数据都保留（/etc/config/agent2api 是 conffiles）
opkg install /tmp/agent2api_新版本_*.ipk

# 卸载：停服务 + 摘自启，数据目录保留
opkg remove luci-app-agent2api agent2api
rm -rf /etc/agent2api          # 连数据一起删（含面板账号、Key、报表）

# 备份/迁移：就一个 SQLite 文件
cp /etc/agent2api/agent2api.db /tmp/agent2api.db.bak
```

`AGENT2API_SELF_UPDATE` 恒为 0：面板的「一键更新」要往 `/usr/bin` 写文件，
squashfs 只读根上必然失败。OpenWrt 上升级只走 `opkg`。

## 九、故障排查

| 现象 | 查法 / 处理 |
| --- | --- |
| 服务起不来 | `logread -e agent2api \| tail -50`；`/etc/init.d/agent2api status` |
| 端口被占 | `netstat -ltnp \| grep 3065`，改 `port` |
| 面板 404 | `ui_dir` 指错，或 `/usr/share/agent2api/ui` 没装进去：`ls` 一下 |
| `/v1` 全部 401/503 | 还没建网关 Key（fail-closed），进面板建一把 |
| 打开面板就 502/空白 | 前面有 nginx/uhttpd 反代却没转发 `Upgrade`/SSE；直连端口试 |
| `Malformed package file` | 下到旧包了：22.03 起 ipk 外层是 gzip 的 tar，不是 ar。重新下 Release 里的包，`head -c2` 应是 `\x1f\x8b` |
| 进程反复重启 | 多半是数据目录不可写：`ls -ld $(uci get agent2api.main.data_dir)` |
| 被 OOM 杀 | `dmesg \| grep -i -E 'killed process\|oom'`；开 zram 或换机器 |
| 空间不足 | `df -h /overlay`；把 `data_dir` 挪到 U 盘，或 extroot |
| 上游 TLS 失败 | 路由器时间不对：`ntpd -q -p ntp.aliyun.com` |
| 登录注册页打不开 | 面板端口只监听在 `127.0.0.1`，改 `host` 或在路由器上 `wget` 测 |

面板自己的日志页读的是 SQLite 里的日志库，syslog 里是进程 stdout/stderr。

## 十一、发布（打 tag 自动出包）

仓库推上去、tag 一推就走 CI：

```bash
git push origin main --tags     # tag v3.6.1 → Actions 编两个 ipk → 自动挂 Release
```

Release 里的产物：

- `agent2api_3.6.1_aarch64_cortex-a53.ipk`（MT7981 / Filogic、IPQ807x、BCM4908 这些 aarch64 路由）
- `agent2api_3.6.1_x86_64.ipk`

本地出包（等价于 CI 干的活）：

```bash
make ipk                                  # aarch64_cortex-a53
make ipk TARGET=x86_64 ARCH=x86_64        # x86 软路由
```

一条龙建仓库 + 推送 + 发 release：

```bash
GITHUB_TOKEN=ghp_xxx ./scripts/publish.sh
# 可加 OWNER=myorg REPO=agent2api-openwrt PRIVATE=1
```

从 Release 直接装：

```bash
wget https://github.com/OWNER/agent2api-openwrt/releases/latest/download/\
agent2api_3.6.1_aarch64_cortex-a53.ipk
opkg install agent2api_3.6.1_aarch64_cortex-a53.ipk
```

## 十、已验证的事实

- 官方 arm64 发行包 ELF：`aarch64`、`INTERP /lib/ld-linux-aarch64.so.1`、
  `NEEDED libc.so.6 / libm.so.6 / libgcc_s.so.1`、版本需求最高 `GLIBC_2.35`
  （`readelf -V` 的 `libm.so.6` 段）。
- 上游 release 的 `[profile.release]` 是 `panic=abort / opt-level=s / thin LTO / strip=true`，
  但产物仍 45MB —— 大头是 wasmtime + Cranelift 的代码生成后端，不是调试信息。
- 面板是纯静态资源（15MB），构建期只用 `include_str!` 嵌几份 CSS/图标，
  不需要 npm 参与；所以本包直接复用仓库里的 `desktop-tauri/ui`。
- 服务端只认 `--systemd-updater` / `--windows-updater` 两个参数，其它参数会被忽略
  **并直接启动网关** —— 所以状态脚本不拿 `--version` 探版本，读安装时写下的 `VERSION` 文件。
- 提供商插件是 `.wasm`（wasmtime 跑），与宿主架构无关，musl 构建照样能装。
