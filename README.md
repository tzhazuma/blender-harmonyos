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
| `scripts/setup_ohos_toolchain.py` | Downloads, verifies and lays out the full OpenHarmony 5.0.0 (API 12) SDK (`12/{native,ets,js,toolchains,previewer}`) + `command-line-tools` (`hvigorw`, `ohpm`) for CI. |
| `scripts/ohos_sign.py` | Signs an unsigned `.hap` offline with the public OpenHarmony debug materials in `signing/` (`hap-sign-tool.jar`, key/cert/profile generation) and runs `verify-app`. |
| `scripts/verify_so_symbols.py` | Audits a packaged NAPI `.so`: every `DT_NEEDED` library is packaged or an OHOS sysroot stub, and every strong undefined symbol is resolved by a `NEEDED` library. |
| `harmony/` | ArkUI (ArkTS, stage model) project: `XComponent` surface + sliders/buttons in `entry/src/main/ets/pages/Index.ets`, NAPI bridge in `entry/src/main/cpp/napi_init.cpp`, CMake linking the cross-compiled Blender archives. |
| `.github/workflows/build-blender-hap.yml` | CI: sets up the OHOS SDK + hvigor, fetches `ohos-deps-v1` and Blender `2ca6aa7b`, builds `bf_blenlib` + `bf_intern_ghost` + `bf_dna` + `bf_intern_{clog,guardedalloc,memutil}`, builds the HAP with `hvigorw assembleHap`, signs + verifies + audits it, and publishes a Release. |
| `signing/` | Public OpenHarmony debug signing materials (OpenHarmony.p12, profile cert/template, rootCA/subCA) used by `scripts/ohos_sign.py`. |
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

