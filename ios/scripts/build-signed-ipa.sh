#!/usr/bin/env bash
# Signed IPA (spec §8.3). Needs a paid Apple Developer account for ad hoc/TestFlight.
# Usage: DEVELOPMENT_TEAM=ABCDE12345 scripts/build-signed-ipa.sh [adhoc|dev]
set -euo pipefail
cd "$(dirname "$0")/.."
: "${DEVELOPMENT_TEAM:?set DEVELOPMENT_TEAM to your Team ID}"
KIND="${1:-adhoc}"
TEMPLATE="ExportOptions-${KIND}.plist"
[ -f "$TEMPLATE" ] || { echo "unknown export kind: $KIND" >&2; exit 2; }
./scripts/xcodegen.sh
mkdir -p build
sed "s/__TEAM_ID__/${DEVELOPMENT_TEAM}/" "$TEMPLATE" > build/ExportOptions.plist
xcodebuild -scheme TVTouchSensor -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/TVTouchSensor.xcarchive archive \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" -allowProvisioningUpdates
xcodebuild -exportArchive \
  -archivePath build/TVTouchSensor.xcarchive \
  -exportOptionsPlist build/ExportOptions.plist \
  -exportPath build/ipa -allowProvisioningUpdates
echo "build/ipa"
