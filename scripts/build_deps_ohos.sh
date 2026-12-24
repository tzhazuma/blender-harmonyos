#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Cross-build the foundational Blender 5.3 (android branch) dependencies for
# OpenHarmony 5.0 aarch64 (aarch64-unknown-linux-ohos, musl libc).
#
# Environment:
#   OHOS_NDK_ROOT      dir containing llvm/ and sysroot/ (auto-detected if unset)
#   OHOS_DEPS_WORK     work dir (downloads, sources, build trees)
#   OHOS_DEPS_PREFIX   staged dependency prefix (default $OHOS_DEPS_WORK/prefix)
#   OHOS_DEPS_DIST     dist dir for tarball / SHA256SUMS
#   JOBS               parallelism (default nproc)
#   OHOS_DEPS_SKIP_OPTIONAL=1  skip optional (OpenEXR chain, libxml2, tiff)
#
# Layout: every dependency installs into $PREFIX/<name>/{include,lib,...}
# matching Blender's precompiled `LIBDIR` layout.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLCHAIN_FILE="${OHOS_TOOLCHAIN_FILE:-$ROOT/cmake/ohos-aarch64-toolchain.cmake}"
WORK="${OHOS_DEPS_WORK:-$HOME/harmonyos/work/ohos-deps}"
PREFIX="${OHOS_DEPS_PREFIX:-$WORK/prefix}"
DIST="${OHOS_DEPS_DIST:-$WORK/dist}"
SRC="$WORK/src"
BUILD="$WORK/build"
DL="$WORK/downloads"
JOBS="${JOBS:-$(nproc)}"
DEPS_VERSION="v1"
TARBALL="blender-ohos-musl-deps-${DEPS_VERSION}.tar.xz"

log() { echo "[deps $(date +%H:%M:%S)] $*"; }

# --------------------------------------------------------------------------
# Locate OHOS native SDK
if [ -z "${OHOS_NDK_ROOT:-}" ]; then
  for c in "$HOME/.ohos-sdk/native" "$HOME/harmonyos/sdk5.0/unpacked/native/native" "/opt/ohos-sdk/native"; do
    if [ -x "$c/llvm/bin/aarch64-unknown-linux-ohos-clang" ]; then OHOS_NDK_ROOT="$c"; break; fi
  done
fi
if [ ! -x "${OHOS_NDK_ROOT:-}/llvm/bin/aarch64-unknown-linux-ohos-clang" ]; then
  log "ERROR: OHOS_NDK_ROOT not found. Run scripts/setup_ohos_sdk.sh or set OHOS_NDK_ROOT."
  exit 1
fi
export OHOS_NDK_ROOT
log "OHOS_NDK_ROOT=$OHOS_NDK_ROOT  PREFIX=$PREFIX  JOBS=$JOBS"
mkdir -p "$SRC" "$BUILD" "$DL" "$PREFIX" "$DIST"

