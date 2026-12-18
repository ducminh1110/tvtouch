#!/usr/bin/env bash
# Unsigned IPA for re-signing with Sideloadly/AltStore (spec §8.4, exact commands).
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/xcodegen.sh
xcodebuild -scheme TVTouchSensor -configuration Release -sdk iphoneos \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
rm -rf build/Payload
mkdir -p build/Payload
cp -R build/Build/Products/Release-iphoneos/TVTouchSensor.app build/Payload/
(cd build && rm -f TVTouchSensor-unsigned.ipa && zip -qr TVTouchSensor-unsigned.ipa Payload)
echo "build/TVTouchSensor-unsigned.ipa"
