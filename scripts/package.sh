#!/bin/bash
set -euo pipefail
BUILDNUM="${1:-1}"
ARCHS="--arch arm64 --arch x86_64"
swift build -c release $ARCHS
BIN="$(swift build -c release $ARCHS --show-bin-path)/HarkTube"
rm -rf dist && mkdir -p dist
APP=dist/HarkTube.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/HarkTube"
sed "s/BUILDNUM/$BUILDNUM/" Resources/Info.plist > "$APP/Contents/Info.plist"

# Icon
ICONSET=$(mktemp -d)/AppIcon.iconset; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d Resources/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# cloudflared (universal)
T=$(mktemp -d)
for a in arm64 amd64; do
  curl -fsSL "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-darwin-$a.tgz" -o "$T/$a.tgz"
  mkdir -p "$T/$a" && tar xzf "$T/$a.tgz" -C "$T/$a"
done
lipo -create "$T/arm64/cloudflared" "$T/amd64/cloudflared" -output "$APP/Contents/MacOS/cloudflared"
chmod +x "$APP/Contents/MacOS/cloudflared"

# Ad-hoc sign
codesign --force -s - "$APP/Contents/MacOS/cloudflared"
codesign --force -s - "$APP"
codesign --verify --verbose "$APP"

# DMG
ROOT=$(mktemp -d)/dmg; mkdir -p "$ROOT"
cp -R "$APP" "$ROOT/"
ln -s /Applications "$ROOT/Applications"
cp "Resources/راهنمای نصب.txt" "$ROOT/" || true
hdiutil create -volname "HarkTube" -srcfolder "$ROOT" -ov -format UDZO dist/HarkTube.dmg
ls -la dist
