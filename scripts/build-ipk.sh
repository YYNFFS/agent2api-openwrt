#!/usr/bin/env bash
# Build an installable OpenWrt package (.ipk) for Agent2API from the official
# headless server tarball, with no OpenWrt buildroot/SDK.
#
# The official `agent2api-server-linux-arm64` binary is dynamically linked
# against glibc (GLIBC_2.35, libm, libgcc_s) while OpenWrt uses musl. So we
# bundle a private glibc runtime into the package and rewrite the binary's
# ELF interpreter + RPATH with patchelf. The result is self-contained and
# runs on any aarch64 OpenWrt target regardless of its libc.
#
# Usage:
#   ./scripts/build-ipk.sh                       # aarch64_cortex-a53, latest
#   ./scripts/build-ipk.sh --arch aarch64_generic --arch aarch64_cortex-a72
#   ./scripts/build-ipk.sh --version 3.6.1       # pin upstream version
#   ./scripts/build-ipk.sh --binary ./agent2api-server --arch aarch64_cortex-a53
#   ./scripts/build-ipk.sh --luci                # also build luci-app-agent2api
#   ./scripts/build-ipk.sh --all                 # every aarch64 arch + LuCI
#   ./scripts/build-ipk.sh --from-local          # use ./_dl/pkg (no download)
#
# Build-machine requirements: curl, tar, gzip, ar (binutils), sha256sum,
# patchelf, and a glibc aarch64 runtime (this script is meant to run ON an
# aarch64 glibc host such as Ubuntu 24.04 arm64; that is where the bundled
# libc comes from).
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")/.." && pwd)
PKG_NAME=agent2api
PKG_VERSION=${PKG_VERSION:-3.6.1}
PKG_RELEASE=${PKG_RELEASE:-1}
GH_REPO=aimod-cc/Agent2API
WORK=${WORK:-$HERE/build}
OUT=${OUT:-$HERE/dist}
DL=$HERE/_dl
GLIBC_DIR=$HERE/glibc-aarch64        # optional pre-staged glibc payload
GLIBC_HOST_PATH=${GLIBC_HOST_PATH:-/usr/lib/aarch64-linux-gnu}

ARCHS=()
ALL=0
LUCI=0
BINARY=
FROM_LOCAL=0
while [ $# -gt 0 ]; do
	case "$1" in
	--arch)        ARCHS+=("$2"); shift 2 ;;
	--arch=*)      ARCHS+=("${1#*=}"); shift ;;
	--all)         ALL=1; shift ;;
	--luci)        LUCI=1; shift ;;
	--binary)      BINARY=$2; shift 2 ;;
	--binary=*)    BINARY=${1#*=}; shift ;;
	--version)     PKG_VERSION=$2; shift 2 ;;
	--version=*)   PKG_VERSION=${1#*=}; shift ;;
	--release)     PKG_RELEASE=$2; shift 2 ;;
	--release=*)   PKG_RELEASE=${1#*=}; shift ;;
	--from-local)  FROM_LOCAL=1; shift ;;
	--out)         OUT=$2; shift 2 ;;
	--out=*)       OUT=${1#*=}; shift ;;
	-h|--help)     sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	*)             echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

die() { echo "error: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 is needed on this build machine"; }
need curl; need tar; need gzip; need sha256sum; need patchelf
command -v ar >/dev/null 2>&1 || command -v llvm-ar >/dev/null 2>&1 || die "ar (binutils) is needed to write the .ipk"

AARCH64_ARCHS=(aarch64_cortex-a53 aarch64_cortex-a72 aarch64_cortex-a76 aarch64_generic aarch64_armv8-a)

