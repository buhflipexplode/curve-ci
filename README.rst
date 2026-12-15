========
curve-ci
========

Cloud binary build farm for Curve Linux ``core`` packages.

Overview
========

This repository builds, verifies, and archives reproducible ``x86_64`` and
``any`` packages for Curve Linux inside a clean ``lovelibc`` + Clang/LLD
``chroot`` bootstrapped directly from the published ``curve-bin`` package
repository on Hugging Face.

Each build job:

1. Downloads and SHA-256 verifies the published Curve ``core`` packages from
   ``https://huggingface.co/datasets/buhflipexplode/curve-bin/resolve/main/packages/x86_64/``.
2. Bootstraps a pure Curve ``lovelibc`` + Clang/LLD 23.1.7 chroot via
   ``repoc -U`` (no glibc and no GCC inside the build chroot) and installs any
   upstream wave artifacts required by the current wave.
3. Builds every target recipe twice independently with ``repoc-build`` under a
   fixed ``SOURCE_DATE_EPOCH=1794828888``, ``CFLAGS="-O2"``, and
   ``-ffile-prefix-map``.
4. Verifies byte-for-byte identity with ``repoc-compare`` and ``cmp -s``,
   strict ``core`` compliance with ``repoc-lint --repo core``, ELF dynamic
   dependencies with ``llvm-readelf -d`` (``lovelibc`` / Curve ``core``
   SONAMEs only; zero ``libc.so.6`` / ``libgcc_s`` / ``libstdc++``), and
   non-empty license files under ``/usr/share/licenses/<pkgname>/``.
5. Uploads verified ``.pkg.tar.zst`` packages as GitHub Actions artifacts.

License
=======

All scripts, workflows, and build recipes in this repository are licensed
under ``0BSD`` (see ``COPYING``).
