#!/usr/bin/env bash
# dotfiles/ubuntu/install.sh（安裝一次，執行 tom 按需啟用）
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

cyan='' green='' yellow='' red='' reset=''
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
  cyan=$'\033[1;36m'
  green=$'\033[1;32m'
  yellow=$'\033[1;33m'
  red=$'\033[1;31m'
  reset=$'\033[0m'
fi

message() {
  local color=$cyan end=$reset
  case "$1" in
    完成) color=$green ;;
    注意) color=$yellow ;;
    失敗) color=$red ;;
  esac
  if [[ ! -t 1 ]]; then color=''; end=''; fi
  printf '  %s[%s]%s  %s\n' "$color" "$1" "$end" "$2"
}

show_profiles() {
  local cols=${COLUMNS:-}
  if [[ -z $cols && -t 1 ]]; then
    cols=$(stty size 2>/dev/null) || cols=''
    cols=${cols##* }
  fi
  printf '\n  %sdotfiles / Ubuntu%s\n\n' "$cyan" "$reset"
  if [[ $cols =~ ^[1-9][0-9]*$ ]] && (( cols < 60 )); then
    printf '  %s1)%s 電腦      %s需 sudo%s\n' "$cyan" "$reset" "$yellow" "$reset"
    printf '  %s2)%s 機器人    %s需 sudo%s\n' "$cyan" "$reset" "$yellow" "$reset"
    printf '  %s3)%s 新帳戶    %s免 sudo%s\n' "$cyan" "$reset" "$green" "$reset"
  else
    printf '  %s1)%s 電腦      --computer    系統 + 個人環境    %s需 sudo%s\n' "$cyan" "$reset" "$yellow" "$reset"
    printf '  %s2)%s 機器人    --robot       系統 + 個人環境    %s需 sudo%s\n' "$cyan" "$reset" "$yellow" "$reset"
    printf '  %s3)%s 新帳戶    --user        僅個人環境         %s免 sudo%s\n' "$cyan" "$reset" "$green" "$reset"
  fi
  printf '\n'
}

usage() {
  show_profiles
  cat <<'EOF'
  bash ubuntu/install.sh [--computer | --robot | --user]
  Ubuntu 22.04 / 24.04 / 26.04 LTS  ·  amd64 / arm64

  電腦      安裝桌面工具、啟用 RustDesk，可選 Hetzner 出口及本地 LAN。
  機器人    Tailscale 只作遠端連線，啟用時清除出口並保留原有 DNS 和路由。
  新帳戶    沿用已安裝的共用工具，登入新帳戶後執行。

  省略參數時可互動選擇。非互動執行須指定模式，並略過 Tailscale。
  電腦與機器人選擇啟用 Tailscale 後，會一併設定開機自啟。
EOF
}

select_profile() {
  INSTALL_PROFILE=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --computer|--robot|--user)
        if [[ -n "$INSTALL_PROFILE" ]]; then
          message 失敗 "請只選擇一種安裝模式。" >&2
          return 1
        fi
        INSTALL_PROFILE="${1#--}"
        ;;
      *) message 失敗 "不支援的參數：$1" >&2; return 1 ;;
    esac
    shift
  done
  if [[ -z "$INSTALL_PROFILE" ]]; then
    if [[ ! -t 0 ]]; then
      message 失敗 "非互動執行請指定 --computer、--robot 或 --user。" >&2
      return 1
    fi
    local answer
    show_profiles
    while [[ -z "$INSTALL_PROFILE" ]]; do
      read -r -p "  ${cyan}選擇模式${reset}  1–3（Enter 選電腦）  " answer || return 1
      case "${answer:-1}" in
        1|computer|--computer) INSTALL_PROFILE=computer ;;
        2|robot|--robot) INSTALL_PROFILE=robot ;;
        3|user|--user) INSTALL_PROFILE=user ;;
        *) message 注意 "請輸入 1、2 或 3。" >&2 ;;
      esac
    done
  fi
  case "$INSTALL_PROFILE" in
    computer) PROFILE_LABEL="電腦" ;;
    robot) PROFILE_LABEL="機器人" ;;
    user) PROFILE_LABEL="新帳戶" ;;
  esac
  printf '\n'
  message 模式 "Ubuntu / $PROFILE_LABEL  (--$INSTALL_PROFILE)"
}

clear_proxy_environment() {
  unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
}

# lists、archives 與 dpkg 的鎖各自獨立。由 APT 實際取鎖，避免先查後跑的時間差。
apt_get() {
  local err="$WORK_DIR/apt.stderr" waited=0 result holder
  local busy='^E: Could not get lock /var/(lib/apt/lists/lock|cache/apt/archives/lock|lib/dpkg/lock(-frontend)?)(\. It is held by process [0-9]+| - open \(11: Resource temporarily unavailable\))'
  while :; do
    # 關閉內層 dpkg 等待，讓每次操作只用一個等候上限，不中斷正在安裝的套件。
    if sudo env LC_ALL=C apt-get -o DPkg::Lock::Timeout=0 "$@" 2>"$err"; then
      cat "$err" >&2
      if (( waited )); then message 完成 "APT 已解除鎖定，操作完成。"; fi
      return 0
    else
      result=$?
    fi
    if (( result != 100 )) || ! grep -Eq "$busy" "$err"; then
      cat "$err" >&2
      return "$result"
    fi
    if (( waited >= 300 )); then
      cat "$err" >&2
      message 失敗 "APT 已等待 300 秒，請待其他套件操作完成後重試。" >&2
      return "$result"
    fi
    if (( waited == 0 )); then
      holder=$(sed -n 's/^E: Could not get lock .*held by process //p' "$err")
      message 等待 "APT 正由其他程序使用${holder:+，PID $holder}。"
    fi
    if (( waited % 15 == 0 )); then
      message 等待 "已等待 $waited / 300 秒，每 5 秒重試一次。"
    fi
    sleep 5 || return 1
    waited=$((waited + 5))
  done
}

install_base_packages() {
  local packages=(
    build-essential git curl wget vim nano htop btop net-tools openssh-server
    cmake gdb unzip zip ca-certificates gawk gpg gnupg lsb-release pkg-config
  )
  if [[ "$INSTALL_PROFILE" == computer ]]; then
    packages+=(xclip wl-clipboard python3 python-is-python3 python3-venv python3-dev libopencv-dev)
  fi
  # 不移除或改版機器人現有的 Python、OpenCV、ROS 套件。
  apt_get install -y "${packages[@]}"
}

install_rustdesk() (
  set -euo pipefail
  [[ ${INSTALL_PROFILE:-} == computer ]] || return 0
  local installed_status arch release_arch tag version stage
  installed_status=$(dpkg-query -W -f='${db:Status-Status}' rustdesk 2>/dev/null || true)
  if [[ "$installed_status" != installed ]]; then
    arch=$(dpkg --print-architecture)
    case "$arch" in
      amd64) release_arch=x86_64 ;;
      arm64) release_arch=aarch64 ;;
      *) message 失敗 "RustDesk 不支援此安裝架構：$arch" >&2; return 1 ;;
    esac
    tag=$(_latest_v rustdesk/rustdesk)
    version="${tag#v}"
    stage=$(mktemp -d)
    trap 'rm -rf "$stage"' EXIT
    # 使用官方穩定版 .deb，包含 systemd 背景服務；由 apt 安裝相依套件。
    curl -fsSL --retry 3 \
      "https://github.com/rustdesk/rustdesk/releases/download/$tag/rustdesk-$version-$release_arch.deb" \
      -o "$stage/rustdesk.deb"
    if [[ $(dpkg-deb -f "$stage/rustdesk.deb" Package) != rustdesk ||
          $(dpkg-deb -f "$stage/rustdesk.deb" Architecture) != "$arch" ]]; then
      message 失敗 "RustDesk 下載套件無效或架構不符，未執行安裝。" >&2
      return 1
    fi
    apt_get install -y "$stage/rustdesk.deb"
  else
    message 提示 "保留既有 RustDesk 版本及設定。"
  fi
  sudo systemctl daemon-reload
  sudo systemctl enable --now rustdesk.service
  sudo systemctl is-enabled --quiet rustdesk.service
  sudo systemctl is-active --quiet rustdesk.service
  message 完成 "RustDesk 背景服務已啟動，並已設定開機自啟。"
)

confirm() {
  local answer
  [[ -t 0 ]] || return 1
  if [[ -n ${2:-} ]]; then message 提示 "$2"; fi
  read -r -p "  ${cyan}[選擇]${reset}  $1 [y/N] " answer && [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]
}

configure_tailscale() (
  set -euo pipefail
  message 網路 "Tailscale（選用）"
  local hint="啟用後會隨電腦開機自動連線。"
  if [[ "$INSTALL_PROFILE" == robot ]]; then
    hint="開機自啟，僅供遠端連線，會清除既有出口節點。"
  fi
  if ! confirm "啟用 Tailscale？" "$hint"; then
    message 略過 "沿用目前網路設定。"
    return 0
  fi
  if ! command -v tailscale >/dev/null 2>&1; then
    local stage
    stage=$(mktemp -d)
    trap 'rm -rf "$stage"' EXIT
    curl -fsSL --retry 3 https://tailscale.com/install.sh -o "$stage/install.sh"
    sh "$stage/install.sh"
  fi
  if [[ "$INSTALL_PROFILE" == robot ]]; then
    sudo systemctl start tailscaled
    # 新裝及重跑都清除出口節點，避免沿用會中斷機器人上網的舊設定。
    # 未使用出口節點時，allow-lan-access=false 不會封鎖本地 LAN。
    sudo tailscale set --exit-node= --exit-node-allow-lan-access=false \
      --accept-dns=false --accept-routes=false
  else
    sudo systemctl enable --now tailscaled
  fi
  message 提示 "首次使用請開啟下方登入網址，完成 Tailscale 登入。"
  if [[ "$INSTALL_PROFILE" == robot ]]; then
    local backend_state
    backend_state=$(sudo tailscale status --json \
      | python3 -c 'import json, sys; print(json.load(sys.stdin)["BackendState"])')
    case "$backend_state" in
      NeedsLogin|NoState)
        # 首次登入的 up 會建立偏好，明確帶上機器人的出口／DNS／路由選項。
        sudo tailscale up --exit-node= --exit-node-allow-lan-access=false \
          --accept-dns=false --accept-routes=false
        ;;
      *) sudo tailscale up ;;
    esac
    sudo systemctl enable tailscaled
    message 完成 "已開啟遠端連線，沿用原有網路出口和 DNS。"
  else
    # 已登入時不帶偏好旗標，保留既有 exit node 等設定。
    sudo tailscale up
    if confirm "使用 Hetzner 作為 exit node？" "選用 100.78.131.72 會同時允許本地 LAN 存取，按 Enter 沿用目前出口。"; then
      sudo tailscale set --exit-node=100.78.131.72 --exit-node-allow-lan-access=true
      message 完成 "已選用 Hetzner，並允許存取本地 LAN。"
    else
      message 提示 "保留目前出口設定。"
    fi
  fi
  sudo systemctl is-enabled --quiet tailscaled
  sudo systemctl is-active --quiet tailscaled
  sudo tailscale status
)

install_codex() (
  set -euo pipefail
  if ! type -P codex >/dev/null 2>&1; then
    npm install --global @openai/codex@latest
  fi
  command codex --version
  local config_dir="${CODEX_HOME:-$HOME/.codex}"
  umask 077
  mkdir -p "$config_dir"
  if [[ -e "$config_dir/config.toml" || -L "$config_dir/config.toml" ]]; then
    message 提示 "保留原有 Codex 設定及登入資料。"
    return 0
  fi
  # 新帳戶只初始化使用偏好，權限由各帳戶自行選擇。
  cat > "$config_dir/config.toml" <<'EOF'
model_reasoning_effort = "xhigh"
web_search = "live"

[tui]
alternate_screen = "never"
animations = false
EOF
)

install_claude_code() (
  set -euo pipefail
  if ! type -P claude >/dev/null 2>&1; then
    # 使用已載入的 nvm / npm；不把 claude.ai 可能回傳的 HTML 當腳本執行。
    # 原生執行檔由各平台的 optional dependency 提供。
    npm install --global --include=optional @anthropic-ai/claude-code@latest || return 1
  else
    message 提示 "保留既有 Claude Code 安裝、設定及登入資料。"
  fi
  command claude --version
)

install_agy() (
  local target="$HOME/.local/bin/agy" stage
  if type -P agy >/dev/null 2>&1; then
    command agy --version
    return
  fi
  if [[ -e "$target" || -L "$target" ]]; then
    message 注意 "請檢查既有的 $target，這個路徑已被使用。" >&2
    return 1
  fi

  # 官方安裝器會驗證 SHA-512，並執行 agy install。讓它在暫存家目錄初始化，
  # 驗證成功後才把執行檔放進目前帳戶，以免另行修改 Shell 啟動檔。
  message 下載 "正在下載並驗證 agy，網路較慢時可能需要幾分鐘。"
  stage=$(mktemp -d "$HOME/.local/bin/.agy.XXXXXX") || return 1
  trap 'rm -rf "$stage"' EXIT
  curl -fsSL --retry 3 https://antigravity.google/cli/install.sh -o "$stage/install.sh" || return 1
  if ! grep -Eq '^#!.*bash' "$stage/install.sh" || ! bash -n "$stage/install.sh"; then
    message 失敗 "Antigravity CLI 下載內容不是有效的 Bash 安裝腳本。" >&2
    return 1
  fi
  if ! env HOME="$stage" XDG_CONFIG_HOME="$stage/.config" XDG_CACHE_HOME="$stage/.cache" \
    XDG_DATA_HOME="$stage/.local/share" XDG_STATE_HOME="$stage/.local/state" \
    bash "$stage/install.sh" --dir "$stage/bin" </dev/null > "$stage/install.log" 2>&1; then
    cat "$stage/install.log" >&2
    return 1
  fi
  [[ -f "$stage/bin/agy" && -x "$stage/bin/agy" && ! -L "$stage/bin/agy" ]] || return 1
  "$stage/bin/agy" --version || return 1
  ln "$stage/bin/agy" "$target"
)

install_tom_autostart_switch() (
  set -euo pipefail
  local bashrc="$HOME/.bashrc" stage backup_file
  # 重跑保留使用者的開關，也避免追加第二份啟動邏輯。
  if [[ -f "$bashrc" ]] && grep -Fqx '# >>> tom auto-start >>>' "$bashrc"; then
    return 0
  fi

  stage=$(mktemp -d)
  trap 'rm -rf "$stage"' EXIT
  cat > "$stage/autostart" <<'EOF'

# >>> tom auto-start >>>
# 1：本機終端自動進入 tom；0：手動執行 tom（預設）。
TOM_AUTO_START=0
if [[ ${TOM_AUTO_START:-0} == 1 && $- == *i* && -t 0 && -t 1 &&
      -z ${SSH_CONNECTION:-} && -z ${SSH_TTY:-} && ${TOM_ACTIVE:-0} != 1 ]] &&
   command -v tom >/dev/null 2>&1; then
  tom
fi
# <<< tom auto-start <<<
EOF

  # 先檢查合併後的語法；只追加內容，保留原檔及符號連結。
  if [[ -e "$bashrc" || -L "$bashrc" ]]; then
    cat "$bashrc" > "$stage/bashrc"
  fi
  cat "$stage/autostart" >> "$stage/bashrc"
  bash -n "$stage/bashrc"
  if [[ -e "$bashrc" || -L "$bashrc" ]]; then
    backup_file=$(mktemp "$bashrc.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
    cp -pL "$bashrc" "$backup_file"
  fi
  cat "$stage/autostart" >> "$bashrc"
)

check_zellij_version() {
  local version
  version=$(zellij --version)
  if [[ ! "$version" =~ ^zellij[[:space:]]+([0-9]+)\.([0-9]+) ]] ||
     (( BASH_REMATCH[1] == 0 && BASH_REMATCH[2] < 45 )); then
    message 失敗 "autolock 0.3.0 需要 Zellij >= 0.45，請先更新 Zellij。" >&2
    return 1
  fi
}

# 固定外掛版本；先在暫存區驗證，通過後才由安裝流程替換使用中的檔案。
prepare_zellij_autolock() {
  local config_dir="$1" stage="$2"
  local name="zellij-autolock-0.3.0.wasm"
  local expected="217e071b785981efda480b279d1a98e86da21971cf0bc7edd45f8b7c6359ab02"
  local plugin_file uri line
  [[ "$config_dir" == /* ]] || config_dir="$PWD/$config_dir"
  check_zellij_version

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
    message 失敗 "autolock 下載內容或 SHA-256 不符，保留現有設定及外掛。" >&2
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

install_personal_environment() (
  set -euo pipefail
  CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
  CONFIG_DIR="$CONFIG_HOME/tom"
  mkdir -p "$CONFIG_HOME" "$HOME/.local/bin"
  WORK_DIR=$(mktemp -d "$CONFIG_HOME/.tom-install.XXXXXX")
  trap 'rm -rf "$WORK_DIR"' EXIT

  cp "$SCRIPT_DIR/.bashrc" "$WORK_DIR/bashrc"
  cp "$SCRIPT_DIR/../zellij/config.kdl" "$WORK_DIR/config.kdl"
  printf '%s\n' "${TOM_PROFILE:-computer}" > "$WORK_DIR/profile"
  # Zellij 每個新窗格都從入口載入個人 Bash，並載入原有 ~/.bashrc。
  printf '\n// Ubuntu 個人環境的新窗格\ndefault_shell "/usr/local/bin/tom"\n' >> "$WORK_DIR/config.kdl"
  bash -n "$WORK_DIR/bashrc"
  prepare_zellij_autolock "$CONFIG_DIR/zellij" "$WORK_DIR"
  if ! zellij --config "$WORK_DIR/config.kdl" setup --check > "$WORK_DIR/zellij-check.log" 2>&1; then
    cat "$WORK_DIR/zellij-check.log" >&2
    return 1
  fi

  mkdir -p "$CONFIG_DIR/zellij/plugins"

  # 先備份及更新 tom 自己的檔案，不取代原有 Bash / Zellij 設定。
  for config_name in zellij/plugins/zellij-autolock-0.3.0.wasm bashrc zellij/config.kdl profile; do
    stage_name="${config_name##*/}"
    if ! cmp -s "$WORK_DIR/$stage_name" "$CONFIG_DIR/$config_name"; then
      if [[ -e "$CONFIG_DIR/$config_name" || -L "$CONFIG_DIR/$config_name" ]]; then
        backup_file=$(mktemp "$CONFIG_DIR/$config_name.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
        cp -P "$CONFIG_DIR/$config_name" "$backup_file"
      fi
      mv -f "$WORK_DIR/$stage_name" "$CONFIG_DIR/$config_name"
    fi
  done

  bash "$SCRIPT_DIR/nvim/install.sh"
  install_tom_autostart_switch
)

install_fcitx5() (
  set -euo pipefail
  if [[ $EUID -eq 0 ]]; then
    message 失敗 "請以一般使用者執行此腳本，套件安裝會自行使用 sudo。" >&2
    exit 1
  fi

  local qt_frontends=(fcitx5-frontend-qt5)
  if [[ "$UBUNTU_CODENAME" == resolute ]]; then
    qt_frontends+=(fcitx5-frontend-qt6)
  fi
  apt_get install -y \
    fcitx5 fcitx5-pinyin fcitx5-chinese-addons fcitx5-config-qt \
    fcitx5-frontend-gtk2 fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 \
    "${qt_frontends[@]}" im-config

  # im-config 自行處理桌面啟動及 GTK / Qt / XIM 變數；不寫入 Shell 啟動檔。
  if [[ -f "$HOME/.xinputrc" ]]; then
    backup_file=$(mktemp "$HOME/.xinputrc.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
    cp -p "$HOME/.xinputrc" "$backup_file"
  fi
  if ! im-config -n fcitx5; then
    message 失敗 "im-config 未能切換輸入法（可能已有手動設定的 ~/.xinputrc）。" >&2
    message 失敗 "請檢查原設定後執行 im-config 選擇 Fcitx5；原設定保留。" >&2
    exit 1
  fi

  FCITX_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5"
  mkdir -p "$FCITX_DIR"
  if [[ ! -e "$FCITX_DIR/profile" && ! -L "$FCITX_DIR/profile" ]]; then
    cat > "$FCITX_DIR/profile" <<'EOF'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=pinyin
Layout=

[GroupOrder]
0=Default
EOF
  else
    message 提示 "保留既有 Fcitx5 輸入法清單；如未有 Pinyin，請用 fcitx5-configtool 加入。"
  fi

  message 提示 "按 Ctrl+Space 切換輸入法，使用 fcitx5-configtool 調整設定。"
)

# 保留官方 tag；HTTP / JSON 錯誤立即停止，避免拼出空白版本的下載網址。
_latest_v() {
  local tag
  tag=$(curl -fsSL --retry 3 "https://api.github.com/repos/$1/releases/latest" \
    | python3 -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])') || return 1
  if [[ ! "$tag" =~ ^v?[0-9]+(\.[0-9]+)+$ ]]; then
    message 失敗 "無效的版本：$1 / $tag" >&2
    return 1
  fi
  printf '%s\n' "$tag"
}
# 取得最新版本號（去除 v 前綴）
_latest()   { _latest_v "$1" | sed 's/^v//'; }

_install_tar_binary() {
  local repo="$1" tag="$2" archive="$3" member="$4" binary="$5" stage
  stage=$(mktemp -d "$WORK_DIR/release.XXXXXX")
  curl -fsSL --retry 3 "https://github.com/$repo/releases/download/$tag/$archive" -o "$stage/archive.tar.gz"
  tar -xzf "$stage/archive.tar.gz" -C "$stage" "$member"
  # 先檢查架構及 libc 相容性，成功後才替換現有執行檔。
  "$stage/$member" --version
  sudo install -m 0755 "$stage/$member" "/usr/local/bin/$binary"
}

prepare_sources() {
  # 線上入口也先取得完整部署檔案，所有設定使用同一份 checkout。
  if [[ ! -f "$SCRIPT_DIR/tom" || ! -f "$SCRIPT_DIR/.bashrc" ||
        ! -f "$SCRIPT_DIR/../zellij/config.kdl" || ! -f "$SCRIPT_DIR/nvim/install.sh" ]]; then
    git clone -q --depth 1 https://github.com/leimouhong/dotfiles.git "$WORK_DIR/dotfiles"
    SCRIPT_DIR="$WORK_DIR/dotfiles/ubuntu"
  fi
}

install_desktop_tools() {
  message 桌面 "安裝 Fcitx5 和拼音輸入法"
  install_fcitx5

  message 桌面 "安裝 VS Code"
  # 已有 Microsoft 來源時沿用其簽章金鑰，避免 .sources 與 .list 的 Signed-By 衝突。
  if ! apt-cache madison code | grep -E 'https://packages\.microsoft\.com/repos/code/?[[:space:]]' >/dev/null; then
    curl -fsSL --retry 3 https://packages.microsoft.com/keys/microsoft.asc -o "$WORK_DIR/microsoft.asc"
    gpg --dearmor -o "$WORK_DIR/microsoft.gpg" "$WORK_DIR/microsoft.asc"
    sudo install -m 0644 "$WORK_DIR/microsoft.gpg" /usr/share/keyrings/packages.microsoft.gpg
    echo "deb [arch=$DPKG_ARCH signed-by=/usr/share/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main" \
      | sudo tee /etc/apt/sources.list.d/vscode.list >/dev/null
    apt_get update -qq
  fi
  apt_get install -y code

  message 桌面 "安裝 RustDesk 並啟用背景服務"
  install_rustdesk

  message 系統 "從源碼安裝 keyd"
  KEYD_SRC="$WORK_DIR/keyd"
  KEYD_TAG=$(
    git ls-remote --tags --refs https://github.com/rvaiya/keyd.git 'v*' \
      | awk -F/ '{print $3}' \
      | grep -E '^v[0-9]+(\.[0-9]+)*$' \
      | sort -V \
      | tail -n1 \
      || true
  )
  if [[ -n "$KEYD_TAG" ]]; then
    git clone -q --depth 1 --branch "$KEYD_TAG" https://github.com/rvaiya/keyd.git "$KEYD_SRC"
  else
    git clone -q --depth 1 https://github.com/rvaiya/keyd.git "$KEYD_SRC"
  fi
  make -C "$KEYD_SRC" --quiet
  sudo make -C "$KEYD_SRC" install --quiet
  rm -rf "$KEYD_SRC"
  unset KEYD_SRC KEYD_TAG

  message 系統 "套用 keyd 映射並啟用服務"
  sudo install -d -m 0755 /etc/keyd
  if ! sudo cmp -s "$SCRIPT_DIR/keyd/default.conf" /etc/keyd/default.conf; then
    if sudo test -e /etc/keyd/default.conf || sudo test -L /etc/keyd/default.conf; then
      KEYD_BACKUP=$(sudo mktemp "/etc/keyd/default.conf.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
      sudo cp -P /etc/keyd/default.conf "$KEYD_BACKUP"
      message 備份 "keyd  $KEYD_BACKUP"
      unset KEYD_BACKUP
    fi
    # 先準備新檔，再替換目的檔；原設定若為符號連結，不改動其來源。
    sudo install -m 0644 "$SCRIPT_DIR/keyd/default.conf" "$WORK_DIR/keyd-default.conf"
    sudo mv -f "$WORK_DIR/keyd-default.conf" /etc/keyd/default.conf
  fi
  sudo systemctl daemon-reload
  sudo systemctl enable keyd
  sudo systemctl restart keyd
  sudo systemctl is-active --quiet keyd
  message 提示 "keyd 已啟用，按住 Tab 配合 h / j / k / l 移動游標。"
}

install_ros() {
  if [[ "$UBUNTU_CODENAME" == jammy ]]; then
    message 系統 "安裝 ROS 2 Humble"
    apt_get install -y locales
    sudo locale-gen en_US en_US.UTF-8
    # 只產生 ROS 可用的 locale，保留 Ubuntu 原本的全域語系。
    ROS_APT_SOURCE_VERSION=$(_latest_v ros-infrastructure/ros-apt-source)
    curl -fsSL --retry 3 -o "$WORK_DIR/ros2-apt-source.deb" \
      "https://github.com/ros-infrastructure/ros-apt-source/releases/download/${ROS_APT_SOURCE_VERSION}/ros2-apt-source_${ROS_APT_SOURCE_VERSION}.${UBUNTU_CODENAME}_all.deb"
    apt_get install -y "$WORK_DIR/ros2-apt-source.deb"
    unset ROS_APT_SOURCE_VERSION
    apt_get update -qq
    apt_get install -y systemd udev
    apt_get install -y \
      ros-humble-desktop \
      ros-dev-tools \
      python3-argcomplete \
      python3-colcon-common-extensions
    if command -v rosdep >/dev/null 2>&1; then
      if [[ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]]; then
        sudo rosdep init
      fi
      rosdep update || message 注意 "rosdep update 失敗，可稍後手動執行 rosdep update"
    fi
  else
    message 略過 "ROS 2 Humble 僅在 Ubuntu 22.04 電腦上安裝。"
  fi
}

install_shared_tools() {
  message 系統 "安裝 ripgrep"
  RG_VER=$(_latest BurntSushi/ripgrep)
  _install_tar_binary BurntSushi/ripgrep "$RG_VER" "ripgrep-${RG_VER}-${RG_ARCH}.tar.gz" "ripgrep-${RG_VER}-${RG_ARCH}/rg" rg

  message 系統 "安裝 fd"
  FD_VER=$(_latest sharkdp/fd)
  _install_tar_binary sharkdp/fd "v$FD_VER" "fd-v${FD_VER}-${FD_ARCH}.tar.gz" "fd-v${FD_VER}-${FD_ARCH}/fd" fd

  message 系統 "安裝 bat / dust / delta（官方預編譯版本）"
  BAT_VER=$(_latest sharkdp/bat)
  _install_tar_binary sharkdp/bat "v$BAT_VER" "bat-v${BAT_VER}-${FD_ARCH}.tar.gz" "bat-v${BAT_VER}-${FD_ARCH}/bat" bat
  DUST_VER=$(_latest bootandy/dust)
  _install_tar_binary bootandy/dust "v$DUST_VER" "dust-v${DUST_VER}-${FD_ARCH}.tar.gz" "dust-v${DUST_VER}-${FD_ARCH}/dust" dust
  DELTA_VER=$(_latest dandavison/delta)
  _install_tar_binary dandavison/delta "$DELTA_VER" "delta-${DELTA_VER}-${DELTA_ARCH}.tar.gz" "delta-${DELTA_VER}-${DELTA_ARCH}/delta" delta

  message 系統 "安裝 fzf"
  FZF_VER=$(_latest junegunn/fzf)
  _install_tar_binary junegunn/fzf "v$FZF_VER" "fzf-${FZF_VER}-linux_${DPKG_ARCH}.tar.gz" fzf fzf
  # 現代 fzf 可直接產生 shell 整合，不再刪除 ~/.fzf 或保留第二份執行檔。

  message 系統 "安裝 eza"
  case "$UBUNTU_CODENAME" in
    noble|resolute)
      apt_get install -y eza
      ;;
    *)
      # Ubuntu 22.04 的 universe 沒有 eza。
      sudo mkdir -p /etc/apt/keyrings
      wget -qO- https://raw.githubusercontent.com/eza-community/eza/main/deb.asc \
        | gpg --dearmor \
        | sudo tee /etc/apt/keyrings/gierens.gpg >/dev/null
      echo "deb [signed-by=/etc/apt/keyrings/gierens.gpg] https://deb.gierens.de stable main" \
        | sudo tee /etc/apt/sources.list.d/gierens.list >/dev/null
      apt_get update -qq
      apt_get install -y eza
      ;;
  esac

  message 系統 "安裝 Neovim（$DPKG_ARCH）"
  NVIM_TAG=$(_latest_v neovim/neovim)
  curl -fsSL --retry 3 -o "$WORK_DIR/nvim.tar.gz" \
    "https://github.com/neovim/neovim/releases/download/${NVIM_TAG}/nvim-linux-${NVIM_ARCH}.tar.gz"
  tar -xzf "$WORK_DIR/nvim.tar.gz" -C "$WORK_DIR"
  "$WORK_DIR/nvim-linux-${NVIM_ARCH}/bin/nvim" --version
  NVIM_DEST="/opt/neovim/$NVIM_TAG/nvim-linux-$NVIM_ARCH"
  if [[ ! -f "$NVIM_DEST/.dotfiles-complete" || ! -x "$NVIM_DEST/bin/nvim" ]]; then
    sudo install -d -m 0755 "$NVIM_DEST"
    sudo cp -R "$WORK_DIR/nvim-linux-${NVIM_ARCH}/." "$NVIM_DEST/"
    # 中途中斷的複製會在重跑時補齊；完成後才切換 nvim 連結。
    sudo touch "$NVIM_DEST/.dotfiles-complete"
  fi
  sudo ln -sfn "$NVIM_DEST/bin/nvim" /usr/local/bin/nvim

  message 系統 "安裝 lazygit"
  LAZYGIT_VERSION=$(_latest jesseduffield/lazygit)
  _install_tar_binary jesseduffield/lazygit "v$LAZYGIT_VERSION" "lazygit_${LAZYGIT_VERSION}_linux_${LG_ARCH}.tar.gz" lazygit lazygit

  message 系統 "安裝 Zellij"
  ZELLIJ_TAG=$(_latest_v zellij-org/zellij)
  _install_tar_binary zellij-org/zellij "$ZELLIJ_TAG" "zellij-${ZJ_ARCH}.tar.gz" zellij zellij
  unset ZELLIJ_TAG

  # 所有帳戶共用這個入口。啟動時依目前帳戶的 HOME 讀取設定。
  bash -n "$SCRIPT_DIR/tom"
  sudo install -m 0755 "$SCRIPT_DIR/tom" /usr/local/bin/tom
}

install_system() {
  # 偵測架構
  DPKG_ARCH=$(dpkg --print-architecture)
  case "$DPKG_ARCH" in
    amd64)
      NVIM_ARCH="x86_64"
      LG_ARCH="x86_64"
      RG_ARCH="x86_64-unknown-linux-musl"
      FD_ARCH="x86_64-unknown-linux-musl"
      DELTA_ARCH="x86_64-unknown-linux-musl"
      ZJ_ARCH="x86_64-unknown-linux-musl"
      ;;
    arm64)
      NVIM_ARCH="arm64"
      LG_ARCH="arm64"
      RG_ARCH="aarch64-unknown-linux-musl"
      FD_ARCH="aarch64-unknown-linux-musl"
      DELTA_ARCH="aarch64-unknown-linux-gnu"
      ZJ_ARCH="aarch64-unknown-linux-musl"
      ;;
    *) message 失敗 "不支援的架構：$DPKG_ARCH" >&2; exit 1 ;;
  esac

  message 系統 "更新套件"
  apt_get update -qq

  message 系統 "安裝共用開發工具和相依套件"
  apt_get install -y software-properties-common
  sudo add-apt-repository --no-update -y universe
  apt_get update -qq
  install_base_packages
  if ! command -v python3 >/dev/null 2>&1; then
    message 失敗 "本安裝器需要 Ubuntu 現有的 python3；機器人模式不自行更換系統 Python。" >&2
    exit 1
  fi

  prepare_sources
  if [[ "$INSTALL_PROFILE" == computer ]]; then
    install_desktop_tools
    install_ros
  fi
  install_shared_tools
}

