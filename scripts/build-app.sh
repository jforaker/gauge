#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${GAUGE_VERSION:-0.1.0}"
BUILD_NUMBER="${GAUGE_BUILD_NUMBER:-1}"
BUNDLE_ID="${GAUGE_BUNDLE_ID:-com.smallcurrents.gauge}"
UNIVERSAL="${GAUGE_UNIVERSAL:-1}"

# Auto-detect a Developer ID Application certificate unless GAUGE_SIGN_IDENTITY is explicitly set.
if [[ -z "${GAUGE_SIGN_IDENTITY:-}" ]]; then
  DETECTED_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)"
  SIGN_IDENTITY="${DETECTED_ID:--}"
else
  SIGN_IDENTITY="$GAUGE_SIGN_IDENTITY"
fi

BUILD_ARGS=(-c release)
if [[ "$UNIVERSAL" == "1" ]]; then
  BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi

swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

APP="$(pwd)/dist/Gauge.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/Gauge" "$APP/Contents/MacOS/Gauge"
cp -R "$BIN_DIR/Gauge_Gauge.bundle" "$APP/Contents/Resources/"
iconutil -c icns Sources/Gauge/Resources/Icons/gauge.iconset -o "$APP/Contents/Resources/gauge.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Gauge</string>
<key>CFBundleDisplayName</key><string>Gauge</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
<key>CFBundleExecutable</key><string>Gauge</string>
<key>CFBundleIconFile</key><string>gauge.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION}</string>
<key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>© Small Currents</string>
</dict></plist>
PLIST

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --deep --sign - "$APP"
  printf 'Built %s (universal=%s, ad-hoc signed)\n' "$APP" "$UNIVERSAL"
else
  # Sign nested resource bundle and binary with Hardened Runtime + secure timestamp for notarization.
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP/Contents/Resources/Gauge_Gauge.bundle"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --deep --strict "$APP"
  printf 'Built %s (universal=%s, signed with "%s")\n' "$APP" "$UNIVERSAL" "$SIGN_IDENTITY"
fi
