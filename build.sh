#!/usr/bin/env bash
# ============================================================
# Build TOS deb packages for forgejo (x86_64 + aarch64)
# ============================================================
# Usage:
#   ./build.sh              # build both platforms
#   ./build.sh x86_64       # build one platform
#   ./build.sh aarch64
#
# Flow: parse UPSTREAM pin -> verify config.ini version -> fetch & verify
# upstream .xz binaries (Codeberg, official .sha256) + vendored git debs
# (Ubuntu jammy) -> stage payload -> pack .deb -> unpack + verify
#
# Layout:
#   /usr/local/forgejo-git/bin/forgejo            upstream binary (xz-decompressed, verbatim)
#   /usr/local/forgejo-git/{config.ini, forgejo-git.lang, images/icons/forgejo-git.svg}
#   /usr/local/forgejo-git/packaging-extras/app.ini  seed config (copied to /etc by postinst)
#   /etc/forgejo-git/app.ini                      seed config (written by postinst; wizard rewrites)
#   /var/lib/forgejo                          state root (db/repositories/logs/data)
#   /usr/bin/git + /usr/lib/git-core + /usr/share/git-core/templates
#                                             vendored git (TOS base has none)
# ============================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${REPO_ROOT}"

BUILD_DIR="build"
OUTPUT_DIR="${BUILD_DIR}/output"
mkdir -p "${OUTPUT_DIR}"

# ---- parse UPSTREAM pin ----
declare -A PIN
while IFS='=' read -r key value; do
    [[ -z "${key}" || "${key}" =~ ^# ]] && continue
    PIN["${key}"]="${value}"
done < UPSTREAM

APP_ID="forgejo-git"
VERSION="${PIN[UPSTREAM_VERSION]}"
TAG="${PIN[UPSTREAM_TAG]}"

# ---- keep config.ini version in lockstep with the pin ----
CONFIG_VERSION=$(python3 -c "import json; print(json.load(open('config.ini'))['version'])")
if [[ "${CONFIG_VERSION}" != "${VERSION}" ]]; then
    echo "ERROR: config.ini version (${CONFIG_VERSION}) != UPSTREAM version (${VERSION})" >&2
    echo "  update config.ini + UPSTREAM together" >&2
    exit 1
fi

# ---- fetch + verify upstream assets ----
# Codeberg assets: fetch_upstream.sh works against any BASE_URL; the .xz.sha256
# companion assets are upstream-official, so the fetch script's sha256 check
# uses the SAME value we pin (verified against upstream .xz.sha256 at pin time).
EVALS="$(bash scripts/fetch_upstream.sh)"
X64_FILE="$(sed -n 's/^FETCHED_X64=//p' <<< "${EVALS}")"
A64_FILE="$(sed -n 's/^FETCHED_A64=//p' <<< "${EVALS}")"
declare -A ASSET_FILE=( [x86_64]="${X64_FILE}" [aarch64]="${A64_FILE}" )

# vendored git debs: verify sha256 from UPSTREAM (recorded at pin time)
declare -A GIT_DEB
for plat in x86_64 aarch64; do
    key="GIT_ASSET_${plat}"; asset="${PIN[$key]}"
    key="GIT_SHA256_${plat}"; expect="${PIN[$key]}"
    out="${REPO_ROOT}/.upstream-cache/${asset}"
    if [[ ! -f "${out}" ]]; then
        echo "== downloading vendored git ${asset}" >&2
        curl -fsSL --retry 3 -o "${out}" \
            "http://deb.debian.org/debian/pool/main/g/git/${asset}"
    fi
    actual="$(python3 -c "import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "${out}")"
    if [[ "${actual}" != "${expect}" ]]; then
        echo "ERROR: vendored git sha256 mismatch for ${asset}" >&2
        echo "  expected: ${expect}" >&2
        echo "  actual:   ${actual}" >&2
        exit 1
    fi
    GIT_DEB[${plat}]="${out}"
done

# platform -> dpkg architecture
platform_to_dpkg() {
    case "$1" in
        x86_64)  echo "amd64" ;;
        aarch64) echo "arm64" ;;
        *) echo "ERROR: unknown platform $1" >&2; exit 1 ;;
    esac
}