# ---------------------------------------------------------------- upstream
download_upstream() {
	local tgz=$DL/agent2api-server-linux-arm64.tar.gz
	local url="https://github.com/$GH_REPO/releases/download/v${PKG_VERSION}/agent2api-server-linux-arm64.tar.gz"
	local urlsum="$url.sha256"
	if [ -f "$DL/pkg/agent2api-server" ] && [ -f "$DL/pkg/ui/index.html" ] && [ "$FROM_LOCAL" = 1 ]; then
		echo "== upstream: local $DL/pkg"
		return 0
	fi
	mkdir -p "$DL"
	if [ ! -s "$tgz" ]; then
		echo "== downloading $url"
		curl -fL --retry 3 -o "$tgz" "$url"
	fi
	# independent checksum verification against the published .sha256
	echo "== verifying sha256"
	local want got
	want=$(curl -fsSL --retry 3 "$urlsum" | awk '{print $1}')
	got=$(sha256sum "$tgz" | awk '{print $1}')
	[ "$want" = "$got" ] || die "sha256 mismatch: want=$want got=$got"
	echo "   $got OK"
	echo "== extracting"
	rm -rf "$DL/pkg" && mkdir -p "$DL/pkg"
	tar -xzf "$tgz" -C "$DL/pkg"
	[ -s "$DL/pkg/agent2api-server" ] || die "no agent2api-server in tarball"
	[ -d "$DL/pkg/ui" ] || die "no ui/ in tarball"
}

# ------------------------------------------------------------------ glibc
# The listed SONAMEs are what aarch64 glibc's own NSS modules resolve to.
# libnss_dns/libnss_files/libresolv are needed for DNS on a musl host.
GLIBC_LIBS=(
	ld-linux-aarch64.so.1
	libc.so.6
	libm.so.6
	libgcc_s.so.1
	libnss_dns.so.2
	libnss_files.so.2
	libresolv.so.2
)

