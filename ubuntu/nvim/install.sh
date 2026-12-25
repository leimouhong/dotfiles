#!/usr/bin/env bash
# 將個人 LazyVim 設定部署到 Ubuntu；Neovim 與系統依賴由 ubuntu/install.sh 負責。
set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "此腳本僅供 Ubuntu 部署使用；macOS 保留原有 Neovim 設定。" >&2
  exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
CONFIG_DIR="$CONFIG_HOME/nvim-tom"
SOURCE_DIR="$SCRIPT_DIR/config"

mkdir -p "$CONFIG_HOME"
WORK_DIR="$(mktemp -d "$CONFIG_HOME/.nvim-install.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

# 支援直接執行本地腳本，也支援 bash <(curl ...)。
if [[ ! -f "$SOURCE_DIR/init.lua" ]]; then
  echo "  [下載]  LazyVim 個人設定"
  git clone -q --depth 1 https://github.com/leimouhong/dotfiles.git "$WORK_DIR/dotfiles"
  SOURCE_DIR="$WORK_DIR/dotfiles/ubuntu/nvim/config"
fi

if [[ ! -f "$SOURCE_DIR/init.lua" || ! -f "$SOURCE_DIR/lua/config/lazy.lua" || ! -f "$SOURCE_DIR/lazy-lock.json" ]]; then
  echo "找不到完整的 LazyVim 設定：$SOURCE_DIR" >&2
  exit 1
fi

# 先完成複製，再移動既有設定，避免下載或複製失敗影響原有環境。
if [[ -d "$CONFIG_DIR" && ! -L "$CONFIG_DIR" ]] && diff -qr "$SOURCE_DIR" "$CONFIG_DIR" >/dev/null; then
  echo "  [略過]  LazyVim 設定已是目前版本。"
  exit 0
fi
mkdir "$WORK_DIR/config"
cp -R "$SOURCE_DIR/." "$WORK_DIR/config/"

BACKUP_DIR=""
if [[ -e "$CONFIG_DIR" || -L "$CONFIG_DIR" ]]; then
  BACKUP_DIR="$(mktemp -d "$CONFIG_HOME/nvim-tom.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")"
  mv "$CONFIG_DIR" "$BACKUP_DIR/nvim"
  echo "  [備份]  LazyVim  $BACKUP_DIR/nvim"
fi

if ! mv "$WORK_DIR/config" "$CONFIG_DIR"; then
  if [[ -n "$BACKUP_DIR" ]]; then
    mv "$BACKUP_DIR/nvim" "$CONFIG_DIR"
    rmdir "$BACKUP_DIR"
  fi
  echo "套用 LazyVim 設定失敗。" >&2
  exit 1
fi

echo "  [完成]  LazyVim  $CONFIG_DIR"
echo "  [提示]  進入 tom 後執行 nvim，首次載入後可用 :LazyHealth 檢查。"
