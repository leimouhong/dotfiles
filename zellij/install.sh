#!/usr/bin/env bash
# dotfiles/zellij/install.sh (zellij 單獨安裝 + 套用本資料夾的 config.kdl)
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

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_URL="https://raw.githubusercontent.com/leimouhong/dotfiles/main/zellij/config.kdl"
CONFIG_DIR="${DOTFILES_ZELLIJ_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/zellij}"
# Linux 預設使用個人位置；只有明確指定 DOTFILES_ZELLIJ_CONFIG_DIR 才另選目錄。
if [[ "$(uname -s)" == Linux && -z ${DOTFILES_ZELLIJ_CONFIG_DIR:-} ]]; then
  CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/tom/zellij"
fi
# 預設 Mac 目標由 chezmoi 管理，獨立指定的目錄仍支援原有部署方式。
if [[ $(uname -s) == Darwin && "$CONFIG_DIR" == "$HOME/.config/zellij" ]]; then
  if [[ -f "$SCRIPT_DIR/../mac/Brewfile" ]]; then
    exec bash "$SCRIPT_DIR/../mac/install.sh" --zellij-only
  fi
  exec bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/mac/install.sh) --zellij-only
fi
WORK_DIR=$(mktemp -d)
CONFIG_STAGE=""
PLUGIN_STAGE=""
trap 'rm -rf "$WORK_DIR"; if [[ -n "$CONFIG_STAGE" ]]; then rm -f "$CONFIG_STAGE"; fi; if [[ -n "$PLUGIN_STAGE" ]]; then rm -f "$PLUGIN_STAGE"; fi' EXIT

