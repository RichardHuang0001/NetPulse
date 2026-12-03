#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
VOL_NAME="NetPulse"
DMG_NAME="NetPulse-${VERSION}-macOS-arm64.dmg"
STAGE_DIR="build/dmg_stage"
RW_DMG="build/NetPulse-rw.dmg"

./Scripts/build_app.sh

mkdir -p dist
rm -rf "${STAGE_DIR}" "${RW_DMG}" "dist/${DMG_NAME}" "dist/${DMG_NAME}.sha256"

echo ">>> Verifying ad-hoc signature..."
codesign --verify --deep --strict build/NetPulse.app

echo ">>> Staging DMG contents..."
mkdir -p "${STAGE_DIR}/.background"
cp -R "build/NetPulse.app" "${STAGE_DIR}/NetPulse.app"
ln -s /Applications "${STAGE_DIR}/Applications"
swift Scripts/generate_dmg_bg.swift "${STAGE_DIR}/.background/dmg-bg.png"

echo ">>> Creating temporary read-write DMG..."
hdiutil create \
    -volname "${VOL_NAME}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDRW \
    "${RW_DMG}" >/dev/null

MOUNT_DIR=""
cleanup() {
    if [[ -n "${MOUNT_DIR}" ]] && [[ -d "${MOUNT_DIR}" ]]; then
        hdiutil detach "${MOUNT_DIR}" -quiet -force || true
    fi
    rm -rf "${STAGE_DIR}" "${RW_DMG}"
}
trap cleanup EXIT

if [[ -d "/Volumes/${VOL_NAME}" ]]; then
    hdiutil detach "/Volumes/${VOL_NAME}" -quiet -force || true
fi

ATTACH_OUT=$(hdiutil attach -readwrite -noverify -noautoopen "${RW_DMG}")
MOUNT_DIR=$(echo "${ATTACH_OUT}" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')

if [[ -n "${MOUNT_DIR}" ]]; then
    DISK_NAME=$(basename "${MOUNT_DIR}")
    echo ">>> Styling DMG Finder window at ${MOUNT_DIR}..."
    osascript >/dev/null 2>&1 <<EOF || true
tell application "Finder"
    tell disk "${DISK_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {300, 200, 860, 588}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 96
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:dmg-bg.png"
        set position of item "NetPulse.app" of container window to {150, 175}
        set position of item "Applications" of container window to {410, 175}
        update without registering applications
        delay 1
        close
    end tell
end tell
EOF
    sync
    hdiutil detach "${MOUNT_DIR}" -quiet || hdiutil detach "${MOUNT_DIR}" -quiet -force
    MOUNT_DIR=""
fi

echo ">>> Compressing final read-only DMG: dist/${DMG_NAME}..."
hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -o "dist/${DMG_NAME}" >/dev/null

(
    cd dist
    shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256"
)

ls -lh "dist/${DMG_NAME}" "dist/${DMG_NAME}.sha256"
cat "dist/${DMG_NAME}.sha256"
