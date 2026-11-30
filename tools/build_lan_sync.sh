#!/usr/bin/env bash
# Build lan-sync static library + copy header for desktop linking.
# Always uses Cargo --release (even when the host app is Debug) to avoid a
# second huge target/debug tree and to reuse one set of artifacts.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CRATE="$ROOT/lan-sync-protocol"
OUT="$ROOT/third-parties/lan-sync"
# Accept legacy "debug"|"release" arg for callers; both map to cargo --release.
PROFILE="${1:-release}"

cd "$CRATE"
cargo build --release --features ffi
LIB="$CRATE/target/release"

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
echo "Installed to $OUT (cargo=release, requested=$PROFILE)"