# --------------------------------------------------------------------------
# Dependency versions pinned to Blender 5.3 build_files/build_environment/cmake/versions.cmake
V_ZLIB=1.3.1
U_ZLIB=https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz
V_ZSTD=1.5.7
U_ZSTD=https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz
V_PNG=1.6.58
U_PNG=https://github.com/pnggroup/libpng/archive/refs/tags/v1.6.58.tar.gz
V_JPEG=2.1.3
U_JPEG=https://github.com/libjpeg-turbo/libjpeg-turbo/archive/2.1.3.tar.gz
V_BROTLI=1.0.9
U_BROTLI=https://github.com/google/brotli/archive/refs/tags/v1.0.9.tar.gz
V_FREETYPE=2.13.3
U_FREETYPE=https://github.com/freetype/freetype/archive/refs/tags/VER-2-13-3.tar.gz
V_EXPAT=2.7.5
U_EXPAT=https://github.com/libexpat/libexpat/archive/R_2_7_5.tar.gz
V_OGG=1.3.5
U_OGG=https://github.com/xiph/ogg/releases/download/v1.3.5/libogg-1.3.5.tar.gz
V_VORBIS=1.3.7
U_VORBIS=https://github.com/xiph/vorbis/releases/download/v1.3.7/libvorbis-1.3.7.tar.gz
V_EIGEN=8a1083e9bf41b91fdea6546681f806154efdc25a
U_EIGEN=https://gitlab.com/libeigen/eigen/-/archive/8a1083e9bf41b91fdea6546681f806154efdc25a/eigen-8a1083e9bf41b91fdea6546681f806154efdc25a.tar.gz
V_FMT=12.1.0
U_FMT=https://github.com/fmtlib/fmt/archive/refs/tags/12.1.0.tar.gz
V_IMATH=3.2.2
U_IMATH=https://github.com/AcademySoftwareFoundation/Imath/archive/v3.2.2.tar.gz
V_DEFLATE=1.18
U_DEFLATE=https://github.com/ebiggers/libdeflate/archive/refs/tags/v1.18.tar.gz
V_OPENJPH=0.25.2
U_OPENJPH=https://github.com/aous72/OpenJPH/archive/refs/tags/0.25.2.tar.gz
V_OPENEXR=3.4.10
U_OPENEXR=https://github.com/AcademySoftwareFoundation/openexr/archive/v3.4.10.tar.gz
V_SSE2NEON=227cc413fb2d50b2a10073087be96b59d5364aea
U_SSE2NEON=https://github.com/DLTcollab/sse2neon/archive/227cc413fb2d50b2a10073087be96b59d5364aea.tar.gz
V_XML2=2.14.6
U_XML2=https://download.gnome.org/sources/libxml2/2.14/libxml2-2.14.6.tar.xz
V_TIFF=4.7.1
U_TIFF=https://gitlab.com/libtiff/libtiff/-/archive/v4.7.1/libtiff-v4.7.1.tar.gz

# dep name -> version/url used in manifest
declare -A DEP_VERSION DEP_URL
record_ver() { DEP_VERSION["$1"]="$2"; DEP_URL["$1"]="$3"; }

fetch() {
  local name="$1" url="$2" out="$DL/$1.tar"
  if [ -s "$out" ]; then log "cached $name"; return 0; fi
  log "download $name <- $url"
  for attempt in 1 2 3 4; do
    if curl -fL --retry 4 --retry-delay 3 --connect-timeout 20 --max-time 600 -o "$out.part" "$url"; then
      mv "$out.part" "$out"; return 0
    fi
    rm -f "$out.part"; sleep 3
  done
  log "ERROR: download failed: $url"; return 1
}

extract() {
  local name="$1" url="$2"
  record_ver "$name" "$3" "$url"
  fetch "$name" "$url" || return 1
  rm -rf "$SRC/$name" || return 1
  mkdir -p "$SRC/$name" || return 1
  tar -xf "$DL/$name.tar" -C "$SRC/$name" --strip-components=1 || return 1
}

# cmake_dep <name> <source-subdir> [extra cmake args...]
cmake_dep() {
  local name="$1" subdir="$2"; shift 2
  local src="$SRC/$name/$subdir"
  local bld="$BUILD/$name"
  local pfx="$PREFIX/$name"
  if [ -f "$pfx/.built" ] && [ "${OHOS_DEPS_REBUILD:-0}" != "1" ]; then
    log "skip $name (already built)"
    return 0
  fi
  log "configure+build $name"
  rm -rf "$bld" "$pfx" || return 1
  cmake -S "$src" -B "$bld" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN_FILE" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$pfx" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_FIND_ROOT_PATH="$OHOS_NDK_ROOT/sysroot;$PREFIX" \
    "$@" || return 1
  cmake --build "$bld" -j "$JOBS" || return 1
  cmake --install "$bld" || return 1
  mkdir -p "$pfx" || return 1
  touch "$pfx/.built"
}

# Run a step; if optional and fails, log and continue.
OPTIONAL_FAILURES=""
run_dep() {
  local opt="$1" name="$2"; shift 2
  if [ "$opt" = "optional" ] && [ "${OHOS_DEPS_SKIP_OPTIONAL:-0}" = "1" ]; then
    log "skip optional $name"; return 0
  fi
  if ! "$@"; then
    if [ "$opt" = "optional" ]; then
      log "WARNING: optional dependency $name failed; continuing"
      OPTIONAL_FAILURES="$OPTIONAL_FAILURES $name"
      return 0
    fi
    log "ERROR: required dependency $name failed"
    exit 1
  fi
}

