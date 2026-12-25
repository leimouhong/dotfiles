#!/usr/bin/env bash
# 清理 Mac、Ubuntu、Robot、Codex、zellij 與 LazyVim 安裝腳本產生的備份。
set -euo pipefail

CLEANUP_DRY_RUN=0
CLEANUP_COUNT=0
CLEANUP_USER_ONLY=0
CLEANUP_ALL=0
CLEANUP_CHEZMOI=0

remove_backup() {
  local backup="$1" flags="$2"

  if [[ $CLEANUP_USER_ONLY == 1 || $CLEANUP_ALL == 1 ]] && [[ ${3:-} != shared ]]; then
    # 父目錄可能經由 XDG 或符號連結指向其他帳戶的檔案。
    local parent
    parent=$(cd -P -- "$(dirname -- "$backup")" && pwd -P)
    [[ "$parent/" == "$CLEANUP_HOME/"* ]] || return 0
  fi

  if [[ "$CLEANUP_DRY_RUN" == 1 ]]; then
    printf '   [預覽] %s\n' "$backup"
  else
    # 一般備份以目前使用者刪除；只有 keyd 備份可能需要 sudo。
    if [[ "$backup" == /etc/keyd/* && ! -w /etc/keyd ]]; then
      sudo rm "$flags" -- "$backup"
    else
      rm "$flags" -- "$backup"
    fi
    printf '   已刪除 %s\n' "$backup"
  fi
  CLEANUP_COUNT=$((CLEANUP_COUNT + 1))
}

cleanup_file_backups() {
  local original="$1" backup suffix
  local suffix_regex='^[0-9]{8}_[0-9]{6}(\.[[:alnum:]]{6})?$'
  suffix_regex="${2:-$suffix_regex}"

  for backup in "$original".backup.*; do
    [[ -f "$backup" || -L "$backup" ]] || continue
    suffix="${backup#"$original.backup."}"
    [[ "$suffix" =~ $suffix_regex ]] || continue
    remove_backup "$backup" -f "${3:-}"
  done
}

cleanup_tinyproxy_backups() {
  local brew_prefix
  local suffix_regex='^[0-9]{8}_[0-9]{6}\.[[:alnum:]]{6}$'

  if command -v brew >/dev/null 2>&1; then
    brew_prefix=$(brew --prefix)
    cleanup_file_backups "$brew_prefix/etc/tinyproxy/tinyproxy.conf" "$suffix_regex" shared
  else
    # brew 未載入 PATH 或已移除時，仍檢查兩種 Mac 的標準安裝位置。
    for brew_prefix in /opt/homebrew /usr/local; do
      cleanup_file_backups "$brew_prefix/etc/tinyproxy/tinyproxy.conf" "$suffix_regex" shared
    done
  fi
}

cleanup_nvim_backups() {
  local config_home="$1" backup suffix app
  local suffix_regex='^[0-9]{8}_[0-9]{6}\.[[:alnum:]]{6}$'

  for app in nvim nvim-tom; do
    for backup in "$config_home/$app".backup.*; do
      [[ -d "$backup" && ! -L "$backup" ]] || continue
      suffix="${backup#"$config_home/$app.backup."}"
      [[ "$suffix" =~ $suffix_regex ]] || continue
      [[ -e "$backup/nvim" || -L "$backup/nvim" ]] || continue
      remove_backup "$backup" -rf
    done
  done
}

cleanup_config_directory_backups() {
  local config_dir="$1" marker="$2" backup suffix
  local suffix_regex='^[0-9]{8}_[0-9]{6}\.[[:alnum:]]{6}$'

  # 只接受安裝器的命名規則，且必須含對應設定檔；不跟隨備份目錄連結。
  for backup in "$config_dir"/backup.*; do
    [[ -d "$backup" && ! -L "$backup" ]] || continue
    suffix="${backup#"$config_dir/backup."}"
    [[ "$suffix" =~ $suffix_regex ]] || continue
    [[ -f "$backup/$marker" || -L "$backup/$marker" ]] || continue
    remove_backup "$backup" -rf
  done
}

cleanup_personal_backups() {
  local config_home="$1" name
  for name in bashrc profile zellij/config.kdl; do
    cleanup_file_backups "$config_home/tom/$name" '^[0-9]{8}_[0-9]{6}\.[[:alnum:]]{6}$'
  done
  cleanup_config_directory_backups "$config_home/tom/zellij" config.kdl
  cleanup_file_backups "$config_home/zellij/config.kdl"
  cleanup_file_backups "$config_home/zellij/plugins/zellij-autolock-0.3.0.wasm"
  cleanup_file_backups "$config_home/tom/zellij/plugins/zellij-autolock-0.3.0.wasm"
  cleanup_config_directory_backups "$config_home/zellij" config.kdl
  cleanup_nvim_backups "$config_home"
}

cleanup_state_backups() {
  local state="$1/dotfiles-backups" backup name actual
  [[ -d $state && ! -L $state ]] || return 0
  actual=$(cd -P -- "$state" && pwd -P)
  [[ "$actual/" == "$CLEANUP_HOME/"* ]] || return 0
  for backup in "$state"/*; do
    [[ ! -L $backup ]] || continue
    name=${backup##*/}
    if [[ $name =~ ^apply-[0-9]{8}-[0-9]{6}-[[:alnum:]]{6}$ && -d $backup ]]; then
      # 舊版只有 files/ 或 new-files.txt，保留中斷及無法辨識的備份。
      [[ ! -e "$backup/.pending" && ! -L "$backup/files" && ! -L "$backup/new-files.txt" &&
         ! -L "$backup/.dotfiles-apply" ]] || continue
      [[ -f "$backup/.dotfiles-apply" || -f "$backup/new-files.txt" ||
         -f "$backup/files/.zshrc" || -f "$backup/files/.zprofile" ||
         -d "$backup/files/.config" || -d "$backup/files/.codex" || -d "$backup/files/.claude" ]] || continue
      remove_backup "$backup" -rf
    elif [[ $CLEANUP_ALL == 1 && $name =~ ^defaults-[[:alnum:]]{6}$ && -f $backup ]]; then
      awk -F '\t' 'NF != 3 || $3 !~ /^(absent|0|1)$/ ||
          ($1 " " $2) !~ /^(NSGlobalDomain AppleShowAllExtensions|com\.apple\.finder ShowPathbar|com\.apple\.dock autohide)$/ {exit 1}
          END {if (!NR) exit 1}' "$backup" || continue
      remove_backup "$backup" -f
    elif [[ $CLEANUP_ALL == 1 && $name =~ ^hostname-[0-9]{8}-[0-9]{6}-[[:alnum:]_-]{8}$ &&
            -d $backup && -f "$backup/names.json" && -f "$backup/.zshrc" ]]; then
      remove_backup "$backup" -rf
    fi
  done
}

main() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --user) CLEANUP_USER_ONLY=1 ;;
      --all) CLEANUP_ALL=1 ;;
      --chezmoi) CLEANUP_CHEZMOI=1 ;;
      --dry-run) CLEANUP_DRY_RUN=1 ;;
      -h|--help)
        cat <<'EOF'
