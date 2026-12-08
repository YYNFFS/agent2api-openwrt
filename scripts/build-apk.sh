#!/usr/bin/env bash
# Build a real .apk package (apk-tools 3, OpenWrt 24.10 / ImmortalWrt 25.x)
# for Agent2API from the official headless server tarball — no OpenWrt SDK,
# no cross toolchain.
#
# The upstream arm64 binary is dynamically linked against glibc
# (GLIBC_2.35, libm, libgcc_s) while OpenWrt ships musl. So we bundle a
# private glibc runtime into the package and rewrite the ELF interpreter
# and RPATH with patchelf. The result is self-contained.
#
# Usage:
#   ./scripts/build-apk.sh                          # aarch64_cortex-a53, latest
#   ./scripts/build-apk.sh --version 3.6.4
#   ./scripts/build-apk.sh --arch aarch64_generic --arch aarch64_cortex-a72
#   ./scripts/build-apk.sh --luci                   # also luci-app-agent2api
#   ./scripts/build-apk.sh --all                    # every aarch64 target + LuCI
#   ./scripts/build-apk.sh --from-local             # reuse ./_dl/pkg
#   APK_TOOL=/path/to/apk ./scripts/build-apk.sh    # use your own apk (needs mkpkg)
#
# Build host: aarch64 glibc Linux (Ubuntu 24.04 arm64 verified) — the bundled
# libc is taken from the host, so an older host yields a wider-compatible bundle.
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")/.." && pwd)
PKG_NAME=agent2api
PKG_VERSION=${PKG_VERSION:-3.6.4}
PKG_RELEASE=${PKG_RELEASE:-0}
LUCI_NAME=luci-app-agent2api
LUCI_VERSION=${LUCI_VERSION:-0.1.0}
GH_REPO=aimod-cc/Agent2API
WORK=${WORK:-$HERE/build}
OUT=${OUT:-$HERE/dist}
DL=$HERE/_dl
GLIBC_HOST_PATH=${GLIBC_HOST_PATH:-/usr/lib/aarch64-linux-gnu}

ARCHS=()
ALL=0
LUCI=0
FROM_LOCAL=0
while [ $# -gt 0 ]; do
	case "$1" in
	--arch)       ARCHS+=("$2"); shift 2 ;;
	--arch=*)     ARCHS+=("${1#*=}"); shift ;;
	--all)        ALL=1; shift ;;
	--luci)       LUCI=1; shift ;;
	--version)    PKG_VERSION=$2; shift 2 ;;
	--version=*)  PKG_VERSION=${1#*=}; shift ;;
	--release)    PKG_RELEASE=$2; shift 2 ;;
	--release=*)  PKG_RELEASE=${1#*=}; shift ;;
	--from-local) FROM_LOCAL=1; shift ;;
	--out)        OUT=$2; shift 2 ;;
	--out=*)      OUT=${1#*=}; shift ;;
	-h|--help)    sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	*)            echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

die() { echo "error: $*" >&2; exit 1; }

AARCH64_ARCHS=(aarch64_cortex-a53 aarch64_cortex-a72 aarch64_cortex-a76 aarch64_generic aarch64_armv8-a)

# ------------------------------------------------------------------- tool
# apk-tools 3 with the mkpkg applet. Distro apk usually lacks mkpkg, and
# Alpine's abuild produces v2 packages, so we build our own from source.
resolve_apk() {
	if [ -n "${APK_TOOL:-}" ]; then
		[ -x "$APK_TOOL" ] || die "APK_TOOL=$APK_TOOL is not executable"
		$APK_TOOL mkpkg 2>&1 | grep -q "required info field" || die "$APK_TOOL has no mkpkg applet"
		echo "$APK_TOOL"; return
	fi
	local cached=$HERE/_tool/apk-tools/src/build/src/apk
	if [ -x "$cached" ]; then echo "$cached"; return; fi
	if command -v apk >/dev/null 2>&1 && apk mkpkg 2>&1 | grep -q "required info field"; then
		command -v apk; return
	fi
	echo "== building apk-tools 3.0.5 (mkpkg) from source" >&2
	"$HERE/scripts/get-mkpkg.sh" >&2
	echo "$cached"
}

