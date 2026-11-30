#!/usr/bin/env bash
# 把上游 Agent2API 交叉编译成 **静态 musl** 的 agent2api-server（aarch64 / x86_64）。
#
# 产物：dist/agent2api-server、dist/ui/、dist/VERSION
# 之后用 scripts/make_ipk.py 打成 OpenWrt 的 .ipk，或 scripts/install-on-router.sh 直接丢上路由器。
#
# 为什么要静态：官方发行包是 glibc 构建（readelf -V 要 GLIBC_2.35），OpenWrt 是
# musl；musl 目标默认 crt-static，链接完不依赖目标机的 libc 版本，跨 OpenWrt
# 版本最省心。代价是二进制大一点。
#
# 依赖：bash、git、curl、tar、perl、make、cargo/rustup（x86_64 Linux 宿主）。
# 工具链（musl.cc 的 aarch64-linux-musl-cross）脚本会自己下到 .build/ 里缓存。
#
# 用法：
#   ./scripts/build-musl-static.sh                       # 默认 aarch64 + v3.6.1
#   ./scripts/build-musl-static.sh --target x86_64
#   ./scripts/build-musl-static.sh --ref v3.6.1 --out dist --jobs 8
#   ./scripts/build-musl-static.sh --src ~/Agent2API     # 用本地已有源码

set -euo pipefail

TARGET=aarch64
REF=v3.6.1
OUT=dist
SRC=''
JOBS=$(nproc 2>/dev/null || echo 2)
MUSL_MIRROR=${MUSL_MIRROR:-https://musl.cc}
UPSTREAM=${UPSTREAM:-https://github.com/aimod-cc/Agent2API.git}

usage() {
	sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--target) TARGET=${2:?}; shift 2 ;;
		--ref) REF=${2:?}; shift 2 ;;
		--out) OUT=${2:?}; shift 2 ;;
		--src) SRC=${2:?}; shift 2 ;;
		--jobs) JOBS=${2:?}; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) echo "未知参数：$1" >&2; exit 1 ;;
	esac
done

case "$TARGET" in
	aarch64)
		TRIPLE=aarch64-unknown-linux-musl
		CC_PREFIX=aarch64-linux-musl
		TOOLCHAIN=aarch64-linux-musl-cross
		;;
	x86_64)
		TRIPLE=x86_64-unknown-linux-musl
		CC_PREFIX=x86_64-linux-musl
		TOOLCHAIN=x86_64-linux-musl-cross
		;;
	*)
		echo "只支持 --target aarch64 或 x86_64（wasmtime 的 Cranelift 没有 mips/armv7 后端）" >&2
		exit 1
		;;
esac

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-"$ROOT/.build"}
mkdir -p "$WORK"

if [ "$(uname -m)" != x86_64 ]; then
	echo "musl.cc 的工具链是 x86_64 宿主版本。在 arm64/macOS 上请用容器跑：" >&2
	echo "  docker run --rm --platform linux/amd64 -v \"$ROOT\":/w -w /w rust:1-bookworm bash -lc 'apt-get update && apt-get install -y perl && ./scripts/build-musl-static.sh'" >&2
	exit 1
fi

for tool in git curl tar make perl; do
	command -v "$tool" >/dev/null 2>&1 || { echo "缺少 $tool" >&2; exit 1; }
done
command -v cargo >/dev/null 2>&1 || { echo "缺少 cargo：装 rustup（https://rustup.rs）后重跑" >&2; exit 1; }
command -v rustup >/dev/null 2>&1 || { echo "缺少 rustup：本脚本用 rustup target add 装目标 std" >&2; exit 1; }

