#!/usr/bin/env bash
# 從 Design/AppIcon 的 SVG 原檔產生 App 圖示（App/AppIcon.xcassets）。
#
#   ./Scripts/generate-app-icons.sh
#
# 正式版（Release）用 AppIcon，開發版（Debug）用 AppIconDev（右下角有 DEV 標籤），
# 兩者的 App 名稱都是 Splex，在 Dock 上靠圖示區分。改了 SVG 之後重跑這個腳本，再把產生的 PNG 一起 commit。
# 需要 rsvg-convert（brew install librsvg）。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

command -v rsvg-convert >/dev/null || fail "找不到 rsvg-convert，請先執行：brew install librsvg"

SOURCE_DIR="$PROJECT_ROOT/Design/AppIcon"
CATALOG="$PROJECT_ROOT/App/AppIcon.xcassets"

# macOS App 圖示需要的點數；每個點數都要 1x 與 2x 兩張。
POINT_SIZES=(16 32 128 256 512)

write_catalog_contents() {
  cat > "$CATALOG/Contents.json" <<'JSON'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON
}

# $1：圖示集名稱（AppIcon／AppIconDev），$2：SVG 原檔
generate_icon_set() {
  local set_name="$1" source="$2"
  local set_dir="$CATALOG/$set_name.appiconset"
  [[ -f "$source" ]] || fail "找不到 SVG 原檔：$source"
  rm -rf "$set_dir"
  mkdir -p "$set_dir"

  local images=()
  for points in "${POINT_SIZES[@]}"; do
    for scale in 1 2; do
      local pixels=$((points * scale))
      local file="icon_${points}x${points}@${scale}x.png"
      rsvg-convert --width "$pixels" --height "$pixels" --keep-aspect-ratio "$source" --output "$set_dir/$file"
      images+=("    { \"filename\" : \"$file\", \"idiom\" : \"mac\", \"scale\" : \"${scale}x\", \"size\" : \"${points}x${points}\" }")
    done
  done

  {
    echo '{'
    echo '  "images" : ['
    local last=$((${#images[@]} - 1))
    for index in "${!images[@]}"; do
      if [[ $index -lt $last ]]; then echo "${images[$index]},"; else echo "${images[$index]}"; fi
    done
    echo '  ],'
    echo '  "info" : {'
    echo '    "author" : "xcode",'
    echo '    "version" : 1'
    echo '  }'
    echo '}'
  } > "$set_dir/Contents.json"
  log "已產生 ${set_name}（${#images[@]} 張）"
}

mkdir -p "$CATALOG"
write_catalog_contents
generate_icon_set AppIcon "$SOURCE_DIR/Splex-icon.svg"
generate_icon_set AppIconDev "$SOURCE_DIR/Splex-icon-dev.svg"