用法：bash scripts/clean-backups.sh [--user] [--all | --chezmoi] [--dry-run]

自動刪除 Mac、Ubuntu、Robot、Codex、zellij 與 LazyVim 安裝腳本產生的設定備份。
包括 tom 個人設定與 Fcitx5 輸入法選擇的備份。
不刪除目前設定、歷史記錄、登入資料、Tailscale 狀態或 /opt/neovim 執行檔。
Codex 備份目錄使用 CODEX_HOME，未設定時使用 ~/.codex。
  --user     只處理個人備份，略過共用的 keyd 和 tinyproxy
  --all      完整清理，包含 chezmoi 套用、macOS 偏好及舊主機名備份
  --chezmoi  只清理 chezmoi 套用備份（包含 Git 遷移備份）
  --dry-run  只列出符合條件的備份，不刪除
  -h, --help 顯示說明
EOF
        return
        ;;
      *) printf '不支援的參數：%s\n' "$1" >&2; return 1 ;;
    esac
    shift
  done
  if (( CLEANUP_ALL && CLEANUP_CHEZMOI )); then
    echo '請擇一使用 --all 或 --chezmoi。' >&2
    return 1
  fi

  echo "==> 檢查安裝腳本產生的備份"
  CLEANUP_HOME=$(cd -P -- "$HOME" && pwd -P)
  if (( CLEANUP_ALL || CLEANUP_CHEZMOI )); then
    cleanup_state_backups "$HOME/.local/state"
    if [[ -n ${XDG_STATE_HOME:-} && $XDG_STATE_HOME != "$HOME/.local/state" ]]; then
      cleanup_state_backups "$XDG_STATE_HOME"
    fi
  fi
  if (( ! CLEANUP_CHEZMOI )); then
    cleanup_standard_backups
  fi

  if [[ "$CLEANUP_COUNT" == 0 ]]; then
    echo "沒有找到符合條件的備份。"
  elif [[ "$CLEANUP_DRY_RUN" == 1 ]]; then
    printf '共找到 %s 個備份，未刪除任何項目。\n' "$CLEANUP_COUNT"
  else
    printf '✅ 已刪除 %s 個備份。\n' "$CLEANUP_COUNT"
  fi
}

cleanup_standard_backups() {
  cleanup_file_backups "$HOME/.zshrc"
  cleanup_file_backups "$HOME/.zprofile"
  cleanup_file_backups "$HOME/.bashrc" '^[0-9]{8}_[0-9]{6}(\.[[:alnum:]]{6})?$'
  cleanup_file_backups "$HOME/.xinputrc" '^[0-9]{8}_[0-9]{6}\.[[:alnum:]]{6}$'
  cleanup_personal_backups "${XDG_CONFIG_HOME:-$HOME/.config}"
  if [[ ${XDG_CONFIG_HOME:-$HOME/.config} != "$HOME/.config" ]]; then
    cleanup_personal_backups "$HOME/.config"
  fi
  if [[ $CLEANUP_ALL == 1 && -n ${DOTFILES_ZELLIJ_CONFIG_DIR:-} &&
        $DOTFILES_ZELLIJ_CONFIG_DIR != "${XDG_CONFIG_HOME:-$HOME/.config}/zellij" &&
        $DOTFILES_ZELLIJ_CONFIG_DIR != "${XDG_CONFIG_HOME:-$HOME/.config}/tom/zellij" ]]; then
    cleanup_config_directory_backups "$DOTFILES_ZELLIJ_CONFIG_DIR" config.kdl
    cleanup_file_backups "$DOTFILES_ZELLIJ_CONFIG_DIR/plugins/zellij-autolock-0.3.0.wasm"
  fi
  if [[ "$CLEANUP_USER_ONLY" == 0 ]]; then
    cleanup_file_backups /etc/keyd/default.conf '^[0-9]{8}_[0-9]{6}(\.[[:alnum:]]{6})?$' shared
    cleanup_tinyproxy_backups
  fi
  cleanup_config_directory_backups "${CODEX_HOME:-$HOME/.codex}" config.toml
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