# decompress forgejo .xz -> raw binary; extract vendored git files
stage_payload() {
    local platform="$1" xz_file="$2" git_deb="$3" app_dest="$4" git_dest="$5"
    python3 - "$xz_file" "$git_deb" "$app_dest" "$git_dest" <<'ENDPY'
import io, lzma, os, stat, sys, tarfile

xz_file, git_deb, app_dest, git_dest = sys.argv[1:5]

# 1) forgejo binary: .xz -> raw binary (upstream ships xz-compressed ELF)
raw = lzma.decompress(open(xz_file, "rb").read())
os.makedirs(os.path.join(app_dest, "bin"), exist_ok=True)
with open(os.path.join(app_dest, "bin", "forgejo"), "wb") as f:
    f.write(raw)
os.chmod(os.path.join(app_dest, "bin", "forgejo"), 0o755)
print(f"  forgejo binary: {len(raw)/1e6:.1f} MB decompressed")

# 2) vendored git: extract /usr/bin/git*, /usr/lib/git-core, /usr/share/git-core
def ar_members(path):
    data = open(path, "rb").read()
    out, off = {}, 8
    while off < len(data):
        hdr = data[off:off + 60]
        name = hdr[0:16].decode().rstrip()
        size = int(hdr[48:58].decode().strip())
        out[name] = data[off + 60:off + 60 + size]
        off += 60 + size + (size % 2)
    return out

ar = ar_members(git_deb)
if "data.tar.xz" in ar:
    raw = lzma.decompress(ar["data.tar.xz"])
else:
    import zstandard as zstd
    raw = zstd.ZstdDecompressor().stream_reader(io.BytesIO(ar["data.tar.zst"])).read()
dt = tarfile.open(fileobj=io.BytesIO(raw))
members = {m.name: m for m in dt.getmembers()}
os.makedirs(git_dest, exist_ok=True)

want_prefixes = ("./usr/bin/git", "./usr/lib/git-core/", "./usr/share/git-core/")
count = 0
for name, m in members.items():
    if not name.startswith(want_prefixes):
        continue
    target = os.path.join(git_dest, name[2:])
    if m.isdir():
        os.makedirs(target, exist_ok=True)
        continue
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if m.issym():
        # Windows dev hosts cannot create symlinks unprivileged: resolve the
        # link within the archive and stage a REGULAR file copy instead —
        # functionally equivalent once installed by dpkg
        link = m.linkname
        cand = []
        if link.startswith("/"):
            cand.append("./" + link.lstrip("/"))
        cand += ["./" + os.path.normpath(os.path.join(os.path.dirname(name), link)).replace("\\", "/"),
                 "./" + link.lstrip("./")]
        src = None
        for c in cand:
            if c in members and not members[c].issym():
                src = members[c]
                break
        if src is None:
            raise SystemExit(f"ERROR: cannot resolve symlink {name} -> {link}")
        with dt.extractfile(src) as f, open(target, "wb") as out:
            out.write(f.read())
        os.chmod(target, 0o755)
        count += 1
        continue
    if m.islnk():
        # hardlink inside the archive: resolve to the target member's content
        src = members.get("./" + m.linkname.lstrip("./"))
        if src is None:
            src = members.get(m.linkname)
        with dt.extractfile(src) as f, open(target, "wb") as out:
            out.write(f.read())
        os.chmod(target, 0o755)
        count += 1
        continue
    with dt.extractfile(m) as f, open(target, "wb") as out:
        out.write(f.read())
    mode = 0o755 if (m.mode & 0o111) else 0o644
    os.chmod(target, mode)
    count += 1
print(f"  vendored git: {count} files staged (bin + git-core + templates)")
ENDPY
}

build_platform() {
    local platform="$1"
    local dpkg_arch
    dpkg_arch="$(platform_to_dpkg "${platform}")"
    local staging="${BUILD_DIR}/${platform}/staging"

    echo "=== Building ${APP_ID} v${VERSION} for ${platform} (${dpkg_arch}) ==="
    rm -rf "${BUILD_DIR}/${platform}"
    mkdir -p "${staging}/usr/local/${APP_ID}/bin" \
             "${staging}/usr/local/${APP_ID}/images/icons" \
             "${staging}/usr/local/${APP_ID}/init.d" \
             "${staging}/usr/local/${APP_ID}/packaging-extras" \
             "${staging}/lib/systemd/system" \
             "${staging}/etc/${APP_ID}" \
             "${staging}/usr/share/doc/${APP_ID}" \
             "${staging}/DEBIAN"

    # application payload (forgejo binary + vendored git)
    stage_payload "${platform}" "${ASSET_FILE[${platform}]}" \
                  "${GIT_DEB[${platform}]}" \
                  "${staging}/usr/local/${APP_ID}" "${staging}"
    install -m 644 LICENSE "${staging}/usr/local/${APP_ID}/LICENSE"
    install -m 644 config.ini "${staging}/usr/local/${APP_ID}/config.ini"
    install -m 644 forgejo-git.lang "${staging}/usr/local/${APP_ID}/forgejo-git.lang"
    install -m 644 images/icons/forgejo-git.svg "${staging}/usr/local/${APP_ID}/images/icons/forgejo-git.svg"
    install -m 644 init.d/forgejo-git.service "${staging}/usr/local/${APP_ID}/init.d/forgejo-git.service"

    # seed config: shipped inside the app dir (forensic copy) + staged at /etc
    install -m 644 packaging-extras/app.ini \
        "${staging}/usr/local/${APP_ID}/packaging-extras/app.ini"
    install -m 644 packaging-extras/app.ini "${staging}/etc/${APP_ID}/app.ini"

    # systemd unit (live path)
    install -m 644 init.d/forgejo-git.service "${staging}/lib/systemd/system/forgejo-git.service"

    # Debian doc files (AGPL redistribution obligations — see NOTICE)
    cat > "${staging}/usr/share/doc/${APP_ID}/copyright" <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: forgejo
Upstream-Homepage: ${PIN[UPSTREAM_REPO]}
Source: ${PIN[UPSTREAM_REPO]}

Files: *
Copyright: $(date +%Y) Forgejo contributors
License: AGPL-3.0
 The complete AGPL-3.0 text ships in /usr/local/forgejo-git/LICENSE and in the
 packaging repository (LICENSE). Source code:
 ${PIN[UPSTREAM_REPO]}.

Files: /usr/bin/git, /usr/lib/git-core/*, /usr/share/git-core/*
Copyright: 2005-2022 Git contributors
License: GPL-2.0
 Vendored from Ubuntu jammy git 2.34.1 (deb sha256 pinned in UPSTREAM);
 TOS base lacks a git binary and Forgejo 17 requires git >= 2.34.1. Source:
 http://archive.ubuntu.com/ubuntu/pool/main/g/git/
EOF
    {
        echo "forgejo (${VERSION}) upstream; urgency=low"
        echo
        echo "  * Built from upstream forgejo/forgejo ${TAG} release binaries for TOS"
        echo "    (xz-decompressed, unmodified). Binary sha256 pinned in UPSTREAM."
        echo "  * Vendored Ubuntu jammy git 2.34.1 (TOS base has no git)."
        echo
        echo " -- ericbyz <ericbyz@users.noreply.github.com>  $(date -R)"
    } | gzip -9 > "${staging}/usr/share/doc/${APP_ID}/changelog.gz"

    # ---- DEBIAN control + per-platform config.ini ----
    install -m 644 DEBIAN/control "${staging}/DEBIAN/control"
    python3 - "$staging" "${dpkg_arch}" "${platform}" <<'PYEOF'
import json, sys
staging, dpkg_arch, platform = sys.argv[1], sys.argv[2], sys.argv[3]
app_root = f"{staging}/usr/local/forgejo-git"
cfg = json.load(open(f"{app_root}/config.ini", encoding="utf-8"))
cfg["platform"] = platform
with open(f"{app_root}/config.ini", "w", encoding="utf-8", newline="\n") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
ctl = open(f"{staging}/DEBIAN/control", encoding="utf-8").read()
import re
ctl = re.sub(r"^Architecture:.*$", f"Architecture: {dpkg_arch}", ctl, flags=re.M)
with open(f"{staging}/DEBIAN/control", "w", encoding="utf-8", newline="\n") as f:
    f.write(ctl)
print(f"  config.ini platform={platform}, control Architecture={dpkg_arch}")
PYEOF

    # maintainer scripts
    for s in postinst prerm postrm; do
        install -m 755 "DEBIAN/${s}" "${staging}/DEBIAN/${s}"
    done

    # ---- pack ----
    local out="${OUTPUT_DIR}/${APP_ID}_${platform}.deb"
    if command -v dpkg-deb >/dev/null 2>&1; then
        dpkg-deb --build --root-owner-group "${staging}" "${out}"
    else
        python3 scripts/build_deb.py --staging "${staging}" --output "${out}"
    fi
    (cd "${OUTPUT_DIR}" && sha256sum "$(basename "${out}")" > "$(basename "${out}").sha256")

    # ---- unpack + verify ----
    python3 scripts/unpack_check.py "${out}" "${platform}" "${VERSION}"
    echo "=== done: ${out}"
}

PLATFORMS=("$@")
[[ ${#PLATFORMS[@]} -eq 0 ]] && PLATFORMS=(x86_64 aarch64)
for p in "${PLATFORMS[@]}"; do
    build_platform "${p}"
done

echo
echo "=== Artifacts ==="
ls -lh "${OUTPUT_DIR}"
