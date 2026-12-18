#!/usr/bin/env bash
# Đóng gói .deb từ bản publish linux-x64: ./installer/linux/build-deb.sh [version]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
VERSION="${1:-1.0.0}"
SRC="$ROOT/../out/host-linux-x64"
OUT="$ROOT/../out"
PKG="$(mktemp -d)/tvtouch-host_${VERSION}_amd64"
[ -x "$SRC/TVTouchHost" ] || { echo "Run: dotnet publish src/Host.App -c Release -r linux-x64 --self-contained -p:PublishSingleFile=true -o ../out/host-linux-x64"; exit 1; }
mkdir -p "$PKG/DEBIAN" "$PKG/opt/tvtouch-host" "$PKG/usr/bin" "$PKG/lib/udev/rules.d" "$PKG/usr/lib/modules-load.d" \
         "$PKG/usr/share/applications" "$PKG/usr/share/icons/hicolor/256x256/apps"
install -m 755 "$SRC/TVTouchHost" "$PKG/opt/tvtouch-host/TVTouchHost"
ln -s /opt/tvtouch-host/TVTouchHost "$PKG/usr/bin/tvtouch-host"
install -m 644 "$HERE/60-tvtouch-uinput.rules" "$PKG/lib/udev/rules.d/60-tvtouch-uinput.rules"
echo uinput > "$PKG/usr/lib/modules-load.d/tvtouch-uinput.conf"
install -m 644 "$ROOT/src/Host.App/Assets/tvtouch.png" "$PKG/usr/share/icons/hicolor/256x256/apps/tvtouch-host.png"
cat > "$PKG/usr/share/applications/tvtouch-host.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=TVTouch Host
Exec=/opt/tvtouch-host/TVTouchHost
Icon=tvtouch-host
Categories=Utility;
DESK
cat > "$PKG/DEBIAN/control" <<CTRL
Package: tvtouch-host
Version: $VERSION
Section: utils
Priority: optional
Architecture: amd64
Depends: libx11-6, libice6, libsm6, libfontconfig1
Recommends: onboard
Maintainer: TVTouch <noreply@example.invalid>
Description: TVTouch Host - turn a TV into a touch screen with an iPhone
CTRL
cat > "$PKG/DEBIAN/postinst" <<'POST'
#!/bin/sh
set -e
modprobe uinput 2>/dev/null || true
udevadm control --reload 2>/dev/null || true
udevadm trigger --subsystem-match=misc 2>/dev/null || true
POST
chmod 755 "$PKG/DEBIAN/postinst"
dpkg-deb --root-owner-group --build "$PKG" "$OUT/tvtouch-host_${VERSION}_amd64.deb"
echo "Built $OUT/tvtouch-host_${VERSION}_amd64.deb"
