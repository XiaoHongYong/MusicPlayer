#!/usr/bin/env bash
# Build lan-sync static library + copy header for desktop linking.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CRATE="$ROOT/lan-sync-protocol"
OUT="$ROOT/third-parties/lan-sync"
PROFILE="${1:-release}"

cd "$CRATE"
if [[ "$PROFILE" == "debug" ]]; then
  cargo build --features ffi
  LIB="$CRATE/target/debug"
else
  cargo build --release --features ffi
  LIB="$CRATE/target/release"
fi

mkdir -p "$OUT/include" "$OUT/lib"
cp -f "$CRATE/include/lan_sync.h" "$OUT/include/"
# Prefer staticlib; fall back to dylib name on some targets.
if [[ -f "$LIB/liblan_sync.a" ]]; then
  cp -f "$LIB/liblan_sync.a" "$OUT/lib/"
elif [[ -f "$LIB/liblan_sync.dylib" ]]; then
  cp -f "$LIB/liblan_sync.dylib" "$OUT/lib/"
else
  echo "error: liblan_sync not found in $LIB" >&2
  exit 1
fi
echo "Installed to $OUT (profile=$PROFILE)"
