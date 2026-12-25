# shellcheck shell=bash
########################################
# 0. 僅互動式 shell 載入
########################################
[[ $- != *i* ]] && return
# 此檔只由 tom --rcfile 載入；不覆寫使用者的 ~/.bashrc。
[[ ${TOM_ACTIVE:-} == 1 ]] || return

# 先載入原有設定，保留提示符、ROS、alias、函式及未匯出的變數。
# TOM_ACTIVE 已由入口設定，可供原有 bashrc 的自動啟動判斷避免再次執行 tom。
[[ ! -r "$HOME/.bashrc" ]] || source "$HOME/.bashrc"
if [[ ${TOM_PROFILE:-computer} == robot ]]; then
  # 原有 bashrc 可能重新設定代理；機器人仍透過 Tailscale 連網。
  unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
fi

# 保留既有 Python / Conda / Node / ROS 的搜尋順序，只補上缺少的工具目錄。
__dotfiles_path_append() {
  [[ -d "$1" ]] || return 0
  case ":$PATH:" in
    *":$1:"*) ;;
    *) PATH="${PATH:+$PATH:}$1" ;;
  esac
}
__dotfiles_path_append "$HOME/.local/bin"
__dotfiles_path_append /usr/local/bin
export PATH
unset -f __dotfiles_path_append
# 原有 bashrc 若已載入 ble.sh，就沿用；否則使用 --noattach 模式載入。
if ! declare -F ble-attach >/dev/null 2>&1 && [[ -r "$HOME/.local/share/blesh/ble.sh" ]]; then
  source "$HOME/.local/share/blesh/ble.sh" --noattach
fi

if [[ ${BLE_VERSION-} ]]; then
  # 保留自動補全、Tab 候選選單與選單內過濾。
  bleopt complete_auto_complete=1
  bleopt complete_auto_delay=300
  bleopt complete_auto_history=1
  bleopt complete_menu_complete=1
  bleopt complete_menu_filter=1
fi

########################################
# 1. History
########################################
# 和原本 Bash 共用歷史，沿用父 Shell 匯出或原有 bashrc 設定的 HISTFILE。
HISTFILE="${HISTFILE:-$HOME/.bash_history}"
HISTSIZE=100000
HISTFILESIZE=100000
HISTCONTROL=ignoredups
HISTIGNORE='ls:cd:pwd:exit:history'
shopt -s histappend cmdhist

if [[ ${BLE_VERSION-} ]]; then
  # 使用 ble.sh 自帶的多終端 history 同步。
  bleopt history_share=1
else
  # 沒有 ble.sh 時才使用 Bash 內建的增量同步。
  __dotfiles_history_sync() {
    builtin history -a
    builtin history -n
  }

  # 同時兼容字串和陣列形式的 PROMPT_COMMAND，並避免重複註冊。
  if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) =~ ^declare[[:space:]]+-[^[:space:]]*a ]]; then
    __dotfiles_history_sync_registered=
    for __dotfiles_prompt_command in "${PROMPT_COMMAND[@]}"; do
      if [[ "$__dotfiles_prompt_command" == __dotfiles_history_sync ]]; then
        __dotfiles_history_sync_registered=1
        break
      fi
    done
    if [[ ! $__dotfiles_history_sync_registered ]]; then
      PROMPT_COMMAND=(__dotfiles_history_sync "${PROMPT_COMMAND[@]}")
    fi
    unset __dotfiles_history_sync_registered __dotfiles_prompt_command
  elif [[ ${PROMPT_COMMAND-} != *__dotfiles_history_sync* ]]; then
    # 上方已處理陣列，此分支保留字串型別。
    # shellcheck disable=SC2178,SC2128
    PROMPT_COMMAND="__dotfiles_history_sync${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
  fi
fi

########################################
# 2. eza
########################################
if command -v eza >/dev/null 2>&1; then
  alias ls='eza --group-directories-first'
  alias l='eza --group-directories-first'
  alias ll='eza -lh --group-directories-first'
  alias la='eza -lah --group-directories-first'
  alias lt='eza --tree --level=2 --group-directories-first'
else
  alias ls='ls --color=auto'
fi

