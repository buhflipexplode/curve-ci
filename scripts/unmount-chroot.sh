#!/usr/bin/env bash
# SPDX-License-Identifier: 0BSD
set -euo pipefail

CHROOT="${1:?usage: unmount-chroot.sh <chroot-dir>}"
for mp in dev/shm dev/pts dev sys proc; do
    if mountpoint -q "$CHROOT/$mp" 2>/dev/null; then
        umount -lf "$CHROOT/$mp" || true
    fi
done
