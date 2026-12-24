# Build status — Blender on OpenHarmony (aarch64-unknown-linux-ohos, musl)

Pinned upstream: `blender/blender` branch `android`, commit
`2ca6aa7b2800179e5e80ceff261168b274265e7a` (Blender 5.3.0-alpha).
Toolchain: OpenHarmony 5.0.0.71 Release native SDK (API 12), Clang 15.0.4,
`aarch64-unknown-linux-ohos` (musl), lld from the same NDK, `-O2 -fno-lto`.
Host: Ubuntu (WSL2 locally, `ubuntu-latest` on CI), x86_64.

## 1. Verified locally (this commit's patch + scripts)

### 1.1 Dependency cross-build (`scripts/build_deps_ohos.sh`) — PASS

Staged prefix: `ohos-deps/prefix/<dep>`, archive `blender-ohos-musl-deps-v1.tar.xz`.
All 18 dependencies built with OHOS Clang 15 and passed
`scripts/verify_elf.py` (every `.a` member + `.so` is ELF64 little-endian
EM_AARCH64; `bad=0`):

| dep | version | library artifacts |
| --- | --- | --- |
| zlib | 1.3.1 | `libz.a` (+ `libz.so.1.3.1`) |
| zstd | 1.5.7 | `libzstd.a` |
| libjpeg-turbo | 2.1.3 (SIMD off, JPEG8 ABI) | `libjpeg.a` |
| brotli | 1.0.9 | `libbrotlicommon-static.a`, `libbrotlidec-static.a`, `libbrotlienc-static.a` (+ `.so`) |
| libpng | 1.6.58 (ARM NEON on) | `libpng16.a` |
| freetype | 2.13.3 (zlib + brotli) | `libfreetype.a` |
| expat | 2.7.5 | `libexpat.a` |
| libogg | 1.3.5 | `libogg.a` |
| libvorbis | 1.3.7 | `libvorbis.a`, `libvorbisenc.a`, `libvorbisfile.a` |
| Eigen | 8a1083e9bf41b91fdea6546681f806154efdc25a (Blender 5.3 pin) | header-only (`Eigen3Config.cmake`, no BLAS/LAPACK libs) |
| fmt | 12.1.0 | `libfmt.a` |
| Imath | 3.2.2 | `libImath-3_2.a` |
| libdeflate | 1.18 | `libdeflate.a` |
| OpenJPH | 0.25.2 | `libopenjph.a` |
| OpenEXR | 3.4.10 | `libOpenEXR-3_4.a`, `libOpenEXRCore-3_4.a`, `libOpenEXRUtil-3_4.a`, `libIex-3_4.a`, `libIlmThread-3_4.a` |
| libxml2 | 2.14.6 | `libxml2.a` |
| libtiff | 4.7.1 | `libtiff.a` |
| sse2neon | 227cc413fb2d50b2a10073087be96b59d5364aea | header `sse2neon/sse2neon.h` |

Note: Blender 5.3 no longer depends on Boost; it was not built.
`MANIFEST.tsv` records every installed file with size + SHA-256 + source URL.

Local dist: `blender-ohos-musl-deps-v1.tar.xz` 4,910,092 bytes,
sha256 `0faf6915bd31ed89086d859ab5107951f4d5f2b74789bbea751371fac5773254`
(the CI run publishes the canonical artifact and hash on release `ohos-deps-v1`).

### 1.2 Blender configure for OHOS — PASS

`scripts/configure_blender_ohos.sh` (CMake 4.3.4 + Ninja, OHOS Clang 15,
`BLENDER_OHOS=ON`, `WITH_PYTHON=OFF`, `WITH_OPENGL_BACKEND=ON`,
`WITH_VULKAN_BACKEND=OFF`, Cycles/USD/Alembic/MaterialX/OpenVDB/TBB/etc. OFF,
`LIBDIR=ohos-deps/prefix`) completes `-- Configuring done / -- Generating done`.

Found from the OHOS prefix: JPEG, PNG, ZLIB, Zstd, Freetype, Brotli, Eigen3,
fmt, sse2neon, OpenEXR (+ Imath/openjph/libdeflate).

### 1.3 Host tools — PASS