# -------------------------------------------------------------- upstream
download_upstream() {
	local tgz=$DL/agent2api-server-linux-arm64.tar.gz
	local url="https://github.com/$GH_REPO/releases/download/v${PKG_VERSION}/agent2api-server-linux-arm64.tar.gz"

	if [ "$FROM_LOCAL" = 1 ] && [ -s "$DL/pkg/agent2api-server" ]; then
		echo "== upstream: local $DL/pkg"
		return 0
	fi
	mkdir -p "$DL"

	local ok=0
	if [ -s "$tgz" ] && tar -tzf "$tgz" >/dev/null 2>&1; then
		ok=1
		echo "== upstream: cached $tgz"
	else
		for base in "$url" "https://gh-proxy.com/$url" "https://ghproxy.net/$url"; do
			echo "== downloading $base"
			if curl -fL --retry 2 --connect-timeout 20 --max-time 900 -o "$tgz.part" "$base"; then
				mv "$tgz.part" "$tgz"; ok=1; break
			fi
			rm -f "$tgz.part"
		done
	fi
	[ "$ok" = 1 ] || die "cannot download upstream v$PKG_VERSION"

	# independent checksum verification against the published .sha256
	local want got
	want=$(curl -fsSL --retry 2 --max-time 60 "$url.sha256" 2>/dev/null | awk '{print $1}')
	got=$(sha256sum "$tgz" | awk '{print $1}')
	if [ -n "$want" ]; then
		[ "$want" = "$got" ] || die "sha256 mismatch: want=$want got=$got"
		echo "   sha256 $got OK"
	else
		echo "   !! upstream .sha256 unavailable, local hash: $got"
	fi

	rm -rf "$DL/pkg" && mkdir -p "$DL/pkg"
	tar -xzf "$tgz" -C "$DL/pkg"
	[ -s "$DL/pkg/agent2api-server" ] || die "no agent2api-server in tarball"
	[ -d "$DL/pkg/ui" ] || die "no ui/ in tarball"
}

# ----------------------------------------------------------------- glibc
GLIBC_LIBS=(
	ld-linux-aarch64.so.1
	libc.so.6
	libm.so.6
	libgcc_s.so.1
	libnss_dns.so.2
	libnss_files.so.2
	libresolv.so.2
)

stage_glibc() { # $1 = staging root
	local dst=$1/usr/lib/agent2api/glibc
	mkdir -p "$dst"
	local f p
	for f in "${GLIBC_LIBS[@]}"; do
		p=$(readlink -f "$GLIBC_HOST_PATH/$f" 2>/dev/null || true)
		[ -n "$p" ] && [ -f "$p" ] || die "glibc lib not found: $GLIBC_HOST_PATH/$f (set GLIBC_HOST_PATH)"
		cp -L "$p" "$dst/$f"
	done
	chmod 0755 "$dst"/*
}

# ---------------------------------------------------------------- binary
stage_binary() { # $1 = staging root
	local bin=$DL/pkg/agent2api-server
	[ -s "$bin" ] || die "binary not found: $bin"
	local dst=$1/usr/bin/agent2api-server
	install -D -m0755 "$bin" "$dst"

	local prefix=/usr/lib/agent2api/glibc
	patchelf --set-interpreter "$prefix/ld-linux-aarch64.so.1" "$dst"
	patchelf --set-rpath "$prefix" "$dst"
	[ "$(patchelf --print-interpreter "$dst")" = "$prefix/ld-linux-aarch64.so.1" ] || die "patchelf interpreter failed"
	[ "$(patchelf --print-rpath "$dst")" = "$prefix" ] || die "patchelf rpath failed"
	echo "   interpreter=$prefix/ld-linux-aarch64.so.1 rpath=$prefix"
}

stage_ui() { # $1 = staging root
	install -d "$1/usr/share/agent2api"
	cp -a "$DL/pkg/ui" "$1/usr/share/agent2api/ui"
	# upstream ships a few helper scripts next to the binary; keep them out
	rm -rf "$1/usr/share/agent2api/ui/.DS_Store" 2>/dev/null || true
}

stage_files() { # $1 = staging root
	install -D -m0755 "$HERE/packages/agent2api/files/etc/init.d/agent2api" "$1/etc/init.d/agent2api"
	install -D -m0644 "$HERE/packages/agent2api/files/etc/config/agent2api" "$1/etc/config/agent2api"
	install -D -m0755 "$HERE/packages/agent2api/files/usr/lib/agent2api/run.sh" "$1/usr/lib/agent2api/run.sh"
	install -d -m0755 "$1/etc/agent2api"
}

normalize_modes() { # $1 = staging root
	find "$1" -type d -exec chmod 0755 {} +
	find "$1" -type f ! -name 'agent2api-server' -exec chmod 0644 {} +
	chmod 0755 "$1/usr/bin/agent2api-server" "$1/etc/init.d/agent2api" "$1/usr/lib/agent2api/run.sh"
	chmod 0755 "$1/usr/lib/agent2api/glibc"/*
}

# ------------------------------------------------------------- packaging
script_post_install() { # $1 = path
	cat > "$1" <<'EOF'
#!/bin/sh
# apk passes the new version as $1
if [ -n "$IPKG_INSTROOT" ]; then exit 0; fi

mkdir -p /overlay/agent2api /tmp/log 2>/dev/null
chmod 700 /overlay/agent2api 2>/dev/null

/etc/init.d/agent2api enable >/dev/null 2>&1
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null

if /etc/init.d/agent2api running >/dev/null 2>&1; then
	/etc/init.d/agent2api restart >/dev/null 2>&1
else
	/etc/init.d/agent2api start >/dev/null 2>&1
fi

echo ""
lanip=$(uci -q get network.lan.ipaddr); lanip=${lanip%%/*}
echo "agent2api installed. Panel: http://${lanip:-<router-ip>}:$(uci -q get agent2api.main.port || echo 3065)/"
echo "First visit registers the admin account; create a gateway key afterwards."
echo ""
exit 0
EOF
	chmod 0755 "$1"
}

script_pre_deinstall() { # $1 = path
	cat > "$1" <<'EOF'
#!/bin/sh
if [ -n "$IPKG_INSTROOT" ]; then exit 0; fi
/etc/init.d/agent2api stop >/dev/null 2>&1
/etc/init.d/agent2api disable >/dev/null 2>&1
exit 0
EOF
	chmod 0755 "$1"
}

apk_one() { # $1 arch $2 staging root $3 name $4 version $5 arch-field
	local apk=$1 stage=$2 name=$3 ver=$4 archf=$5
	local out=$OUT/${name}_${ver}_${archf}.apk
	mkdir -p "$OUT"

	local args=(mkpkg --xattrs=no
		-I "name:$name"
		-I "version:$ver"
		-I "arch:$archf"
		-I "origin:$name"
		-I "license:AGPL-3.0-only"
		-I "url:https://github.com/aimod-cc/Agent2API"
		-I "maintainer:Agent2API OpenWrt port"
		-I "description:AI routing gateway with Agent client takeover (headless server)"
		-I "depends:ca-bundle"
		-I "provider-priority:0"
		-F "$stage"
		-o "$out")

	[ -f "$WORK/scripts/post-install" ] && [ "$name" = "$PKG_NAME" ] && \
		args+=(-s "post-install:$WORK/scripts/post-install")
	[ -f "$WORK/scripts/pre-deinstall" ] && [ "$name" = "$PKG_NAME" ] && \
		args+=(-s "pre-deinstall:$WORK/scripts/pre-deinstall")

	"$APK" "${args[@]}"
	( cd "$OUT" && sha256sum "${out##*/}" > "${out##*/}.sha256" )
	echo "== $out ($(du -h "$out" | cut -f1))"
}

