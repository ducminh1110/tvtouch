#!/usr/bin/env bash
# Tạo TVTouch Host.app + .dmg trên macOS: ./installer/macos/build-dmg.sh [version] [osx-arm64|osx-x64]
# Ký & công chứng (bắt buộc để Gatekeeper cho chạy và để quyền Accessibility ổn định):
#   export SIGN_ID="Developer ID Application: <Tên> (<TEAMID>)"; export NOTARY_PROFILE=<tên profile notarytool>
#   (tạo profile: xcrun notarytool store-credentials <profile> --apple-id ... --team-id ... --password <app-specific>)
# Ứng dụng .NET single-file cần hardened runtime với entitlement com.apple.security.cs.allow-jit,
# allow-unsigned-executable-memory, disable-library-validation.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"
VERSION="${1:-1.0.0}"; RID="${2:-osx-arm64}"
OUT="$ROOT/../out"; SRC="$OUT/host-$RID"
dotnet publish "$ROOT/src/Host.App" -c Release -r "$RID" --self-contained -p:PublishSingleFile=true -o "$SRC"
APP="$OUT/TVTouch Host.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$SRC/TVTouchHost" "$APP/Contents/MacOS/"
sed "s/__VERSION__/$VERSION/g" "$HERE/Info.plist" > "$APP/Contents/Info.plist"
ICONSET="$(mktemp -d)/tvtouch.iconset"; mkdir -p "$ICONSET"
for s in 16 32 128 256; do sips -z $s $s "$ROOT/src/Host.App/Assets/tvtouch.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null; done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/tvtouch.icns"
if [ -n "${SIGN_ID:-}" ]; then
  ENT="$(mktemp)"; cat > "$ENT" <<ENTS
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.cs.allow-jit</key><true/>
<key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
<key>com.apple.security.cs.disable-library-validation</key><true/>
</dict></plist>
ENTS
  codesign --force --deep --options runtime --timestamp --entitlements "$ENT" --sign "$SIGN_ID" "$APP"
fi
DMG="$OUT/TVTouchHost-$VERSION-$RID.dmg"
rm -f "$DMG"; hdiutil create -volname "TVTouch Host" -srcfolder "$APP" -ov -format UDZO "$DMG"
if [ -n "${SIGN_ID:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
  codesign --sign "$SIGN_ID" --timestamp "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi
echo "Built $DMG"