`ninja host_tools` builds `makesdna`, `makesrna`, `datatoc`, `shader_tool`,
`msgfmt` for the x86_64 host (needed for Blender's generated DNA/RNA sources).
The host sub-build is configured with the same `BLENDER_OHOS` switch so it uses
the host's system dev libraries instead of the musl prefix.

### 1.4 Cross-compiled OHOS targets — PASS

Every object below is ELF64 little-endian AArch64 (`verify_elf.py`: 164 ELF
members checked, 0 bad):

| artifact | members / objects | notes |
| --- | --- | --- |
| `lib/libbf_blenlib.a` | 139 objects, 4,345,752 bytes | full BLI core (math, containers, strings, threading via musl pthreads, kdtree, delaunay, index masks, etc.) |
| `lib/libbf_dna.a` | 5 objects, 461,870 bytes | generated DNA for the target |
| `lib/libbf_intern_ghost.a` | 19 objects, 352,278 bytes | full GHOST including **GHOST OHOS**: `GHOST_SystemOHOS.cc.o`, `GHOST_WindowOHOS.cc.o`, `GHOST_OHOS_bridge.cc.o`, `GHOST_ContextEGL.cc.o` (OHOS GLES/EGL path), `GHOST_SystemPathsUnix.cc.o` |
| `GHOST_OHOS_NAPI.o` | 1 object, 7,496 bytes | ArkUI XComponent NAPI glue (surface + touch + mouse + key callbacks) |

Additionally ~1,450 other object files were compiled on the way to
`bf_intern_ghost` (RNA, blenkernel, GPU, nodes, editors, ...), with only the
four Clang 15 compatibility issues listed in §3 needing patches. The build
stopped only when the NAPI glue was added separately; `bf_blenlib`,
`bf_dna` and `bf_intern_ghost` archives all link successfully with `llvm-ar`.

`bf_intern_ghost.a` archive members:
`GHOST_Buttons`, `GHOST_CallbackEventConsumer`, `GHOST_Context`,
`GHOST_ContextNone`, `GHOST_ContextEGL`, `GHOST_EventManager`, `GHOST_ISystem`,
`GHOST_ISystemPaths`, `GHOST_ModifierKeys`, `GHOST_PathUtils`, `GHOST_Rect`,
`GHOST_System`, `GHOST_TimerManager`, `GHOST_Window`, `GHOST_WindowManager`,
`GHOST_SystemOHOS`, `GHOST_WindowOHOS`, `GHOST_OHOS_bridge`,
`GHOST_SystemPathsUnix` (all `.cc.o`).

## 2. Patches applied (all in `patches/blender-android-ohos-ghost.patch`)

- **OHOS CMake platform**: `BLENDER_OHOS` option → `OHOS` variable; relax Clang
  >= 17 check for OHOS (NDK 15 accepted); GHOST OHOS backend selected instead
  of X11/Wayland/SDL; X11/Wayland/DBUS/IME/NDOF/Pulse/PipeWire/JACK/Hydra/NDOF
  auto-disabled; portable install; platform_unix included for OHOS.
- **GHOST OHOS backend** (`intern/ghost/intern/`):
  - `GHOST_SystemOHOS.{hh,cc}`: system factory, event queue drain, pointer /
    wheel / key / text mapping, capability flags, offscreen EGL pbuffer context.
  - `GHOST_WindowOHOS.{hh,cc}`: wraps ArkUI `OHNativeWindow*`, creates GEES
    3.2→3.0→2.0 `GHOST_ContextEGL` contexts, pbuffer fallback when no surface
    is attached, surface lifecycle/resize handling.
  - `GHOST_OHOS_bridge.{h,cc}`: C API for NAPI glue (`GHOST_OHOS_surface_created`,
    `GHOST_OHOS_surface_created_from_id`, `GHOST_OHOS_on_pointer`,
    `GHOST_OHOS_on_wheel`, `GHOST_OHOS_on_key`, `GHOST_OHOS_on_text`,
    `GHOST_OHOS_request_redraw`, ...) with a thread-safe queue, OHOS `KEY_*` →
    `GHOST_TKey` mapping, `OH_NativeWindow_CreateNativeWindowFromSurfaceId`.
  - `GHOST_OHOS_NAPI.cc`: ArkUI `XComponent` NAPI module (`Init` unwraps
    `OH_NATIVE_XCOMPONENT_OBJ`, registers `OH_NativeXComponent_Callback`,
    mouse and key callbacks, plus `surfaceCreatedFromId`/`surfaceDestroyed`/
    `requestRedraw` JS functions).
  - `GHOST_ISystem.cc`: creates `GHOST_SystemOHOS` for `WITH_GHOST_OHOS`.
  - `GHOST_ContextEGL.{hh,cc}` + `GHOST_Context.cc`: on `__OHOS__` includes
    `<EGL/egl.h>`, `<EGL/eglext.h>`, `<GLES3/gl3.h>` directly and replaces the
    seven `epoxy_egl_version` / `epoxy_has_egl_extension` calls with native EGL
    queries; falls back to `eglGetPlatformDisplay(EGL_PLATFORM_OHOS_KHR, ...)`.
- **Dependency checks**: `platform_unix.cmake` sets OHOS find roots, makes
  Epoxy non-required (OHOS links `-lEGL -lGLESv3` directly), makes
  OpenEXR/OpenImageIO/OpenColorIO non-required for now; `dependency_targets.cmake`
  provides placeholder `OpenImageIO::OpenImageIO`, `OpenColorIO::OpenColorIO`,
  `OpenEXR::OpenEXR` INTERFACE targets when absent.
- **Host tools**: `host_tools.cmake` forwards `BLENDER_OHOS`; CMakeLists uses
  host `python3` instead of the missing `lib/linux_x64` precompiled Python for
  OHOS cross builds; skips the `startup.blend` Git-LFS pointer check on OHOS.
- **Clang 15 compatibility fixes**:
  - toolchain: `-D_LIBCPP_ENABLE_EXPERIMENTAL` (enables libc++ 15's
    `std::ranges::sort` / `upper_bound` / `reverse`).
  - `source/blender/blenlib/BLI_ustring.hh`: use `static const inline` for
    `UString::EMPTY_ENTRY` on `__OHOS__` (libc++ 15 has no constexpr
    `std::string` allocation).
  - `source/blender/blenlib/intern/kdtree.cc`: `template allocate_array<Node>`
    (same fix as the Android Clang 19 port).
  - `source/blender/makesrna/intern/rna_path.cc`: braced aggregate init
    (`rna_path::LookupKey{...}`, `LookupIndex{...}`, `Member{...}`).
  - `source/blender/blenkernel/BKE_node_socket_value.hh`: `typename T::generic_type`.

## 3. Not done / blockers remaining

Honest scope boundaries — none of these are claimed as working:

1. **No `libblender.so`, no executable, no `.hap`.** Only static archives and
   object files were produced. Linking the final shared library was not
   attempted.
2. **OpenImageIO and OpenColorIO are not cross-built for musl.** They are
   required by Blender's full build (`imbuf`, colour management, GPU shader
   data). Placeholder targets let core libraries configure and compile, but
   `bf_imbuf`/`libblender.so` need real OIIO/OCIO builds. OCIO 2.5.0 + OIIO
   3.1.13.1 on musl is the largest remaining dependency task (expat, yaml-cpp,
   pugixml, libtiff, webp, etc.).
