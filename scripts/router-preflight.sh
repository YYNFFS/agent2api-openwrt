#!/bin/sh
# 在 OpenWrt 路由器上跑：判断这台机器能不能装 Agent2API，给出该用哪个 ipk。
#   sh router-preflight.sh
# 只读，不改任何配置。

MODEL=$(cat /tmp/sysinfo/model 2>/dev/null)
[ -n "$MODEL" ] || MODEL=$(grep -m1 'model' /proc/cpuinfo 2>/dev/null | cut -d: -f2-)
[ -n "$MODEL" ] || MODEL=unknown
MACHINE=$(uname -m)
REL=$(sed -n "s/^DISTRIB_DESCRIPTION='\(.*\)'/\1/p" /etc/openwrt_release 2>/dev/null)
[ -n "$REL" ] || REL=$(uname -sr)

MEM_TOTAL_KB=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
MEM_AVAIL_KB=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo 2>/dev/null)
OVERLAY_FREE_KB=$(df -k /overlay 2>/dev/null | awk 'NR==2{print $4}')
OVERLAY_TOTAL_KB=$(df -k /overlay 2>/dev/null | awk 'NR==2{print $2}')
SWAP_KB=$(awk '/^SwapTotal:/{print $2}' /proc/meminfo 2>/dev/null)
OPKG_ARCH=$(opkg print-architecture 2>/dev/null | awk '$1=="arch"{print $2}' | head -1)

echo "设备     : $MODEL"
echo "系统     : $REL"
echo "内核架构 : $MACHINE"
echo "内存     : $(( ${MEM_TOTAL_KB:-0} / 1024 )) MiB（可用 $(( ${MEM_AVAIL_KB:-0} / 1024 )) MiB，swap $(( ${SWAP_KB:-0} / 1024 )) MiB）"
echo "overlay  : 共 $(( ${OVERLAY_TOTAL_KB:-0} / 1024 )) MiB，可用 $(( ${OVERLAY_FREE_KB:-0} / 1024 )) MiB"
echo "opkg 架构: ${OPKG_ARCH:-未知}"
echo

case "$MACHINE" in
	aarch64|arm64) ARCH=aarch64_cortex-a53 ;;
	x86_64) ARCH=x86_64 ;;
	*) ARCH='' ;;
esac
if [ -z "$ARCH" ]; then
	echo "结论：$MACHINE 不在支持范围（网关内置 wasmtime，只有 aarch64 / x86_64 后端）"
	exit 1
fi
echo "推荐 ipk 架构串：$ARCH"

FREE=${OVERLAY_FREE_KB:-0}
# 安装后未压缩约 60MB；UBIFS 会压缩二进制（45MB 文本大概压到 15~18MB），
# 面板 15MB 里多是已压过的图片，压不动。
if [ "$FREE" -ge 46000 ]; then
	echo "空间：够（可用 $((FREE/1024)) MiB，装完预计占 30~35 MiB 实际闪存）"
elif [ "$FREE" -ge 30000 ]; then
	echo "空间：偏紧（可用 $((FREE/1024)) MiB）—— 装完剩不了多少，升级前先清 /overlay"
else
	echo "空间：不够（可用 $((FREE/1024)) MiB）—— 建议用 SDK 把包编进固件（走 squashfs），或换 256MB 闪存版本"
fi

if [ "${SWAP_KB:-0}" -lt 65536 ] 2>/dev/null; then
	echo "内存：256MB 机型建议开 zram：opkg update && opkg install zram-swap"
fi
if [ "${MEM_TOTAL_KB:-0}" -lt 200000 ] 2>/dev/null; then
	echo "警告：内存 < 200MiB，网关常驻可能被 OOM 杀掉"
fi
if netstat -ltn 2>/dev/null | grep -q ':3065 '; then
	echo "端口：3065 已被占用，装完改 UCI 里的 port"
fi
