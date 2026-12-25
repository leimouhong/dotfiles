# dotfiles

[檢查與補裝](#檢查與補裝) · [安裝](#安裝) · [Mac 更新](#mac-更新) · [Ubuntu 使用](#ubuntu-使用) · [Tailscale](#tailscale) · [清理備份](#清理備份)

## 檢查與補裝

已安裝的機器無需重裝。Ubuntu 可在[安裝選單](#安裝)輸入 **4** 或 `check`，也可用以下指令直接檢查。

```bash
# Mac
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/mac/install.sh) --check

# Ubuntu 電腦或機器人
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/ubuntu/install.sh) --check
```

列出缺少的工具、主要配置及服務狀態。輸入 **y** 才補裝缺少的工具和套件，完成後再檢查。按 Enter 或非互動執行只檢查。保留既有配置與 Tailscale 設定。服務狀態只提示，新裝的系統套件可能自行啟動服務。

Ubuntu 依 `tom` 記錄判斷設備，無記錄時只檢查目前帳戶。可在指令末尾加 `--computer` 或 `--robot` 指定設備，或加 `--user` 限定個人補裝（免 sudo）。仍有缺漏時回傳非零狀態。

## 安裝

在目標裝置用一般帳戶執行，選一條即可。已安裝的帳戶無需重裝。

**新 Mac**　安裝 Homebrew、[Brewfile](mac/Brewfile) 軟件及 chezmoi 配置。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/mac/install.sh)
```

**Ubuntu 電腦或機器人**　支援 22.04、24.04、26.04 LTS（amd64／arm64）。按 Enter 預設選電腦，輸入 **4** 檢查現有環境。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/ubuntu/install.sh)
```

| 選項 | 功能 | 權限 |
| --- | --- | --- |
| 1 電腦 `--computer` | 系統、桌面工具及個人環境 | 需 sudo |
| 2 機器人 `--robot` | 共用工具及個人環境，保留原有 ROS、系統 Python 和硬體設定 | 需 sudo |
| 3 新帳戶 `--user` | 只設定目前帳戶，沿用共用工具及網路設定 | 免 sudo |
| 4 檢查與補裝 `--check` | 先列出缺漏，輸入 `y` 才補裝 | 檢查免 sudo，補裝系統套件需 sudo |

**Ubuntu 新帳戶**　電腦已完成安裝時，登入新帳戶後直接執行。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/ubuntu/install.sh) --user
```

已有倉庫時，在根目錄執行 `bash mac/install.sh` 或 `bash ubuntu/install.sh`。Ubuntu 可在指令末尾加上表中的參數，跳過選單。

## Mac 更新

在要接收更新的 Mac 上，先取得 GitHub 最新版本並查看差異。

```bash
chezmoi git -- pull --ff-only
chezmoi diff
```

| 確認差異後，選一種方式 | 指令 |
| --- | --- |
| 直接套用 | `chezmoi apply` |
| 先備份再套用，首次遷移 Git 忽略規則也用此方式 | 在倉庫根目錄執行 `bash mac/install.sh --config-only` |

用 `chezmoi verify` 檢查結果。共用配置在 [home/](home/)，Mac 專屬設定放在 `~/.config/dotfiles/hosts/<主機名>.zsh`。SSH 私鑰、登入資料及 Tailscale 身分留在各機。

## Ubuntu 使用

輸入 **`tom`** 進入個人 Bash，看到 `[tom]` 後可用 `nvim` 開啟 LazyVim，或用 `zellij` 開啟工作階段。輸入 **`exit`** 返回原本的 Shell。在 Zellij 內，`exit` 只關閉目前窗格。

`tom` 會載入原本的 `~/.bashrc` 並共用命令歷史。要讓本機終端自動進入，將 `~/.bashrc` 的 `TOM_AUTO_START=0` 改為 `1`。SSH 登入仍須手動執行 `tom`。

- **個人工具**　ble.sh、fzf、eza、zoxide、nvm、uv、Codex（`codex`）、Claude Code（`claude`）、Antigravity CLI（`agy`）。
- **電腦專用**　VS Code、OpenCV、Fcitx5 拼音、keyd、RustDesk 和 ROS 2 Humble（僅 22.04）。keyd 和 RustDesk 開機自啟。登出再登入後按 `Ctrl+Space` 切換輸入法。
- **APT 鎖定**　每 5 秒重試，最多等待 5 分鐘。逾時請待其他更新完成後重跑，勿刪除鎖檔。

## Tailscale

完整安裝最後會詢問是否啟用，按 Enter 保留現況。`--user` 跳過網路設定。

| 裝置 | 選擇啟用後 |
| --- | --- |
| Mac、Ubuntu 電腦 | 可選 Hetzner 作為出口並允許本地 LAN 存取。略過則沿用原出口。 |
| Ubuntu 機器人 | 僅供遠端連線，清除出口節點，不接受 Tailscale DNS 和子網路由。 |

Ubuntu 啟用 Tailscale 後，服務會隨開機啟動。每台裝置須各自登入，可用 `tailscale status` 查看連線。

## 清理備份

以下範例會檢查全部備份。**只清理自己的帳戶**時，兩條指令都在末尾加上 `--user`。

**1. 預覽**　列出可清理的備份，不會刪除檔案。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/scripts/clean-backups.sh) --all --dry-run
```

**2. 確認後刪除**　會移除列出的還原點，保留現用設定。共用備份可能需要 `sudo`。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/scripts/clean-backups.sh) --all
```

| 參數 | 清理範圍 |
| --- | --- |
| `--all` | 個人及共用備份，含 Mac 配置、系統偏好及舊主機名備份 |
| `--all --user` | 只清理目前帳戶，略過 keyd 和 tinyproxy，免 sudo |
| `--chezmoi` | 只清理 Mac 配置套用備份，含 Git 遷移備份 |

已有倉庫時，在根目錄執行 `bash scripts/clean-backups.sh --all --dry-run` 預覽，確認後移除 `--dry-run` 再執行。
