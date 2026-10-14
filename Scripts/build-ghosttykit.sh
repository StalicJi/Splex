#!/usr/bin/env bash
# 從 Vendor/ghostty（固定 commit 的 submodule）建置 GhosttyKit.xcframework 與執行期 resources。
#
# 產出（皆已 gitignore）：
#   Vendor/GhosttyKit.xcframework       — libghostty 靜態函式庫 + C header + module map
#   Vendor/GhosttyResources/terminfo    — xterm-ghostty terminfo（Ghostty 以此定位 resources）
#   Vendor/GhosttyResources/ghostty     — shell integration、themes 等
#
# 環境變數：
#   GHOSTTYKIT_TARGET=native|universal  預設 native（只建本機架構，速度較快）
#   GHOSTTYKIT_OPTIMIZE=ReleaseFast|Debug 預設 ReleaseFast
#   FORCE=1                             忽略快取強制重建
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

TARGET="${GHOSTTYKIT_TARGET:-native}"
OPTIMIZE="${GHOSTTYKIT_OPTIMIZE:-ReleaseFast}"
RESOURCES_OUTPUT="$PROJECT_ROOT/Vendor/GhosttyResources"
STAMP_FILE="$PROJECT_ROOT/Vendor/.ghosttykit-build-key"

[[ -f "$GHOSTTY_DIR/include/ghostty.h" ]] || \
  fail "找不到 Vendor/ghostty，請先執行：git submodule update --init --recursive"

ACTUAL_COMMIT="$(git -C "$GHOSTTY_DIR" rev-parse HEAD)"
if [[ "$ACTUAL_COMMIT" != "$GHOSTTY_EXPECTED_COMMIT" ]]; then
  printf 'warning: Vendor/ghostty 目前為 %s，預期 %s\n' "$ACTUAL_COMMIT" "$GHOSTTY_EXPECTED_COMMIT" >&2
fi

"$PROJECT_ROOT/Scripts/bootstrap-zig.sh"

DEVELOPER_DIR_FOR_CHECK="${DEVELOPER_DIR:-$(xcode-select -p)}"
DEVELOPER_DIR="$DEVELOPER_DIR_FOR_CHECK" xcrun -sdk macosx metal --version >/dev/null 2>&1 || \
  fail "Metal Toolchain 不可用，請執行：xcodebuild -downloadComponent MetalToolchain"

BUILD_KEY="$(git -C "$GHOSTTY_DIR" rev-parse HEAD)-$TARGET-$OPTIMIZE-zig$ZIG_VERSION"
if [[ "${FORCE:-0}" != "1" && -f "$STAMP_FILE" && "$(cat "$STAMP_FILE")" == "$BUILD_KEY" \
      && -d "$RESOURCES_OUTPUT/terminfo" ]]; then
  log "GhosttyKit 已是最新（${BUILD_KEY}），略過建置。設定 FORCE=1 可強制重建。"
  exit 0
fi

log "建置 GhosttyKit（target=$TARGET, optimize=${OPTIMIZE}）"
(
  cd "$GHOSTTY_DIR"
  # -Demit-macos-app=false：只需要函式庫，不建 Ghostty.app。
  # -Dsentry=false：DevMux 不使用 Ghostty 內建的 crash reporter。
  # -Di18n=false：避免額外依賴 gettext。
  "$ZIG_BIN" build \
    -Demit-macos-app=false \
    -Demit-xcframework=true \
    -Dxcframework-target="$TARGET" \
    -Dsentry=false \
    -Di18n=false \
    -Doptimize="$OPTIMIZE"
)

BUILT_XCFRAMEWORK="$GHOSTTY_DIR/macos/GhosttyKit.xcframework"
BUILT_SHARE="$GHOSTTY_DIR/zig-out/share"
[[ -d "$BUILT_XCFRAMEWORK" ]] || fail "建置完成但找不到 $BUILT_XCFRAMEWORK"
[[ -f "$BUILT_SHARE/terminfo/78/xterm-ghostty" ]] || fail "建置完成但找不到 terminfo"

rm -rf "$GHOSTTYKIT_OUTPUT" "$RESOURCES_OUTPUT"
cp -R "$BUILT_XCFRAMEWORK" "$GHOSTTYKIT_OUTPUT"
mkdir -p "$RESOURCES_OUTPUT"
cp -R "$BUILT_SHARE/terminfo" "$RESOURCES_OUTPUT/terminfo"
cp -R "$BUILT_SHARE/ghostty" "$RESOURCES_OUTPUT/ghostty"
printf '%s' "$BUILD_KEY" > "$STAMP_FILE"

log "完成：$GHOSTTYKIT_OUTPUT"
