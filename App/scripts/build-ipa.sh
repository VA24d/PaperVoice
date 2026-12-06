#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_DIR="$ROOT_DIR/App"
BUILD_DIR="$APP_DIR/build"
ARCHIVE_PATH="$BUILD_DIR/PaperVoice.xcarchive"
IPA_PATH="$BUILD_DIR/PaperVoice.ipa"
BUNDLE_ID="${BUNDLE_ID:-}"
# Free Personal Teams cannot reuse a bundle id registered by anyone else: make it unique per team.
BUNDLE_ID="${BUNDLE_ID:-local.papervoice.${DEVELOPMENT_TEAM:-app}}"

CONFIGURATION="${CONFIGURATION:-Release}"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is not installed. Run: brew install xcodegen" >&2
  exit 1
fi

echo "==> Generating Xcode project..."
(cd "$APP_DIR" && xcodegen generate)

rm -rf "$ARCHIVE_PATH" "$BUILD_DIR/Payload" "$IPA_PATH"
mkdir -p "$BUILD_DIR"

echo "==> Archiving PaperVoice ($CONFIGURATION)..."
if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
  xcodebuild \
    -project "$APP_DIR/PaperVoice.xcodeproj" \
    -scheme PaperVoice \
    -destination "generic/platform=iOS" \
    -configuration "$CONFIGURATION" \
    -archivePath "$ARCHIVE_PATH" \
    -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
    PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
    archive
else
  echo "note: DEVELOPMENT_TEAM not set; creating unsigned archive for SideStore re-signing."
  xcodebuild \
    -project "$APP_DIR/PaperVoice.xcodeproj" \
    -scheme PaperVoice \
    -destination "generic/platform=iOS" \
    -configuration "$CONFIGURATION" \
    -archivePath "$ARCHIVE_PATH" \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
    archive
fi

APP_IN_ARCHIVE="$ARCHIVE_PATH/Products/Applications/PaperVoice.app"
if [[ ! -d "$APP_IN_ARCHIVE" ]]; then
  echo "error: Archive did not produce PaperVoice.app at $APP_IN_ARCHIVE" >&2
  exit 1
fi

echo "==> Packaging Payload into PaperVoice.ipa..."
mkdir -p "$BUILD_DIR/Payload"
cp -R "$APP_IN_ARCHIVE" "$BUILD_DIR/Payload/PaperVoice.app"
# Release builds stamp their version (the IPA is unsigned, so editing Info.plist is safe).
if [[ -n "${APP_VERSION:-}" ]]; then
  PLIST="$BUILD_DIR/Payload/PaperVoice.app/Info.plist"
  # -replace adds the key when the built plist lacks it.
  plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$PLIST"
  plutil -replace CFBundleVersion -string "${APP_BUILD:-1}" "$PLIST"
fi
(cd "$BUILD_DIR" && zip -qry "$IPA_PATH" Payload)
rm -rf "$BUILD_DIR/Payload"

echo "==> Created: $IPA_PATH"
echo "Transfer PaperVoice.ipa to your iPhone/iPad (AirDrop or Files) and open it in SideStore."
