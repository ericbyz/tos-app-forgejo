#!/usr/bin/env python3
"""Unpack a built forgejo .deb and verify structure without dpkg (pure stdlib).

Checks (per platform):
  - ar members: debian-binary / control.tar.gz / data.tar.xz
  - control.tar members live at the tar ROOT (./control — not ./DEBIAN/control)
  - control fields: Package / Version / Architecture match the build
  - payload: platform-mandated metadata layout
    usr/local/forgejo/{config.ini, forgejo-git.lang, images/icons/forgejo-git.svg}
    + forgejo binary (ELF machine per platform) + vendored git (ELF, exec bit)
    + unit + /etc/forgejo-git/app.ini seed + doc files
  - app.ini port must be 18251, DISABLE_SSH true, INSTALL_LOCK false
  - unit needles: port, vendored git env, hardened flags

Usage: unpack_check.py <file.deb> <x86_64|aarch64> [expected_version]
Exit code 0 = pass.
"""
import io
import json
import lzma
import re
import sys
import tarfile

ELF_MACHINE = {"x86_64": 0x3E, "aarch64": 0xB7}

REQUIRED_FILES = [
    "./usr/local/forgejo-git/bin/forgejo",
    "./usr/local/forgejo-git/config.ini",
    "./usr/local/forgejo-git/forgejo-git.lang",
    "./usr/local/forgejo-git/images/icons/forgejo-git.svg",
    "./usr/local/forgejo-git/init.d/forgejo-git.service",
    "./usr/local/forgejo-git/packaging-extras/app.ini",
    "./usr/local/forgejo-git/LICENSE",
    "./etc/forgejo-git/app.ini",
    "./lib/systemd/system/forgejo-git.service",
    "./usr/bin/git",
    "./usr/lib/git-core/git-receive-pack",
    "./usr/share/git-core/templates/info/exclude",
    "./usr/share/doc/forgejo-git/copyright",
    "./usr/share/doc/forgejo-git/changelog.gz",
]


def err(msg):
    print(f"ERROR: {msg}")
    return 1


def main() -> int:
    deb, platform = sys.argv[1], sys.argv[2]
    version = sys.argv[3] if len(sys.argv) > 3 else None
    if platform not in ELF_MACHINE:
        return err(f"unknown platform {platform}")
    app_id = "forgejo-git"

    data = open(deb, "rb").read()
    if data[:8] != b"!<arch>\n":
        return err("not an ar archive")

    members = {}
    off = 8
    while off < len(data):
        hdr = data[off:off + 60]
        if len(hdr) < 60:
            return err("truncated ar header")
        name = hdr[0:16].decode().rstrip()
        size = int(hdr[48:58].decode().strip())
        members[name] = data[off + 60:off + 60 + size]
        off += 60 + size + (size % 2)

    for m in ("debian-binary", "control.tar.gz", "data.tar.xz"):
        if m not in members:
            return err(f"missing ar member {m}")
    if members["debian-binary"] != b"2.0\n":
        return err("debian-binary != 2.0")

    with tarfile.open(fileobj=io.BytesIO(members["control.tar.gz"])) as tf:
        names = tf.getnames()
        ctl_txt = tf.extractfile("./control").read().decode()
    if "./control" not in names:
        return err(f"control.tar members not at root: {names[:5]}")
    if "DEBIAN" in "".join(names):
        return err(f"control.tar must not carry a DEBIAN/ prefix: {names}")

    want_arch = {"x86_64": "amd64", "aarch64": "arm64"}[platform]
    fields = dict(re.findall(r"^(\w[\w-]*):\s*(.*)$", ctl_txt, re.M))
    if fields.get("Package") != app_id:
        return err(f"Package != {app_id}: {fields.get('Package')}")
    if fields.get("Architecture") != want_arch:
        return err(f"Architecture != {want_arch}: {fields.get('Architecture')}")
    if version and fields.get("Version") != version:
        return err(f"Version != {version}: {fields.get('Version')}")

    with tarfile.open(fileobj=io.BytesIO(lzma.decompress(members["data.tar.xz"]))) as tf:
        payloads = {m.name: m for m in tf.getmembers()}
        for need in REQUIRED_FILES:
            if need not in payloads:
                return err(f"data.tar missing {need}")

        # both binaries: ELF machine + exec bit
        for path in ("./usr/local/forgejo-git/bin/forgejo", "./usr/bin/git"):
            m = payloads[path]
            if not m.isfile():
                return err(f"{path} is not a regular file")
            if not (m.mode & 0o111):
                return err(f"{path} not executable (mode {oct(m.mode)})")
            with tf.extractfile(m) as f:
                head = f.read(20)
            if head[:4] != b"\x7fELF" or head[4] != 2:
                return err(f"{path} is not an ELF64 file")
            f_machine = int.from_bytes(head[18:20], "little")
            if f_machine != ELF_MACHINE[platform]:
                return err(f"{path} ELF machine 0x{f_machine:x} != "
                           f"0x{ELF_MACHINE[platform]:x} ({platform})")

        # config.ini sanity + platform wiring
        cfg = json.loads(tf.extractfile("./usr/local/forgejo-git/config.ini").read().decode())
        if cfg.get("platform") != platform:
            return err(f"config.ini platform != {platform}: {cfg.get('platform')}")
        if "18251" not in cfg.get("path", ""):
            return err(f"config.ini path port != 18251: {cfg.get('path')}")

        # seed config sanity (both copies identical)
        seed = tf.extractfile("./etc/forgejo-git/app.ini").read()
        seed2 = tf.extractfile("./usr/local/forgejo-git/packaging-extras/app.ini").read()
        if seed != seed2:
            return err("app.ini seed copies drifted (/etc vs app dir)")
        text = seed.decode()
        for needle in ("HTTP_PORT = 18251", "DB_TYPE = sqlite3",
                       "DISABLE_SSH = true", "INSTALL_LOCK = false"):
            if needle not in text:
                return err(f"app.ini missing `{needle}`")

        # unit needles
        unit = tf.extractfile("./lib/systemd/system/forgejo-git.service").read().decode()
        for needle in ("--config /etc/forgejo-git/app.ini",
                       "WorkingDirectory=/var/lib/forgejo-git",
                       "FORGEJO_WORK_DIR=/var/lib/forgejo-git",
                       "GIT_EXEC_PATH=/usr/lib/git-core",
                       "NoNewPrivileges=true"):
            if needle not in unit:
                return err(f"unit missing `{needle}`")

    for s in ("postinst", "prerm", "postrm"):
        if f"./{s}" not in names:
            return err(f"control.tar missing ./{s}")

    print(f"OK {deb} [{platform}]")
    print(f"  control: Package={fields.get('Package')} Version={fields.get('Version')} "
          f"Architecture={fields.get('Architecture')}")
    print(f"  payload: {len(payloads)} entries, forgejo+git ELF machine ok ({platform})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
