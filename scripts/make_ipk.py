#!/usr/bin/env python3
"""把预编译好的 Agent2API 产物打成 OpenWrt 的 .ipk（外层 tar.gz 格式）。

为什么不是 ar：OpenWrt 22.03 起官方 ipk 就是「gzip 的 tar，里面装
debian-binary + data.tar.gz + control.tar.gz」，24.10 的 opkg 按 tar 读，
喂 ar 会直接报 `pkg_init_from_file: Malformed package file`。


包内布局（与 OpenWrt 源码包 agent2api/Makefile 的 install 段一致）：
  /usr/bin/agent2api-server
  /usr/share/agent2api/ui/**           面板静态资源
  /usr/share/agent2api/VERSION
  /etc/init.d/agent2api                procd 启动脚本
  /etc/config/agent2api                UCI 配置（conffiles）
  /etc/uci-defaults/90-agent2api       首次开机补账号/目录/自启
  /usr/libexec/agent2api/{status,postinst,prerm}

用法：
  python3 scripts/make_ipk.py --dist dist --arch aarch64_cortex-a53
  python3 scripts/make_ipk.py --dist dist --arch x86_64 --depends libc --version 3.6.1
  # 静态 musl 二进制没有 libc 依赖（--depends 留空）；动态链接时补 libc

只依赖 Python 标准库，CI 与本地都能跑。
"""

import argparse
import gzip
import io
import os
import shutil
import sys
import tarfile
import tempfile

# 固定时间戳，产物可复现（遵循 SOURCE_DATE_EPOCH 约定）
EPOCH = int(os.environ.get("SOURCE_DATE_EPOCH", "1700000000"))

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_FILES = os.path.normpath(os.path.join(HERE, "..", "agent2api", "files"))


