#!/bin/bash
set -euo pipefail

# Project Root
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$ROOT_DIR"

APP_NAME="NetPulse"
APP_BUNDLE="build/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

# 科学规范：构建前自动清理残留进程与无用缓存
"${SCRIPT_DIR}/clean.sh"

echo "==> Building ${APP_NAME} in Release mode..."
swift build -c release

echo "==> Packaging into ${APP_BUNDLE}..."
rm -rf "build"
mkdir -p "${MACOS_DIR}"
mkdir -p "${RESOURCES_DIR}"

cp ".build/release/${APP_NAME}" "${MACOS_DIR}/${APP_NAME}"
cp "Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
cp "Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"

# Ad-hoc sign for local execution
echo "==> Ad-hoc code signing..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "==> Build complete! Output: ${APP_BUNDLE}"
