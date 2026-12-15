#!/usr/bin/env bash
# SPDX-License-Identifier: 0BSD
# Bootstrap a pure Curve Linux (lovelibc + Clang/LLD) chroot on an x86_64 Linux host.
set -euo pipefail

CHROOT="${1:?usage: bootstrap-chroot.sh <chroot-dir> <cache-dir> [extra-pkgs-dir]}"
CACHE_DIR="${2:?usage: bootstrap-chroot.sh <chroot-dir> <cache-dir> [extra-pkgs-dir]}"
EXTRA_PKGS_DIR="${3:-}"

BASE_URL="${CURVE_BIN_URL:-https://huggingface.co/datasets/buhflipexplode/curve-bin/resolve/main/packages/x86_64}"
SEED_DIR="${CHROOT}.seed"

mkdir -p "$CACHE_DIR" "$CHROOT"

echo "=== Fetching SHA256SUMS from $BASE_URL ==="
curl -fsSL --retry 5 --retry-delay 2 "$BASE_URL/SHA256SUMS" -o "$CACHE_DIR/SHA256SUMS"

# Download all base core packages except the kernel image (not needed in chroot)
awk '$2 !~ /^linux-[0-9]/ && $2 !~ /^limine-/' "$CACHE_DIR/SHA256SUMS" > "$CACHE_DIR/SHA256SUMS.chroot"

echo "=== Downloading missing core packages ==="
while read -r expected fname; do
    if [ -f "$CACHE_DIR/$fname" ]; then
        actual=$(sha256sum "$CACHE_DIR/$fname" | awk '{print $1}')
        if [ "$actual" = "$expected" ]; then
            continue
        fi
        rm -f "$CACHE_DIR/$fname"
    fi
    printf '%s\n' "$fname"
done < "$CACHE_DIR/SHA256SUMS.chroot" > "$CACHE_DIR/.to_fetch"

if [ -s "$CACHE_DIR/.to_fetch" ]; then
    xargs -P 12 -I{} bash -c '
        set -euo pipefail
        curl -fsSL --retry 5 --retry-delay 2 "'"$BASE_URL"'/{}" -o "'"$CACHE_DIR"'/{}.tmp"
        mv "'"$CACHE_DIR"'/{}.tmp" "'"$CACHE_DIR"'/{}"
    ' < "$CACHE_DIR/.to_fetch"
fi
rm -f "$CACHE_DIR/.to_fetch"

echo "=== Verifying SHA-256 of cached core packages ==="
(cd "$CACHE_DIR" && sha256sum -c SHA256SUMS.chroot >/dev/null)

# Deduplicate package list: extra packages override base packages of the same pkgname
STAGE_PKGS="${CHROOT}.stagepkgs"
rm -rf "$STAGE_PKGS" "$SEED_DIR"
mkdir -p "$STAGE_PKGS" "$SEED_DIR"

python3 - "$CACHE_DIR" "$EXTRA_PKGS_DIR" "$STAGE_PKGS" <<'PY'
import os, sys, subprocess, shutil, glob

cache_dir, extra_dir, stage_dir = sys.argv[1:4]

def get_pkgname(path):
    out = subprocess.check_output(
        ["tar", "--zstd", "-xOf", path, ".PKGINFO"],
        text=True,
    )
    for line in out.splitlines():
        if line.startswith("pkgname = "):
            return line.split(" = ", 1)[1].strip()
    raise RuntimeError(f"no pkgname in {path}")

pkgs = {}
for p in sorted(glob.glob(os.path.join(cache_dir, "*.pkg.tar.zst"))):
    bn = os.path.basename(p)
    if bn.startswith("linux-") and bn[6:7].isdigit():
        continue
    if bn.startswith("limine-"):
        continue
    pkgs[get_pkgname(p)] = p

if extra_dir and os.path.isdir(extra_dir):
    for root, _, files in os.walk(extra_dir):
        for f in sorted(files):
            if f.endswith(".pkg.tar.zst"):
                p = os.path.join(root, f)
                name = get_pkgname(p)
                print(f"Overlaying extra package: {name} <- {f}")
                pkgs[name] = p

for name, src in sorted(pkgs.items()):
    dst = os.path.join(stage_dir, os.path.basename(src))
    if not os.path.exists(dst):
        os.link(src, dst)

print(f"Staged {len(pkgs)} unique packages for chroot install.")
PY