# --------------------------------------------------------------------------
# 1. zlib
dep_zlib() {
  extract zlib "$U_ZLIB" "$V_ZLIB"
  cmake_dep zlib . \
    -DZLIB_BUILD_EXAMPLES=OFF -DZLIB_BUILD_TESTING=OFF -DZLIB_COMPAT=OFF
}
# 2. zstd
dep_zstd() {
  extract zstd "$U_ZSTD" "$V_ZSTD"
  cmake_dep zstd build/cmake \
    -DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_SHARED=OFF -DZSTD_BUILD_STATIC=ON \
    -DZSTD_BUILD_TESTS=OFF -DZSTD_LEGACY_SUPPORT=OFF -DZSTD_LZMA_SUPPORT=OFF \
    -DZSTD_ZLIB_SUPPORT=OFF -DZSTD_LZ4_SUPPORT=OFF -DZSTD_MULTITHREAD_SUPPORT=ON
}
# 3. libjpeg-turbo (no SIMD: avoids NASM/SIMD asm in cross builds)
dep_jpeg() {
  extract jpeg "$U_JPEG" "$V_JPEG"
  cmake_dep jpeg . \
    -DWITH_JPEG8=ON -DENABLE_STATIC=ON -DENABLE_SHARED=OFF -DWITH_SIMD=OFF \
    -DWITH_TURBOJPEG=OFF -DCMAKE_INSTALL_LIBDIR="$PREFIX/jpeg/lib"
}
# 4. brotli
dep_brotli() {
  extract brotli "$U_BROTLI" "$V_BROTLI"
  cmake_dep brotli . -DBROTLI_DISABLE_TESTS=ON
}
# 5. libpng (after zlib)
dep_png() {
  extract png "$U_PNG" "$V_PNG"
  cmake_dep png . \
    -DPNG_SHARED=OFF -DPNG_STATIC=ON -DPNG_TESTS=OFF -DPNG_TOOLS=OFF \
    -DPNG_EXECUTABLES=OFF \
    -DPNG_ARM_NEON=on -DPNG_HARDWARE_OPTIMIZATIONS=ON \
    -DZLIB_LIBRARY="$PREFIX/zlib/lib/libz.a" \
    -DZLIB_INCLUDE_DIR="$PREFIX/zlib/include"
}
# 6. freetype (brotli + zlib, no harfbuzz/png/bzip2)
dep_freetype() {
  extract freetype "$U_FREETYPE" "$V_FREETYPE"
  cmake_dep freetype . \
    -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_PNG=ON \
    -DFT_REQUIRE_BROTLI=ON -DFT_REQUIRE_ZLIB=ON \
    -DBROTLIDEC_INCLUDE_DIRS="$PREFIX/brotli/include" \
    -DBROTLIDEC_LIBRARIES="$PREFIX/brotli/lib/libbrotlidec-static.a;$PREFIX/brotli/lib/libbrotlicommon-static.a" \
    -DZLIB_LIBRARY="$PREFIX/zlib/lib/libz.a" \
    -DZLIB_INCLUDE_DIR="$PREFIX/zlib/include"
}
# 7. expat
dep_expat() {
  extract expat "$U_EXPAT" "$V_EXPAT"
  cmake_dep expat expat \
    -DEXPAT_BUILD_DOCS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF \
    -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_SHARED_LIBS=OFF
}
# 8. ogg + vorbis
dep_ogg() {
  extract ogg "$U_OGG" "$V_OGG"
  cmake_dep ogg . -DINSTALL_DOCS=OFF -DBUILD_SHARED_LIBS=OFF
}
dep_vorbis() {
  extract vorbis "$U_VORBIS" "$V_VORBIS"
  cmake_dep vorbis . \
    -DOGG_ROOT="$PREFIX/ogg" \
    -DOGG_INCLUDE_DIR="$PREFIX/ogg/include" \
    -DOGG_LIBRARY="$PREFIX/ogg/lib/libogg.a"
}
# 9. eigen (header-only)
dep_eigen() {
  extract eigen "$U_EIGEN" "$V_EIGEN"
  cmake_dep eigen . \
    -DBUILD_TESTING=OFF -DEIGEN_BUILD_TESTING=OFF -DEIGEN_BUILD_DOC=OFF \
    -DEIGEN_BUILD_DEMOS=OFF -DEIGEN_BUILD_BLAS=OFF -DEIGEN_BUILD_LAPACK=OFF \
    -DEIGEN_BUILD_BTL=OFF -DEIGEN_BUILD_SPBENCH=OFF
}
# 10. fmt
dep_fmt() {
  extract fmt "$U_FMT" "$V_FMT"
  cmake_dep fmt . -DFMT_TEST=OFF -DFMT_DOC=OFF -DFMT_INSTALL=ON
}
# 11. imath -> deflate -> openjph -> openexr (Blender OpenEXR stack)
dep_imath() {
  extract imath "$U_IMATH" "$V_IMATH"
  cmake_dep imath . -DBUILD_TESTING=OFF -DIMATH_INSTALL_PKG_CONFIG=OFF
}
dep_deflate() {
  extract deflate "$U_DEFLATE" "$V_DEFLATE"
  cmake_dep deflate . -DLIBDEFLATE_BUILD_STATIC_LIB=ON -DLIBDEFLATE_BUILD_SHARED_LIB=OFF \
    -DLIBDEFLATE_BUILD_GZIP=OFF
}
dep_openjph() {
  extract openjph "$U_OPENJPH" "$V_OPENJPH"
  cmake_dep openjph . -DOJPH_BUILD_TESTS=OFF -DOJPH_ENABLE_TIFF_SUPPORT=OFF \
    -DOJPH_BUILD_EXECUTABLES=OFF
}
dep_openexr() {
  extract openexr "$U_OPENEXR" "$V_OPENEXR"
  cmake_dep openexr . \
    -DBUILD_TESTING=OFF -DOPENEXR_BUILD_TOOLS=OFF -DOPENEXR_INSTALL_TOOLS=OFF \
    -DOPENEXR_BUILD_EXAMPLES=OFF -DOPENEXR_INSTALL_EXAMPLES=OFF \
    -DOPENEXR_BUILD_BOTH_STATIC_SHARED=OFF \
    -DImath_DIR="$PREFIX/imath/lib/cmake/Imath" \
    -Dlibdeflate_DIR="$PREFIX/deflate/lib/cmake/libdeflate" \
    -Dopenjph_DIR="$PREFIX/openjph/lib/cmake/openjph"
}
# 12. libxml2 (optional; optional dependency of OIIO/others)
dep_xml2() {
  extract xml2 "$U_XML2" "$V_XML2"
  cmake_dep xml2 . \
    -DLIBXML2_WITH_ICONV=OFF -DLIBXML2_WITH_LZMA=OFF -DLIBXML2_WITH_ZLIB=ON \
    -DLIBXML2_WITH_PYTHON=OFF -DLIBXML2_WITH_TESTS=OFF -DLIBXML2_WITH_PROGRAMS=OFF \
    -DLIBXML2_WITH_FTP=OFF -DLIBXML2_WITH_HTTP=OFF -DLIBXML2_WITH_HTML=OFF \
    -DLIBXML2_WITH_C14N=OFF -DLIBXML2_WITH_CATALOG=OFF -DLIBXML2_WITH_DEBUG=OFF \
    -DLIBXML2_WITH_SAX1=OFF -DLIBXML2_WITH_MODULES=OFF -DLIBXML2_WITH_ICU=OFF \
    -DLIBXML2_WITH_SCHEMAS=OFF -DLIBXML2_WITH_SCHEMATRON=OFF \
    -DZLIB_LIBRARY="$PREFIX/zlib/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/zlib/include"
}
# 13. tiff (optional)
dep_tiff() {
  extract tiff "$U_TIFF" "$V_TIFF"
  cmake_dep tiff . \
    -Dtiff-tools=OFF -Dtiff-tests=OFF -Dtiff-contrib=OFF -Dtiff-docs=OFF \
    -Dtiff-install=ON -Dzlib=ON -Djpeg=ON -Dwebp=OFF -Dlzma=OFF -Dzstd=OFF \
    -Djbig=OFF -Dlibdeflate=OFF -DZLIB_LIBRARY="$PREFIX/zlib/lib/libz.a" \
    -DZLIB_INCLUDE_DIR="$PREFIX/zlib/include" \
    -DJPEG_LIBRARY="$PREFIX/jpeg/lib/libjpeg.a" \
    -DJPEG_INCLUDE_DIR="$PREFIX/jpeg/include"
}
# sse2neon single header
dep_sse2neon() {
  extract sse2neon "$U_SSE2NEON" "$V_SSE2NEON" || return 1
  mkdir -p "$PREFIX/sse2neon" || return 1
  cp "$SRC/sse2neon/sse2neon.h" "$PREFIX/sse2neon/sse2neon.h" || return 1
  touch "$PREFIX/sse2neon/.built"
}