# ── 1. 交叉工具链（缓存）────────────────────────────────────
TC="$WORK/$TOOLCHAIN"
if [ ! -x "$TC/bin/$CC_PREFIX-gcc" ]; then
	echo "→ 下载 musl 交叉工具链 $TOOLCHAIN"
	curl -fL --retry 3 --retry-delay 2 -o "$WORK/$TOOLCHAIN.tgz" "$MUSL_MIRROR/$TOOLCHAIN.tgz"
	tar xzf "$WORK/$TOOLCHAIN.tgz" -C "$WORK"
	rm -f "$WORK/$TOOLCHAIN.tgz"
fi
CROSS="$TC/bin/$CC_PREFIX"
echo "→ 交叉工具链：$($CROSS-gcc -dumpmachine) / $($CROSS-gcc -dumpversion)"

# ── 2. 目标 std ─────────────────────────────────────────────
rustup target add "$TRIPLE" >/dev/null 2>&1 || true

# ── 3. 源码 ─────────────────────────────────────────────────
if [ -z "$SRC" ]; then
	SRC="$WORK/src"
	if [ ! -d "$SRC/.git" ]; then
		echo "→ 克隆 $UPSTREAM ($REF)"
		git clone --depth 1 --branch "$REF" "$UPSTREAM" "$SRC"
	else
		echo "→ 复用已有源码 $SRC"
	fi
fi
[ -f "$SRC/desktop-tauri/src-tauri/Cargo.toml" ] || {
	echo "$SRC 不像 Agent2API 仓库根（找不到 desktop-tauri/src-tauri/Cargo.toml）" >&2
	exit 1
}

# ── 4. 交叉编译 ─────────────────────────────────────────────
TRIPLE_TAG=$(echo "$TRIPLE" | tr 'a-z-' 'A-Z_')
export CARGO_HOME="$WORK/cargo"
export CARGO_TARGET_DIR="$WORK/target-$TARGET"
export CARGO_NET_GIT_FETCH_WITH_CLI=true
export "CARGO_TARGET_${TRIPLE_TAG}_LINKER=$CROSS-gcc"
export "CC_${TRIPLE_TAG}=$CROSS-gcc"
export "CXX_${TRIPLE_TAG}=$CROSS-g++"
export "AR_${TRIPLE_TAG}=$CROSS-ar"
export "RANLIB_${TRIPLE_TAG}=$CROSS-ranlib"
# 说明：不给 RUSTFLAGS。musl 目标默认 crt-static，rustc 自己会带 -static；
# 手动再拼一套 flags 反而容易和 cc-rs 的 C 编译参数打架。

echo "→ 编译 agent2api-server（$TRIPLE，-j$JOBS）"
cd "$SRC/desktop-tauri/src-tauri"
cargo build --release --locked -p agent2api-server --target "$TRIPLE" -j "$JOBS"

BIN="$CARGO_TARGET_DIR/$TRIPLE/release/agent2api-server"
[ -f "$BIN" ] || { echo "编译产物不存在：$BIN" >&2; exit 1; }

# ── 5. 归位 ─────────────────────────────────────────────────
echo "→ 产出到 $OUT/"
rm -rf "$OUT"
mkdir -p "$OUT"
cp "$BIN" "$OUT/agent2api-server"
cp -r "$SRC/desktop-tauri/ui" "$OUT/ui"
echo "${REF#v}" > "$OUT/VERSION"

# 已经是 strip 过的（profile.release.strip=true），这里只补一刀防止配置漂移
if [ -x "$CROSS-strip" ]; then
	"$CROSS-strip" --strip-all "$OUT/agent2api-server" 2>/dev/null || true
fi

size_bin=$(du -h "$OUT/agent2api-server" | awk '{print $1}')
size_ui=$(du -sh "$OUT/ui" | awk '{print $1}')
echo "✅ 完成：$OUT/agent2api-server（$size_bin）+ ui/（$size_ui）"
if command -v sha256sum >/dev/null 2>&1; then
	sha256sum "$OUT/agent2api-server"
elif command -v shasum >/dev/null 2>&1; then
	shasum -a 256 "$OUT/agent2api-server"
fi