echo "=== Extracting minimal Curve seed for repoc -U ==="
extract_seed() {
    local pat="$1"
    local f
    f=$(ls "$STAGE_PKGS"/${pat}-[0-9]*.pkg.tar.zst 2>/dev/null | head -n1 || true)
    if [ -z "$f" ]; then
        echo "ERROR: seed package not found for $pat" >&2
        exit 1
    fi
    tar --zstd -xpf "$f" -C "$SEED_DIR" --keep-directory-symlink \
        --exclude='.PKGINFO' --exclude='.MTREE' --exclude='.BUILDINFO' --exclude='.INSTALL'
}

# Extract filesystem first so merged-/usr symlinks exist
extract_seed filesystem
for p in lovelibc zlib zstd xz bzip2 lz4 expat openssl libcurl libarchive \
         ca-certificates repoc oksh curio credere credere-diff credere-awk; do
    extract_seed "$p"
done

mkdir -p "$SEED_DIR/proc" "$SEED_DIR/sys" "$SEED_DIR/dev" "$SEED_DIR/tmp" \
         "$SEED_DIR/target" "$SEED_DIR/pkgcache"
chmod 1777 "$SEED_DIR/tmp"

mkdir -p "$CHROOT/var/lib/repoc/local" "$CHROOT/etc" "$CHROOT/tmp"
chmod 1777 "$CHROOT/tmp"

cleanup_seed() {
    set +e
    umount -lf "$SEED_DIR/pkgcache" 2>/dev/null
    umount -lf "$SEED_DIR/target" 2>/dev/null
    umount -lf "$SEED_DIR/dev/pts" 2>/dev/null
    umount -lf "$SEED_DIR/dev" 2>/dev/null
    umount -lf "$SEED_DIR/sys" 2>/dev/null
    umount -lf "$SEED_DIR/proc" 2>/dev/null
    rm -rf "$SEED_DIR" "$STAGE_PKGS"
}
trap cleanup_seed EXIT

mount -t proc proc "$SEED_DIR/proc"
mount -t sysfs sysfs "$SEED_DIR/sys"
mount --bind /dev "$SEED_DIR/dev"
mount --bind "$CHROOT" "$SEED_DIR/target"
mount --bind "$STAGE_PKGS" "$SEED_DIR/pkgcache"

cat >"$SEED_DIR/tmp/bootstrap.conf" <<'CONF'
[options]
Architecture = x86_64
SigLevel = Optional
LocalFileSigLevel = Optional
PolicyFile = /usr/share/repoc/license-policy.conf
AllowLicense = PSF-2.0 Artistic-1.0-Perl GPL-1.0-or-later
CONF

echo "=== Installing all staged packages into pure Curve chroot via repoc -U ==="
chroot "$SEED_DIR" /usr/bin/env -i \
    PATH=/opt/curve/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin \
    HOME=/root LC_ALL=C.UTF-8 \
    /bin/sh -ec 'repoc -r /target --config /tmp/bootstrap.conf --policy /usr/share/repoc/license-policy.conf -U --noconfirm /pkgcache/*.pkg.tar.zst'

cleanup_seed
trap - EXIT

echo "=== Mounting virtual filesystems into Curve chroot ==="
mkdir -p "$CHROOT/proc" "$CHROOT/sys" "$CHROOT/dev" "$CHROOT/dev/pts" "$CHROOT/dev/shm" "$CHROOT/work" "$CHROOT/tmp"
chmod 1777 "$CHROOT/tmp"
mount -t proc proc "$CHROOT/proc"
mount -t sysfs sysfs "$CHROOT/sys"
mount --bind /dev "$CHROOT/dev"
mount -t devpts devpts "$CHROOT/dev/pts" -o gid=5,mode=620,ptmxmode=0666 || mount --bind /dev/pts "$CHROOT/dev/pts"
mount -t tmpfs tmpfs "$CHROOT/dev/shm"
cp -L /etc/resolv.conf "$CHROOT/etc/resolv.conf"

echo "=== Verifying pure Curve chroot (lovelibc + Clang/LLD, zero glibc/GCC) ==="
test ! -e "$CHROOT/lib/x86_64-linux-gnu"
test ! -e "$CHROOT/usr/bin/gcc"
chroot "$CHROOT" /usr/bin/env -i \
    PATH=/opt/curve/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin \
    HOME=/root LC_ALL=C.UTF-8 \
    /bin/sh -ec '
        clang --version | head -n 1
        ld.lld --version | head -n 1
        repoc --version
        echo "Installed packages: $(repoc -Q | wc -l)"
    '
echo "=== Pure Curve chroot ready at $CHROOT ==="
