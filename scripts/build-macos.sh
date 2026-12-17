#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "build-macos.sh must run on macOS." >&2
  exit 1
fi

./scripts/build-engine.sh

echo "Generating Xcode project with xcodegen..."
xcodegen generate --spec macos/project.yml

echo "Building SamplerFFT.app and SamplerFFTAU.appex (arm64 Release)..."
xcodebuild \
  -project macos/SamplerFFT.xcodeproj \
  -scheme SamplerFFT \
  -configuration Release \
  -arch arm64 \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGN_IDENTITY="-" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  build

APP_SRC="build/DerivedData/Build/Products/Release/SamplerFFT.app"
APP_DST="build/macos-arm64/SamplerFFT.app"
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"

echo "Packaging build/SamplerFFT-macos-arm64.zip..."
rm -f build/SamplerFFT-macos-arm64.zip
ditto -c -k --sequesterRsrc --keepParent "$APP_DST" build/SamplerFFT-macos-arm64.zip
ls -lh build/SamplerFFT-macos-arm64.zip