# 固定外掛版本；先在暫存區驗證，通過後才由安裝流程替換使用中的檔案。
prepare_zellij_autolock() {
  local config_dir="$1" stage="$2"
  local name="zellij-autolock-0.3.0.wasm"
  local expected="217e071b785981efda480b279d1a98e86da21971cf0bc7edd45f8b7c6359ab02"
  local version plugin_file uri line
  [[ "$config_dir" == /* ]] || config_dir="$PWD/$config_dir"
  version=$(zellij --version)
  if [[ ! "$version" =~ ^zellij[[:space:]]+([0-9]+)\.([0-9]+) ]] ||
     (( BASH_REMATCH[1] == 0 && BASH_REMATCH[2] < 45 )); then
    message ERROR "autolock 0.3.0 requires Zellij >= 0.45. Upgrade Zellij first." >&2
    return 1
  fi

  autolock_valid() {
    local header digest
    [[ -f "$1" ]] || return 1
    header=$(od -An -tx1 -N8 "$1" | tr -d ' \n') || return 1
    [[ "$header" == 0061736d01000000 ]] || return 1
    if command -v sha256sum >/dev/null 2>&1; then
      digest=$(sha256sum "$1") || return 1
    else
      digest=$(shasum -a 256 "$1") || return 1
    fi
    [[ "${digest%% *}" == "$expected" ]]
  }

  plugin_file="$config_dir/plugins/$name"
  if autolock_valid "$plugin_file"; then
    cp "$plugin_file" "$stage/$name"
  else
    curl -fsSL --retry 3 \
      "https://github.com/fresh2dev/zellij-autolock/releases/download/0.3.0/zellij-autolock.wasm" \
      -o "$stage/$name"
  fi
  if ! autolock_valid "$stage/$name"; then
    message ERROR "Invalid autolock file or SHA-256 mismatch. Existing files unchanged." >&2
    return 1
  fi

  # 使用絕對 file: URI，兼容自訂 XDG 目錄及含空格的路徑。
  uri="${plugin_file//%/%25}"
  uri="${uri// /%20}"
  uri="${uri//#/%23}"
  uri="${uri//\?/%3F}"
  uri="${uri//\\/%5C}"
  uri="${uri//\"/%22}"
  uri="${uri//$'\n'/%0A}"
  uri="${uri//$'\r'/%0D}"
  uri="${uri//$'\t'/%09}"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == *'autolock location='* ]]; then
      printf '    autolock location="file:%s" {\n' "$uri"
    else
      printf '%s\n' "$line"
    fi
  done < "$stage/config.kdl" > "$stage/config.kdl.local"
  mv "$stage/config.kdl.local" "$stage/config.kdl"
}

# 先下載完整設定；網路失敗時保留既有設定。
if [[ -f "$SCRIPT_DIR/config.kdl" ]]; then
  cp "$SCRIPT_DIR/config.kdl" "$WORK_DIR/config.kdl"
else
  curl -fsSL --retry 3 "$CONFIG_URL" -o "$WORK_DIR/config.kdl"
fi
if [[ "$CONFIG_DIR" == "${XDG_CONFIG_HOME:-$HOME/.config}/tom/zellij" && -x /usr/local/bin/tom ]]; then
  printf '\n// Ubuntu 個人環境的新窗格\ndefault_shell "/usr/local/bin/tom"\n' >> "$WORK_DIR/config.kdl"
fi

# ZELLIJ_REINSTALL=1 可強制重裝已存在的 zellij
ZELLIJ_REINSTALL="${ZELLIJ_REINSTALL:-0}"

# 取得最新版本號（帶 v 前綴）
_latest_v() {
  local tag
  tag=$(curl -fsSL --retry 3 "https://api.github.com/repos/$1/releases/latest" \
    | sed -n 's/^[[:space:]]*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p') || return 1
  if [[ ! "$tag" =~ ^v[0-9]+(\.[0-9]+)+$ ]]; then
    message ERROR "Could not read a valid Zellij release tag." >&2
    return 1
  fi
  printf '%s\n' "$tag"
}

########################################
# 安裝 zellij
########################################
install_zellij_macos() {
  if command -v brew >/dev/null 2>&1; then
    message INFO "Installing Zellij with Homebrew"
    brew install zellij
    return
  fi

  message INFO "Homebrew unavailable. Installing Zellij from GitHub."
  case "$(uname -m)" in
    arm64|aarch64) ZJ_ARCH="aarch64-apple-darwin" ;;
    x86_64)        ZJ_ARCH="x86_64-apple-darwin" ;;
    *) message ERROR "Unsupported architecture ($(uname -m))."; exit 1 ;;
  esac
  install_zellij_release "$ZJ_ARCH"
}

install_zellij_linux() {
  message INFO "Installing Zellij from GitHub"
  case "$(uname -m)" in
    x86_64)        ZJ_ARCH="x86_64-unknown-linux-musl" ;;
    aarch64|arm64) ZJ_ARCH="aarch64-unknown-linux-musl" ;;
    *) message ERROR "Unsupported architecture ($(uname -m))."; exit 1 ;;
  esac
  install_zellij_release "$ZJ_ARCH"
}

install_zellij_release() {
  local arch="$1" tag
  tag=$(_latest_v zellij-org/zellij)
  message INFO "Downloading Zellij ${tag} (${arch})"
  curl -fsSL --retry 3 -o "$WORK_DIR/zellij.tar.gz" \
    "https://github.com/zellij-org/zellij/releases/download/${tag}/zellij-${arch}.tar.gz"
  tar -xzf "$WORK_DIR/zellij.tar.gz" -C "$WORK_DIR" zellij
  # 驗證架構與設定相容性後，再替換執行檔。
  "$WORK_DIR/zellij" --version
  "$WORK_DIR/zellij" --config "$WORK_DIR/config.kdl" setup --check
  if [[ $EUID -eq 0 ]]; then
    install -d -m 0755 /usr/local/bin
    install -m 0755 "$WORK_DIR/zellij" /usr/local/bin/zellij
  else
    sudo install -d -m 0755 /usr/local/bin
    sudo install -m 0755 "$WORK_DIR/zellij" /usr/local/bin/zellij
  fi
}

if command -v zellij >/dev/null 2>&1 && [[ "$ZELLIJ_REINSTALL" != "1" ]]; then
  message INFO "Keeping the installed version ($(zellij --version))."
  message INFO "To reinstall, run ZELLIJ_REINSTALL=1 $0"
else
  case "$(uname -s)" in
    Darwin) install_zellij_macos ;;
    Linux)  install_zellij_linux ;;
    *) message ERROR "Unsupported operating system ($(uname -s))."; exit 1 ;;
  esac
fi

########################################
# 套用 zellij 設定
########################################
message INFO "Applying Zellij configuration"
prepare_zellij_autolock "$CONFIG_DIR" "$WORK_DIR"
zellij --config "$WORK_DIR/config.kdl" setup --check
mkdir -p "$CONFIG_DIR/plugins"
PLUGIN_FILE="$CONFIG_DIR/plugins/zellij-autolock-0.3.0.wasm"
if ! cmp -s "$WORK_DIR/zellij-autolock-0.3.0.wasm" "$PLUGIN_FILE"; then
  PLUGIN_STAGE=$(mktemp "$CONFIG_DIR/plugins/.autolock.XXXXXX")
  cp "$WORK_DIR/zellij-autolock-0.3.0.wasm" "$PLUGIN_STAGE"
  if [[ -e "$PLUGIN_FILE" || -L "$PLUGIN_FILE" ]]; then
    PLUGIN_BACKUP=$(mktemp "$PLUGIN_FILE.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
    cp -P "$PLUGIN_FILE" "$PLUGIN_BACKUP"
  fi
  mv -f "$PLUGIN_STAGE" "$PLUGIN_FILE"
  PLUGIN_STAGE=""
fi
if cmp -s "$WORK_DIR/config.kdl" "$CONFIG_DIR/config.kdl"; then
  message INFO "Zellij configuration is up to date."
else
  # 在設定目錄先準備完整檔案，再備份及切換，避免覆寫符號連結的目標。
  CONFIG_STAGE=$(mktemp "$CONFIG_DIR/.config.kdl.XXXXXX")
  cp "$WORK_DIR/config.kdl" "$CONFIG_STAGE"
  if [[ -e "$CONFIG_DIR/config.kdl" || -L "$CONFIG_DIR/config.kdl" ]]; then
    BACKUP=$(mktemp -d "$CONFIG_DIR/backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
    cp -P "$CONFIG_DIR/config.kdl" "$BACKUP/config.kdl"
    message INFO "Saved Zellij backup at $BACKUP/config.kdl"
  fi
  mv "$CONFIG_STAGE" "$CONFIG_DIR/config.kdl"
  message OK "Zellij configuration applied."
fi

echo ""
message OK "Zellij ready in ${CONFIG_DIR}. Verified local autolock 0.3.0."
if [[ "$CONFIG_DIR" == "${XDG_CONFIG_HOME:-$HOME/.config}/tom/zellij" ]]; then
  message INFO "After full setup, run tom and then zellij."
  printf 'zellij --config-dir %q\n' "$CONFIG_DIR"
else
  message INFO "Run zellij to start."
fi