def die(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(1)


def norm(info):
    info.uid = 0
    info.gid = 0
    info.uname = "root"
    info.gname = "root"
    info.mtime = EPOCH
    if info.isdir():
        info.mode = 0o755
    return info


def put(src, dst, mode):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copyfile(src, dst)
    os.chmod(dst, mode)


def tree_dirs(root):
    out = []
    for base, dirs, files in os.walk(root):
        dirs.sort()
        files.sort()
        rel = os.path.relpath(base, root)
        if rel != ".":
            out.append(rel)
        for name in files:
            out.append(name if rel == "." else os.path.join(rel, name))
    out.sort()
    return out


def tar_plain(root, out_path):
    """把 staging 目录打成未压缩 tar（GNU 格式，带 ./ 根条目）。

    GNU_FORMAT 是刻意的：Python 默认的 PAX 会插入 @PaxHeader 扩展头，
    opkg 的 tar 解析器不认。
    """
    with tarfile.open(out_path, "w", format=tarfile.GNU_FORMAT) as tf:
        root_info = tarfile.TarInfo(".")
        root_info.type = tarfile.DIRTYPE
        root_info.mode = 0o755
        root_info.mtime = EPOCH
        tf.addfile(root_info)
        for rel in tree_dirs(root):
            full = os.path.join(root, rel)
            tf.add(full, arcname="./" + rel.replace(os.sep, "/"), recursive=False, filter=norm)
    return out_path


def gz_file(path):
    with open(path, "rb") as fh:
        raw = fh.read()
    return gzip.compress(raw, 9, mtime=EPOCH)


def build_data(dist, files_dir, staging):
    binary = os.path.join(dist, "agent2api-server")
    ui = os.path.join(dist, "ui")
    version_file = os.path.join(dist, "VERSION")

    if not os.path.isfile(binary):
        die("找不到 %s（先跑 scripts/build-musl-static.sh）" % binary)
    if not os.path.isdir(ui):
        die("找不到面板目录 %s" % ui)

    put(binary, os.path.join(staging, "usr/bin/agent2api-server"), 0o755)

    dst_ui = os.path.join(staging, "usr/share/agent2api/ui")
    shutil.copytree(ui, dst_ui)
    for base, _dirs, names in os.walk(dst_ui):
        os.chmod(base, 0o755)
        for name in names:
            p = os.path.join(base, name)
            if not os.path.islink(p):
                os.chmod(p, 0o644)

    version = "0"
    if os.path.isfile(version_file):
        version = open(version_file).read().strip() or "0"
    ver_path = os.path.join(staging, "usr/share/agent2api/VERSION")
    os.makedirs(os.path.dirname(ver_path), exist_ok=True)
    with open(ver_path, "w") as fh:
        fh.write(version + "\n")
    os.chmod(ver_path, 0o644)

    put(os.path.join(files_dir, "agent2api.init"),
        os.path.join(staging, "etc/init.d/agent2api"), 0o755)
    put(os.path.join(files_dir, "agent2api.config"),
        os.path.join(staging, "etc/config/agent2api"), 0o600)
    put(os.path.join(files_dir, "uci-defaults"),
        os.path.join(staging, "etc/uci-defaults/90-agent2api"), 0o755)
    for name in ("status", "postinst", "prerm"):
        put(os.path.join(files_dir, name),
            os.path.join(staging, "usr/libexec/agent2api", name), 0o755)

    return version


def build_control(version, arch, depends, staging, installed_kb):
    os.makedirs(staging, exist_ok=True)

    desc = (
        "Agent2API AI routing gateway: a unified OpenAI/Anthropic compatible API "
        "for multiple upstream providers, with model mapping, account routing, "
        "gateway keys and request reports. Headless server plus web panel, run by "
        "procd and configured through /etc/config/agent2api."
    )
    lines = [
        "Package: agent2api",
        "Version: %s-1" % version,
    ]
    if depends:
        lines.append("Depends: %s" % depends)
    lines += [
        "Source: https://github.com/aimod-cc/Agent2API",
        "SourceName: Agent2API",
        "Section: net",
        "Priority: optional",
        "Architecture: %s" % arch,
        "Installed-Size: %d" % installed_kb,
        "Maintainer: Agent2API",
        "License: AGPL-3.0-only",
        "Description: %s" % desc,
        " .",
        " Only aarch64/x86_64 targets: wasmtime Cranelift has no mips or armv7 backend.",
        "",
    ]
    with open(os.path.join(staging, "control"), "w") as fh:
        fh.write("\n".join(lines))

    conf_path = os.path.join(staging, "conffiles")
    with open(conf_path, "w") as fh:
        fh.write("/etc/config/agent2api\n")
    os.chmod(conf_path, 0o644)
    os.chmod(os.path.join(staging, "control"), 0o644)

    scripts = {
        "postinst": (
            "#!/bin/sh\n"
            "[ -n \"${IPKG_INSTROOT}\" ] && exit 0\n"
            "[ -x /usr/libexec/agent2api/postinst ] && /usr/libexec/agent2api/postinst\n"
            "exit 0\n"
        ),
        "prerm": (
            "#!/bin/sh\n"
            "[ -n \"${IPKG_INSTROOT}\" ] && exit 0\n"
            "[ -x /usr/libexec/agent2api/prerm ] && /usr/libexec/agent2api/prerm\n"
            "exit 0\n"
        ),
    }
    for name, body in scripts.items():
        path = os.path.join(staging, name)
        with open(path, "w") as fh:
            fh.write(body)
        os.chmod(path, 0o755)


def write_ipk_tar(out_path, members):
    """写 ipk 外层：gzip 的 tar，成员为 ./debian-binary 等。

    members: [(name, bytes, mode)]，与 OpenWrt 官方 ipkg-build 的产物一致。
    """
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.GNU_FORMAT) as tf:
        for name, data, mode in members:
            info = tarfile.TarInfo("./" + name)
            info.size = len(data)
            info.mode = mode
            info.mtime = EPOCH
            info.uid = info.gid = 0
            info.uname = info.gname = "root"
            tf.addfile(info, io.BytesIO(data))
    with open(out_path, "wb") as fh:
        fh.write(gzip.compress(raw.getvalue(), 9, mtime=EPOCH))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dist", default="dist", help="build-musl-static.sh 的产物目录")
    ap.add_argument("--files", default=DEFAULT_FILES,
                    help="包内脚本目录（agent2api/files）")
    ap.add_argument("--arch", default="aarch64_cortex-a53",
                    help="opkg 架构串：aarch64_cortex-a53 / aarch64_generic / x86_64 / all")
    ap.add_argument("--version", default="", help="留空则读 dist/VERSION")
    ap.add_argument("--depends", default="", help="依赖，如 libc；静态二进制留空")
    ap.add_argument("--out", default="", help="输出 ipk 路径")
    ap.add_argument("--keep", action="store_true", help="保留临时 staging 目录")
    args = ap.parse_args()

    dist = os.path.abspath(args.dist)
    files_dir = os.path.abspath(args.files)
    if not os.path.isdir(files_dir):
        die("找不到包内脚本目录 %s" % files_dir)

    tmp = tempfile.mkdtemp(prefix="a2a-ipk-")
    data_root = os.path.join(tmp, "data-root")
    control_root = os.path.join(tmp, "control-root")
    os.makedirs(data_root)

    version = build_data(dist, files_dir, data_root)
    if args.version:
        version = args.version

    installed_kb = 0
    for base, _dirs, names in os.walk(data_root):
        for name in names:
            installed_kb += (os.path.getsize(os.path.join(base, name)) + 1023) // 1024

    build_control(version, args.arch, args.depends, control_root, installed_kb)

    data_tar = os.path.join(tmp, "data.tar")
    control_tar = os.path.join(tmp, "control.tar")
    tar_plain(data_root, data_tar)
    tar_plain(control_root, control_tar)

    out = args.out or "agent2api_%s_%s.ipk" % (version, args.arch)
    out = os.path.abspath(out)
    write_ipk_tar(out, [
        ("debian-binary", b"2.0\n", 0o644),
        ("data.tar.gz", gz_file(data_tar), 0o644),
        ("control.tar.gz", gz_file(control_tar), 0o644),
    ])

    print("✅ %s（%.1f MiB，arch=%s，version=%s，安装后 %d KiB）"
          % (out, os.path.getsize(out) / 1024.0 / 1024.0, args.arch, version, installed_kb))
    print("   装到路由器：opkg install %s" % os.path.basename(out))
    print("   之后：/etc/init.d/agent2api start（面板 http://<路由器IP>:3065/）")

    if args.keep:
        print("   staging 保留在 %s" % tmp)
    else:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