########################################
# 3. fzf
########################################
if command -v fd >/dev/null 2>&1; then
  export FZF_DEFAULT_COMMAND='fd --hidden --follow --exclude .git --exclude node_modules'
  export FZF_CTRL_T_COMMAND="$FZF_DEFAULT_COMMAND"
  export FZF_ALT_C_COMMAND='fd -t d --hidden --follow --exclude .git'
fi

export FZF_DEFAULT_OPTS="--ansi --layout=reverse --info=inline \
  --bind '?:toggle-preview,ctrl-/:toggle-preview' \
  --preview-window=right,50%,wrap"

export FZF_CTRL_T_OPTS='--preview "if [ -d {} ]; then eza -1 --color=always --group-directories-first {}; else head -n 50 {}; fi"'
export FZF_ALT_C_OPTS='--preview "eza -1 --color=always --group-directories-first {}"'

__dotfiles_fzf_history_widget() {
  command -v fzf >/dev/null 2>&1 || return 1

  local histfile="${HISTFILE:-$HOME/.bash_history}"
  [[ -r "$histfile" ]] || return 1
  history -a 2>/dev/null || :

  local selected cmd
  selected="$(
    awk '
      $0 != "" && $0 !~ /^#[0-9]+$/ { entries[++count] = NR "\t" $0 }
      END {
        for (i = count; i >= 1; i--) print entries[i]
      }
    ' "$histfile" | fzf --scheme=history --query "${READLINE_LINE:-}" --delimiter=$'\t' --with-nth=2.. --bind 'ctrl-r:toggle-sort'
  )" || return

  [[ -n "$selected" ]] || return 0
  cmd="${selected#*$'\t'}"
  __dotfiles_history_nav_reset
  READLINE_LINE="$cmd"
  READLINE_POINT=${#READLINE_LINE}
}

__dotfiles_history_nav_reset() {
  __dotfiles_history_nav_active=
  __dotfiles_history_nav_query=
  __dotfiles_history_nav_index=
  __dotfiles_history_nav_current=
}

# ble.sh 直接搜尋記憶體中的 history，避免每按一次方向鍵都重讀整份歷史檔。
__dotfiles_ble_history_bindings() {
  ble-bind -f up history-substring-search-backward
  ble-bind -f down history-substring-search-forward
}

__dotfiles_ble_fzf_bindings() {
  ble-bind -x 'M-x' 'fzf-file-widget'
  ble-bind -c 'M-c' 'ble/util/eval-stdout "__fzf_cd__"'
  ble-bind -x 'C-r' '__dotfiles_fzf_history_widget'
}

if [[ ${BLE_VERSION-} ]]; then
  __dotfiles_ble_history_bindings
  ble-import -d integration/fzf-completion
  ble-import -d integration/fzf-key-bindings -C __dotfiles_ble_fzf_bindings
elif command -v fzf >/dev/null 2>&1; then
  # 沒有 ble.sh 時才退回 fzf 原生 bash 綁定
  eval "$(fzf --bash)"

  # 重新綁定快捷鍵（需在 source 之後）
  bind -m emacs -r '\C-t' 2>/dev/null
  bind -m vi-insert -r '\C-t' 2>/dev/null

  # Alt-X 檔案搜尋（ESC+x，與 Mac 一致，無前綴等待延遲）
  bind -m emacs -x '"\ex": fzf-file-widget' 2>/dev/null
  bind -m vi-insert -x '"\ex": fzf-file-widget' 2>/dev/null

  # Alt-C 目錄跳轉（ESC+c）
  # __fzf_cd__ 輸出已跳脫的 cd 指令，需在目前 Shell 執行才會切換目錄。
  __dotfiles_fzf_cd_widget() {
    local cd_command
    cd_command=$(__fzf_cd__) || return
    builtin eval "$cd_command"
  }
  bind -m emacs -x '"\ec": __dotfiles_fzf_cd_widget' 2>/dev/null
  bind -m vi-insert -x '"\ec": __dotfiles_fzf_cd_widget' 2>/dev/null

  # Ctrl-R 歷史搜尋：直接逐行讀取共用 HISTFILE
  bind -m emacs -x '"\C-r": __dotfiles_fzf_history_widget' 2>/dev/null
  bind -m vi-insert -x '"\C-r": __dotfiles_fzf_history_widget' 2>/dev/null

  # 方向鍵 history 搜尋：使用 Readline 記憶體 history，不重讀整份檔案
  bind -m emacs '"\e[A": history-search-backward' 2>/dev/null
  bind -m emacs '"\e[B": history-search-forward' 2>/dev/null
  bind -m emacs '"\eOA": history-search-backward' 2>/dev/null
  bind -m emacs '"\eOB": history-search-forward' 2>/dev/null
  bind -m vi-insert '"\e[A": history-search-backward' 2>/dev/null
  bind -m vi-insert '"\e[B": history-search-forward' 2>/dev/null
  bind -m vi-insert '"\eOA": history-search-backward' 2>/dev/null
  bind -m vi-insert '"\eOB": history-search-forward' 2>/dev/null
