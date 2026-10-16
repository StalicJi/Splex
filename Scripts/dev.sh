#!/usr/bin/env bash
# DevMux 日常開發指令。
#
#   ./Scripts/dev.sh setup            初始化 submodule、下載 Zig、建置 GhosttyKit
#   ./Scripts/dev.sh build [Debug|Release]
#   ./Scripts/dev.sh test             執行單元測試與 Ghostty 整合測試
#   ./Scripts/dev.sh run [Debug|Release]  建置後啟動 DevMux.app
#   ./Scripts/dev.sh install          建置 Release 並安裝到 ~/Applications/DevMux.app（日常使用的穩定版）
#   ./Scripts/dev.sh clean            刪除 build/（不影響 GhosttyKit 快取）
#
# 在 DevMux 裡開發 DevMux：日常使用 install 安裝的穩定版（bundle id dev.devmux.DevMux），
# 開發中的版本用 run 啟動 Debug 版（dev.devmux.DevMux.debug）。兩者是不同的 App，可以同時執行，
# Workspace 設定也各自獨立，重新編譯 Debug 版不會影響正在使用的終端機。
# Debug 版的檔名是「DevMux Debug.app」，在 Dock 與 App 切換器裡才分得出兩者。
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

STABLE_BUNDLE_ID="dev.devmux.DevMux"

# 建置產物的路徑；Debug 版的檔名與 Release 不同（見 project.pbxproj 的 WRAPPER_NAME）。
built_app_path() {
  local app_name="DevMux.app"
  [[ "$1" == "Debug" ]] && app_name="DevMux Debug.app"
  echo "$DERIVED_DATA/Build/Products/$1/$app_name"
}

# 安裝 Release 版。只覆蓋確認是 DevMux 穩定版的既有 App，避免誤刪同名的其他檔案；
# 穩定版正在執行時拒絕安裝，以免替換掉使用中的執行檔。
install_stable_app() {
  local install_dir="${DEVMUX_INSTALL_DIR:-$HOME/Applications}"
  local target="$install_dir/DevMux.app"
  local built
  built="$(built_app_path Release)"

  if pgrep -f "$target/Contents/MacOS/DevMux" >/dev/null; then
    fail "穩定版 DevMux 正在執行，請先結束它（結束時其中的終端機會被關閉）再安裝。"
  fi
  if [[ -e "$target" ]]; then
    local existing_id
    existing_id="$(defaults read "$target/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
    [[ "$existing_id" == "$STABLE_BUNDLE_ID" ]] || \
      fail "$target 已存在但不是 DevMux 穩定版（bundle id：${existing_id:-無法讀取}），不會覆蓋。"
    rm -rf "$target"
  fi
  mkdir -p "$install_dir"
  ditto "$built" "$target"
  log "已安裝：$target"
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
    open "$(built_app_path "$CONFIGURATION")"
    ;;
  install)
    require_ghosttykit
    CONFIGURATION=Release
    xcodebuild_devmux build
    install_stable_app
    ;;
  clean)
    rm -rf "$PROJECT_ROOT/build"
    ;;
  *)
    fail "未知指令：${COMMAND}（可用：setup、build、test、run、install、clean）"
    ;;
esac
