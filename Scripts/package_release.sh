#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
ARCHIVE_NAME="NetPulse-${VERSION}-macOS-arm64.zip"

./Scripts/build_app.sh

mkdir -p dist
rm -f "dist/${ARCHIVE_NAME}" "dist/${ARCHIVE_NAME}.sha256"

echo ">>> Verifying ad-hoc signature..."
codesign --verify --deep --strict build/NetPulse.app

echo ">>> Packaging dist/${ARCHIVE_NAME} (Apple Silicon arm64)..."
ditto -c -k --sequesterRsrc --keepParent build/NetPulse.app "dist/${ARCHIVE_NAME}"

(
    cd dist
    shasum -a 256 "${ARCHIVE_NAME}" > "${ARCHIVE_NAME}.sha256"
)

ls -lh "dist/${ARCHIVE_NAME}" "dist/${ARCHIVE_NAME}.sha256"
cat "dist/${ARCHIVE_NAME}.sha256"
