#!/usr/bin/env bash
# 每次只寫入有差異的布林值，還原時只還原本次有修改的鍵。
set -euo pipefail
[[ $(uname -s) == Darwin ]] || exit 1
keys=("NSGlobalDomain AppleShowAllExtensions" "com.apple.finder ShowPathbar" "com.apple.dock autohide")
current() {
  local domain=$1 key=$2 value
  if value=$(defaults read "$domain" "$key" 2>/dev/null); then
    [[ $(defaults read-type "$domain" "$key") == *boolean* && $value =~ ^[01]$ ]] || {
      echo "[ERROR]  Expected a Boolean value for $domain $key" >&2; return 1;
    }
    printf '%s\n' "$value"
  else
    echo absent
  fi
}

case ${1:---check} in
  --check|--apply)
    mode=${1:---check}
    backup=''
    for pair in "${keys[@]}"; do
      read -r domain key <<< "$pair"
      old=$(current "$domain" "$key")
      printf '%-19s %-24s %s -> 1\n' "$domain" "$key" "$old"
      [[ $mode == --apply && $old != 1 ]] || continue
      if [[ -z $backup ]]; then
        state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles-backups"
        (umask 077; mkdir -p "$state")
        backup=$(mktemp "$state/defaults-XXXXXX")
        echo "[INFO]   Restore file saved at $backup"
      fi
      printf '%s\t%s\t%s\n' "$domain" "$key" "$old" >> "$backup"
      defaults write "$domain" "$key" -bool true
    done ;;
  --restore)
    [[ $# == 2 && -f $2 ]] || exit 2
    while IFS=$'\t' read -r domain key old; do
      case "$domain $key" in
        "NSGlobalDomain AppleShowAllExtensions"|"com.apple.finder ShowPathbar"|"com.apple.dock autohide") ;;
        *) exit 2 ;;
      esac
      case "$old" in
        absent) if defaults read "$domain" "$key" >/dev/null 2>&1; then defaults delete "$domain" "$key"; fi ;;
        0) defaults write "$domain" "$key" -bool false ;;
        1) defaults write "$domain" "$key" -bool true ;;
        *) exit 2 ;;
      esac
    done < "$2" ;;
  *) echo 'defaults.sh [--check | --apply | --restore backup-file]' >&2; exit 2 ;;
esac