A **signed, installable OpenHarmony `.hap`** is now published:
[`v5.3.0-alpha-ohos-core1`](https://github.com/tzhazuma/blender-harmonyos/releases/tag/v5.3.0-alpha-ohos-core1) — `blender-ohos-5.3.0-alpha-arm64.hap`
(2,186,133 bytes, sha256
`888203fc9ca9b5c1b6926585e09ddb21bebf7bfbd5ac0b1b10046bbe83dd5adb`), built by
[run 51638726451](https://github.com/tzhazuma/blender-harmonyos/actions/runs/51638726451).
It embeds cross-compiled Blender core libraries (`bf_blenlib`, `bf_dna`,
`bf_intern_ghost`, `bf_intern_clog`, `bf_intern_guardedalloc`,
`bf_intern_memutil`) in `libs/arm64-v8a/libblender_harmony.so` and drives them
from ArkUI: Blender's CDT (`delaunay_2d_calc`), Perlin noise (`noise::perlin` /
`perlin_fbm`) and 2D convex hull generate a terrain mesh that is rendered
through `GHOST_ContextEGL` on the `XComponent` surface, with the `GHOST_OHOS_*`
surface/redraw/keycode bridge linked in. The full `libblender.so` application
(Python, GPU/EEVEE, OIIO/OCIO, full UI) is still out of scope, and the `.hap`
has not been run on a physical device yet. See [Signed `.hap` release](#signed-hap-release)
and `docs/build-status.md` for exact evidence, scope and limits.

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

```bash
# Build + sign + audit + publish the .hap on GitHub Actions (ubuntu-latest)
gh workflow run build-blender-hap.yml -R tzhazuma/blender-harmonyos --ref main \
  -f release_tag=v5.3.0-alpha-ohos-core1
```

## Signed `.hap` release

Release: <https://github.com/tzhazuma/blender-harmonyos/releases/tag/v5.3.0-alpha-ohos-core1> (workflow run <https://github.com/tzhazuma/blender-harmonyos/actions/runs/51638726451>, **success**)

| Asset | Size (bytes) | SHA-256 |
| --- | --- | --- |
| `blender-ohos-5.3.0-alpha-arm64.hap` | 2,186,133 | `888203fc9ca9b5c1b6926585e09ddb21bebf7bfbd5ac0b1b10046bbe83dd5adb` |
| `SHA256SUMS.txt` | 101 | `86c49c65c9101556bfe4233a05c01aba5ceb3349554d150d47f09ddfabac81e4` |
| `build-summary.md` | 4,663 | `de95da07603891316b4cea5913a19939d303356283638ecfc1e3e716cfddc588` |
| `so-symbol-audit.txt` | 1,989 | `a17b39d99062b41889331f1fb0da00730dc475b19b64f2c42e8312d40235e7a1` |
| `blender-symbols.txt` | 705 | `552f5119d043cf13b2d6b2f42089e4f9df5bb5337a0e65cb4aaeeea65b7412b1` |
| `symbol-stats.txt` | 121 | `86c030a895b7508e5ef586cafa1b20a8326750cf05c94f54623413bdefc303fe` |
| `hap-contents.txt` | 775 | `b558d6e2429cb911c6f3b067b06efb4c86b3a8317769d25ee6cf9af1f120bd9b` |
| `elf-verification.txt` | 221 | `3f38d5360460492fb8c16466522585109c8b56dd1f558c42dd01fa62c8e7ea0a` |

### What is inside the `.hap`

- Bundle `org.blender.harmonyos`, versionName `5.3.0-alpha`, versionCode `105030001`, min API 12 (OpenHarmony 5.0), module `entry` (stage model, ArkTS `ets/modules.abc` 31,304 bytes).
- `libs/arm64-v8a/libblender_harmony.so` (764,848 bytes, ELF64 AArch64, dynamic symbols only — hvigor strips `.symtab`).
  - Static archives linked: `libbf_blenlib.a`, `libbf_intern_ghost.a`, `libbf_dna.a`, `libbf_intern_clog.a`, `libbf_intern_guardedalloc.a`, `libbf_intern_memutil.a` (built on the CI runner from Blender `android` branch commit `2ca6aa7b2800179e5e80ceff261168b274265e7a` + `patches/blender-android-ohos-ghost.patch`), plus `libfmt.a`, `libz.a`, `libzstd.a` from release `ohos-deps-v1`.
  - C ABI exported for the NAPI wrappers: `blender_version`, `blender_generate_terrain`, `blender_orbit`, `blender_zoom`, `blender_reset_camera`, `blender_set_wireframe`, `blender_render_frame`, `blender_status_json`, `blender_map_keycode`; plus the GHOST OHOS bridge: `GHOST_OHOS_surface_created/changed/destroyed`, `GHOST_OHOS_request_redraw`, `GHOST_OHOS_map_keycode`, `GHOST_OHOS_get_native_window`, ... and `GHOST_ContextEGL::initializeDrawingContext` from `bf_intern_ghost`.
  - NAPI exports (`Init`): `version`, `generateTerrain`, `orbit`, `zoom`, `resetCamera`, `setWireframe`, `renderFrame`, `status`, `mapKeycode`.
- `libs/arm64-v8a/libc++_shared.so` (1,262,104 bytes, from the OHOS NDK 12 native SDK).
- `DT_NEEDED`: `libace_napi.z.so`, `libace_ndk.z.so`, `libnative_window.so`, `libhilog_ndk.z.so`, `libEGL.so`, `libGLESv3.so`, `libc++_shared.so` (packaged), `libc.so` — all resolved.
- Dynamic symbols: 1,248 total; `BLI_` 160, `GHOST_` 64, `delaunay_2d` 1, `noise::perlin` 28, `convexhull` 2; includes `blender::meshintersect::delaunay_2d_calc<double>`, `blender::noise::perlin`, `blender::BLI_convexhull_2d`, `GHOST_ContextEGL::initializeDrawingContext()`, `GHOST_OHOS_surface_created`.

### What the ArkUI UI does

`harmony/entry/src/main/ets/pages/Index.ets` shows a full-screen `XComponent` (`blender_surface`, library `blender_harmony`) with an overlay:

- `Res` slider (8–56, step 4), `Height` slider (0.2–2.0), `Seed` slider (1–48) and a `Generate` button → `generateTerrain(resolution, heightScale, seed, jitter)` runs Blender's CDT + Perlin fBm on a jittered grid (plus `BLI_convexhull_2d` for stats) and returns vertex/triangle/hull/area/gen-ms stats.
- One-finger drag → `orbit(dx, dy)`; two-finger pinch → `zoom(delta)`; `Reset view` → `resetCamera()`; `Wire: ON/OFF` → `setWireframe()`.
- A 16 ms timer calls `renderFrame()`: `GHOST_ContextEGL` (from `bf_intern_ghost`) creates the EGL/GLES 3 context on the `OHNativeWindow` from `XComponent`, draws the shaded terrain + wireframe, and swaps; the overlay shows FPS, GL renderer string, mesh stats and the GHOST surface state.

### Verification performed

- CI (run <https://github.com/tzhazuma/blender-harmonyos/actions/runs/51638726451>, **success**): `hvigorw assembleHap` → `ohos_sign.py` → `verify-app success`; `scripts/verify_elf.py` OK; `scripts/verify_so_symbols.py` OK; `SHA256SUMS.txt` generated; Release published.
- Local re-download of the Release asset (`/home/azuma/harmonyos/work/verify-bl-hap/`):
  - `sha256sum` = `888203fc9ca9b5c1b6926585e09ddb21bebf7bfbd5ac0b1b10046bbe83dd5adb` == GitHub API asset digest == `SHA256SUMS.txt`.
  - `java -jar hap-sign-tool.jar verify-app -inFile blender-ohos-5.3.0-alpha-arm64.hap ...` → `verify-app success` (rc 0).
  - `unzip -l`: `ets/modules.abc`, `libs/arm64-v8a/libblender_harmony.so`, `libs/arm64-v8a/libc++_shared.so`, `module.json`, `resources.index`, `rpcid.sc`, `resources/...`.
  - `llvm-readelf -h`: `ELF64`, `AArch64`, `DYN` for both `.so` files.
  - `llvm-nm -D -C`: 1,248 dynamic symbols; `BLI_` 160, `GHOST_` 64, `delaunay_2d` 1, `noise::perlin` 28, `convexhull` 2; key functions present.
  - `scripts/verify_so_symbols.py`: 8/8 `NEEDED` libraries found (7 in OHOS sysroot stubs + packaged `libc++_shared.so`); 220/220 strong undefined symbols resolved; 3 unresolved weak (`__at_fini`, `__deregister_frame_info`, `__register_frame_info`).

### Honest limits

- Embedded Blender scope is the **core geometry/math libraries + GHOST OHOS backend**, not the full Blender application: no Python, no Cycles/EEVEE/GPU module (`bf_gpu`), no `libblender.so`, no scene/file I/O (`bf_dna` layouts are linked, there is no `blend` reader), no full `GHOST_SystemOHOS`/`GHOST_WindowOHOS` event loop (the demo uses `GHOST_ContextEGL` directly and links the `GHOST_OHOS_*` bridge functions; the bridge's `GHOST_SystemOHOS` consumer is not instantiated).
- **Not tested on a physical OpenHarmony/HarmonyOS device or emulator** — EGL surface creation, touch input and frame pacing were verified statically (ELF/symbol/link audit) and by successful build/sign/packaging only.
- Signed with the **public OpenHarmony debug materials** (`signing/`), intended for OpenHarmony devices/emulators; commercial HarmonyOS NEXT retail devices require a Huawei developer profile/certificate.
- The HAP's NAPI `.so` is stripped by hvigor (`DoNativeStrip`), so Blender symbols are verified via the dynamic symbol table (`.dynsym`), not `.symtab`.

## License

SPDX-License-Identifier: GPL-2.0-or-later. The patch, scripts and docs are
intended for upstreaming to Blender and follow Blender's GPL-2.0-or-later
licensing.
