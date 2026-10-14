#!/usr/bin/env bash
# DevMux 日常開發指令。
#
#   ./Scripts/dev.sh setup            初始化 submodule、下載 Zig、建置 GhosttyKit
#   ./Scripts/dev.sh build [Debug|Release]
#   ./Scripts/dev.sh test             執行單元測試與 Ghostty 整合測試
#   ./Scripts/dev.sh run [Debug|Release]  建置後啟動 DevMux.app
#   ./Scripts/dev.sh clean            刪除 build/（不影響 GhosttyKit 快取）
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

DERIVED_DATA="$PROJECT_ROOT/build/DerivedData"
COMMAND="${1:-build}"
CONFIGURATION="${2:-Debug}"

xcodebuild_devmux() {
  xcodebuild \
    -project "$PROJECT_ROOT/DevMux.xcodeproj" \
    -scheme DevMux \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA" \
    -destination 'platform=macOS' \
    "$@"
}

require_ghosttykit() {
  [[ -d "$GHOSTTYKIT_OUTPUT" ]] || fail "尚未建置 GhosttyKit，請先執行：./Scripts/dev.sh setup"
}

case "$COMMAND" in
  setup)
    git -C "$PROJECT_ROOT" submodule update --init --recursive
    "$PROJECT_ROOT/Scripts/build-ghosttykit.sh"
    ;;
  build)
    require_ghosttykit
    xcodebuild_devmux build
    ;;
  test)
    require_ghosttykit
    CONFIGURATION=Debug
    xcodebuild_devmux test
    ;;
  run)
    require_ghosttykit
    xcodebuild_devmux build
    open "$DERIVED_DATA/Build/Products/$CONFIGURATION/DevMux.app"
    ;;
  clean)
    rm -rf "$PROJECT_ROOT/build"
    ;;
  *)
    fail "未知指令：${COMMAND}（可用：setup、build、test、run、clean）"
    ;;
esac
