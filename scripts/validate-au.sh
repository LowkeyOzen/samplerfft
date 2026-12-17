#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_PATH="${1:-build/macos-arm64/SamplerFFT.app}"
APP_PATH="$(cd "$(dirname "$APP_PATH")" && pwd)/$(basename "$APP_PATH")"
APPEX_PATH="${APP_PATH}/Contents/PlugIns/SamplerFFTAU.appex"

if [[ ! -d "$APPEX_PATH" ]]; then
  echo "Missing AUv3 extension at: $APPEX_PATH" >&2
  exit 1
fi
python3 scripts/check-macos-metadata.py "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f -R -trusted "$APP_PATH"
fi

pluginkit -a "$APPEX_PATH"

# Registration is asynchronous. Wait for the exact descriptor, not a fixed delay.
discovered=0
for attempt in {1..15}; do
  components="$(auval -a)"
  if awk '$1 == "aufx" && $2 == "sfft" && $3 == "SFFT" { found=1 } END { exit !found }' <<< "$components"; then
    discovered=1
    break
  fi
  sleep 2
done
if [[ "$discovered" -ne 1 ]]; then
  echo "SamplerFFT AUv3 was not discovered after registration." >&2
  pluginkit -m -A -D -v -i com.samplerfft.app.au
  printf '%s\n' "$components"
  exit 1
fi

echo "Validating AUv3 component (aufx sfft SFFT):"
auval -v aufx sfft SFFT