run_dep required zlib dep_zlib
run_dep required zstd dep_zstd
run_dep required jpeg dep_jpeg
run_dep required brotli dep_brotli
run_dep required png dep_png
run_dep required freetype dep_freetype
run_dep required expat dep_expat
run_dep required ogg dep_ogg
run_dep required vorbis dep_vorbis
run_dep required eigen dep_eigen
run_dep required fmt dep_fmt
run_dep required sse2neon dep_sse2neon
run_dep optional imath dep_imath
run_dep optional deflate dep_deflate
run_dep optional openjph dep_openjph
run_dep optional openexr dep_openexr
run_dep optional xml2 dep_xml2
run_dep optional tiff dep_tiff

# --------------------------------------------------------------------------
# Manifest + ELF verification
log "verifying ELF64 AArch64 for all libs"
python3 "$ROOT/scripts/verify_elf.py" --prefix "$PREFIX" \
  --manifest "$PREFIX/elf-verification.tsv" "$PREFIX" | tee "$PREFIX/elf-verification.txt"
# verify_elf exits non-zero on any mismatch (set -e propagates)

# Persistent dep-name -> version/url map consumed by the manifest generator.
{
  for n in "${!DEP_VERSION[@]}"; do printf '%s\t%s\t%s\n' "$n" "${DEP_VERSION[$n]}" "${DEP_URL[$n]}"; done
} > "$WORK/.dep-versions"

