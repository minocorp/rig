#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-1.0.0}"
TEAM_ID="${TEAM_ID:-6M2785TSD2}"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Mino Jeon (${TEAM_ID})}"
NOTARY_PROFILE="${NOTARY_PROFILE:-rig-notary}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-ai.minocorp.rig}"
ARCHIVE_PATH="dist/Rig.xcarchive"
APP_PATH="dist/Rig.app"
DMG_PATH="dist/Rig-${VERSION}.dmg"

mkdir -p dist

xcodegen generate
xcodebuild archive \
  -project Rig.xcodeproj \
  -scheme Rig \
  -configuration Release \
  -derivedDataPath build/DerivedData \
  -archivePath "${ARCHIVE_PATH}" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="${SIGN_IDENTITY}" \
  DEVELOPMENT_TEAM="${TEAM_ID}" \
  OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime"

rm -rf "${APP_PATH}"
cp -R "${ARCHIVE_PATH}/Products/Applications/Rig.app" "${APP_PATH}"

# Pin explicit Designated Requirements so Sparkle updates preserve macOS TCC grants.
sign_with_dr() {
  local target="$1"
  local bundle_id="$2"
  local req="designated => identifier \"${bundle_id}\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"${TEAM_ID}\""
  codesign --force --timestamp --options runtime \
    --sign "${SIGN_IDENTITY}" \
    -r="${req}" \
    "${target}"
}

SPARKLE_FW="${APP_PATH}/Contents/Frameworks/Sparkle.framework/Versions/Current"
if [[ -d "${SPARKLE_FW}" ]]; then
  codesign --force --timestamp --options runtime --sign "${SIGN_IDENTITY}" "${SPARKLE_FW}/XPCServices/Installer.xpc"
  codesign --force --timestamp --options runtime --sign "${SIGN_IDENTITY}" "${SPARKLE_FW}/XPCServices/Downloader.xpc"
  codesign --force --timestamp --options runtime --sign "${SIGN_IDENTITY}" "${SPARKLE_FW}/Autoupdate"
  codesign --force --timestamp --options runtime --sign "${SIGN_IDENTITY}" "${SPARKLE_FW}/Updater.app"
  codesign --force --timestamp --options runtime --sign "${SIGN_IDENTITY}" "${SPARKLE_FW}"
fi

sign_with_dr "${APP_PATH}/Contents/XPCServices/RigMonitorWorker.xpc" "ai.minocorp.rig.monitor-worker"
sign_with_dr "${APP_PATH}/Contents/XPCServices/RigDisplayWorker.xpc" "ai.minocorp.rig.display-worker"
sign_with_dr "${APP_PATH}" "ai.minocorp.rig"

codesign --verify --deep --strict --verbose=2 "${APP_PATH}"

rm -f "${DMG_PATH}" dist/Rig.dmg
hdiutil create -volname "Rig" -srcfolder "${APP_PATH}" -ov -format UDZO "${DMG_PATH}"
codesign --force --timestamp --sign "${SIGN_IDENTITY}" "${DMG_PATH}"
cp "${DMG_PATH}" dist/Rig.dmg

SPARKLE_BIN="$(find build/DerivedData/SourcePackages/artifacts -name generate_appcast -print -quit 2>/dev/null | xargs -I{} dirname {} || true)"
if [[ -n "${SPARKLE_BIN}" && -x "${SPARKLE_BIN}/generate_appcast" ]]; then
  mkdir -p dist/releases
  cp "${DMG_PATH}" "dist/releases/Rig-${VERSION}.dmg"
  "${SPARKLE_BIN}/generate_appcast" \
    --account "${SPARKLE_ACCOUNT}" \
    --download-url-prefix "https://github.com/minocorp/rig/releases/download/v${VERSION}/" \
    dist/releases
  cp dist/releases/appcast.xml dist/appcast.xml
fi

if [[ "${SKIP_NOTARIZE:-0}" != "1" ]]; then
  xcrun notarytool submit "${DMG_PATH}" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "${DMG_PATH}"
  spctl -a -vv -t install "${APP_PATH}"
fi

echo "Built ${DMG_PATH}"
