#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'HELP'

  dotfiles / macOS

  bash mac/install.sh [選項]

  預設             安裝 Brewfile、開發工具及個人配置
  --preview        預覽配置變更
  --config-only    驗證、備份及套用個人配置
  --zellij-only    安裝 Zellij 及其配置

  完整安裝可加上
  --defaults       套用 Finder 和 Dock 偏好
  --tailscale      直接啟用連線，再詢問是否使用 Hetzner
HELP
}

confirm() {
  local answer label='[選擇]'
  [[ -t 0 ]] || return 1
  if [[ -t 2 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
    label=$'\033[1;36m[選擇]\033[0m'
  fi
  if [[ -n ${2:-} ]]; then printf '  [提示]  %s\n' "$2" >&2; fi
  read -r -p "  $label  $1 [y/N] " answer && [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]
}

mode=full
defaults=no
network=no
for arg in "$@"; do
  case "$arg" in
    --preview|--config-only|--zellij-only)
      [[ $mode == full ]] || { usage >&2; exit 2; }
      mode=${arg#--} ;;
    --defaults) defaults=yes ;;
    --tailscale) network=yes ;;
    --help|-h) usage; exit ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ $(uname -s) == Darwin ]] || { echo '此入口限 macOS 使用。' >&2; exit 1; }
if [[ $mode != full && ($defaults == yes || $network == yes) ]]; then usage >&2; exit 2; fi

export PATH="$HOME/.local/bin:$PATH"
for brew_bin in /opt/homebrew/bin/brew /usr/local/bin/brew; do
  if ! command -v brew >/dev/null && [[ -x $brew_bin ]]; then eval "$("$brew_bin" shellenv)"; fi
done
if ! command -v brew >/dev/null && { [[ $mode == full || $mode == zellij-only ]] || ! command -v chezmoi >/dev/null; }; then
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  if [[ -x /opt/homebrew/bin/brew ]]; then eval "$(/opt/homebrew/bin/brew shellenv)"; else eval "$(/usr/local/bin/brew shellenv)"; fi
fi
export HOMEBREW_NO_INSTALL_CLEANUP=1
command -v chezmoi >/dev/null || brew install chezmoi

# 下載入口與 checkout 入口都交給同一份已取回的版本執行。
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ ! -f "$script_dir/../.chezmoiroot" || ! -f "$script_dir/Brewfile" ]]; then
  source_dir=$(chezmoi execute-template '{{ .chezmoi.workingTree }}')
  fresh=no
  if [[ ! -e $source_dir ]]; then
    fresh=yes
    git clone https://github.com/leimouhong/dotfiles.git "$source_dir"
  fi
  remote=$(git -C "$source_dir" config --get remote.origin.url)
  case "${remote%.git}" in
    https://github.com/leimouhong/dotfiles|git@github.com:leimouhong/dotfiles) ;;
    *) echo "已有另一個 chezmoi 倉庫：$source_dir" >&2; exit 1 ;;
  esac
  if [[ $fresh == no ]]; then
    if [[ $(git -C "$source_dir" branch --show-current) != main ||
          -n $(git -C "$source_dir" status --porcelain) ]]; then
      echo "此 checkout 有本機變更或使用其他分支，請從 $source_dir 執行 mac/install.sh。" >&2
      exit 1
    fi
    git -C "$source_dir" pull --ff-only origin main
  fi
  [[ -f "$source_dir/.chezmoiroot" && -f "$source_dir/mac/Brewfile" ]] || {
    echo '請先檢視並更新既有 checkout 至 chezmoi 版本。' >&2; exit 1;
  }
  exec bash "$source_dir/mac/install.sh" "$@"
fi
repo=$(cd "$script_dir/.." && pwd -P)

# 這些目的地屬於目前帳戶。自訂 XDG 或 zsh/app 目錄要先核對，避免寫錯位置。
if [[ ${XDG_CONFIG_HOME:-$HOME/.config} != "$HOME/.config" ||
      ${ZDOTDIR:-$HOME} != "$HOME" || ${CODEX_HOME:-$HOME/.codex} != "$HOME/.codex" ||
      ${CLAUDE_CONFIG_DIR:-$HOME/.claude} != "$HOME/.claude" ]]; then
  echo '發現自訂配置目錄。先用 chezmoi managed 核對目標，再單獨套用。' >&2; exit 1
fi
config=$(chezmoi execute-template '{{ .chezmoi.configFile }}')
if [[ -f $config || -L $config ]]; then
  current=$(chezmoi execute-template '{{ .chezmoi.workingTree }}')
  [[ -d $current && $(cd "$current" && pwd -P) == "$repo" ]] || {
    echo "已有其他 chezmoi source：${current}，保留現有設定。" >&2; exit 1;
  }
else
  chezmoi --source "$repo" init
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
if [[ $mode == full ]]; then
  brew bundle install --no-upgrade --file "$script_dir/Brewfile"
  export NVM_DIR="$HOME/.nvm"
  if [[ ! -s "$NVM_DIR/nvm.sh" ]]; then
    curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh -o "$stage/nvm.sh"
    PROFILE=/dev/null bash "$stage/nvm.sh"
  fi
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh" --no-use
  nvm use default || nvm install --lts
  if ! npm list --global neovim --depth=0 >/dev/null 2>&1; then npm install -g neovim; fi
  if [[ ! -e "$HOME/.config/uv/.python-version" && ! -e "$HOME/.local/bin/python" &&
        ! -e "$HOME/.local/bin/python3" ]]; then
    uv python install --default 3.12
    uv python pin --global 3.12
  else
    uv python install 3.12
  fi
  if ! command -v pynvim-python >/dev/null; then
    UV_TOOL_BIN_DIR="$HOME/.local/bin" uv tool install --managed-python --python 3.12 'pynvim>=0.6.0'
  fi
  pynvim-python -c 'import pynvim'
elif [[ $mode == zellij-only ]]; then
  if [[ ${ZELLIJ_REINSTALL:-0} == 1 ]] && brew list --formula zellij >/dev/null 2>&1; then
    brew reinstall zellij
  elif ! command -v zellij >/dev/null; then
    brew install zellij
  fi
fi

scope=()
if [[ $mode == zellij-only ]]; then scope=("$HOME/.config/zellij"); fi
# macOS Bash 3.2 在 set -u 時不能直接展開空陣列。
chezmoi managed --include=files ${scope[@]+"${scope[@]}"} > "$stage/files"
targets=()
while IFS= read -r name; do
  target="$HOME/$name"
  parent=$target
  while [[ $parent != "$HOME" ]]; do
    if [[ -L $parent ]]; then echo "保留符號連結，請先核對：$parent" >&2; exit 1; fi
    parent=$(dirname -- "$parent")
  done
  [[ ! -e $target || -f $target ]] || { echo "目的地不是一般檔案：$target" >&2; exit 1; }
  targets+=("$target")
done < "$stage/files"
[[ ${#targets[@]} -gt 0 ]] || { echo '目前沒有可套用的 Mac 設定。' >&2; exit 1; }

# 一次渲染、驗證全部預定變更，避免網路錯誤或無效外掛造成部分套用。
chezmoi status "${targets[@]}" > "$stage/status"
cat "$stage/status"
chezmoi cat "$HOME/.config/zellij/plugins/zellij-autolock-0.3.0.wasm" > "$stage/plugin.wasm"
[[ $(od -An -tx1 -N8 "$stage/plugin.wasm" | tr -d ' \n') == 0061736d01000000 ]]
chezmoi cat "$HOME/.config/zellij/config.kdl" > "$stage/config.kdl"
if command -v zellij >/dev/null; then
  version=$(zellij --version)
  if [[ ! $version =~ ^zellij[[:space:]]+([0-9]+)\.([0-9]+) ]] ||
     (( BASH_REMATCH[1] == 0 && BASH_REMATCH[2] < 45 )); then
    echo 'autolock 0.3.0 需要 Zellij >= 0.45。' >&2; exit 1
  fi
  zellij --config "$stage/config.kdl" setup --check >/dev/null
fi
if [[ $mode != zellij-only ]]; then
  for name in .zprofile .zshrc; do chezmoi cat "$HOME/$name" | zsh -n; done
fi
if [[ $mode == preview ]]; then exit 0; fi

if [[ -s "$stage/status" ]]; then
  if [[ ! -t 0 ]]; then
    while IFS= read -r line; do
      name=${line:3}
      if [[ -e "$HOME/$name" ]]; then
        echo "已保留既有檔案：${name}。請在互動終端核對並套用。" >&2
        exit 1
      fi
    done < "$stage/status"
  fi
  state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles-backups"
  (umask 077; mkdir -p "$state")
  backup=$(mktemp -d "$state/apply-$(date +%Y%m%d-%H%M%S)-XXXXXX")
  echo "套用前備份：$backup"
  while IFS= read -r line; do
    name=${line:3}
    if [[ -f "$HOME/$name" ]]; then
      mkdir -p "$backup/files/$(dirname "$name")"
      cp -p "$HOME/$name" "$backup/files/$name"
    else
      printf '%s\n' "$name" >> "$backup/new-files.txt"
    fi
  done < "$stage/status"
  # 只建立缺少的父目錄；保留現存目錄的權限。
  for target in "${targets[@]}"; do
    case "$target" in
      "$HOME/.codex/"*|"$HOME/.claude/"*) (umask 077; mkdir -p "$(dirname "$target")") ;;
      *) mkdir -p "$(dirname "$target")" ;;
    esac
  done
  if [[ -t 0 ]]; then
    chezmoi --less-interactive apply "${targets[@]}"
  else
    chezmoi --no-tty --error-on-conflict --less-interactive apply "${targets[@]}" </dev/null
  fi
fi
if [[ $defaults == yes ]]; then bash "$script_dir/defaults.sh" --apply; fi
if [[ $mode == full ]] && { [[ $network == yes ]] || confirm '是否安裝並啟用 Tailscale？'; }; then
  app=/Applications/Tailscale.app
  if [[ ! -d $app && -d "$HOME/Applications/Tailscale.app" ]]; then app="$HOME/Applications/Tailscale.app"; fi
  if [[ ! -d $app ]] && brew list --formula tailscale >/dev/null 2>&1; then
    sudo "$(command -v brew)" services start tailscale
    client=(sudo "$(brew --prefix tailscale)/bin/tailscale")
  else
    [[ -d $app ]] || brew install --cask --appdir=/Applications tailscale-app
    open -a "$app"
    client=(env TAILSCALE_BE_CLI=1 "$app/Contents/MacOS/Tailscale")
  fi
  "${client[@]}" up
  if confirm '使用 Hetzner 作為出口節點？' '選用 100.78.131.72 會同時允許本地 LAN 存取，按 Enter 沿用目前出口。'; then
    "${client[@]}" set --exit-node=100.78.131.72 --exit-node-allow-lan-access=true
    echo '  [完成]  已選用 Hetzner，並允許存取本地 LAN。'
  fi
fi
