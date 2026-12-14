#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${GAUGE_VERSION:-0.1.0}"
NOTARY_PROFILE="${GAUGE_NOTARY_PROFILE:-}"
APPLE_ID="${GAUGE_APPLE_ID:-}"
TEAM_ID="${GAUGE_TEAM_ID:-}"
APP_PASSWORD="${GAUGE_APP_PASSWORD:-}"
SKIP_NOTARIZE="${GAUGE_SKIP_NOTARIZE:-0}"
DOWNLOAD_BASE_URL="${GAUGE_DOWNLOAD_BASE_URL:-https://smallcurrents.com/downloads}"

bash scripts/build-app.sh

APP="$(pwd)/dist/Gauge.app"
ZIP="$(pwd)/dist/Gauge-${VERSION}.zip"
DMG="$(pwd)/dist/Gauge-${VERSION}.dmg"
CASK="$(pwd)/dist/gauge.rb"

SIGN_AUTHORITY="$(codesign -dv --verbose=2 "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -n 1 || true)"

notarize_artifact() {
  local file="$1"
  if [[ -n "$NOTARY_PROFILE" ]]; then
    xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait
  elif [[ -n "$APPLE_ID" && -n "$TEAM_ID" && -n "$APP_PASSWORD" ]]; then
    xcrun notarytool submit "$file" \
      --apple-id "$APPLE_ID" \
      --team-id "$TEAM_ID" \
      --password "$APP_PASSWORD" \
      --wait
  else
    cat <<'ERR' >&2
Error: Notarization credentials not configured.

Set up a saved keychain profile once:
  xcrun notarytool store-credentials "gauge-notary" \
    --apple-id "you@smallcurrents.com" \
    --team-id "YOUR_TEAM_ID" \
    --password "app-specific-password"

Then run:
  GAUGE_NOTARY_PROFILE=gauge-notary bash scripts/release-app.sh

(Or run with GAUGE_SKIP_NOTARIZE=1 to test packaging locally without notarizing.)
ERR
    exit 1
  fi
}

if [[ "$SKIP_NOTARIZE" != "1" ]]; then
  if [[ "$SIGN_AUTHORITY" != Developer\ ID\ Application:* ]]; then
    printf 'Error: %s is ad-hoc or development signed (%s).\n' "$APP" "${SIGN_AUTHORITY:-adhoc}" >&2
    printf 'Install a "Developer ID Application" certificate in Keychain (or pass GAUGE_SIGN_IDENTITY) before notarizing,\n' >&2
    printf 'or pass GAUGE_SKIP_NOTARIZE=1 to package a local test build.\n' >&2
    exit 1
  fi

  PRE_NOTARY_ZIP="$(pwd)/dist/Gauge-notary-upload.zip"
  rm -f "$PRE_NOTARY_ZIP"
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$PRE_NOTARY_ZIP"
  printf 'Submitting %s to Apple Notary Service...\n' "$PRE_NOTARY_ZIP"
  notarize_artifact "$PRE_NOTARY_ZIP"
  rm -f "$PRE_NOTARY_ZIP"

  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose "$APP"
fi

# Package final stapled .zip
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# Package drag-to-Applications .dmg
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP" "$STAGING/Gauge.app"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
hdiutil create -volname "Gauge" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null

if [[ "$SKIP_NOTARIZE" != "1" ]]; then
  printf 'Submitting %s to Apple Notary Service...\n' "$DMG"
  notarize_artifact "$DMG"
  xcrun stapler staple "$DMG"
fi

ZIP_SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
DMG_SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"

cat > "$CASK" <<RUBY
cask "gauge" do
  version "${VERSION}"
  sha256 "${ZIP_SHA}"

  url "${DOWNLOAD_BASE_URL}/Gauge-#{version}.zip"
  name "Gauge"
  desc "Menu bar readings for Codex, Claude, and Antigravity subscription usage"
  homepage "https://smallcurrents.com"

  depends_on macos: ">= :sonoma"

  app "Gauge.app"
end
RUBY

chmod +x scripts/build-app.sh scripts/release-app.sh 2>/dev/null || true

printf '\nRelease artifacts ready:\n'
printf '  App:  %s\n' "$APP"
printf '  ZIP:  %s (sha256: %s)\n' "$ZIP" "$ZIP_SHA"
printf '  DMG:  %s (sha256: %s)\n' "$DMG" "$DMG_SHA"
printf '  Cask: %s\n' "$CASK"