3. **Python embedding disabled** (`WITH_PYTHON=OFF`). CPython 3.11.9 already
   cross-compiles to OHOS musl in a sibling effort; it must be wired into
   `LIBDIR/python` and `WITH_PYTHON=ON`.
4. **GPU / GLES**: GHOST compiles with the OHOS EGL/GLES3 headers and
   `GHOST_ContextEGL`, but `source/blender/gpu` still includes `<epoxy/gl.h>`
   and desktop-GL entry points. A GLES3 compatibility shim (or building
   epoxy for OHOS with EGL only) is required before `bf_gpu` and the final
   link.
5. **Vulkan backend disabled** for OHOS (`WITH_VULKAN_BACKEND=OFF`); OHOS
   sysroot provides `libvulkan.so`, and `GHOST_ContextVK` can be extended with
   an OHOS surface path later.
6. **Cycles, OpenVDB, Alembic, USD, MaterialX, Embree, OIDN, FFmpeg,
   Audaspace, libsndfile, Haru, Potrace, TBB, GMP, Libmv, Freestyle** are
   disabled. Wavelet/Forrest-heavy and Fortran dependencies are out of scope
   for this milestone.
7. **Runtime not tested on a device/emulator.** The XComponent hand-off, EGL
   surface creation, input mapping and `.hap` packaging/signing with
   `hvigor` remain unverified at runtime. `GHOST_OHOS_NAPI.cc` was
   compile-checked (ELF64 AArch64 object) but not linked into a NAPI module
   nor loaded by ArkUI.
8. **LFS datafiles** (`startup.blend`, icons, etc.) were not fetched; the
   configure LFS guard is skipped for OHOS compile probes. Packaging needs
   `git lfs pull` or datafiles from Blender's release mirrors.

