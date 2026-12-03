#!/bin/bash
set -euo pipefail

# Scripts/clean.sh: 科学高效清理工程残留进程与编译临时垃圾
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$ROOT_DIR"

APP_NAME="NetPulse"

echo "==> 1. 正常退出 ${APP_NAME}..."
# Match the executable name, never arbitrary command lines containing the project path.
if pgrep -x "${APP_NAME}" >/dev/null; then
    osascript -e 'tell application "NetPulse" to quit' >/dev/null 2>&1 || true
    for ((attempt=0; attempt<100; attempt++)); do
        if ! pgrep -x "${APP_NAME}" >/dev/null; then break; fi
        sleep 0.1
    done
    if pgrep -x "${APP_NAME}" >/dev/null; then
        pkill -TERM -x "${APP_NAME}" || true
        sleep 2
    fi
    if pgrep -x "${APP_NAME}" >/dev/null; then
        echo "应用未能安全退出；停止清理，避免丢失账本或遗留子进程。" >&2
        exit 1
    fi
fi

echo "==> 2. 清理构建目录与临时缓存..."
rm -rf build .build
find . -name ".DS_Store" -depth -exec rm -f {} +

echo "==> 3. 清理完成，工作区已恢复干净整洁状态。"
