#!/usr/bin/env bash
# Build lan-sync static library + copy header for desktop linking.
# Unix: always Cargo --release (even when the host app is Debug) to avoid a
# second huge target/debug tree and to reuse one set of artifacts.
# Windows MSVC: match CRT to the host (/MT vs /MTd) by selecting cargo profile.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CRATE="$ROOT/lan-sync-protocol"
OUT="$ROOT/third-parties/lan-sync"
# Accept legacy "debug"|"release" arg; also Debug|Release from build.sh.
PROFILE_RAW="${1:-release}"
PROFILE="$(printf '%s' "$PROFILE_RAW" | tr '[:upper:]' '[:lower:]')"

uname_s="$(uname -s 2>/dev/null || echo unknown)"
HOST_WINDOWS=0
case "$uname_s" in
  MINGW*|MSYS*|CYGWIN*) HOST_WINDOWS=1 ;;
esac

if [[ ! -f "$CRATE/Cargo.toml" ]]; then
  echo "error: $CRATE/Cargo.toml not found (clone lan-sync-protocol first)." >&2
  exit 1
fi
if [[ ! -f "$CRATE/include/lan_sync.h" ]]; then
  echo "error: missing $CRATE/include/lan_sync.h (FFI header)." >&2
  exit 1
fi

cd "$CRATE"

# Cursor / 部分 CI 会把产物写到 CARGO_TARGET_DIR，不要写死 crate/target。
TARGET_ROOT="${CARGO_TARGET_DIR:-$CRATE/target}"

CARGO_ARGS=(build --features ffi)
LIB="$TARGET_ROOT/release"
if [[ "$HOST_WINDOWS" == 1 ]]; then
  # 宿主 MSVC 用静态 CRT：Release=/MT，Debug=/MTd。须与 rustc crt-static 对齐。
  export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }-C target-feature=+crt-static"
  if [[ "$PROFILE" == "debug" ]]; then
    LIB="$TARGET_ROOT/debug"
  else
    CARGO_ARGS+=(--release)
  fi
else
  CARGO_ARGS+=(--release)
fi

cargo "${CARGO_ARGS[@]}"

mkdir -p "$OUT/include" "$OUT/lib"
cp -f "$CRATE/include/lan_sync.h" "$OUT/include/"

copied=""
for cand in \
  "$LIB/liblan_sync.a" \
  "$LIB/lan_sync.lib" \
  "$LIB/liblan_sync.lib" \
  "$LIB/liblan_sync.dylib"
do
  if [[ -f "$cand" ]]; then
    cp -f "$cand" "$OUT/lib/"
    copied="$(basename "$cand")"
    break
  fi
done

if [[ -z "$copied" ]]; then
  echo "error: lan_sync static library not found in $LIB" >&2
  ls -la "$LIB"/lan_sync* "$LIB"/liblan_sync* 2>/dev/null || true
  exit 1
fi
echo "Installed to $OUT ($copied, cargo profile=$(basename "$LIB"), requested=$PROFILE_RAW)"
