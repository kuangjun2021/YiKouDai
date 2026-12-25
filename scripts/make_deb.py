#!/usr/bin/env python3
"""不依赖 dpkg-deb 生成 Debian 包（给没装 dpkg 的 macOS 构建机用）。用法：make_deb.py <pkg目录> <输出.deb>"""
import io
import os
import stat
import sys
import tarfile

FIXED_MTIME = 1577836800  # package.sh 里统一 touch 的 2020-01-01


def add_path(tar, full, arcname):
    st = os.lstat(full)
    info = tarfile.TarInfo(arcname)
    info.mode = stat.S_IMODE(st.st_mode) or 0o644
    info.uid = 0
    info.gid = 0
    info.uname = "root"
    info.gname = "root"
    info.mtime = FIXED_MTIME
    if stat.S_ISLNK(st.st_mode):
        info.type = tarfile.SYMTYPE
        info.linkname = os.readlink(full)
        tar.addfile(info)
    elif stat.S_ISDIR(st.st_mode):
        info.type = tarfile.DIRTYPE
        info.mode = stat.S_IMODE(st.st_mode) or 0o755
        tar.addfile(info)
        for name in sorted(os.listdir(full)):
            add_path(tar, os.path.join(full, name), arcname.rstrip("/") + "/" + name)
    elif stat.S_ISREG(st.st_mode):
        info.type = tarfile.REGTYPE
        info.size = st.st_size
        with open(full, "rb") as f:
            tar.addfile(info, f)


def make_tar_gz(pairs):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", format=tarfile.GNU_FORMAT) as tar:
        for full, arcname in pairs:
            add_path(tar, full, arcname)
    return buf.getvalue()


def write_ar(out_path, members):
    with open(out_path, "wb") as f:
        f.write(b"!<arch>\n")
        for name, data in members:
            header = (
                f"{name:<16}"
                f"{FIXED_MTIME:<12}"
                f"{0:<6}{0:<6}"
                f"{'100644':<8}"
                f"{len(data):<10}"
                "`\n"
            ).encode("ascii")
            if len(header) != 60:
                raise RuntimeError("bad ar header")
            f.write(header)
            f.write(data)
            if len(data) % 2:
                f.write(b"\n")


def main():
    if len(sys.argv) != 3:
        print("usage: make_deb.py <pkg-dir> <out.deb>", file=sys.stderr)
        return 2
    pkg, out_path = sys.argv[1], sys.argv[2]
    debian = os.path.join(pkg, "DEBIAN")
    control_pairs = []
    for name in sorted(os.listdir(debian)):
        full = os.path.join(debian, name)
        if os.path.isfile(full):
            control_pairs.append((full, "./" + name))
    data_pairs = []
    var_dir = os.path.join(pkg, "var")
    if os.path.isdir(var_dir):
        data_pairs.append((var_dir, "./var"))
    control_tgz = make_tar_gz(control_pairs)
    data_tgz = make_tar_gz(data_pairs)
    write_ar(out_path, [
        ("debian-binary", b"2.0\n"),
        ("control.tar.gz", control_tgz),
        ("data.tar.gz", data_tgz),
    ])
    print("make_deb：%s（%d 字节）" % (out_path, os.path.getsize(out_path)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