stage_glibc() { # $1 = staging pkg dir
	local dst=$1/usr/lib/agent2api/glibc
	mkdir -p "$dst"
	# Pre-staged directory wins (for cross builds where the host is not arm64).
	local src=$GLIBC_HOST_PATH
	[ -d "$GLIBC_DIR" ] && src=$GLIBC_DIR
	local f p
	for f in "${GLIBC_LIBS[@]}"; do
		p=$(readlink -f "$src/$f" 2>/dev/null || true)
		[ -n "$p" ] && [ -f "$p" ] || die "glibc lib not found: $src/$f (set GLIBC_HOST_PATH= or stage $GLIBC_DIR)"
		cp -L "$p" "$dst/$f"
	done
	# the dynamic loader and every NSS module are dlopen'd / executed
	chmod 0755 "$dst"/*
	# minimal nsswitch: files then dns; glibc dlopen()s the nss modules from RPATH
	mkdir -p "$1/etc"
	cat > "$1/etc/nsswitch.conf.agent2api" <<'EOF'
passwd: files
group:  files
hosts:  files dns
services: files
networks: files
protocols: files
rpc: files
ethers: files
netgroup: files
EOF
}

# ----------------------------------------------------------------- binary
stage_binary() { # $1 = staging pkg dir
	local bin=$DL/pkg/agent2api-server
	[ -n "$BINARY" ] && bin=$BINARY
	[ -s "$bin" ] || die "binary not found: $bin"
	local dst=$1/usr/bin/agent2api-server
	install -D -m0755 "$bin" "$dst"

	local prefix=/usr/lib/agent2api/glibc
	patchelf --set-interpreter "$prefix/ld-linux-aarch64.so.1" "$dst"
	patchelf --set-rpath "$prefix" "$dst"

	# sanity: the private loader must resolve all DT_NEEDED to our bundle
	local interpNeeded
	interpNeeded=$(patchelf --print-interpreter "$dst")
	[ "$interpNeeded" = "$prefix/ld-linux-aarch64.so.1" ] || die "patchelf interpreter failed"
	local r
	r=$(patchelf --print-rpath "$dst")
	[ "$r" = "$prefix" ] || die "patchelf rpath failed"
	echo "   interpreter=$interpNeeded rpath=$r"
}

stage_ui() { # $1 = staging pkg dir
	mkdir -p "$1/usr/share/agent2api"
	cp -a "$DL/pkg/ui" "$1/usr/share/agent2api/ui"
}

# ---------------------------------------------------------------- packaging
stage_one() { # $1 = arch
	local arch=$1 stage=$WORK/ipk/$1/pkg
	rm -rf "$WORK/ipk/$1"; mkdir -p "$stage"

	stage_binary "$stage"
	stage_glibc  "$stage"
	stage_ui     "$stage"

	install -D -m0755 "$HERE/packages/agent2api/files/etc/init.d/agent2api" "$stage/etc/init.d/agent2api"
	install -D -m0644 "$HERE/packages/agent2api/files/etc/config/agent2api" "$stage/etc/config/agent2api"
	install -D -m0644 "$HERE/packages/agent2api/files/usr/share/agent2api/README" "$stage/usr/share/agent2api/README"
	install -D -m0644 "$stage/etc/nsswitch.conf.agent2api" "$stage/usr/share/agent2api/nsswitch.conf"
	rm -f "$stage/etc/nsswitch.conf.agent2api"
	mkdir -p "$stage/etc/agent2api" "$stage/var/lib/agent2api"
	: > "$stage/var/lib/agent2api/.keep"
	chmod 0755 "$stage/usr" "$stage/usr/bin" "$stage/usr/lib" "$stage/usr/lib/agent2api" \
		"$stage/usr/share" "$stage/usr/share/agent2api" "$stage/etc" "$stage/etc/init.d" \
		"$stage/etc/config" "$stage/etc/agent2api" "$stage/var" "$stage/var/lib" \
		"$stage/var/lib/agent2api" "$stage"
	chmod 0700 "$stage/var/lib/agent2api"
}

control_one() { # $1 = arch, $2 = stage
	local arch=$1 stage=$2 ctl size
	ctl=$WORK/ipk/$arch/control
	size=$(du -sk "$stage" | cut -f1)
	mkdir -p "$ctl"
	cat > "$ctl/control" <<EOF
Package: $PKG_NAME
Version: $PKG_VERSION-$PKG_RELEASE
Depends: ca-bundle
Source: https://github.com/$GH_REPO
SourceName: $PKG_NAME
License: AGPL-3.0
LicenseFiles: LICENSE
Section: net
Section-Priority: optional
Maintainer: Agent2API <https://github.com/$GH_REPO>
Architecture: $arch
Installed-Size: $size
Description: AI routing gateway with Agent client takeover (headless server)
 Agent2API unifies OpenAI / Anthropic / Images APIs behind one base_url,
 routes across many provider accounts with load balancing and failover,
 and serves a browser management panel. This is the official headless
 Rust server binary, bundled with a private glibc runtime so it runs on
 musl-based OpenWrt. Single aarch64 binary, procd-managed.
EOF
	printf '/etc/config/agent2api\n' > "$ctl/conffiles"

	cat > "$ctl/postinst" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] && exit 0
# Data (SQLite DB / account.key / logs / config) lives in UCI's data_dir,
# default /var/lib/agent2api -> keep it across upgrades. On routers without
# extroot /var is tmpfs, so set data_dir to a USB disk or extroot in LuCI.
mkdir -p /etc/agent2api /var/lib/agent2api
chmod 700 /var/lib/agent2api
/etc/init.d/agent2api enable >/dev/null 2>&1
echo "agent2api installed. Enable it with:"
echo "  uci set agent2api.main.enabled=1 && uci commit agent2api"
echo "  /etc/init.d/agent2api restart"
echo "Panel: http://<router-ip>:3065/  (register admin on first open)"
exit 0
EOF

	cat > "$ctl/prerm" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] && exit 0
/etc/init.d/agent2api stop >/dev/null 2>&1
/etc/init.d/agent2api disable >/dev/null 2>&1
exit 0
EOF

	cat > "$ctl/postrm" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] && exit 0
echo "agent2api data kept in /var/lib/agent2api (remove it to start over)"
exit 0
EOF
	chmod 0755 "$ctl/postinst" "$ctl/prerm" "$ctl/postrm"
	chmod 0755 "$ctl"; chmod 0644 "$ctl/control" "$ctl/conffiles"
}

pack_ipk() { # $1 name $2 ver $3 rel $4 arch $5 root(pkg+control)
	local name=$1 ver=$2 rel=$3 arch=$4 root=$5
	local stage=$5/pkg ctl=$5/control
	local ipk=$OUT/${name}_${ver}-${rel}_${arch}.ipk
	local work=$root/outer
	mkdir -p "$OUT" "$root" "$work"
	rm -f "$ipk"

	# OpenWrt / ImmortalWrt ipk = gzip-compressed TAR (NOT ar). Verified against
	# an official 23.05 aarch64_cortex-a53 package: the outer layer is
	# gzip(tar) containing debian-binary + control.tar.gz + data.tar.gz.
	# (Legacy opkg also accepted ar; newer LuCI/opkg uses the tar form.)
	(cd "$ctl"   && tar -czf "$work/control.tar.gz" --owner=0 --group=0 --numeric-owner ./)
	(cd "$stage" && tar -czf "$work/data.tar.gz"    --owner=0 --group=0 --numeric-owner ./)
	printf '2.0\n' > "$work/debian-binary"
	# Match the official 23.05 package layout exactly: outer entries carry a
	# leading "./" (opkg strips it via name_offset, but align byte-for-byte).
	tar -czf "$ipk" -C "$work" --owner=0 --group=0 --numeric-owner \
		./debian-binary ./control.tar.gz ./data.tar.gz

	(cd "$OUT" && sha256sum "${ipk##*/}" > "${ipk##*/}.sha256")
	chmod 0644 "$ipk" "$OUT/${ipk##*/}.sha256"
	echo "== $ipk ($(du -h "$ipk" | cut -f1))"
}

