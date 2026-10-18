#!/usr/bin/env bash
# Splex 日常開發指令。
#
#   ./Scripts/dev.sh setup            初始化 submodule、下載 Zig、建置 GhosttyKit
#   ./Scripts/dev.sh build [Debug|Release]
#   ./Scripts/dev.sh test             執行單元測試與 Ghostty 整合測試
#   ./Scripts/dev.sh run [Debug|Release]  建置後啟動 Splex.app
#   ./Scripts/dev.sh install          建置 Release 並安裝到 ~/Applications/Splex.app（日常使用的穩定版）
#   ./Scripts/dev.sh clean            刪除 build/（不影響 GhosttyKit 快取）
#
# 在 Splex 裡開發 Splex：日常使用 install 安裝的穩定版（bundle id dev.splex.Splex），
# 開發中的版本用 run 啟動 Debug 版（dev.splex.Splex.debug）。兩者是不同的 App，可以同時執行，
# Workspace 設定也各自獨立，重新編譯 Debug 版不會影響正在使用的終端機。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# 資料夾名稱以 .noindex 結尾，Spotlight 不會索引，建置出來的 Splex.app 不會出現在「打開」選單。
DERIVED_DATA="$PROJECT_ROOT/build/DerivedData.noindex"
COMMAND="${1:-build}"
CONFIGURATION="${2:-Debug}"

xcodebuild_splex() {
  xcodebuild \
    -project "$PROJECT_ROOT/Splex.xcodeproj" \
    -scheme Splex \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA" \
    -destination 'platform=macOS' \
    "$@"
}

require_ghosttykit() {
  [[ -d "$GHOSTTYKIT_OUTPUT" ]] || fail "尚未建置 GhosttyKit，請先執行：./Scripts/dev.sh setup"
}

STABLE_BUNDLE_ID="dev.splex.Splex"

# 安裝 Release 版。只覆蓋確認是 Splex 穩定版的既有 App，避免誤刪同名的其他檔案；
# 穩定版正在執行時拒絕安裝，以免替換掉使用中的執行檔。
install_stable_app() {
  local install_dir="${SPLEX_INSTALL_DIR:-$HOME/Applications}"
  local target="$install_dir/Splex.app"
  local built="$DERIVED_DATA/Build/Products/Release/Splex.app"

  # -a：macOS 的 pgrep 預設排除自己的上層程序，從 Splex 裡的終端機執行時會查不到 Splex 本身。
  if pgrep -af "$target/Contents/MacOS/Splex" >/dev/null; then
    fail "穩定版 Splex 正在執行，請先結束它（結束時其中的終端機會被關閉）再安裝。"
  fi
  if [[ -e "$target" ]]; then
    local existing_id
    existing_id="$(defaults read "$target/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
    [[ "$existing_id" == "$STABLE_BUNDLE_ID" ]] || \
      fail "$target 已存在但不是 Splex 穩定版（bundle id：${existing_id:-無法讀取}），不會覆蓋。"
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
    xcodebuild_splex build
    ;;
  test)
    require_ghosttykit
    CONFIGURATION=Debug
    xcodebuild_splex test
    ;;
  run)
    require_ghosttykit
    xcodebuild_splex build
    open "$DERIVED_DATA/Build/Products/$CONFIGURATION/Splex.app"
    ;;
  install)
    require_ghosttykit
    CONFIGURATION=Release
    xcodebuild_splex build
    install_stable_app
    ;;
  clean)
    rm -rf "$PROJECT_ROOT/build"
    ;;
  *)
    fail "未知指令：${COMMAND}（可用：setup、build、test、run、install、clean）"
    ;;
esac