fi

########################################
# 4. 環境變數
########################################
export EDITOR="nvim"
export LESS='-R'

# 只加模式標記，保留原本提示符的顏色與格式，避免重複添加。
if [[ ${PS1:-} != '[tom] '* ]]; then
  PS1="[tom] ${PS1:-}"
fi

# Git 偏好只傳給子程序；保留 ~/.gitconfig 及既有身份、remote 等設定。
if command -v delta >/dev/null 2>&1; then
  __tom_git_option() {
    local index="${GIT_CONFIG_COUNT:-0}"
    [[ "$index" =~ ^[0-9]+$ ]] || index=0
    export "GIT_CONFIG_KEY_$index=$1" "GIT_CONFIG_VALUE_$index=$2"
    export GIT_CONFIG_COUNT=$((index + 1))
  }
  __tom_git_option core.pager delta
  __tom_git_option interactive.diffFilter 'delta --color-only'
  __tom_git_option delta.side-by-side true
  __tom_git_option delta.line-numbers true
  __tom_git_option delta.syntax-theme Dracula
  unset -f __tom_git_option
fi

########################################
# 5. ROS（優先沿用既有發行版與工作空間）
########################################
if [[ ${TOM_PROFILE:-computer} == computer &&
      -z ${ROS_DISTRO:-} && -z ${ROS_VERSION:-} &&
      -z ${AMENT_PREFIX_PATH:-} && -z ${COLCON_PREFIX_PATH:-} &&
      -z ${ROS_PACKAGE_PATH:-} && -f /opt/ros/humble/setup.bash ]]; then
  source /opt/ros/humble/setup.bash
fi

########################################
# 6. zoxide（快取 init 輸出）
########################################
if command -v zoxide >/dev/null 2>&1; then
  _zoxide_cache="$HOME/.cache/zoxide-init.bash"
  if [[ ! -f "$_zoxide_cache" || "$(command -v zoxide)" -nt "$_zoxide_cache" ]]; then
    mkdir -p "$HOME/.cache"
    _zoxide_tmp="${_zoxide_cache}.$$"
    if zoxide init bash > "$_zoxide_tmp" && mv -f "$_zoxide_tmp" "$_zoxide_cache"; then
      :
    else
      rm -f "$_zoxide_tmp"
    fi
    unset _zoxide_tmp
  fi
  if [[ -r "$_zoxide_cache" ]]; then
    # shellcheck source=/dev/null
    source "$_zoxide_cache"
    alias j='z'
    if declare -F __zoxide_zi >/dev/null 2>&1; then
      ji() { __zoxide_zi "$@"; }
    fi
  fi
  unset _zoxide_cache
fi

########################################
# 7. nvm（Node 版本管理）
########################################
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"

# 原有 bashrc 已載入 nvm 時直接沿用，不替換 node / npm / npx。
if ! declare -F nvm >/dev/null 2>&1 && [[ -s "$NVM_DIR/nvm.sh" ]]; then
  if command -v node >/dev/null 2>&1; then
    # 已有 Node：只在呼叫 nvm 時載入管理工具，不自動切換版本。
    nvm() {
      unset -f nvm
      source "$NVM_DIR/nvm.sh" --no-use || return
      [[ ! -s "$NVM_DIR/bash_completion" ]] || source "$NVM_DIR/bash_completion"
      nvm "$@"
    }
  else
    # 尚無 Node：使用使用者的 default 別名，不再挑選最新安裝版本。
    source "$NVM_DIR/nvm.sh" --no-use
    nvm use --silent default
  fi
fi

########################################
# 8. ble.sh attach（必須在最底端）
########################################
if [[ ${BLE_VERSION-} ]]; then
  ble-attach
fi
