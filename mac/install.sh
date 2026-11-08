#!/usr/bin/env bash
# dotfiles/mac/install.sh (Mac 一鍵配置)
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"

if [[ "$(uname -s)" != Darwin ]]; then
  echo "此腳本僅供 macOS 使用。" >&2
  exit 1
fi

# Homebrew 已安裝但尚未加入 PATH 時，直接載入既有安裝。
if ! command -v brew >/dev/null 2>&1; then
  for brew_bin in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x "$brew_bin" ]]; then
      eval "$("$brew_bin" shellenv)"
      break
    fi
  done
  unset brew_bin
fi

########################################
# Homebrew
########################################
if ! command -v brew >/dev/null 2>&1; then
  echo "==> 安裝 Homebrew"
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  # 依晶片載入 brew 路徑
  if [[ -f /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"   # Apple Silicon
  elif [[ -f /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"      # Intel
  fi
else
  echo "==> Homebrew 已安裝，更新中"
  brew update -q
fi

########################################
# 套件安裝
########################################
echo "==> 安裝套件"
brew install \
  zinit \
  bat \
  btop \
  dust \
  git-delta \
  uv \
  eza \
  fzf \
  fd \
  zoxide \
  starship \
  fastfetch \
  ripgrep \
  neovim \
  tree-sitter-cli \
  lazygit \
  zellij

# 只補上缺少的 Git 顯示設定，保留使用者已有的偏好。
git config --global --get core.pager >/dev/null || git config --global core.pager delta
git config --global --get interactive.diffFilter >/dev/null || git config --global interactive.diffFilter 'delta --color-only'
git config --global --get delta.side-by-side >/dev/null || git config --global delta.side-by-side true
git config --global --get delta.line-numbers >/dev/null || git config --global delta.line-numbers true
git config --global --get delta.syntax-theme >/dev/null || git config --global delta.syntax-theme Dracula

########################################
# NVM
########################################
if [[ ! -s "$HOME/.nvm/nvm.sh" ]]; then
  echo "==> 安裝 NVM"
  curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash
else
  echo "==> NVM 已安裝，跳過"
fi
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
# 重跑時沿用預設 Node，避免無意切換版本而遺失全域工具。
if ! nvm use default; then
  nvm install --lts
fi

########################################
# uv / Neovim providers
########################################
(
  set -euo pipefail

  WORK_DIR=$(mktemp -d)
  trap 'rm -rf "$WORK_DIR"' EXIT
  export PATH="$HOME/.local/bin:$PATH"
  export UV_TOOL_BIN_DIR="$HOME/.local/bin"

  if ! command -v uv >/dev/null 2>&1; then
    brew install uv
  fi

  echo "==> uv 安裝 Python 3.12 與 pynvim"
  # Mac 的使用者命令預設為 Python 3.12。
  uv python install 3.12 --default
  uv python pin --global 3.12
  PYTHON=$(uv python find --managed-python 3.12)
  PIPX_PYNVIM=0
  if command -v pipx >/dev/null 2>&1; then
    pipx list --json > "$WORK_DIR/pipx.json"
    PIPX_PYNVIM=$("$PYTHON" -c 'import json, sys; print(int("pynvim" in json.load(open(sys.argv[1]))["venvs"]))' "$WORK_DIR/pipx.json")
  fi

  if [[ "$PIPX_PYNVIM" == 1 ]]; then
    # 先準備並驗證 uv 環境，再移除 pipx 的 pynvim；不影響其他 pipx 工具。
    UV_TOOL_BIN_DIR="$WORK_DIR/bin" uv tool install --force --managed-python --python 3.12 'pynvim>=0.6.0'
    "$(uv tool dir)/pynvim/bin/python" -c 'import pynvim, sys; assert sys.version_info[:2] == (3, 12)'
    pipx uninstall pynvim
    uv tool install --force --offline --managed-python --python 3.12 'pynvim>=0.6.0'
  else
    uv tool install --managed-python --python 3.12 'pynvim>=0.6.0'
  fi
  "$(uv tool dir)/pynvim/bin/python" -c 'import pynvim, sys; assert sys.version_info[:2] == (3, 12)'

  echo "==> 安裝目前 Node 版本的 Neovim provider"
  npm install --global neovim
  # tree-sitter-cli 已由 Homebrew 安裝。

  echo "==> 驗證 Neovim 的 Python / Node provider"
  cat > "$WORK_DIR/check-provider.lua" <<'LUA'
vim.g.python3_host_prog = vim.fn.expand("~/.local/bin/pynvim-python")
assert(vim.fn.has("python3") == 1, "Python provider unavailable")
assert(vim.fn.py3eval("6 * 7") == 42, "Python evaluation failed")
local version = vim.fn.py3eval('__import__("sys").version.split()[0]')
assert(version:match("^3%.12%."), "Expected Python 3.12, got " .. version)
vim.cmd([[python3 vim.vars['provider_check'] = 'ok']])
assert(vim.g.provider_check == "ok", "Python RPC failed")
assert(vim.fn["provider#node#Prog"]() ~= "", "Node provider unavailable")
local channel = vim.fn["remote#host#Require"]("node")
assert(channel > 0 and vim.fn.rpcrequest(channel, "poll") == "ok", "Node RPC failed")
print("Neovim providers OK; Python " .. version)
LUA
  nvim --headless -u NONE -i NONE -n -l "$WORK_DIR/check-provider.lua"
)

########################################
# Claude Code
########################################
echo "==> 安裝 Claude Code"
CLAUDE_CODE_FAILED=0
if ! (
  set -euo pipefail
  export PATH="$HOME/.local/bin:$PATH"
  if ! type -P claude >/dev/null 2>&1; then
    # 官方支援 Homebrew 安裝，無需執行 claude.ai 回傳的安裝腳本。
    brew install --cask claude-code || exit 1
  else
    echo "   保留既有 Claude Code 安裝、設定及登入資料。"
  fi
  command claude --version
); then
  CLAUDE_CODE_FAILED=1
  echo "⚠ Claude Code 安裝或版本驗證失敗，先繼續其餘設定。" >&2
fi

########################################
# 套用設定（先取得並驗證全部檔案，再備份及替換）
########################################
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
    echo "autolock 0.3.0 需要 Zellij >= 0.45，請先更新 Zellij。" >&2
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
    echo "autolock 下載內容或 SHA-256 不符，保留現有設定及外掛。" >&2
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

install_mac_configs() (
  set -euo pipefail
  local stage relative name target pending="" backup
  stage=$(mktemp -d)
  trap 'rm -rf "$stage"; if [[ -n "$pending" ]]; then rm -f "$pending"; fi' EXIT
  for relative in zellij/config.kdl mac/.zprofile mac/.zshrc; do
    name="${relative##*/}"
    if [[ -f "$SCRIPT_DIR/../$relative" ]]; then
      cp "$SCRIPT_DIR/../$relative" "$stage/$name"
    else
      curl -fsSL --retry 3 "https://raw.githubusercontent.com/leimouhong/dotfiles/main/$relative" -o "$stage/$name"
    fi
    # 空白下載仍是合法 Shell 語法，必須另外檢查。
    [[ -s "$stage/$name" ]] || { echo "設定檔是空白：$relative" >&2; return 1; }
  done
  zsh -n "$stage/.zprofile"
  zsh -n "$stage/.zshrc"
  prepare_zellij_autolock "${XDG_CONFIG_HOME:-$HOME/.config}/zellij" "$stage"
  zellij --config "$stage/config.kdl" setup --check

  for name in zellij-autolock-0.3.0.wasm config.kdl .zprofile .zshrc; do
    if [[ "$name" == *.wasm ]]; then
      target="${XDG_CONFIG_HOME:-$HOME/.config}/zellij/plugins/$name"
    elif [[ "$name" == config.kdl ]]; then
      target="${XDG_CONFIG_HOME:-$HOME/.config}/zellij/config.kdl"
    else
      target="$HOME/$name"
    fi
    if cmp -s "$stage/$name" "$target"; then
      echo "   設定相同，保留 $target"
      continue
    fi
    mkdir -p "$(dirname -- "$target")"
    pending=$(mktemp "$target.install.XXXXXX")
    cp "$stage/$name" "$pending"
    if [[ -e "$target" || -L "$target" ]]; then
      backup=$(mktemp "$target.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
      cp -P "$target" "$backup"
      echo "   已備份至 $backup"
    fi
    # 替換入口而非寫穿符號連結，不改動連結指向的原檔。
    mv -f "$pending" "$target"
    pending=""
    echo "   已套用 $target"
  done
)

echo "==> 套用 Zellij 與 Zsh 設定"
install_mac_configs

########################################
# Tailscale（最後連線，首次登入不阻塞其他套件安裝）
########################################
echo "==> 安裝並啟用 Tailscale"
TAILSCALE_APP="/Applications/Tailscale.app"
if [[ ! -x "$TAILSCALE_APP/Contents/MacOS/Tailscale" &&
      -x "$HOME/Applications/Tailscale.app/Contents/MacOS/Tailscale" ]]; then
  TAILSCALE_APP="$HOME/Applications/Tailscale.app"
fi

if [[ ! -x "$TAILSCALE_APP/Contents/MacOS/Tailscale" ]] &&
   brew list --formula tailscale >/dev/null 2>&1; then
  # 沿用已安裝的命令列版，避免同時啟動兩種 Tailscale。
  sudo "$(command -v brew)" services start tailscale
  TAILSCALE_CMD=(sudo "$(brew --prefix tailscale)/bin/tailscale")
else
  if [[ ! -x "$TAILSCALE_APP/Contents/MacOS/Tailscale" ]]; then
    brew install --cask --appdir=/Applications tailscale-app
  fi
  open -a "$TAILSCALE_APP"
  echo "   首次使用請在 Tailscale App／系統設定允許網路擴充功能及 VPN，並完成登入。"
  TAILSCALE_CMD=(env TAILSCALE_BE_CLI=1 "$TAILSCALE_APP/Contents/MacOS/Tailscale")
fi

if ! "${TAILSCALE_CMD[@]}" up; then
  echo "Tailscale 尚未完成連線。請處理上方錯誤／登入提示後，執行：" >&2
  printf ' %q' "${TAILSCALE_CMD[@]}" up >&2
  printf '\n' >&2
  exit 1
fi
"${TAILSCALE_CMD[@]}" status
unset TAILSCALE_APP TAILSCALE_CMD

echo ""
if [[ "$CLAUDE_CODE_FAILED" == 1 ]]; then
  echo "⚠ 其餘設定已完成，Claude Code 仍未安裝或驗證成功。" >&2
  echo "   執行 source ~/.zshrc 載入設定；可重試：brew install --cask claude-code && claude --version" >&2
  exit 1
fi
echo "✅ 完成！執行 source ~/.zshrc 生效"
