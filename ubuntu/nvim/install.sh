#!/usr/bin/env bash
# 將個人 LazyVim 設定部署到 Ubuntu；Neovim 與系統依賴由 ubuntu/install.sh 負責。
set -euo pipefail

message() {
  local color='' reset=''
  if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
    case "$1" in
      INFO)  color=$'\033[1;36m' ;;
      OK)    color=$'\033[1;32m' ;;
      ERROR) color=$'\033[1;31m' ;;
    esac
    reset=$'\033[0m'
  fi
  printf '%s%-7s%s  %s\n' "$color" "[$1]" "$reset" "$2"
}

if [[ "$(uname -s)" != "Linux" ]]; then
  message ERROR "This installer requires Ubuntu. macOS Neovim settings are unchanged." >&2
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
  message INFO "Downloading the LazyVim configuration"
  git clone -q --depth 1 https://github.com/leimouhong/dotfiles.git "$WORK_DIR/dotfiles"
  SOURCE_DIR="$WORK_DIR/dotfiles/ubuntu/nvim/config"
fi

if [[ ! -f "$SOURCE_DIR/init.lua" || ! -f "$SOURCE_DIR/lua/config/lazy.lua" || ! -f "$SOURCE_DIR/lazy-lock.json" ]]; then
  message ERROR "Incomplete LazyVim configuration in $SOURCE_DIR" >&2
  exit 1
fi

# 先完成複製，再移動既有設定，避免下載或複製失敗影響原有環境。
if [[ -d "$CONFIG_DIR" && ! -L "$CONFIG_DIR" ]] && diff -qr "$SOURCE_DIR" "$CONFIG_DIR" >/dev/null; then
  message OK "LazyVim configuration is up to date."
  exit 0
fi
mkdir "$WORK_DIR/config"
cp -R "$SOURCE_DIR/." "$WORK_DIR/config/"

BACKUP_DIR=""
if [[ -e "$CONFIG_DIR" || -L "$CONFIG_DIR" ]]; then
  BACKUP_DIR="$(mktemp -d "$CONFIG_HOME/nvim-tom.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")"
  mv "$CONFIG_DIR" "$BACKUP_DIR/nvim"
  message INFO "Saved LazyVim backup at $BACKUP_DIR/nvim"
fi

if ! mv "$WORK_DIR/config" "$CONFIG_DIR"; then
  if [[ -n "$BACKUP_DIR" ]]; then
    mv "$BACKUP_DIR/nvim" "$CONFIG_DIR"
    rmdir "$BACKUP_DIR"
  fi
  message ERROR "Could not apply the LazyVim configuration." >&2
  exit 1
fi

message OK "LazyVim configured in $CONFIG_DIR"
message INFO "In tom, run nvim and use :LazyHealth to check the setup."
