#!/usr/bin/env bash
# 下載固定版本的 Zig 到專案內 .tools/，並驗證 SHA256。不修改全域環境。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [[ -x "$ZIG_BIN" ]] && [[ "$("$ZIG_BIN" version)" == "$ZIG_VERSION" ]]; then
  log "Zig $ZIG_VERSION 已存在：$ZIG_BIN"
  exit 0
fi

case "$(uname -m)" in
  arm64) ZIG_ARCH="aarch64"; ZIG_SHA256="b23d70deaa879b5c2d486ed3316f7eaa53e84acf6fc9cc747de152450d401489" ;;
  x86_64) ZIG_ARCH="x86_64"; ZIG_SHA256="0387557ed1877bc6a2e1802c8391953baddba76081876301c522f52977b52ba7" ;;
  *) fail "不支援的 CPU 架構：$(uname -m)" ;;
esac

ARCHIVE_NAME="zig-$ZIG_ARCH-macos-$ZIG_VERSION"
URL="https://ziglang.org/download/$ZIG_VERSION/$ARCHIVE_NAME.tar.xz"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

log "下載 $URL"
curl --fail --location --silent --show-error --output "$TMP_DIR/zig.tar.xz" "$URL"

ACTUAL_SHA256="$(shasum -a 256 "$TMP_DIR/zig.tar.xz" | awk '{print $1}')"
[[ "$ACTUAL_SHA256" == "$ZIG_SHA256" ]] || fail "Zig 壓縮檔 SHA256 不符：$ACTUAL_SHA256"

tar -xf "$TMP_DIR/zig.tar.xz" -C "$TMP_DIR"
mkdir -p "$(dirname "$ZIG_INSTALL_DIR")"
rm -rf "$ZIG_INSTALL_DIR"
mv "$TMP_DIR/$ARCHIVE_NAME" "$ZIG_INSTALL_DIR"
log "Zig $("$ZIG_BIN" version) 安裝於 $ZIG_INSTALL_DIR"