stage_agent2api() { # $1 = arch
	local arch=$1 stage=$WORK/apk/$1
	rm -rf "$stage"; mkdir -p "$stage"

	stage_binary "$stage"
	stage_glibc  "$stage"
	stage_ui     "$stage"
	stage_files  "$stage"
	normalize_modes "$stage"

	apk_one "$arch" "$stage" "$PKG_NAME" "${PKG_VERSION}-r${PKG_RELEASE}" "$arch"
	# keep the staged tree for inspection / repacking
}

build_luci() {
	local stage=$WORK/luci
	rm -rf "$stage"; mkdir -p "$stage"
	cp -a "$HERE/packages/luci-app-agent2api/root/." "$stage/"
	mkdir -p "$stage/www"
	cp -a "$HERE/packages/luci-app-agent2api/htdocs/." "$stage/www/"
	find "$stage" -type d -exec chmod 0755 {} +
	find "$stage" -type f -exec chmod 0644 {} +

	local out=$OUT/${LUCI_NAME}_${LUCI_VERSION}-r0_noarch.apk
	mkdir -p "$OUT"
	"$APK" mkpkg --xattrs=no \
		-I "name:$LUCI_NAME" \
		-I "version:${LUCI_VERSION}-r0" \
		-I "arch:noarch" \
		-I "origin:$LUCI_NAME" \
		-I "license:Apache-2.0" \
		-I "url:https://github.com/aimod-cc/Agent2API" \
		-I "maintainer:Agent2API OpenWrt port" \
		-I "description:LuCI pages for Agent2API (status / settings / log)" \
		-I "depends:luci-base" \
		-I "depends:agent2api" \
		-F "$stage" -o "$out"
	( cd "$OUT" && sha256sum "${out##*/}" > "${out##*/}.sha256" )
	echo "== $out ($(du -h "$out" | cut -f1))"
}

# ------------------------------------------------------------------- main
main() {
	if [ "$ALL" = 1 ]; then ARCHS=("${AARCH64_ARCHS[@]}"); LUCI=1; fi
	[ ${#ARCHS[@]} -gt 0 ] || ARCHS=(aarch64_cortex-a53)

	command -v patchelf >/dev/null 2>&1 || die "patchelf missing (apt-get install patchelf)"
	mkdir -p "$WORK" "$OUT"

	APK=$(resolve_apk)
	echo "== apk tool: $APK"
	download_upstream

	mkdir -p "$WORK/scripts"
	script_post_install "$WORK/scripts/post-install"
	script_pre_deinstall "$WORK/scripts/pre-deinstall"

	local a
	for a in "${ARCHS[@]}"; do
		case "$a" in
		aarch64_*|armv8*) ;;
		*) echo "!! $a skipped: upstream only ships arm64 / amd64 server binaries" >&2; continue ;;
		esac
		echo "== staging $a"
		stage_agent2api "$a"
	done

	[ "$LUCI" = 1 ] && build_luci

	echo
	echo "done: $(ls -1 "$OUT"/*.apk 2>/dev/null | wc -l) package(s) in $OUT"
	ls -1 "$OUT"/*.apk 2>/dev/null || true
}

main "$@"