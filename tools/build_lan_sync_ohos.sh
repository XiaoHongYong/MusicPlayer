#!/usr/bin/env bash
# Cross-compile lan-sync for HarmonyOS and install into ohos/entry/libs/<abi>/.
# Invoked by ./build.sh -o、DevEco hvigor、以及 CMake 配置阶段；无需手动预编译。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CRATE="$ROOT/lan-sync-protocol"
ABI="${1:-arm64-v8a}"
FORCE="${LAN_SYNC_FORCE:-0}"

case "$ABI" in
  arm64-v8a)   TARGET="${OHOS_RUST_TARGET:-aarch64-unknown-linux-ohos}" ;;
  armeabi-v7a) TARGET="${OHOS_RUST_TARGET:-armv7-unknown-linux-ohos}" ;;
  x86_64)      TARGET="${OHOS_RUST_TARGET:-x86_64-unknown-linux-ohos}" ;;
  *)
    echo "error: unsupported ABI '$ABI' (use arm64-v8a|armeabi-v7a|x86_64)" >&2
    exit 1
    ;;
esac

OUT="$ROOT/ohos/entry/libs/$ABI"
# NAPI 静态链接需要 .a；仅有 .so 时仍继续编一次以补齐 .a
if [[ "$FORCE" != "1" && -f "$OUT/liblan_sync.a" ]]; then
  echo "liblan_sync.a already present for ${ABI}"
  echo "Set LAN_SYNC_FORCE=1 to rebuild."
  exit 0
fi

if ! command -v cargo >/dev/null 2>&1; then
  echo "error: cargo not found in PATH" >&2
  exit 1
fi

find_ohos_native() {
  local candidates=(
    "${OHOS_NATIVE_HOME:-}"
    "${DEVECO_SDK_HOME:+$DEVECO_SDK_HOME/default/openharmony/native}"
    "${DEVECO_SDK_HOME:+$DEVECO_SDK_HOME/openharmony/native}"
    "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native"
    "${HOME}/Library/Huawei/Sdk/openharmony/9/native"
    "${HOME}/Library/Huawei/Sdk/openharmony/12/native"
    "${HOME}/Library/Huawei/Sdk/openharmony/14/native"
  )
  local c
  for c in "${candidates[@]}"; do
    if [[ -n "$c" && -x "$c/llvm/bin/${TARGET}-clang" ]]; then
      echo "$c"
      return 0
    fi
  done
  # 扫 Huawei Sdk 下任意 native
  local hit
  hit="$(find "${HOME}/Library/Huawei/Sdk/openharmony" -path '*/native/llvm/bin/'"${TARGET}"'-clang' 2>/dev/null | head -n 1 || true)"
  if [[ -n "$hit" ]]; then
    echo "$(cd "$(dirname "$hit")/../.." && pwd)"
    return 0
  fi
  return 1
}

if ! OHOS_NATIVE="$(find_ohos_native)"; then
  echo "error: OpenHarmony native SDK not found (need ${TARGET}-clang)." >&2
  echo "Install DevEco Studio SDK, or set DEVECO_SDK_HOME / OHOS_NATIVE_HOME." >&2
  exit 1
fi

OHOS_CLANG="$OHOS_NATIVE/llvm/bin/${TARGET}-clang"
OHOS_CLANGXX="$OHOS_NATIVE/llvm/bin/${TARGET}-clang++"
OHOS_AR="$OHOS_NATIVE/llvm/bin/llvm-ar"
OHOS_LLVM_BIN="$OHOS_NATIVE/llvm/bin"
if [[ ! -x "$OHOS_CLANG" ]]; then
  echo "error: missing linker $OHOS_CLANG" >&2
  exit 1
fi
if [[ ! -x "$OHOS_AR" ]]; then
  echo "error: missing ar $OHOS_AR" >&2
  exit 1
fi

# 自动安装 Rust ohos target（不提示手动操作）
if ! rustup target list --installed 2>/dev/null | grep -q "^${TARGET}$"; then
  echo "Installing Rust target ${TARGET}..."
  rustup target add "$TARGET"
fi

# 通过环境变量配置 linker，避免改 ~/.cargo/config.toml
TRIPLE_ENV="$(echo "$TARGET" | tr 'a-z-' 'A-Z_')"
export "CARGO_TARGET_${TRIPLE_ENV}_LINKER=$OHOS_CLANG"
export "CARGO_TARGET_${TRIPLE_ENV}_AR=$OHOS_AR"

# aws-lc-sys / cmake 依赖：必须用 OHOS clang，并让 ld.lld 在 PATH 中
export PATH="${OHOS_LLVM_BIN}:${PATH}"
export CC="$OHOS_CLANG"
export CXX="$OHOS_CLANGXX"
export AR="$OHOS_AR"
export CMAKE_C_COMPILER="$OHOS_CLANG"
export CMAKE_CXX_COMPILER="$OHOS_CLANGXX"
export CMAKE_AR="$OHOS_AR"
export CMAKE_TOOLCHAIN_FILE="${OHOS_NATIVE}/build/cmake/ohos.toolchain.cmake"
# 部分 crate 仍读 HOST cc；强制覆盖
export HOST_CC="${HOST_CC:-/usr/bin/cc}"
export HOST_CXX="${HOST_CXX:-/usr/bin/c++}"

echo "Building lan-sync for ${TARGET} (ABI=${ABI})"
echo "  OHOS_NATIVE=$OHOS_NATIVE"
cd "$CRATE"
# 清掉可能用错编译器的 aws-lc 半成品缓存
rm -rf "$CRATE/target/${TARGET}/release/build/aws-lc-sys-"* 2>/dev/null || true
cargo build --release --features ffi --target "$TARGET"

LIB_DIR="$CRATE/target/$TARGET/release"
mkdir -p "$OUT"
# 同步头文件到 NAPI 可直接 include 的位置（可选，CMake 已指向 crate include）
mkdir -p "$ROOT/ohos/entry/src/main/cpp/lansync/include"
cp -f "$CRATE/include/lan_sync.h" "$ROOT/ohos/entry/src/main/cpp/lansync/include/" 2>/dev/null || true

# NAPI 优先静态链接 .a；同时保留 .so 以便调试
installed=0
if [[ -f "$LIB_DIR/liblan_sync.a" ]]; then
  cp -f "$LIB_DIR/liblan_sync.a" "$OUT/"
  echo "Installed $OUT/liblan_sync.a"
  installed=1
fi
if [[ -f "$LIB_DIR/liblan_sync.so" ]]; then
  cp -f "$LIB_DIR/liblan_sync.so" "$OUT/"
  echo "Installed $OUT/liblan_sync.so"
  installed=1
fi
if [[ "$installed" -eq 0 ]]; then
  echo "error: liblan_sync not found in $LIB_DIR" >&2
  ls -la "$LIB_DIR"/liblan_sync* 2>/dev/null || true
  exit 1
fi
