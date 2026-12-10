#!/bin/sh
# Builds build/Sawt.app (release) and signs it.
#
# macOS ties the Accessibility, Microphone and Screen Recording permissions to
# the app's code signature. An ad-hoc signature changes with every build, so the
# permissions would have to be granted again after each rebuild. This script
# therefore signs with a stable identity:
#   - $SAWT_SIGN_IDENTITY if set (name or SHA-1 hash of a codesigning identity),
#   - otherwise the first "Apple Development" identity in the keychain,
#   - otherwise ad-hoc, with a warning.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product Sawt
BIN="$(swift build -c release --show-bin-path)/Sawt"

APP=build/Sawt.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sawt"

# App icon: Resources/AppIcon.png (1024x1024) -> AppIcon.icns with all standard sizes.
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>io.github.angelol.sawt</string>
    <key>CFBundleName</key><string>sawt</string>
    <key>CFBundleDisplayName</key><string>sawt</string>
    <key>CFBundleExecutable</key><string>Sawt</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>sawt records your voice while you hold the right Command key and sends it to OpenAI for transcription.</string>
</dict>
</plist>
PLIST

IDENTITY="${SAWT_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
    echo "warning: no Apple Development identity found; signing ad-hoc." >&2
    echo "         Permissions will have to be granted again after every rebuild." >&2
    IDENTITY="-"
fi
codesign --force --options runtime --entitlements Resources/Sawt.entitlements \
    --sign "$IDENTITY" --identifier io.github.angelol.sawt "$APP"
codesign --verify "$APP"
echo "built $(pwd)/$APP"