## 4. Next steps towards a `.hap`

1. Cross-build OIIO + OCIO (+ expat/yaml-cpp/pugixml/webp/tiff) for OHOS musl
   and add them to `scripts/build_deps_ohos.sh`.
2. Add CPython 3.11.9 (`libpython3.11.so`) + enable `WITH_PYTHON=ON`.
3. Add a GLES3 shim for `source/blender/gpu/opengl` and switch GPU backend to
   GLES (or build epoxy for OHOS with EGL-only).
4. Link `libblender.so` with `-shared`, verify `readelf -d` NEEDED entries only
   reference OHOS system libs + bundled musl libs, strip with `llvm-strip`.
5. Build `libghost_ohos.so` NAPI module from `GHOST_OHOS_NAPI.cc` linked against
   `libblender.so`, `libace_napi.z.so`, `libace_ndk.z.so`, `libnative_window.so`.
6. Create an ArkUI `XComponent({ id, type: 'surface', libraryname: 'ghost_ohos' })`
   entry in an `entry` module, package with `hvigorw assembleHap`, sign, and
   test on an OpenHarmony device/emulator.
7. Wire Blender's `BLI_system_backend` / `GHOST_ISystem` startup under the
   NAPI worker or main thread as appropriate, and handle lifecycle
   (background/foreground surface destroy/recreate).


## 5. CI verification (GitHub Actions, ubuntu-latest, 2026-12-24)

- `build-deps.yml` run <https://github.com/tzhazuma/blender-harmonyos/actions/runs/51521971754>
  — **success**. Published release <https://github.com/tzhazuma/blender-harmonyos/releases/tag/ohos-deps-v1>:
  - `blender-ohos-musl-deps-v1.tar.xz` 4,929,852 bytes, sha256
    `9d2e5d63b15acec2cc841ff39729cb44cc107e7a4d082a7853679a6cc09aa6cc`
  - `SHA256SUMS.txt`, `MANIFEST.tsv` (302,493 bytes), `elf-verification.txt`
    (1,176 bytes; every checked member `OK`), `elf-verification.tsv`.
- `build-blender-ohos.yml` run <https://github.com/tzhazuma/blender-harmonyos/actions/runs/51522654180>
  — **success**. All steps green: SDK setup, host dev packages + ccache,
  deps release asset fetch + `sha256sum -c`, Blender tarball fetch, patch apply
  (`patch -p1`), OHOS configure, host tools, `bf_blenlib` + `bf_intern_ghost`,
  NAPI glue compile, ELF verification, packaging, release publish.
  Published release <https://github.com/tzhazuma/blender-harmonyos/releases/tag/ohos-core-v1>:
  - `blender-ohos-core-v1.tar.xz` 840,600 bytes, sha256
    `8dd9dc4a0487e57af5ae9eb6f67aeca41975ab4a941ccd8885c79c4e2201b9d5`
    (contains `lib/libbf_blenlib.a`, `lib/libbf_intern_ghost.a`,
    `lib/libbf_dna.a`, `GHOST_OHOS_NAPI.o`, `dist/elf-verification.*`,
    `dist/build-summary.txt`)
  - `build-summary.txt` 4,800 bytes, sha256
    `2440174216dfb44f067efb9738a7a6f32fd946bbfdc78ad82e9cd50dde340ae3`
  - `elf-verification.tsv` 142 bytes, sha256
    `0772444143e0b1b6ef5b39783e12c16bf3fee44bc481dd8520cdb34ec74d8c48`
    (4 rows: `GHOST_OHOS_NAPI.o` 1, `libbf_blenlib.a` 139, `libbf_dna.a` 5,
    `libbf_intern_ghost.a` 19 — all `OK`)
  - `SHA256SUMS.txt` 265 bytes, sha256
    `1a4ed1b42f39fe86893b985f8bc78c141120783ffe884056e9349f0548850b52`
  - CI build summary: total `.o` 1,507; `libbf_blenlib.a` 4,345,752 bytes
    (139 objects), `libbf_intern_ghost.a` 352,278 bytes (19 objects),
    `libbf_dna.a` 461,870 bytes (5 objects), `GHOST_OHOS_NAPI.o` 7,496 bytes.
- Workflow artifacts are retained for 90 days under each run (`blender-ohos-musl-deps-v1`,
  `blender-ohos-core-libs`).
