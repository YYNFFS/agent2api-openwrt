#!/bin/sh
# 在路由器上直接把 Agent2API 铺开（不走 opkg）。适合先试跑、或懒得编 ipk 的场景。
#
# 用法（在路由器上执行）：
#   1) 电脑上先编好静态二进制：scripts/build-musl-static.sh --target aarch64
#   2) 把 dist/ 和整个 openwrt-agent2api/ 目录 scp 到路由器 /tmp
#   3) ssh 进路由器：sh /tmp/openwrt-agent2api/scripts/install-on-router.sh \
#        --dist /tmp/dist
#
# 参数：
#   --dist DIR    放 agent2api-server 与 ui/ 的目录（默认 ./dist）
#   --files DIR   包内脚本目录（默认脚本上两级 agent2api/files）
#   --no-start    只铺文件，不启动服务

set -e

DIST=''
FILES=''
START=1

while [ $# -gt 0 ]; do
	case "$1" in
		--dist) DIST=$2; shift 2 ;;
		--files) FILES=$2; shift 2 ;;
		--no-start) START=0; shift ;;
		-h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) echo "未知参数：$1" >&2; exit 1 ;;
	esac
done

HERE=$(cd "$(dirname "$0")" && pwd)
[ -n "$DIST" ] || DIST="$HERE/../dist"
[ -n "$FILES" ] || FILES="$HERE/../agent2api/files"

[ "$(id -u)" = 0 ] || { echo "需要 root：ssh 进路由器后用 root 跑" >&2; exit 1; }

BIN="$DIST/agent2api-server"
[ -f "$BIN" ] || { echo "找不到 $BIN" >&2; exit 1; }
[ -d "$DIST/ui" ] || { echo "找不到 $DIST/ui" >&2; exit 1; }
[ -f "$FILES/agent2api.init" ] || { echo "找不到 $FILES/agent2api.init" >&2; exit 1; }

MACHINE=$(uname -m)
case "$MACHINE" in
	aarch64|arm64) WANT=aarch64 ;;
	x86_64) WANT=x86_64 ;;
	*) echo "本机架构 $MACHINE 不在支持范围（只有 aarch64 / x86_64）" >&2; exit 1 ;;
esac
echo "→ 本机架构 $MACHINE（预期 $WANT 的二进制）"

# 体积检查：装完约 60MB
AVAIL_KB=$(df -k /overlay 2>/dev/null | awk 'NR==2{print $4}')
if [ -n "$AVAIL_KB" ] && [ "$AVAIL_KB" -lt 90000 ] 2>/dev/null; then
	echo "⚠️  /overlay 可用 ${AVAIL_KB}kB，装完大约要 60MB —— 先腾空间或改用 U 盘 extroot" >&2
fi

# 停掉旧实例（存在才停）
if [ -x /etc/init.d/agent2api ]; then
	echo "→ 停止已有服务"
	/etc/init.d/agent2api stop 2>/dev/null || true
fi

echo "→ 安装程序到 /usr/bin"
mkdir -p /usr/bin /usr/share/agent2api /usr/libexec/agent2api
cp -f "$BIN" /usr/bin/agent2api-server
chmod 755 /usr/bin/agent2api-server

echo "→ 安装面板到 /usr/share/agent2api/ui"
rm -rf /usr/share/agent2api/ui
cp -r "$DIST/ui" /usr/share/agent2api/ui
if [ -f "$DIST/VERSION" ]; then
	cp -f "$DIST/VERSION" /usr/share/agent2api/VERSION
else
	echo unknown > /usr/share/agent2api/VERSION
fi
chmod 644 /usr/share/agent2api/VERSION
chmod -R u+rwX,go+rX /usr/share/agent2api/ui

echo "→ 安装启动脚本与配置"
mkdir -p /etc/init.d /etc/config
cp -f "$FILES/agent2api.init" /etc/init.d/agent2api
chmod 755 /etc/init.d/agent2api
if [ -f /etc/config/agent2api ]; then
	echo "   /etc/config/agent2api 已存在，保留原配置"
	cp -f "$FILES/agent2api.config" /etc/config/agent2api.new
else
	cp -f "$FILES/agent2api.config" /etc/config/agent2api
	chmod 600 /etc/config/agent2api
fi
cp -f "$FILES/status" /usr/libexec/agent2api/status
cp -f "$FILES/postinst" /usr/libexec/agent2api/postinst
cp -f "$FILES/prerm" /usr/libexec/agent2api/prerm
chmod 755 /usr/libexec/agent2api/*

echo "→ 建账号与数据目录"
IPKG_INSTROOT= /bin/sh /usr/libexec/agent2api/postinst || true

# uci-defaults 已经由 postinst 代劳；把标记删掉避免开机再跑一遍
rm -f /etc/uci-defaults/90-agent2api

if [ "$START" = 1 ]; then
	echo "→ 启动服务"
	/etc/init.d/agent2api restart
	sleep 3
	if /usr/libexec/agent2api/status | grep -q '"running":1'; then
		PORT=$(uci -q get agent2api.main.port || echo 3065)
		echo "✅ 跑起来了：http://$(uci -q get network.lan.ipaddr || echo 192.168.1.1):${PORT:-3065}/"
		echo "   首次打开先注册管理员，再到「网关 Key」页创建第一把 Key。"
	else
		echo "⚠️  进程没起来，看日志：logread -e agent2api | tail -30" >&2
	fi
else
	echo "✅ 文件已就位（未启动）：/etc/init.d/agent2api start"
fi