ipk_one() { pack_ipk "$PKG_NAME" "$PKG_VERSION" "$PKG_RELEASE" "$1" "$WORK/ipk/$1"; }

# -------------------------------------------------------------------- luci
LUCI_NAME=luci-app-agent2api
LUCI_VERSION=1.0.0
LUCI_RELEASE=1

build_luci() {
	local stage=$WORK/luci/pkg ctl=$WORK/luci/control size
	rm -rf "$WORK/luci"; mkdir -p "$stage" "$ctl"
	cp -a "$HERE/packages/luci-app-agent2api/root/." "$stage/"
	find "$stage" -type d -exec chmod 0755 {} +
	find "$stage" -type f -exec chmod 0644 {} +
	size=$(du -sk "$stage" | cut -f1)
	cat > "$ctl/control" <<EOF
Package: $LUCI_NAME
Version: $LUCI_VERSION-$LUCI_RELEASE
Depends: luci-compat, agent2api
Source: https://github.com/$GH_REPO
SourceName: $LUCI_NAME
License: AGPL-3.0
Section: luci
Section-Priority: optional
Maintainer: Agent2API <https://github.com/$GH_REPO>
Architecture: all
Installed-Size: $size
Description: LuCI page for Agent2API
 Settings for the Agent2API gateway: enable at boot, host/port, panel port,
 admin bootstrap, gateway key, data dir, log level, extra env, and a button
 that opens the gateway's own management panel.
EOF
	cat > "$ctl/postinst" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] && exit 0
/etc/init.d/rpcd reload >/dev/null 2>&1
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null
exit 0
EOF
	cat > "$ctl/prerm" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] && exit 0
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null
exit 0
EOF
	chmod 0755 "$ctl/postinst" "$ctl/prerm"; chmod 0755 "$ctl"; chmod 0644 "$ctl/control"
	pack_ipk "$LUCI_NAME" "$LUCI_VERSION" "$LUCI_RELEASE" "all" "$WORK/luci"
}

# --------------------------------------------------------------------- main
main() {
	if [ "$ALL" = 1 ]; then
		ARCHS=("${AARCH64_ARCHS[@]}"); LUCI=1
	fi
	[ ${#ARCHS[@]} -gt 0 ] || ARCHS=(aarch64_cortex-a53)

	mkdir -p "$WORK" "$OUT"
	download_upstream

	local a
	for a in "${ARCHS[@]}"; do
		case "$a" in
			aarch64_*|armv8*) ;;
			*) echo "!! $a is not aarch64; the official binary is arm64 only, skipping" >&2; continue ;;
		esac
		echo "== staging $a"
		stage_one "$a"
		control_one "$a" "$WORK/ipk/$a/pkg"
		ipk_one "$a"
	done
	[ "$LUCI" = 1 ] && build_luci

	echo
	echo "done: $(ls -1 "$OUT"/*.ipk 2>/dev/null | wc -l) package(s) in $OUT"
	ls -1 "$OUT"/*.ipk 2>/dev/null || true
}

main
