# SPDX-License-Identifier: GPL-2.0-or-later
#
# CMake cross-compilation toolchain for OpenHarmony 5.0 (API 12)
# target: aarch64-unknown-linux-ohos (musl libc), OHOS NDK Clang 15.
#
# Usage:
#   cmake -DCMAKE_TOOLCHAIN_FILE=cmake/ohos-aarch64-toolchain.cmake \
#         -DOHOS_DEPS_PREFIX=/path/to/deps/prefix ...
#
# OHOS_NDK_ROOT must point at the directory that contains both `llvm/` and
# `sysroot/` (i.e. <sdk>/native/native for the official 5.0 native zip, or the
# pruned layout produced by scripts/setup_ohos_sdk.sh).

if(NOT DEFINED OHOS_NDK_ROOT AND DEFINED ENV{OHOS_NDK_ROOT})
  set(OHOS_NDK_ROOT "$ENV{OHOS_NDK_ROOT}")
endif()
if(NOT DEFINED OHOS_NDK_ROOT)
  foreach(_cand
      "$ENV{OHOS_SDK_NATIVE}"
      "$ENV{HOME}/.ohos-sdk/native"
      "$ENV{HOME}/harmonyos/sdk5.0/unpacked/native/native")
    if(EXISTS "${_cand}/llvm/bin/aarch64-unknown-linux-ohos-clang")
      set(OHOS_NDK_ROOT "${_cand}")
      break()
    endif()
  endforeach()
endif()
if(NOT EXISTS "${OHOS_NDK_ROOT}/llvm/bin/aarch64-unknown-linux-ohos-clang")
  message(FATAL_ERROR
    "OHOS_NDK_ROOT is not set to a valid OpenHarmony native SDK directory "
    "(expected ${OHOS_NDK_ROOT}/llvm/bin/aarch64-unknown-linux-ohos-clang). "
    "Set the OHOS_NDK_ROOT environment variable or pass -DOHOS_NDK_ROOT=...")
endif()

set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)

set(_ohos_bin "${OHOS_NDK_ROOT}/llvm/bin")
set(CMAKE_C_COMPILER "${_ohos_bin}/aarch64-unknown-linux-ohos-clang")
set(CMAKE_CXX_COMPILER "${_ohos_bin}/aarch64-unknown-linux-ohos-clang++")
set(CMAKE_AR "${_ohos_bin}/llvm-ar" CACHE FILEPATH "" FORCE)
set(CMAKE_RANLIB "${_ohos_bin}/llvm-ranlib" CACHE FILEPATH "" FORCE)
set(CMAKE_STRIP "${_ohos_bin}/llvm-strip" CACHE FILEPATH "" FORCE)
set(CMAKE_NM "${_ohos_bin}/llvm-nm" CACHE FILEPATH "" FORCE)
set(CMAKE_OBJCOPY "${_ohos_bin}/llvm-objcopy" CACHE FILEPATH "" FORCE)
set(CMAKE_OBJDUMP "${_ohos_bin}/llvm-objdump" CACHE FILEPATH "" FORCE)
set(CMAKE_READELF "${_ohos_bin}/llvm-readelf" CACHE FILEPATH "" FORCE)
set(CMAKE_SYSROOT "${OHOS_NDK_ROOT}/sysroot")
unset(_ohos_bin)

# The OHOS clang wrapper already selects --target aarch64-linux-ohos and the
# sysroot; passing CMAKE_SYSROOT keeps CMake's find_* machinery consistent.
set(CMAKE_FIND_ROOT_PATH "${OHOS_NDK_ROOT}/sysroot")
if(DEFINED OHOS_DEPS_PREFIX AND NOT OHOS_DEPS_PREFIX STREQUAL "")
  list(APPEND CMAKE_FIND_ROOT_PATH "${OHOS_DEPS_PREFIX}")
endif()
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)

# OHOS NDK 5.0 ships LLVM 15 lld which cannot consume LTO bitcode produced by
# newer toolchains. Keep the whole build non-LTO and optimize with -O2.
# `_LIBCPP_ENABLE_EXPERIMENTAL` unlocks the C++20 ranges algorithms (ranges::sort,
# ranges::upper_bound, ...) that libc++ 15 ships but disables by default; Blender 5.3
# relies on them.
set(_ohos_common_flags "-O2 -fno-lto -fPIC -DOHOS_PLATFORM -D__OHOS__=1 -D__MUSL__=1 -D_LIBCPP_ENABLE_EXPERIMENTAL")
set(CMAKE_C_FLAGS_INIT "${_ohos_common_flags}")
set(CMAKE_CXX_FLAGS_INIT "${_ohos_common_flags}")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fuse-ld=lld")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fuse-ld=lld")
unset(_ohos_common_flags)
set(OHOS_TRIPLE "aarch64-unknown-linux-ohos")
