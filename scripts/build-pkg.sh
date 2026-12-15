#!/usr/bin/env bash
# SPDX-License-Identifier: 0BSD
# Build a Curve core recipe twice independently inside a pure Curve chroot,
# verify byte-identical reproducibility, core license/lint policy, and ELF cleanliness.
set -euo pipefail

CHROOT="${1:?usage: build-pkg.sh <chroot-dir> <recipe-dir> <out-dir>}"
RECIPE_DIR="${2:?usage: build-pkg.sh <chroot-dir> <recipe-dir> <out-dir>}"
OUT_DIR="${3:?usage: build-pkg.sh <chroot-dir> <recipe-dir> <out-dir>}"
PKG_LABEL="$(basename "$RECIPE_DIR")"

mkdir -p "$OUT_DIR" "$CHROOT/work/srcdest"
rm -rf "$CHROOT/work/recipe" "$CHROOT/work/pkg-a" "$CHROOT/work/pkg-b" "$CHROOT/work/b-a" "$CHROOT/work/b-b"
cp -a "$RECIPE_DIR" "$CHROOT/work/recipe"
rm -rf "$CHROOT/work/recipe/.git"

JOBS="$(nproc)"
echo "=== Building $PKG_LABEL inside pure Curve chroot (JOBS=$JOBS) ==="

chroot "$CHROOT" /usr/bin/env -i \
    PATH=/opt/curve/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin \
    HOME=/root \
    TERM=xterm \
    LC_ALL=C.UTF-8 \
    SOURCE_DATE_EPOCH=1794828888 \
    JOBS="$JOBS" \
    MAKEFLAGS="-j$JOBS" \
    /bin/sh -ec '
set -eu

for pass in a b; do
    echo "=== [pass=$pass] Setup ==="
    BDIR="/work/b-$pass"
    PDIR="/work/pkg-$pass"
    rm -rf "$BDIR" "$PDIR"
    mkdir -p "$BDIR" "$PDIR" /work/srcdest

    cat >"/tmp/repoc-$pass.conf" <<CONF
[options]
Sandbox = current
PolicyFile = /usr/share/repoc/license-policy.conf

[build]
SRCDEST = /work/srcdest
BUILDDIR = $BDIR
PKGDEST = $PDIR
CONF

    rdir="/tmp/rec-$pass"
    chmod -R u+w "$rdir" 2>/dev/null || true
    rm -rf "$rdir"
    cp -a /work/recipe "$rdir"

    if [ "$pass" = "a" ]; then
        echo "=== [pass=a] oksh -n + repoc-lint (recipe) ==="
        oksh -n "$rdir/PKGBUILD"
        repoc-lint --repo core --config "/tmp/repoc-$pass.conf" \
            --policy /usr/share/repoc/license-policy.conf "$rdir"
    fi

    echo "=== [pass=$pass] repoc-build ==="
    repoc-build -D "$rdir" -b /var/lib/repoc -d -f \
        --config "/tmp/repoc-$pass.conf" \
        --policy /usr/share/repoc/license-policy.conf

    chmod -R u+w "$BDIR" "$rdir" 2>/dev/null || true
    rm -rf "$BDIR" "$rdir"
done

echo "=== Verification: repoc-compare + cmp -s + repoc-lint + ELF + license ==="
cat >/tmp/v.conf <<CONF
[options]
Sandbox = current
PolicyFile = /usr/share/repoc/license-policy.conf
CONF

mkdir -p /work/verified
count=0
for f1 in /work/pkg-a/*.pkg.tar.zst; do
    [ -f "$f1" ] || continue
    count=$((count + 1))
    base=${f1##*/}
    f2="/work/pkg-b/$base"
    if [ ! -f "$f2" ]; then
        echo "ERROR: pass B did not produce $base" >&2
        exit 1
    fi

    echo "--- Comparing $base ---"
    repoc-compare "$f1" "$f2"
    cmp -s "$f1" "$f2"

    echo "--- Linting $base (--repo core) ---"
    repoc-lint --repo core --config /tmp/v.conf \
        --policy /usr/share/repoc/license-policy.conf "$f1"

    echo "--- ELF and license audit for $base ---"
    rm -rf /tmp/elfchk && mkdir -p /tmp/elfchk
    bsdtar -xpf "$f1" -C /tmp/elfchk --exclude ".[A-Z]*"

    pkgname=$(bsdtar -xOf "$f1" .PKGINFO | awk -F" = " "\$1==\"pkgname\"{print \$2; exit}")
    licdir="/tmp/elfchk/usr/share/licenses/$pkgname"
    if [ ! -d "$licdir" ] || [ -z "$(find "$licdir" -type f -size +0c 2>/dev/null)" ]; then
        echo "ERROR: missing non-empty license file under /usr/share/licenses/$pkgname" >&2
        exit 1
    fi

    find /tmp/elfchk -type f | while IFS= read -r ef; do
        dyn=$(llvm-readelf -d "$ef" 2>/dev/null || true)
        [ -n "$dyn" ] || continue
        echo "ELF: ${ef#/tmp/elfchk}"
        printf "%s\n" "$dyn" | grep -E "NEEDED|R(UN)?PATH|SONAME" || true
        if printf "%s\n" "$dyn" | grep -qE "NEEDED.*(libc\.so\.6|libm\.so\.6|libpthread\.so\.0|libdl\.so\.2|ld-linux-x86-64|libstdc\+\+|libgcc_s|libatomic|libcrypt\.so\.2|libfts)"; then
            echo "ERROR: forbidden ELF dependency in $ef" >&2
            exit 1
        fi
        if printf "%s\n" "$dyn" | grep -qE "R(UN)?PATH.*(/work|/tmp|/sysroot)"; then
            echo "ERROR: forbidden RPATH in $ef" >&2
            exit 1
        fi
    done

    echo "--- Contents (first 80 lines) ---"
    bsdtar -tvf "$f1" | head -n 80

    rm -rf /tmp/elfchk
    cp -af "$f1" "/work/verified/$base"
    sha256sum "/work/verified/$base"
done

if [ "$count" -eq 0 ]; then
    echo "ERROR: no .pkg.tar.zst produced" >&2
    exit 1
fi
'

cp -af "$CHROOT/work/verified/"*.pkg.tar.zst "$OUT_DIR/"
echo "=== Verified $PKG_LABEL artifacts ==="
ls -la "$OUT_DIR"
