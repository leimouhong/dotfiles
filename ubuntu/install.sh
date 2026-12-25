#!/usr/bin/env bash
# dotfiles/ubuntu/install.sh（安裝一次，執行 tom 按需啟用）
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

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

shortcut() {
  highlight INFO "$1" 10
  printf '%s\n' "$2"
}

show_profiles() {
  local cols=${COLUMNS:-} compact=0
  if [[ -z $cols && -t 1 ]]; then
    cols=$(stty size 2>/dev/null) || cols=''
    cols=${cols##* }
  fi
  if [[ $cols =~ ^[1-9][0-9]*$ ]] && (( cols < 60 )); then compact=1; fi
  highlight INFO 'dotfiles / Ubuntu'
  printf '\n\n'
  profile_row "$compact" '1) Computer' --computer 'System + user' WARN 'sudo required'
  profile_row "$compact" '2) Robot'    --robot    'System + user' WARN 'sudo required'
  profile_row "$compact" '3) New user' --user     'User only'     OK   'no sudo'
  printf '\n'
}

profile_row() {
  highlight INFO "$2" 14
  if [[ $1 == 0 ]]; then printf '%-13s%-16s' "$3" "$4"; fi
  highlight "$5" "$6"
  printf '\n'
}

usage() {
  show_profiles
  cat <<'EOF'
bash ubuntu/install.sh [--check] [--computer | --robot | --user]
--check    Check tools, configs and services. Ask before installing missing tools.
Ubuntu 22.04 / 24.04 / 26.04 LTS  -  amd64 / arm64

Computer   Desktop tools, RustDesk on startup, optional Hetzner exit node.
Robot      Keeps ROS and system Python. Tailscale clears the exit node if enabled.
New user   Reuses shared tools. Leaves services and networking unchanged.

Run without options to choose a mode. Press Enter for Computer.
Non-interactive runs require a mode and skip Tailscale.
Enabling Tailscale also starts it at boot.
EOF
}

select_profile() {
  INSTALL_PROFILE=""
  CHECK_ONLY=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --check) CHECK_ONLY=1 ;;
      --computer|--robot|--user)
        if [[ -n "$INSTALL_PROFILE" ]]; then
          message ERROR "Choose only one mode." >&2
          return 1
        fi
        INSTALL_PROFILE="${1#--}"
        ;;
      *) message ERROR "Unknown option $1. Run with --help for usage." >&2; return 1 ;;
    esac
    shift
  done
  if [[ -z "$INSTALL_PROFILE" && $CHECK_ONLY == 1 ]]; then
    local profile_file="${XDG_CONFIG_HOME:-$HOME/.config}/tom/profile"
    if [[ -f $profile_file ]]; then INSTALL_PROFILE=$(cat "$profile_file"); fi
    case "$INSTALL_PROFILE" in
      computer|robot) ;;
      *)
        INSTALL_PROFILE=user
        message WARN "No saved device type. Checking this user only. Add --computer or --robot for system checks." ;;
    esac
  fi
  if [[ -z "$INSTALL_PROFILE" ]]; then
    if [[ ! -t 0 ]]; then
      message ERROR "Non-interactive setup requires --computer, --robot or --user." >&2
      return 1
    fi
    local answer
    show_profiles
    while [[ -z "$INSTALL_PROFILE" ]]; do
      highlight input 'Select mode (1-3, Enter = 1) > ' >&2
      read -r answer || return 1
      case "${answer:-1}" in
        1|computer|--computer) INSTALL_PROFILE=computer ;;
        2|robot|--robot) INSTALL_PROFILE=robot ;;
        3|user|--user) INSTALL_PROFILE=user ;;
        *) message WARN "Enter 1, 2 or 3." >&2 ;;
      esac
    done
  fi
  case "$INSTALL_PROFILE" in
    computer) PROFILE_LABEL="Computer" ;;
    robot) PROFILE_LABEL="Robot" ;;
    user) PROFILE_LABEL="New user" ;;
  esac
  printf '\n'
  if (( CHECK_ONLY )); then
    message INFO "Ubuntu / Check   $PROFILE_LABEL (--$INSTALL_PROFILE)"
  else
    message INFO "Ubuntu / $PROFILE_LABEL  (--$INSTALL_PROFILE)"
  fi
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
      if (( waited )); then message OK "APT lock released. Operation complete."; fi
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
      message ERROR "APT still locked after 300 seconds. Retry when other updates finish." >&2
      return "$result"
    fi
    if (( waited == 0 )); then
      holder=$(sed -n 's/^E: Could not get lock .*held by process //p' "$err")
      message WARN "APT is busy${holder:+. Lock holder PID $holder}."
    fi
    if (( waited % 15 == 0 )); then
      message INFO "Waited $waited / 300 seconds. Retrying every 5 seconds."
    fi
    sleep 5 || return 1
    waited=$((waited + 5))
  done
}

