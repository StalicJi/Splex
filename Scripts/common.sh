#!/usr/bin/env bash
# DevMux 建置腳本共用設定。由其他腳本 source，不直接執行。

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PROJECT_ROOT

# Ghostty 的 requireZig 要求 major.minor 完全一致；目前固定的 Ghostty commit 需要 0.16.x。
# 註：Zig 0.15.x 無法在 macOS 27 host 上連結原生程式（見 Docs/KNOWN_ISSUES.md）。
ZIG_VERSION="0.16.0"
ZIG_INSTALL_DIR="$PROJECT_ROOT/.tools/zig-$ZIG_VERSION"
ZIG_BIN="$ZIG_INSTALL_DIR/zig"

GHOSTTY_DIR="$PROJECT_ROOT/Vendor/ghostty"
# 固定的 Ghostty commit（main 分支，2026-10-14）。升級時需同步更新此值與 submodule。
GHOSTTY_EXPECTED_COMMIT="291fd050b9e9c293c8adb6a140742649b7e42d3a"
GHOSTTYKIT_OUTPUT="$PROJECT_ROOT/Vendor/GhosttyKit.xcframework"

# 不修改 xcode-select；若使用者沒有指定，就優先使用 /Applications/Xcode.app。
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
fi

log() { printf '==> %s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }
