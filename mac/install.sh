#!/usr/bin/env bash
set -euo pipefail

# These entry points also run from bash <(curl ...). Check the actual output stream.
highlight() {
  local color='' reset=''
  if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
    case "$1" in
      INFO)  color=$'\033[1;36m' ;;
      OK)    color=$'\033[1;32m' ;;
      WARN)  color=$'\033[1;33m' ;;
      ERROR) color=$'\033[1;31m' ;;
      input) color=$'\033[1;35m' ;;
    esac
    reset=$'\033[0m'
  fi
  printf '%s%-*s%s' "$color" "${3:-0}" "$2" "$reset"
}

message() {
  highlight "$1" "[$1]" 7
  printf '  %s\n' "$2"
}

usage() {
  highlight INFO 'dotfiles / macOS'
  printf '\n\nbash mac/install.sh [options]\n\n'
  option 'Default'       'Install packages, developer tools and personal settings'
  option '--check'       'Check setup and ask before installing missing tools'
  option '--preview'     'Preview changes'
  option '--config-only' 'Validate, back up and apply personal settings'
  option '--zellij-only' 'Install and configure Zellij'
  printf '\nFull install options\n'
  option '--defaults'    'Apply Finder and Dock preferences'
  option '--tailscale'   'Enable Tailscale and ask about the Hetzner exit node'
}

option() {
  highlight INFO "$1" 17
  printf '%s\n' "$2"
}

confirm() {
  local answer
  [[ -t 0 ]] || return 1
  if [[ -n ${2:-} ]]; then message INFO "$2" >&2; fi
  highlight input "$1 [y/N] " >&2
  read -r answer && [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]
}

mode=full
defaults=no
network=no
for arg in "$@"; do
  case "$arg" in
    --check|--preview|--config-only|--zellij-only)
      [[ $mode == full ]] || { usage >&2; exit 2; }
      mode=${arg#--} ;;
    --defaults) defaults=yes ;;
    --tailscale) network=yes ;;
    --help|-h) usage; exit ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ $(uname -s) == Darwin ]] || { message ERROR 'This installer requires macOS.' >&2; exit 1; }
if [[ $mode != full && ($defaults == yes || $network == yes) ]]; then usage >&2; exit 2; fi

export PATH="$HOME/.local/bin:$PATH"
for brew_bin in /opt/homebrew/bin/brew /usr/local/bin/brew; do
  if ! command -v brew >/dev/null && [[ -x $brew_bin ]]; then
    if [[ $mode == check ]]; then export PATH="${brew_bin%/*}:$PATH"; else eval "$("$brew_bin" shellenv)"; fi
  fi
done

install_homebrew() {
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  if [[ -x /opt/homebrew/bin/brew ]]; then eval "$(/opt/homebrew/bin/brew shellenv)"; else eval "$(/usr/local/bin/brew shellenv)"; fi
}

prepare_node() {
  export NVM_DIR="$HOME/.nvm"
  if [[ ! -s "$NVM_DIR/nvm.sh" ]]; then
    curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh -o "$stage/nvm.sh"
    PROFILE=/dev/null bash "$stage/nvm.sh"
  fi
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh" --no-use
  nvm use default || nvm install --lts
}

# --check must work before Homebrew, chezmoi or a local checkout exists.
# Use command names for detection so existing non-Homebrew installs are kept.
mac_inventory() {
  local tool item prefix config file
  missing=() formulas=() casks=() extras=() issues=0
  prefix=$(brew --prefix 2>/dev/null || true)
  if [[ -z $prefix ]]; then missing+=(Homebrew); fi
  for item in chezmoi zinit bat btop dust delta:git-delta uv eza fzf fd zoxide starship \
      fastfetch rg:ripgrep nvim:neovim tree-sitter:tree-sitter-cli lazygit zellij; do
    tool=${item%%:*}
    if [[ $tool == zinit ]]; then
      [[ -n $prefix && -r "$prefix/opt/zinit/zinit.zsh" ]] && continue
    elif type -P "$tool" >/dev/null; then
      continue
    fi
    missing+=("$tool")
    formulas+=("${item##*:}")
  done
  for item in ghostty font-jetbrains-mono-nerd-font codex claude:claude-code agy:antigravity-cli; do
    tool=${item%%:*}
    case "$tool" in
      ghostty) [[ -d /Applications/Ghostty.app || -d "$HOME/Applications/Ghostty.app" ]] && continue ;;
      font-*)
        if [[ -n $prefix && -d "$prefix/Caskroom/$tool" ]] ||
           compgen -G "$HOME/Library/Fonts/JetBrainsMono*Nerd*" >/dev/null ||
           compgen -G '/Library/Fonts/JetBrainsMono*Nerd*' >/dev/null; then continue; fi ;;
      *) type -P "$tool" >/dev/null && continue ;;
    esac
    missing+=("$tool")
    casks+=("${item##*:}")
  done
  [[ -s "$HOME/.nvm/nvm.sh" ]] || extras+=(nvm)
  for tool in node npm neovim-node-host pynvim-python; do
    type -P "$tool" >/dev/null || extras+=("$tool")
  done
  missing+=(${extras[@]+"${extras[@]}"})
  if (( ${#missing[@]} )); then
    message WARN "Tools            Missing ${missing[*]}"
  else
    message OK "Tools            Homebrew, apps, CLI tools and Neovim providers"
  fi

  config=${XDG_CONFIG_HOME:-$HOME/.config}
  local files=()
  for file in "${ZDOTDIR:-$HOME}"/.zshrc "${ZDOTDIR:-$HOME}"/.zprofile \
      "$config"/{chezmoi/chezmoi.toml,ghostty/config.ghostty,starship.toml,git/config,git/ignore} \
      "$config"/nvim/{init.lua,lua/config/lazy.lua,lua/plugins/completion.lua,lua/plugins/snacks.lua} \
      "$config"/zellij/config.kdl "${CODEX_HOME:-$HOME/.codex}/config.toml" \
      "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"; do
    [[ -f $file ]] || files+=("${file#"$HOME"/}")
  done
  file="$config/zellij/plugins/zellij-autolock-0.3.0.wasm"
  if [[ ! -f $file ]] || ! shasum -a 256 "$file" 2>/dev/null |
      grep '^217e071b785981efda480b279d1a98e86da21971cf0bc7edd45f8b7c6359ab02 ' >/dev/null; then
    files+=(zellij-autolock.wasm)
  fi
  if [[ -f $config/zellij/config.kdl ]] && ! grep -Fq 'autolock location="file:' "$config/zellij/config.kdl"; then
    files+=(zellij/config.kdl)
  fi
  if (( ${#files[@]} )); then
    message WARN "Config           Missing or invalid ${files[*]}"
    message INFO "Review with chezmoi diff. No settings will be applied."
    issues=1
  else
    message OK "Config           Shell, Git, Ghostty, Zellij, Neovim, Codex and Claude"
  fi
  if pgrep -x tailscaled >/dev/null || pgrep -i 'io[.]tailscale|^Tailscale$' >/dev/null; then
    message INFO "Tailscale        Running (optional)"
  else
    message INFO "Tailscale        Not running (optional)"
  fi
}

mac_check() (
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_INSTALL_UPGRADE=1
  local dir stage
  for dir in "$HOME"/.nvm/versions/node/*/bin; do
    if [[ -x $dir/node ]]; then PATH="$PATH:$dir"; fi
  done
  message INFO "macOS / Check    Current account"
  mac_inventory
  if (( ${#missing[@]} )); then
    if ! confirm 'Install missing tools only?'; then
      message INFO "No changes made."
      return 1
    fi
    if ! command -v brew >/dev/null; then install_homebrew; fi
    if (( ${#formulas[@]} )); then brew install --formula "${formulas[@]}"; fi
    if (( ${#casks[@]} )); then brew install --cask "${casks[@]}"; fi
    if (( ${#extras[@]} )); then
      stage=$(mktemp -d)
      trap 'rm -rf "$stage"' EXIT
      if [[ ! -s "$HOME/.nvm/nvm.sh" ]] || ! type -P node >/dev/null || ! type -P npm >/dev/null; then
        prepare_node
      fi
      if ! type -P neovim-node-host >/dev/null; then
        npm install --global --prefix "$HOME/.local" neovim
      fi
      if ! type -P pynvim-python >/dev/null; then
        UV_TOOL_BIN_DIR="$HOME/.local/bin" uv tool install --managed-python --python 3.12 'pynvim>=0.6.0'
      fi
    fi
    message INFO "Checking again"
    mac_inventory
  fi
  (( ${#missing[@]} == 0 && issues == 0 ))
)

if [[ $mode == check ]]; then
  mac_check
  exit 0
fi
if ! command -v brew >/dev/null && { [[ $mode == full || $mode == zellij-only ]] || ! command -v chezmoi >/dev/null; }; then
  install_homebrew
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
    *) message ERROR "Another repository already uses $source_dir." >&2; exit 1 ;;
  esac
  if [[ $fresh == no ]]; then
    if [[ $(git -C "$source_dir" branch --show-current) != main ||
          -n $(git -C "$source_dir" status --porcelain) ]]; then
      message ERROR "Local changes or a different branch detected. Run mac/install.sh from $source_dir." >&2
      exit 1
    fi
    git -C "$source_dir" pull --ff-only origin main
  fi
  [[ -f "$source_dir/.chezmoiroot" && -f "$source_dir/mac/Brewfile" ]] || {
    message ERROR 'Review and update this checkout to the chezmoi version first.' >&2; exit 1;
  }
  exec bash "$source_dir/mac/install.sh" "$@"
fi
repo=$(cd "$script_dir/.." && pwd -P)

# 這些目的地屬於目前帳戶。自訂 XDG 或 zsh/app 目錄要先核對，避免寫錯位置。
if [[ ${XDG_CONFIG_HOME:-$HOME/.config} != "$HOME/.config" ||
      ${ZDOTDIR:-$HOME} != "$HOME" || ${CODEX_HOME:-$HOME/.codex} != "$HOME/.codex" ||
      ${CLAUDE_CONFIG_DIR:-$HOME/.claude} != "$HOME/.claude" ]]; then
  message ERROR 'Custom config paths detected. Check targets with chezmoi managed before applying.' >&2; exit 1
fi
config=$(chezmoi execute-template '{{ .chezmoi.configFile }}')
if [[ -f $config || -L $config ]]; then
  current=$(chezmoi execute-template '{{ .chezmoi.workingTree }}')
  [[ -d $current && $(cd "$current" && pwd -P) == "$repo" ]] || {
    message ERROR "Another chezmoi source is active at ${current}. Settings unchanged." >&2; exit 1;
  }
else
  chezmoi --source "$repo" init
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
if [[ $mode == full ]]; then
  message INFO "Installing packages from mac/Brewfile"
  brew bundle install --no-upgrade --file "$script_dir/Brewfile"
  prepare_node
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
  message INFO "Setting up Zellij"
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
    if [[ -L $parent ]]; then message ERROR "Check this symlink before continuing. Kept $parent" >&2; exit 1; fi
    parent=$(dirname -- "$parent")
  done
  [[ ! -e $target || -f $target ]] || { message ERROR "Expected a regular file at $target" >&2; exit 1; }
  targets+=("$target")
done < "$stage/files"
[[ ${#targets[@]} -gt 0 ]] || { message ERROR 'No managed macOS settings found.' >&2; exit 1; }

# 一次渲染、驗證全部預定變更，避免網路錯誤或無效外掛造成部分套用。
message INFO "Checking managed files with chezmoi"
chezmoi status "${targets[@]}" > "$stage/status"
cat "$stage/status"
chezmoi cat "$HOME/.config/zellij/plugins/zellij-autolock-0.3.0.wasm" > "$stage/plugin.wasm"
[[ $(od -An -tx1 -N8 "$stage/plugin.wasm" | tr -d ' \n') == 0061736d01000000 ]]
chezmoi cat "$HOME/.config/zellij/config.kdl" > "$stage/config.kdl"
if command -v zellij >/dev/null; then
  version=$(zellij --version)
  if [[ ! $version =~ ^zellij[[:space:]]+([0-9]+)\.([0-9]+) ]] ||
     (( BASH_REMATCH[1] == 0 && BASH_REMATCH[2] < 45 )); then
    message ERROR 'autolock 0.3.0 requires Zellij >= 0.45. Upgrade Zellij first.' >&2; exit 1
  fi
  zellij --config "$stage/config.kdl" setup --check >/dev/null
fi
if [[ $mode != zellij-only ]]; then
  for name in .zprofile .zshrc; do chezmoi cat "$HOME/$name" | zsh -n; done
fi

# 只處理已知的舊版設定。私人規則、其他來源和符號連結留給使用者核對。
switch_ignore=no
legacy="$HOME/.gitignore_global"
gitconfig="$HOME/.gitconfig"
if [[ $mode != zellij-only ]] && excludes=$(git config --global --includes --path --get-all core.excludesFile 2>/dev/null); then
  if [[ $excludes == "$legacy" && -z ${GIT_CONFIG_GLOBAL+x} &&
        -f $gitconfig && ! -L $gitconfig && -f $legacy && ! -L $legacy &&
        $(git config --file "$gitconfig" --path --get-all core.excludesFile) == "$legacy" &&
        $(cat "$legacy") == .DS_Store ]]; then
    switch_ignore=yes
    message INFO 'Git will switch to ~/.config/git/ignore after backup. Removing ~/.gitignore_global requires verification.'
  elif [[ $excludes != "$HOME/.config/git/ignore" ]]; then
    message INFO 'Keeping custom core.excludesFile. Check the active Git ignore rules.'
  fi
fi
if [[ $mode == preview ]]; then message OK "Preview complete. No files applied."; exit 0; fi

if [[ -s "$stage/status" || $switch_ignore == yes ]]; then
  if [[ ! -t 0 ]]; then
    while IFS= read -r line; do
      name=${line:3}
      if [[ -e "$HOME/$name" ]]; then
        message WARN "Kept ${name}. Review and apply in an interactive terminal." >&2
        exit 1
      fi
    done < "$stage/status"
  fi
  state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles-backups"
  (umask 077; mkdir -p "$state")
  backup=$(mktemp -d "$state/apply-$(date +%Y%m%d-%H%M%S)-XXXXXX")
  touch "$backup/.pending"
  message INFO "Saving backup to $backup"
  if [[ $switch_ignore == yes ]]; then
    mkdir -p "$backup/files"
    cp -p "$gitconfig" "$legacy" "$backup/files/"
  fi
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
  if [[ $switch_ignore == yes ]]; then
    # 在空倉庫驗證目的檔，避免專案自己的 .gitignore 掩蓋缺失或反向規則。
    git init -q "$stage/git-check"
    ignore="$HOME/.config/git/ignore"
    if [[ -f $ignore && ! -L $ignore && ! -L $gitconfig && -f $legacy && ! -L $legacy &&
          $(cat "$backup/files/.gitignore_global") == .DS_Store ]] &&
       cmp -s "$legacy" "$backup/files/.gitignore_global" &&
       cmp -s "$gitconfig" "$backup/files/.gitconfig" &&
       git -C "$stage/git-check" -c core.excludesFile="$ignore" check-ignore -q --no-index .DS_Store &&
       git -C "$stage/git-check" -c core.excludesFile="$ignore" check-ignore -q --no-index .claude/settings.local.json; then
      git config --file "$gitconfig" --unset core.excludesFile
      if git -C "$stage/git-check" check-ignore -q --no-index .DS_Store &&
         git -C "$stage/git-check" check-ignore -q --no-index .claude/settings.local.json &&
         [[ -f $legacy && ! -L $legacy ]] && cmp -s "$legacy" "$backup/files/.gitignore_global"; then
        rm -- "$legacy"
        message OK 'Git now uses ~/.config/git/ignore. Removed the old file.'
      else
        git config --file "$gitconfig" core.excludesFile "$legacy"
        message ERROR 'Git verification failed. Restored the original ignore settings.' >&2
        exit 1
      fi
    else
      message WARN 'Git settings changed or verification failed. Keeping the original core.excludesFile.' >&2
    fi
  fi
  # 只標記已完成套用的備份，清理時保留中斷或無法辨識的目錄。
  mv "$backup/.pending" "$backup/.dotfiles-apply"
fi
if [[ $defaults == yes ]]; then bash "$script_dir/defaults.sh" --apply; fi
if [[ $mode == full ]] && { [[ $network == yes ]] || confirm 'Install and enable Tailscale?'; }; then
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
  if confirm 'Use Hetzner as the exit node?' 'Hetzner (100.78.131.72) enables LAN access. Enter keeps the current exit node.'; then
    "${client[@]}" set --exit-node=100.78.131.72 --exit-node-allow-lan-access=true
    message OK 'Hetzner exit node enabled with LAN access.'
  fi
fi
message OK "macOS / $mode  Setup complete."
