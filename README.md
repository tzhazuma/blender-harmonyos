# Blender for OpenHarmony (OHOS)

Work-in-progress port of **Blender** to **OpenHarmony 5.0** on
`aarch64-unknown-linux-ohos` (musl libc, OHOS NDK 5.0 / LLVM 15), built on top
of Blender's official `android` branch at commit
`2ca6aa7b2800179e5e80ceff261168b274265e7a` (Blender 5.3 alpha).

This repository contains:

| Path | Purpose |
| --- | --- |
| `patches/blender-android-ohos-ghost.patch` | Clean patch against `2ca6aa7b2800...` adding the native OpenHarmony GHOST backend (`GHOST_SystemOHOS`, `GHOST_WindowOHOS`, `GHOST_OHOS_bridge`, `GHOST_OHOS_NAPI`), OHOS CMake detection (`BLENDER_OHOS=ON`), EGL/GLES context path without epoxy, and Clang 15 compatibility fixes. |
| `cmake/ohos-aarch64-toolchain.cmake` | CMake cross toolchain for OHOS NDK Clang 15 / musl sysroot (`-fno-lto`, `_LIBCPP_ENABLE_EXPERIMENTAL` for C++20 ranges). |
| `scripts/setup_ohos_sdk.sh` | Downloads (or prunes a local copy of) the OHOS 5.0 native SDK into a ~500 MB cacheable toolchain tree. |
| `scripts/build_deps_ohos.sh` | Cross-builds 18 foundational Blender dependencies for musl, verifies every `.a`/ELF member is ELF64 AArch64, writes `MANIFEST.tsv` + `SHA256SUMS.txt`. |
| `scripts/configure_blender_ohos.sh` | Configures the Blender android branch for OHOS against the staged `LIBDIR` dependency prefix. |
| `scripts/verify_elf.py` | Verification that ELF files and ar archive members are ELF64 little-endian EM_AARCH64. |
| `.github/workflows/build-deps.yml` | CI: builds the musl deps and publishes release `ohos-deps-v1` (`blender-ohos-musl-deps-v1.tar.xz` + `SHA256SUMS.txt` + `MANIFEST.tsv` + `elf-verification.*`). |
| `.github/workflows/build-blender-ohos.yml` | CI: applies the patch to the pinned Blender tree, configures for OHOS, builds host tools, `bf_blenlib` and `bf_intern_ghost`, compiles the NAPI glue, verifies ELF and publishes `ohos-core-v1`. |
| `docs/build-status.md` | Exact verified compile status, what is proven, what is not, and next steps. |
| `docs/ghost-ohos-architecture.md` | How ArkUI `XComponent` hands its `OHNativeWindow*` to GHOST, EGL/GLES rendering path, input bridge, and ArkTS integration sketch. |

## Status in one paragraph

The **musl dependency prefix** (zlib, zstd, libpng, libjpeg-turbo, brotli,
freetype, expat, libogg, libvorbis, Eigen, fmt, Imath, libdeflate, OpenJPH,
OpenEXR, libxml2, libtiff, sse2neon) cross-builds cleanly with OHOS Clang 15 and
every archive member is verified ELF64 AArch64. Blender **configures
successfully** for OHOS with `BLENDER_OHOS=ON`, and the core libraries
`libbf_blenlib.a`, `libbf_dna.a` and the native OpenHarmony window backend
`libbf_intern_ghost.a` (including `GHOST_SystemOHOS`, `GHOST_WindowOHOS`,
`GHOST_ContextEGL`, `GHOST_OHOS_bridge`) **compile to ELF64 AArch64 objects**.

This is **not** yet a linkable `libblender.so` and **no `.hap` exists**. See
`docs/build-status.md` for the exact list of what is compiled versus what
remains (OpenImageIO/OpenColorIO, Python embedding, GPU GLES shim, full link,
ArkUI packaging/signing, device testing).

## Quick start (Linux x86_64 host)

```bash
export OHOS_NDK_ROOT=/path/to/ohos-sdk/native   # see scripts/setup_ohos_sdk.sh
export TC_ROOT=$PWD/.ohos-sdk
bash scripts/setup_ohos_sdk.sh

export OHOS_DEPS_WORK=$PWD/ohos-deps
bash scripts/build_deps_ohos.sh

# Blender source at commit 2ca6aa7b2800179e5e80ceff261168b274265e7a
curl -fL https://codeload.github.com/blender/blender/tar.gz/2ca6aa7b2800179e5e80ceff261168b274265e7a \
  | tar -xz --strip-components=1 -C blender-src
(cd blender-src && patch -p1 < ../patches/blender-android-ohos-ghost.patch)

# Host codegen tools need host dev packages (libjpeg-dev libpng-dev zlib1g-dev
# libzstd-dev libfreetype-dev libbrotli-dev libfmt-dev libeigen3-dev libexpat1-dev).
bash scripts/configure_blender_ohos.sh blender-src blender-build "$OHOS_DEPS_WORK/prefix"
ninja -C blender-build host_tools
ninja -C blender-build -j "$(nproc)" bf_blenlib bf_intern_ghost
python3 scripts/verify_elf.py blender-build/lib/libbf_blenlib.a blender-build/lib/libbf_intern_ghost.a
```

## License

SPDX-License-Identifier: GPL-2.0-or-later. The patch, scripts and docs are
intended for upstreaming to Blender and follow Blender's GPL-2.0-or-later
licensing.
