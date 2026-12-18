#!/usr/bin/env bash
# Generates TVTouchSensor.xcodeproj. CFBundleVersion = git commit count (spec §8.2).
set -euo pipefail
cd "$(dirname "$0")/.."
export TVTOUCH_BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
export TVTOUCH_BUNDLE_PREFIX="${TVTOUCH_BUNDLE_PREFIX:-example}"
export DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
xcodegen generate
