#!/usr/bin/env bash
# Fetch and build apk-tools 3.x with the `mkpkg` applet into ./_tool.
# Distro packages (and Alpine's abuild) don't give you mkpkg, and OpenWrt
# 24.10+/25.x only accepts apk-tools 3 packages, so we build it ourselves.
#
# Needs: gcc/clang, meson, ninja, pkg-config, openssl + zstd + zlib headers.
#   Debian/Ubuntu: apt-get install build-essential meson ninja-build \
#                    pkg-config libssl-dev libzstd-dev zlib1g-dev
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
VERSION=${APK_TOOLS_VERSION:-3.0.5}
PREFIX=$HERE/_tool/apk-tools
SRC=$PREFIX/src
BIN=$SRC/build/src/apk

if [ -x "$BIN" ]; then echo "$BIN"; exit 0; fi

for t in meson ninja pkg-config; do
	command -v "$t" >/dev/null 2>&1 || { echo "missing build tool: $t" >&2; exit 1; }
done

mkdir -p "$PREFIX"
if [ ! -d "$SRC" ]; then
	echo "== fetching apk-tools $VERSION" >&2
	for url in \
		"https://gitlab.alpinelinux.org/alpine/apk-tools/-/archive/v$VERSION/apk-tools-v$VERSION.tar.gz" \
		"https://github.com/alpinelinux/apk-tools/archive/refs/tags/v$VERSION.tar.gz"
	do
		if curl -fL --retry 2 --connect-timeout 20 -o "$PREFIX/src.tar.gz" "$url"; then break; fi
	done
	tar -xzf "$PREFIX/src.tar.gz" -C "$PREFIX"
	mv "$PREFIX/apk-tools-v$VERSION" "$SRC" 2>/dev/null || \
		mv "$PREFIX"/apk-tools-*[0-9] "$SRC" 2>/dev/null || true
	[ -d "$SRC" ] || { echo "unpack failed" >&2; exit 1; }
fi

echo "== building apk-tools $VERSION" >&2
cd "$SRC"
rm -rf build
meson setup build --prefix=/usr --buildtype=release \
	-Ddocs=disabled -Dpython=disabled -Dlua=disabled -Dhelp=disabled -Dtests=disabled >/dev/null
ninja -C build >/dev/null
[ -x "$BIN" ] || { echo "build failed" >&2; exit 1; }
echo "$BIN"