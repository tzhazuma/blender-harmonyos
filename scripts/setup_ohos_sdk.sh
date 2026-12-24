#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Fetch and prune the OpenHarmony 5.0 (API 12) native SDK for Linux x86_64.
#
# Output layout ($TC_ROOT/native):
#   llvm/bin/            clang-15, lld, llvm-ar, llvm-ranlib, llvm-readelf, ...
#   llvm/lib/clang/...   compiler resource dir (headers + aarch64 runtime)
#   llvm/lib/aarch64-linux-ohos/  libc++, libc++abi, libunwind
#   sysroot/             musl headers + API 12 stub libraries
#
# Set OHOS_NDK_ROOT=$TC_ROOT/native afterwards (scripts do this automatically).
# If OHOS_SDK_LOCAL points at an already extracted native dir, it is copied /
# pruned instead of downloading.
set -euo pipefail

TC_ROOT="${TC_ROOT:-$HOME/.ohos-sdk}"
SDK_URL="${OHOS_SDK_URL:-https://mirrors.huaweicloud.com/openharmony/os/5.0.0-Release/ohos-sdk-windows_linux-public.tar.gz}"
SDK_VERSION_DIR="5.0.0.71-Release"
NATIVE_MEMBER="linux/native-linux-x64-${SDK_VERSION_DIR}.zip"
CACHE_DIR="${TC_ROOT}/downloads"
DEST="${TC_ROOT}/native"
MARKER="${DEST}/.pruned-ok"

log() { echo "[setup_ohos_sdk] $*"; }

if [ -f "$MARKER" ] && [ -x "${DEST}/llvm/bin/clang-15" ]; then
  log "pruned SDK already present at ${DEST}"
  exit 0
fi

mkdir -p "$CACHE_DIR" "$TC_ROOT"

src=""
if [ -n "${OHOS_SDK_LOCAL:-}" ] && [ -d "${OHOS_SDK_LOCAL}" ]; then
  src="$OHOS_SDK_LOCAL"
  log "using local SDK at ${src}"
else
  tar="$CACHE_DIR/ohos-sdk.tar.gz"
  if [ ! -s "$tar" ] || [ "${OHOS_SDK_FORCE_DOWNLOAD:-0}" = "1" ]; then
    log "downloading ${SDK_URL}"
    curl -fL --retry 8 --retry-delay 5 --retry-all-errors --connect-timeout 20 \
      -C - -o "$tar" "$SDK_URL" || {
        # Server may not support resume; retry clean.
        rm -f "$tar"
        curl -fL --retry 8 --retry-delay 5 --retry-all-errors --connect-timeout 20 \
          -o "$tar" "$SDK_URL"
      }
  fi
  log "extracting ${NATIVE_MEMBER}"
  rm -rf "$TC_ROOT/raw" && mkdir -p "$TC_ROOT/raw"
  tar -xzf "$tar" -C "$TC_ROOT/raw" "$NATIVE_MEMBER"
  unzip -q -o "$TC_ROOT/raw/$NATIVE_MEMBER" -d "$TC_ROOT/raw/unpacked"
  if [ -d "$TC_ROOT/raw/unpacked/native/native" ]; then
    src="$TC_ROOT/raw/unpacked/native/native"
  elif [ -d "$TC_ROOT/raw/unpacked/native" ]; then
    src="$TC_ROOT/raw/unpacked/native"
  else
    log "ERROR: cannot locate native SDK inside zip"; find "$TC_ROOT/raw/unpacked" -maxdepth 3; exit 1
  fi
  rm -f "$tar"
fi

log "pruning toolchain into ${DEST}"
rm -rf "$DEST"
mkdir -p "${DEST}/llvm/bin" "${DEST}/llvm/lib/clang" "${DEST}/llvm/lib/aarch64-linux-ohos"

# Wrapper scripts + real compiler binaries and symlinks.
for f in clang-15 clang clang++ clang-cpp \
         aarch64-unknown-linux-ohos-clang aarch64-unknown-linux-ohos-clang++ \
         lld ld.lld \
         llvm-ar llvm-ranlib llvm-nm llvm-readelf llvm-readobj \
         llvm-strip llvm-objcopy llvm-objdump llvm-symbolizer; do
  if [ -e "${src}/llvm/bin/${f}" ] || [ -L "${src}/llvm/bin/${f}" ]; then
    cp -a "${src}/llvm/bin/${f}" "${DEST}/llvm/bin/${f}"
  fi
done

# Compiler resource dir: builtin headers and aarch64 runtime objects.
for vdir in "${src}"/llvm/lib/clang/*; do
  [ -d "$vdir" ] || continue
  base=$(basename "$vdir")
  mkdir -p "${DEST}/llvm/lib/clang/${base}/lib"
  [ -d "${vdir}/include" ] && cp -a "${vdir}/include" "${DEST}/llvm/lib/clang/${base}/include"
  [ -d "${vdir}/share" ] && cp -a "${vdir}/share" "${DEST}/llvm/lib/clang/${base}/share"
  [ -d "${vdir}/lib/aarch64-linux-ohos" ] && cp -a "${vdir}/lib/aarch64-linux-ohos" "${DEST}/llvm/lib/clang/${base}/lib/aarch64-linux-ohos"
  if [ -d "${vdir}/bin/aarch64-linux-ohos" ]; then
    mkdir -p "${DEST}/llvm/lib/clang/${base}/bin"
    cp -a "${vdir}/bin/aarch64-linux-ohos" "${DEST}/llvm/lib/clang/${base}/bin/aarch64-linux-ohos"
  fi
done

# Host shared library required by the NDK's lld (links libxml2 at build time).
cp -a "${src}/llvm/lib/libxml2.so"* "${DEST}/llvm/lib/" 2>/dev/null || true

# OHOS libc++ headers (clang looks for <llvm>/include/libcxx-ohos/include/c++/v1).
mkdir -p "${DEST}/llvm/include"
cp -a "${src}/llvm/include/libcxx-ohos" "${DEST}/llvm/include/libcxx-ohos"
cp -a "${src}/llvm/include/c++" "${DEST}/llvm/include/c++" 2>/dev/null || true

# C++ runtime libraries used by the wrapper at link time.
cp -a "${src}/llvm/lib/aarch64-linux-ohos/." "${DEST}/llvm/lib/aarch64-linux-ohos/"

# musl headers and OHOS 5.0 API 12 stub libraries.
cp -a "${src}/sysroot" "${DEST}/sysroot"
cp -a "${src}/oh-uni-package.json" "${DEST}/oh-uni-package.json" 2>/dev/null || true
cp -a "${src}/compatible_config.json" "${DEST}/compatible_config.json" 2>/dev/null || true

# Sanity: compile + link a tiny C++ program (threads + filesystem + iostream).
testdir=$(mktemp -d)
cat > "${testdir}/t.cc" <<'EOF'
#include <cstdio>
#include <thread>
#include <filesystem>
int main() { std::thread t([]{}); t.join(); return std::filesystem::exists("/") ? 0 : 1; }
EOF
export OHOS_NDK_ROOT="$DEST"
"${DEST}/llvm/bin/aarch64-unknown-linux-ohos-clang++" -std=c++20 -O2 -fno-lto "${testdir}/t.cc" -o "${testdir}/t"
file "${testdir}/t"
readelf_out=$("${DEST}/llvm/bin/llvm-readelf" -h "${testdir}/t")
echo "$readelf_out" | grep -q "AArch64" || { log "ERROR: self-test binary is not AArch64"; exit 1; }
rm -rf "$testdir"

touch "$MARKER"
log "done: OHOS_NDK_ROOT=${DEST}"