base_packages() {
  packages=(
    build-essential git curl wget vim nano htop btop net-tools openssh-server
    cmake gdb unzip zip ca-certificates gawk gpg gnupg lsb-release pkg-config
  )
  if [[ "$INSTALL_PROFILE" == computer ]]; then
    packages+=(xclip wl-clipboard python3 python-is-python3 python3-venv python3-dev libopencv-dev)
  fi
}

install_rustdesk_package() (
  set -euo pipefail
  [[ ${INSTALL_PROFILE:-} == computer ]] || return 0
  local installed_status arch release_arch tag version stage
  installed_status=$(dpkg-query -W -f='${db:Status-Status}' rustdesk 2>/dev/null || true)
  if [[ "$installed_status" != installed ]]; then
    arch=$(dpkg --print-architecture)
    case "$arch" in
      amd64) release_arch=x86_64 ;;
      arm64) release_arch=aarch64 ;;
      *) message ERROR "RustDesk does not support $arch." >&2; return 1 ;;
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
      message ERROR "Invalid RustDesk package or architecture mismatch. Installation stopped." >&2
      return 1
    fi
    apt_get install --no-remove -y "$stage/rustdesk.deb"
  else
    message INFO "Keeping the existing RustDesk version and settings."
  fi
)

install_rustdesk() (
  install_rustdesk_package
  sudo systemctl daemon-reload
  sudo systemctl enable --now rustdesk.service
  sudo systemctl is-enabled --quiet rustdesk.service
  sudo systemctl is-active --quiet rustdesk.service
  message OK "RustDesk is running and will start at boot."
)

confirm() {
  local answer
  [[ -t 0 ]] || return 1
  if [[ -n ${2:-} ]]; then message INFO "$2" >&2; fi
  highlight input "$1 [y/N] " >&2
  read -r answer && [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]
}

configure_tailscale() (
  set -euo pipefail
  local hint="Starts at boot. Enter keeps the current network settings."
  if [[ "$INSTALL_PROFILE" == robot ]]; then
    hint="Remote access only. Starts at boot and clears the exit node."
    if [[ -t 0 ]]; then message WARN "Enabling Tailscale keeps local DNS and rejects subnet routes." >&2; fi
  fi
  if ! confirm "Enable Tailscale?" "$hint"; then
    message INFO "Network settings unchanged."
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
  message INFO "First login? Open the Tailscale link below to sign in."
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
    message OK "Remote access enabled. Using local DNS and the original internet route."
  else
    # 已登入時不帶偏好旗標，保留既有 exit node 等設定。
    sudo tailscale up
    if confirm "Use Hetzner as the exit node?" "Hetzner (100.78.131.72) enables LAN access. Enter keeps the current exit node."; then
      sudo tailscale set --exit-node=100.78.131.72 --exit-node-allow-lan-access=true
      message OK "Hetzner exit node enabled with LAN access."
    else
      message INFO "Exit node unchanged."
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
    message INFO "Keeping existing Codex settings and login."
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
    message INFO "Keeping the installed Claude Code version, settings and login."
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
    message WARN "Path already in use. Check $target before retrying." >&2
    return 1
  fi

  # 官方安裝器會驗證 SHA-512，並執行 agy install。讓它在暫存家目錄初始化，
  # 驗證成功後才把執行檔放進目前帳戶，以免另行修改 Shell 啟動檔。
  message INFO "Downloading and verifying agy. This can take a few minutes."
  stage=$(mktemp -d "$HOME/.local/bin/.agy.XXXXXX") || return 1
  trap 'rm -rf "$stage"' EXIT
  curl -fsSL --retry 3 https://antigravity.google/cli/install.sh -o "$stage/install.sh" || return 1
  if ! grep -Eq '^#!.*bash' "$stage/install.sh" || ! bash -n "$stage/install.sh"; then
    message ERROR "Invalid Antigravity CLI installer. Expected a Bash script." >&2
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
    message ERROR "autolock 0.3.0 requires Zellij >= 0.45. Upgrade Zellij first." >&2
    return 1
  fi
}

