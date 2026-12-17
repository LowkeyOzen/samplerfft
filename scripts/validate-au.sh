#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_PATH="${1:-build/macos-arm64/SamplerFFT.app}"
APPEX_PATH="${APP_PATH}/Contents/PlugIns/SamplerFFTAU.appex"

if [[ ! -d "$APPEX_PATH" ]]; then
  echo "Missing AUv3 extension at: $APPEX_PATH" >&2
  exit 1
fi

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f -R -trusted "$APP_PATH" || true
fi

pluginkit -a "$APPEX_PATH" || true
sleep 2

echo "Listing discovered Audio Units matching SFFT:"
auval -a | grep -i "SFFT" || true

echo "Validating AUv3 component (aufx sfft SFFT):"
auval -v aufx sfft SFFT