check_user_prerequisites() {
  local tool config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
  local missing=()
  for tool in curl git make gawk python3 fzf eza fd rg nvim zellij; do
    command -v "$tool" >/dev/null || missing+=("$tool")
  done
  [[ -x /usr/local/bin/tom ]] || missing+=(/usr/local/bin/tom)
  if (( ${#missing[@]} )); then
    message 失敗 "缺少共用工具：${missing[*]}。請管理員先完成 --computer 安裝。" >&2
    return 1
  fi
  check_zellij_version

  # 自訂目錄或符號連結可能指向共用設定，先核對實際位置再寫入。
  python3 - "$HOME/.bashrc" "$HOME/.nvm" "$HOME/.local/bin" "$HOME/.local/lib" \
    "$HOME/.local/share/blesh" "$HOME/.local/share/man" "$HOME/.local/bin/zoxide" \
    "$config_home" "$config_home/tom" "$config_home/tom/zellij" "$config_home/tom/zellij/plugins" \
    "${CODEX_HOME:-$HOME/.codex}" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" \
    "${XDG_DATA_HOME:-$HOME/.local/share}" "${XDG_CACHE_HOME:-$HOME/.cache}" \
    "${UV_TOOL_DIR:-$HOME/.local/share/uv/tools}" "${UV_PYTHON_INSTALL_DIR:-$HOME/.local/share/uv/python}" <<'PY'
from pathlib import Path
import sys

home = Path.home().resolve()
for value in sys.argv[1:]:
    path = Path(value)
    if not path.is_absolute() or home not in path.resolve().parents:
        sys.exit(f"--user 只寫入目前帳戶的家目錄，請核對路徑：{path}")
PY
}

# 允許測試只載入函式；直接執行時才進行安裝。
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
  return 0
fi
if [[ ${1:-} == -h || ${1:-} == --help ]]; then
  usage
  exit 0
fi
select_profile "$@"

if [[ "$(uname -s)" != Linux ]]; then
  message 失敗 "此腳本僅供 Ubuntu 使用。" >&2
  exit 1
fi

if [[ -r /etc/os-release ]]; then
  # shellcheck source=/dev/null
  . /etc/os-release
  UBUNTU_CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
else
  UBUNTU_CODENAME=""
fi
if [[ "${ID:-}" != ubuntu ]]; then
  message 失敗 "此腳本僅供 Ubuntu 使用。" >&2
  exit 1
fi
if [[ $EUID -eq 0 ]]; then
  message 失敗 "請登入要設定的帳戶，以一般使用者執行 bash ubuntu/install.sh。" >&2
  exit 1
fi

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT
export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"

if [[ "$INSTALL_PROFILE" == user ]]; then
  message 檢查 "共用工具與個人設定目錄"
  check_user_prerequisites
  # --user 是安裝範圍。tom 仍使用電腦或機器人的執行設定。
  TOM_PROFILE=computer
  profile_file="${XDG_CONFIG_HOME:-$HOME/.config}/tom/profile"
  if [[ -f "$profile_file" && $(cat "$profile_file") == robot ]]; then
    TOM_PROFILE=robot
    clear_proxy_environment
  fi
  umask 077
  unset NPM_CONFIG_PREFIX npm_config_prefix
  prepare_sources
else
  TOM_PROFILE=$INSTALL_PROFILE
  if [[ "$TOM_PROFILE" == robot ]]; then
    clear_proxy_environment
  fi
  install_system
fi

mkdir -p "$HOME/.local/bin"
if [[ "$INSTALL_PROFILE" != user ]] || ! command -v zoxide >/dev/null; then
  message 個人 "安裝 zoxide"
  curl -fsSL --retry 3 https://raw.githubusercontent.com/ajeetdsouza/zoxide/main/install.sh -o "$WORK_DIR/zoxide-install.sh"
  bash "$WORK_DIR/zoxide-install.sh" --sudo=false
fi

message 個人 "安裝 ble.sh"
BLE_SRC="$WORK_DIR/blesh"
git clone -q --recursive https://github.com/akinomyoga/ble.sh.git "$BLE_SRC"
make -C "$BLE_SRC" install PREFIX="$HOME/.local" --quiet
rm -rf "$BLE_SRC"
unset BLE_SRC

message 個人 "安裝 nvm"
export NVM_DIR="$HOME/.nvm"
if [[ ! -s "$NVM_DIR/nvm.sh" ]]; then
  mkdir -p "$NVM_DIR"
  curl -fsSL --retry 3 https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh -o "$WORK_DIR/nvm-install.sh"
  PROFILE=/dev/null bash "$WORK_DIR/nvm-install.sh"
fi
# shellcheck source=/dev/null
. "$NVM_DIR/nvm.sh" --no-use
if ! nvm use default; then
  nvm install --lts
fi
if [[ "$INSTALL_PROFILE" == user ]]; then
  # 限定這次安裝的 npm 全域套件位置，避免沿用系統 prefix。
  export npm_config_prefix="$HOME/.local"
fi

message 個人 "設定 uv 和 Neovim providers"
(
  set -euo pipefail

  WORK_DIR=$(mktemp -d)
  trap 'rm -rf "$WORK_DIR"' EXIT
  export PATH="$HOME/.local/bin:$PATH"
  export UV_TOOL_BIN_DIR="$HOME/.local/bin"

  if ! command -v uv >/dev/null 2>&1; then
    curl -fsSL --retry 3 https://astral.sh/uv/install.sh -o "$WORK_DIR/uv-install.sh"
    UV_INSTALL_DIR="$HOME/.local/bin" UV_NO_MODIFY_PATH=1 sh "$WORK_DIR/uv-install.sh"
  fi

  message 個人 "安裝 Python 3.12 和 pynvim"
  # uv 管理的 Python 僅供個人工具使用，保留 Ubuntu／機器人的系統 python3。
  uv python install 3.12
  if [[ ! -x "$HOME/.local/bin/pynvim-python" ]]; then
    uv tool install --managed-python --python 3.12 'pynvim>=0.6.0'
  fi
  if ! "$HOME/.local/bin/pynvim-python" -c 'import pynvim, sys; assert sys.version_info[:2] == (3, 12)'; then
    message 失敗 "請檢查 ~/.local/bin/pynvim-python，Neovim 需要 Python 3.12 及 pynvim。" >&2
    exit 1
  fi

  message 個人 "安裝 Node.js provider 和 tree-sitter"
  npm install --global neovim
  # LazyVim / nvim-treesitter 編譯 parser 使用。
  npm install --global tree-sitter-cli

  message 驗證 "Neovim 的 Python 和 Node.js providers"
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

message 個人 "設定 tom、Bash、LazyVim 和 Zellij"
install_personal_environment

message 工具 "Codex CLI          codex"
install_codex

claude_failed=0
agy_failed=0
message 工具 "Claude Code        claude"
if ! install_claude_code; then
  claude_failed=1
  message 失敗 "Claude Code 安裝或版本驗證失敗。" >&2
fi

message 工具 "Antigravity CLI    agy"
if ! install_agy; then
  agy_failed=1
  message 失敗 "Antigravity CLI 安裝或版本驗證失敗。" >&2
fi

if [[ "$INSTALL_PROFILE" != user ]]; then
  configure_tailscale
fi

printf '\n'
if (( claude_failed || agy_failed )); then
  message 注意 "Ubuntu / $PROFILE_LABEL  部分工具需重試" >&2
else
  message 完成 "Ubuntu / $PROFILE_LABEL  安裝完成"
fi
printf '          %-10s%s\n' tom '進入個人 Shell' exit '返回原本 Shell'
printf '          %-10s%s\n' nvim '開啟 LazyVim' zellij '開啟終端工作階段'
message 提示 "自動進入 tom 的開關在 ~/.bashrc，SSH 登入預設手動啟用。"
if [[ "$INSTALL_PROFILE" == computer ]]; then
  message 提示 "請登出圖形桌面再登入，讓 Fcitx5 生效。"
fi
if (( claude_failed )); then
  message 重試 "npm install --global --prefix ~/.local --include=optional @anthropic-ai/claude-code@latest" >&2
fi
if (( agy_failed )); then
  message 重試 "請核對 agy 路徑與網路連線，確認尚未安裝後可單獨執行" >&2
  printf '          %s\n' 'bash <(curl -fsSL https://antigravity.google/cli/install.sh)' >&2
fi
if (( claude_failed || agy_failed )); then exit 1; fi