# 固定外掛版本；先在暫存區驗證，通過後才由安裝流程替換使用中的檔案。
autolock_valid() {
  local expected="217e071b785981efda480b279d1a98e86da21971cf0bc7edd45f8b7c6359ab02"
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

prepare_zellij_autolock() {
  local config_dir="$1" stage="$2"
  local name="zellij-autolock-0.3.0.wasm"
  local plugin_file uri line
  [[ "$config_dir" == /* ]] || config_dir="$PWD/$config_dir"
  check_zellij_version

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

input_packages() {
  fcitx_packages=(fcitx5 fcitx5-pinyin fcitx5-chinese-addons fcitx5-config-qt
    fcitx5-frontend-gtk2 fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-frontend-qt5 im-config)
  if [[ "$UBUNTU_CODENAME" == resolute ]]; then fcitx_packages+=(fcitx5-frontend-qt6); fi
}

install_fcitx5() (
  set -euo pipefail
  if [[ $EUID -eq 0 ]]; then
    message ERROR "Run as a regular user. The installer calls sudo when needed." >&2
    exit 1
  fi

  local fcitx_packages
  input_packages
  apt_get install -y "${fcitx_packages[@]}"

  # im-config 自行處理桌面啟動及 GTK / Qt / XIM 變數；不寫入 Shell 啟動檔。
  if [[ -f "$HOME/.xinputrc" ]]; then
    backup_file=$(mktemp "$HOME/.xinputrc.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
    cp -p "$HOME/.xinputrc" "$backup_file"
  fi
  if ! im-config -n fcitx5; then
    message ERROR "im-config could not enable Fcitx5. Check ~/.xinputrc." >&2
    message INFO "Existing settings kept. Run im-config to select Fcitx5." >&2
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
    message INFO "Keeping the Fcitx5 profile. Add Pinyin in fcitx5-configtool if needed."
  fi

  message INFO "Press Ctrl+Space to switch input methods."
)

# 保留官方 tag；HTTP / JSON 錯誤立即停止，避免拼出空白版本的下載網址。
_latest_v() {
  local tag
  tag=$(curl -fsSL --retry 3 "https://api.github.com/repos/$1/releases/latest" \
    | python3 -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])') || return 1
  if [[ ! "$tag" =~ ^v?[0-9]+(\.[0-9]+)+$ ]]; then
    message ERROR "Invalid release tag for $1 ($tag)." >&2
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

install_vscode() {
  message INFO "Installing VS Code"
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
}

install_keyd() {
  message INFO "Building keyd from source"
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
}

install_desktop_tools() {
  message INFO "Installing Fcitx5 and Pinyin"
  install_fcitx5

  install_vscode

  message INFO "Installing RustDesk and enabling its background service"
  install_rustdesk

  install_keyd

  message INFO "Applying keyd mappings and enabling the service"
  sudo install -d -m 0755 /etc/keyd
  if ! sudo cmp -s "$SCRIPT_DIR/keyd/default.conf" /etc/keyd/default.conf; then
    if sudo test -e /etc/keyd/default.conf || sudo test -L /etc/keyd/default.conf; then
      KEYD_BACKUP=$(sudo mktemp "/etc/keyd/default.conf.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")
      sudo cp -P /etc/keyd/default.conf "$KEYD_BACKUP"
      message INFO "Saved keyd backup at $KEYD_BACKUP"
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
  message OK "keyd enabled. Hold Tab and press h, j, k or l to move the cursor."
}

install_ros() {
  if [[ "$UBUNTU_CODENAME" == jammy ]]; then
    message INFO "Installing ROS 2 Humble"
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
      rosdep update || message WARN "rosdep update failed. Run rosdep update again later."
    fi
  else
    message INFO "Skipping ROS 2 Humble. Requires an Ubuntu 22.04 computer."
  fi
}

shared_tools=(rg fd bat dust delta fzf eza nvim lazygit zellij tom)

install_shared_tool() {
  case "$1" in
    rg)
      message INFO "Installing ripgrep"
      RG_VER=$(_latest BurntSushi/ripgrep)
      _install_tar_binary BurntSushi/ripgrep "$RG_VER" "ripgrep-${RG_VER}-${RG_ARCH}.tar.gz" "ripgrep-${RG_VER}-${RG_ARCH}/rg" rg ;;
    fd)
      message INFO "Installing fd"
      FD_VER=$(_latest sharkdp/fd)
      _install_tar_binary sharkdp/fd "v$FD_VER" "fd-v${FD_VER}-${FD_ARCH}.tar.gz" "fd-v${FD_VER}-${FD_ARCH}/fd" fd ;;
    bat)
      message INFO "Installing bat"
      BAT_VER=$(_latest sharkdp/bat)
      _install_tar_binary sharkdp/bat "v$BAT_VER" "bat-v${BAT_VER}-${FD_ARCH}.tar.gz" "bat-v${BAT_VER}-${FD_ARCH}/bat" bat ;;
    dust)
      message INFO "Installing dust"
      DUST_VER=$(_latest bootandy/dust)
      _install_tar_binary bootandy/dust "v$DUST_VER" "dust-v${DUST_VER}-${FD_ARCH}.tar.gz" "dust-v${DUST_VER}-${FD_ARCH}/dust" dust ;;
    delta)
      message INFO "Installing delta"
      DELTA_VER=$(_latest dandavison/delta)
      _install_tar_binary dandavison/delta "$DELTA_VER" "delta-${DELTA_VER}-${DELTA_ARCH}.tar.gz" "delta-${DELTA_VER}-${DELTA_ARCH}/delta" delta ;;
    fzf)
      message INFO "Installing fzf"
      FZF_VER=$(_latest junegunn/fzf)
      _install_tar_binary junegunn/fzf "v$FZF_VER" "fzf-${FZF_VER}-linux_${DPKG_ARCH}.tar.gz" fzf fzf
      ;;
    eza)
      message INFO "Installing eza"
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
      esac ;;
    nvim)
      message INFO "Installing Neovim ($DPKG_ARCH)"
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
      sudo ln -sfn "$NVIM_DEST/bin/nvim" /usr/local/bin/nvim ;;
    lazygit)
      message INFO "Installing lazygit"
      LAZYGIT_VERSION=$(_latest jesseduffield/lazygit)
      _install_tar_binary jesseduffield/lazygit "v$LAZYGIT_VERSION" "lazygit_${LAZYGIT_VERSION}_linux_${LG_ARCH}.tar.gz" lazygit lazygit ;;
    zellij)
      message INFO "Installing Zellij"
      ZELLIJ_TAG=$(_latest_v zellij-org/zellij)
      _install_tar_binary zellij-org/zellij "$ZELLIJ_TAG" "zellij-${ZJ_ARCH}.tar.gz" zellij zellij
      unset ZELLIJ_TAG ;;
    tom)
      message INFO "Installing tom"
      # 所有帳戶共用這個入口。啟動時依目前帳戶的 HOME 讀取設定。
      bash -n "$SCRIPT_DIR/tom"
      sudo install -m 0755 "$SCRIPT_DIR/tom" /usr/local/bin/tom ;;
  esac
}

detect_arch() {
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
    *) message ERROR "Unsupported architecture ($DPKG_ARCH)." >&2; exit 1 ;;
  esac
}

install_system() {
  local tool
  detect_arch
  message INFO "Updating APT package lists"
  apt_get update -qq

  message INFO "Installing shared development tools and dependencies"
  apt_get install -y software-properties-common
  sudo add-apt-repository --no-update -y universe
  apt_get update -qq
  local packages
  base_packages
  apt_get install -y "${packages[@]}"
  if ! command -v python3 >/dev/null 2>&1; then
    message ERROR "System python3 is missing. Robot mode keeps the system Python unchanged." >&2
    exit 1
  fi

  prepare_sources
  if [[ "$INSTALL_PROFILE" == computer ]]; then
    install_desktop_tools
    install_ros
  fi
  for tool in "${shared_tools[@]}"; do install_shared_tool "$tool"; done
}

check_user_prerequisites() {
  local tool
  local missing=()
  for tool in curl git make gawk python3 fzf eza fd rg nvim zellij; do
    command -v "$tool" >/dev/null || missing+=("$tool")
  done
  [[ -x /usr/local/bin/tom ]] || missing+=(/usr/local/bin/tom)
  if (( ${#missing[@]} )); then
    message ERROR "Missing shared tools (${missing[*]}). Ask an admin to run --computer first." >&2
    return 1
  fi
  check_zellij_version
  check_user_paths
}

check_user_paths() {
  local config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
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
        sys.exit(f"--user requires a path inside your home directory. Check {path}")
PY
}

install_zoxide() {
  message INFO "Installing zoxide"
  curl -fsSL --retry 3 https://raw.githubusercontent.com/ajeetdsouza/zoxide/main/install.sh -o "$WORK_DIR/zoxide-install.sh"
  bash "$WORK_DIR/zoxide-install.sh" --sudo=false
}

install_blesh() {
  message INFO "Installing ble.sh"
  BLE_SRC="$WORK_DIR/blesh"
  git clone -q --recursive https://github.com/akinomyoga/ble.sh.git "$BLE_SRC"
  make -C "$BLE_SRC" install PREFIX="$HOME/.local" --quiet
  rm -rf "$BLE_SRC"
  unset BLE_SRC
}

prepare_node() {
  message INFO "Installing nvm"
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
}

install_uv() {
  curl -fsSL --retry 3 https://astral.sh/uv/install.sh -o "$WORK_DIR/uv-install.sh"
  UV_INSTALL_DIR="$HOME/.local/bin" UV_NO_MODIFY_PATH=1 sh "$WORK_DIR/uv-install.sh"
}

service_status() {
  local service=$1 state enabled
  state=$(systemctl is-active "$service" 2>/dev/null || true)
  enabled=$(systemctl is-enabled "$service" 2>/dev/null || true)
  if [[ $service == tailscaled ]]; then
    message INFO "Tailscale        ${state:-unavailable}, ${enabled:-unknown} (optional)"
  elif [[ $state == active && $enabled == enabled ]]; then
    message OK "Service          $service active, enabled"
  else
    message WARN "Service          $service ${state:-unavailable}, ${enabled:-unknown}"
    issues=1
  fi
}

ubuntu_inventory() {
  local config="${XDG_CONFIG_HOME:-$HOME/.config}" tool file package
  local files=() packages=() fcitx_packages=()
  personal=() shared=() apt_missing=() issues=0
  [[ -f "$HOME/.local/share/blesh/ble.sh" ]] || personal+=(ble.sh)
  [[ -x "$HOME/.local/bin/pynvim-python" ]] || personal+=(pynvim-python)
  if [[ ! -s "$HOME/.nvm/nvm.sh" ]]; then personal+=(nvm); fi
  for tool in zoxide uv node npm neovim-node-host tree-sitter codex claude agy; do
    type -P "$tool" >/dev/null || personal+=("$tool")
  done
  if (( ${#personal[@]} )); then
    message WARN "User tools       Missing ${personal[*]}"
  else
    message OK "User tools       Shell, Node, Python, Neovim providers, codex, claude, agy"
  fi
  for tool in "${shared_tools[@]}"; do
    if [[ $tool == tom ]]; then
      [[ -x /usr/local/bin/tom ]] || shared+=(tom)
    else
      type -P "$tool" >/dev/null || shared+=("$tool")
    fi
  done
  if [[ $INSTALL_PROFILE == user ]]; then
    for tool in curl git make gawk python3; do
      type -P "$tool" >/dev/null || shared+=("$tool")
    done
  else
    if [[ $INSTALL_PROFILE == robot ]] && ! type -P python3 >/dev/null; then
      message WARN "System python3 missing. Robot mode preserves system Python."
      issues=1
    fi
    base_packages
    packages+=(software-properties-common)
    if [[ $INSTALL_PROFILE == computer ]]; then
      input_packages
      packages+=("${fcitx_packages[@]}")
      for tool in code keyd rustdesk; do
        type -P "$tool" >/dev/null || shared+=("$tool")
      done
      if [[ $UBUNTU_CODENAME == jammy ]]; then
        packages+=(ros-humble-desktop ros-dev-tools python3-argcomplete python3-colcon-common-extensions)
      fi
    fi
    for package in "${packages[@]}"; do
      if [[ $(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true) != installed ]]; then
        apt_missing+=("$package")
      fi
    done
    if (( ${#apt_missing[@]} )); then
      message WARN "Packages         Missing ${apt_missing[*]}"
    else
      message OK "Packages         $PROFILE_LABEL dependencies"
    fi
  fi
  if (( ${#shared[@]} )); then
    message WARN "Shared tools     Missing ${shared[*]}"
    if [[ $INSTALL_PROFILE == user ]]; then
      message INFO "Shared tools require an admin. User mode never runs sudo."
      issues=1
      shared=()
    fi
  else
    message OK "Shared tools     tom, shell tools, Neovim and Zellij"
  fi

  for file in "$config"/tom/{profile,bashrc,zellij/config.kdl} \
      "$config"/nvim-tom/{init.lua,lua/config/lazy.lua,lazy-lock.json} \
      "${CODEX_HOME:-$HOME/.codex}/config.toml"; do
    [[ -f $file ]] || files+=("${file#"$HOME"/}")
  done
  if [[ -f $config/tom/profile ]] && ! grep -qxE '(computer|robot)' "$config/tom/profile"; then
    files+=(tom/profile)
  fi
  if [[ -f $config/tom/bashrc ]] && ! bash -n "$config/tom/bashrc" 2>/dev/null; then
    files+=(tom/bashrc)
  fi
  if ! grep -Fqx '# >>> tom auto-start >>>' "$HOME/.bashrc" 2>/dev/null; then files+=(tom-auto-start); fi
  if ! autolock_valid "$config/tom/zellij/plugins/zellij-autolock-0.3.0.wasm"; then
    files+=(zellij-autolock.wasm)
  fi
  if [[ -f $config/tom/zellij/config.kdl ]] && ! grep -Fq 'autolock location="file:' "$config/tom/zellij/config.kdl"; then
    files+=(tom/zellij/config.kdl)
  fi
  if [[ $INSTALL_PROFILE == computer ]]; then
    [[ -f /etc/keyd/default.conf ]] || files+=(/etc/keyd/default.conf)
    [[ -f "$config/fcitx5/profile" ]] || files+=(fcitx5/profile)
  fi
  if (( ${#files[@]} )); then
    message WARN "Config           Missing or invalid ${files[*]}"
    issues=1
  else
    message OK "Config           tom, Bash, LazyVim, Zellij and Codex"
  fi
  if [[ $INSTALL_PROFILE == computer ]]; then
    service_status keyd
    service_status rustdesk
  fi
  if [[ $INSTALL_PROFILE != user ]]; then
    if systemctl is-active --quiet ssh.service 2>/dev/null || systemctl is-active --quiet ssh.socket 2>/dev/null; then
      message OK "SSH              Active"
    else
      message INFO "SSH              Inactive or unavailable"
    fi
    if type -P tailscale >/dev/null; then service_status tailscaled
    else message INFO "Tailscale        Not installed (optional)"; fi
  fi
}

install_missing_tools() {
  local tool
  if (( ${#shared[@]} + ${#apt_missing[@]} )); then
    detect_arch
    if (( ${#apt_missing[@]} )); then
      apt_get update -qq
      apt_get install --no-remove --no-upgrade -y "${apt_missing[@]}"
    fi
    for tool in ${shared[@]+"${shared[@]}"}; do
      # A dependency may already have supplied the tool.
      if [[ $tool != tom ]] && type -P "$tool" >/dev/null; then continue; fi
      if [[ -e /usr/local/bin/$tool || -L /usr/local/bin/$tool ]]; then
        message WARN "Keeping existing /usr/local/bin/$tool. Check permissions and PATH." >&2
        continue
      fi
      case "$tool" in
        code|eza) apt_get install --no-remove --no-upgrade -y "$tool" ;;
        keyd) install_keyd ;;
        rustdesk) install_rustdesk_package ;;
        tom) prepare_sources; install_shared_tool tom ;;
        *) install_shared_tool "$tool" ;;
      esac
    done
  fi
  if (( ${#personal[@]} )); then
    check_user_paths
    umask 077
    mkdir -p "$HOME/.local/bin"
    unset NPM_CONFIG_PREFIX npm_config_prefix
    if [[ " ${personal[*]} " =~ [[:space:]](nvm|node|npm)[[:space:]] ]]; then prepare_node; fi
    export npm_config_prefix="$HOME/.local"
    for tool in "${personal[@]}"; do
      case "$tool" in
        ble.sh) install_blesh ;;
        zoxide) install_zoxide ;;
        uv) install_uv ;;
        pynvim-python) UV_TOOL_BIN_DIR="$HOME/.local/bin" uv tool install --managed-python --python 3.12 'pynvim>=0.6.0' ;;
        neovim-node-host) npm install --global neovim ;;
        tree-sitter) npm install --global tree-sitter-cli ;;
        codex) npm install --global @openai/codex@latest ;;
        claude) install_claude_code ;;
        agy) install_agy ;;
      esac
    done
  fi
}

ubuntu_check() {
  local dir prompt
  # SSH may not have loaded nvm. Inspect existing binaries without sourcing shell startup files.
  for dir in "$HOME"/.nvm/versions/node/*/bin; do
    if [[ -x $dir/node ]]; then PATH="$PATH:$dir"; fi
  done
  ubuntu_inventory
  if (( ${#personal[@]} + ${#shared[@]} + ${#apt_missing[@]} )); then
    prompt='Install missing user tools only?'
    if (( ${#shared[@]} + ${#apt_missing[@]} )); then
      message INFO "System packages may start their own services. Tailscale stays unchanged."
      prompt='Install missing tools and packages (requires sudo)?'
    fi
    if ! confirm "$prompt"; then message INFO "No changes made."; return 1; fi
    WORK_DIR=$(mktemp -d)
    trap 'rm -rf "$WORK_DIR"' EXIT
    if [[ $INSTALL_PROFILE == robot ]]; then clear_proxy_environment; fi
    install_missing_tools
    message INFO "Checking again"
    ubuntu_inventory
  fi
  (( ${#personal[@]} + ${#shared[@]} + ${#apt_missing[@]} == 0 && issues == 0 ))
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
  message ERROR "This installer requires Ubuntu." >&2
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
  message ERROR "This installer requires Ubuntu." >&2
  exit 1
fi
if [[ $EUID -eq 0 ]]; then
  message ERROR "Run as the target user without sudo." >&2
  exit 1
fi

export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
if (( CHECK_ONLY )); then
  ubuntu_check
  exit 0
fi

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

if [[ "$INSTALL_PROFILE" == user ]]; then
  message INFO "Checking shared tools and user directories"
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
  install_zoxide
fi

install_blesh
prepare_node
if [[ "$INSTALL_PROFILE" == user ]]; then
  # 限定這次安裝的 npm 全域套件位置，避免沿用系統 prefix。
  export npm_config_prefix="$HOME/.local"
fi

message INFO "Configuring uv and Neovim providers"
(
  set -euo pipefail

  WORK_DIR=$(mktemp -d)
  trap 'rm -rf "$WORK_DIR"' EXIT
  export PATH="$HOME/.local/bin:$PATH"
  export UV_TOOL_BIN_DIR="$HOME/.local/bin"

  if ! command -v uv >/dev/null 2>&1; then
    install_uv
  fi

  message INFO "Installing Python 3.12 and pynvim"
  # uv 管理的 Python 僅供個人工具使用，保留 Ubuntu／機器人的系統 python3。
  uv python install 3.12
  if [[ ! -x "$HOME/.local/bin/pynvim-python" ]]; then
    uv tool install --managed-python --python 3.12 'pynvim>=0.6.0'
  fi
  if ! "$HOME/.local/bin/pynvim-python" -c 'import pynvim, sys; assert sys.version_info[:2] == (3, 12)'; then
    message ERROR "Check ~/.local/bin/pynvim-python. Neovim needs Python 3.12 and pynvim." >&2
    exit 1
  fi

  message INFO "Installing the Node.js provider and tree-sitter"
  npm install --global neovim
  # LazyVim / nvim-treesitter 編譯 parser 使用。
  npm install --global tree-sitter-cli

  message INFO "Verifying Neovim Python and Node.js providers"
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

message INFO "Configuring tom, Bash, LazyVim and Zellij"
install_personal_environment

message INFO "Setting up Codex CLI        (codex)"
install_codex

claude_failed=0
agy_failed=0
message INFO "Setting up Claude Code      (claude)"
if ! install_claude_code; then
  claude_failed=1
  message ERROR "Claude Code installation or version check failed." >&2
fi

message INFO "Setting up Antigravity CLI  (agy)"
if ! install_agy; then
  agy_failed=1
  message ERROR "Antigravity CLI installation or version check failed." >&2
fi

if [[ "$INSTALL_PROFILE" != user ]]; then
  configure_tailscale
fi

printf '\n'
if (( claude_failed || agy_failed )); then
  message WARN "Ubuntu / $PROFILE_LABEL  Some tools need a retry." >&2
else
  message OK "Ubuntu / $PROFILE_LABEL  Setup complete."
fi
printf '\n'
shortcut tom    'Start your personal Bash shell'
shortcut exit   'Return to the original shell'
shortcut nvim   'Open LazyVim'
shortcut zellij 'Start a terminal session'
printf '\n'
message INFO "Set TOM_AUTO_START=1 in ~/.bashrc for local terminals. SSH stays manual."
if [[ "$INSTALL_PROFILE" == computer ]]; then
  message INFO "Sign out and back in to activate Fcitx5."
fi
if (( claude_failed )); then
  message INFO "Retry Claude Code with the following command" >&2
  printf '%s\n' 'npm install --global --prefix ~/.local --include=optional @anthropic-ai/claude-code@latest' >&2
fi
if (( agy_failed )); then
  message WARN "Check your network and PATH. If agy is missing, install it without sudo" >&2
  printf '%s\n' 'bash <(curl -fsSL https://antigravity.google/cli/install.sh)' 'agy --version' >&2
fi
if (( claude_failed || agy_failed )); then exit 1; fi
