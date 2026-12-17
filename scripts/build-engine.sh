#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ODIN_BIN="${ODIN:-odin}"
OS_NAME="$(uname -s)"
ARCH_NAME="$(uname -m)"

if [[ "$OS_NAME" == "Darwin" ]]; then
  TARGET="macos-arm64"
  ODIN_TARGET_FLAGS="-target:darwin_arm64"
else
  TARGET="linux-${ARCH_NAME}"
  ODIN_TARGET_FLAGS=""
fi

OUT_DIR="build/${TARGET}"
mkdir -p "$OUT_DIR"

BUILD_LIB=1
BUILD_CLI=1
for arg in "$@"; do
  case "$arg" in
    --lib-only) BUILD_CLI=0 ;;
    --cli-only) BUILD_LIB=0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

if [[ "$BUILD_LIB" -eq 1 ]]; then
  echo "Building static library -> ${OUT_DIR}/libsamplerfft.a"
  rm -f "${OUT_DIR}/libsamplerfft.a" "${OUT_DIR}/liblibsamplerfft.a"
  "$ODIN_BIN" build packages/ffi \
    -collection:sfft=packages \
    -build-mode:lib \
    -no-entry-point \
    -o:speed \
    $ODIN_TARGET_FLAGS \
    -out:"${OUT_DIR}/libsamplerfft.a"

  # Handle Odin naming lib<name>.a vs exact -out path depending on compiler version
  if [[ ! -f "${OUT_DIR}/libsamplerfft.a" && -f "${OUT_DIR}/liblibsamplerfft.a" ]]; then
    mv "${OUT_DIR}/liblibsamplerfft.a" "${OUT_DIR}/libsamplerfft.a"
  fi
  ls -lh "${OUT_DIR}/libsamplerfft.a"
fi

if [[ "$BUILD_CLI" -eq 1 ]]; then
  echo "Building offline CLI -> ${OUT_DIR}/samplerfft-render"
  "$ODIN_BIN" build cmd/render \
    -collection:sfft=packages \
    -o:speed \
    $ODIN_TARGET_FLAGS \
    -out:"${OUT_DIR}/samplerfft-render"
  ls -lh "${OUT_DIR}/samplerfft-render"
fi