python3 - "$PREFIX" "$PREFIX/MANIFEST.tsv" "$WORK/.dep-versions" <<'PYEOF'
import hashlib, os, sys
prefix, out, verfile = sys.argv[1], sys.argv[2], sys.argv[3]
vers = {}
for line in open(verfile, encoding="utf-8"):
    n, v, u = line.rstrip("\n").split("\t")
    vers[n] = (v, u)
rows = []
for dep in sorted(os.listdir(prefix)):
    dp = os.path.join(prefix, dep)
    if not os.path.isdir(dp) or dep.startswith("."):
        continue
    v, u = vers.get(dep, ("", ""))
    for root, _, names in os.walk(dp):
        for name in sorted(names):
            if name.startswith("."):
                continue
            fp = os.path.join(root, name)
            if not os.path.isfile(fp):
                continue
            rel = os.path.relpath(fp, prefix)
            h = hashlib.sha256()
            with open(fp, "rb") as f:
                for blk in iter(lambda: f.read(1 << 20), b""):
                    h.update(blk)
            rows.append((dep, v, rel, str(os.path.getsize(fp)), h.hexdigest(), u))
with open(out, "w", encoding="utf-8") as f:
    f.write("# dep\tversion\tpath\tsize_bytes\tsha256\tsource_url\n")
    for r in rows:
        f.write("\t".join(r) + "\n")
print(f"manifest: {len(rows)} files -> {out}")
PYEOF
# --------------------------------------------------------------------------
# Package
log "packaging $TARBALL"
rm -f "$DIST/$TARBALL" "$DIST/$TARBALL.part"
tar -cJf "$DIST/$TARBALL.part" -C "$WORK" prefix
mv "$DIST/$TARBALL.part" "$DIST/$TARBALL"
cp "$PREFIX/MANIFEST.tsv" "$DIST/MANIFEST.tsv"
cp "$PREFIX/elf-verification.txt" "$DIST/elf-verification.txt"
cp "$PREFIX/elf-verification.tsv" "$DIST/elf-verification.tsv"
(
  cd "$DIST"
  sha256sum "$TARBALL" > SHA256SUMS.txt
  sha256sum MANIFEST.tsv >> SHA256SUMS.txt
)
ls -la "$DIST"
cat "$DIST/SHA256SUMS.txt"
[ -z "$OPTIONAL_FAILURES" ] || log "optional deps failed:${OPTIONAL_FAILURES}"
log "done"
