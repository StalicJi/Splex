#!/bin/sh
# Xcode Run Script：把 Ghostty 執行期 resources 複製到 DevMux.app/Contents/Resources。
# libghostty 會從執行檔往上尋找 Contents/Resources/terminfo/78/xterm-ghostty 來定位 resources，
# 找不到時 TERM 會退回 xterm-256color，且 shell integration 無法載入。
set -eu

SOURCE_DIR="${PROJECT_DIR}/Vendor/GhosttyResources"
DESTINATION_DIR="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}"

if [ ! -f "${SOURCE_DIR}/terminfo/78/xterm-ghostty" ]; then
  echo "error: 找不到 Ghostty resources，請先執行 ./Scripts/build-ghosttykit.sh"
  exit 1
fi

mkdir -p "${DESTINATION_DIR}"
rsync -a --delete "${SOURCE_DIR}/terminfo/" "${DESTINATION_DIR}/terminfo/"
rsync -a --delete "${SOURCE_DIR}/ghostty/" "${DESTINATION_DIR}/ghostty/"
