# dotfiles

兩台 Mac 用 chezmoi 共用個人配置。Ubuntu 電腦與機器人沿用各自的安裝模式。

## 安裝

在專案根目錄，以一般使用者執行，依平台擇一：

```bash
bash mac/install.sh                 # macOS
bash ubuntu/install.sh --computer   # 新電腦，系統及目前帳戶
bash ubuntu/install.sh --robot      # 新機器人，系統及目前帳戶
bash ubuntu/install.sh --user       # 已配置的電腦，只安裝目前帳戶，免 sudo
```

支援 Ubuntu 22.04、24.04、26.04 LTS（amd64／arm64）。三種模式都需要網路，只有完整安裝需要 `sudo`。省略參數時可互動選擇，按 Enter 預設選電腦。

也可直接執行 GitHub `main` 上的版本：

```bash
# macOS
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/mac/install.sh)

# Ubuntu，互動選擇安裝模式
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/ubuntu/install.sh)

# Ubuntu，登入新帳戶後執行
bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/ubuntu/install.sh) --user
```

**已配置的 Ubuntu 電腦**　現有帳戶可繼續使用，無需重裝。新增帳戶時，登入該帳戶執行 `--user`，完成後輸入 `tom`。安裝器沿用共用的 `/usr/local/bin/tom`、fzf、eza、Neovim 和 Zellij 等工具，缺少必要工具時會列出清單並停止。個人設定和工具目錄須位於該帳戶的家目錄內。

`--user` 會設定 Bash、ble.sh、zoxide、LazyVim、Zellij、nvm、uv Python 3.12、Neovim providers 和下表的三個 AI 工具。npm 套件安裝在 `~/.local`。各帳戶自行登入，沿用系統現有的桌面、服務與網路設定。

Ubuntu 選單會隨終端寬度調整。要用純文字顯示，可執行 `NO_COLOR=1 bash ubuntu/install.sh`。

`--computer` 和 `--robot` 執行 APT 時，遇到套件鎖佔用會每 5 秒重試，單次操作最多等待 300 秒。逾時請待其他更新完成後重跑，不要刪除鎖檔。其他錯誤會直接回報。`--user` 不執行 APT。

| Ubuntu 完整安裝內容 | 電腦 | 機器人 |
| --- | --- | --- |
| tom、ble.sh、fzf、eza、zoxide、Zellij、LazyVim | ✓ | ✓ |
| Codex CLI、Claude Code、Antigravity CLI（`agy`） | ✓ | ✓ |
| Git／C/C++ 工具、nvm、uv Python 3.12／Neovim provider | ✓ | ✓ |
| 系統 Python／OpenCV 開發套件、VS Code、Fcitx5 拼音 | ✓ | 不安裝 |
| RustDesk | 安裝、背景執行並開機自啟 | 不安裝 |
| ROS 2 Humble | 僅 22.04 | 不安裝／不自動載入 |
| keyd | 安裝、套用映射並開機自啟 | 不安裝 |

機器人保留系統 Python、ROS 及廠商設定，個人工具使用 uv 的獨立環境。Ubuntu 以 npm 安裝 Claude Code，並用 Google 官方安裝器驗證及部署 `agy` 到 `~/.local/bin`。兩者安裝失敗時會顯示重試提示並傳回非零狀態。

## Mac 配置與更新

新 Mac 執行上方的一鍵指令。安裝器會準備 Homebrew、chezmoi、Brewfile 軟件、nvm、uv Python 3.12 和 Neovim providers，並沿用已有的 Python 選擇。完整安裝最後可選擇是否啟用 Tailscale。Codex、Claude Code 和 Antigravity CLI 在每台 Mac 各自登入。

| 配置 | 共用內容 | 每台 Mac 自行保存 |
| --- | --- | --- |
| Zsh、Starship、Ghostty | Shell、提示符、字體及快捷鍵 | 主機與角色的 Zsh 補充檔 |
| Zellij、Neovim | 快捷鍵、autolock、LazyVim 插件與補全，首次安裝的版本鎖 | 工作階段、快取、後續插件鎖定及其他自訂 Lua 檔 |
| Git | delta 顯示偏好、macOS 和編輯器暫存檔、AI 工具的本機資料忽略規則 | 自訂忽略規則、`~/.gitconfig` 的身分、簽署與憑證設定 |
| Codex、Claude Code | 首次建立 Codex 主題及 Claude 回覆偏好 | 已有設定、插件快捷鍵、權限、專案信任、登入與歷史 |

`.chezmoiroot` 指向 `home/`。從 checkout 安裝會沿用這份 checkout；下載入口在新機 clone 到 `~/.local/share/chezmoi`，之後只快轉乾淨的 `main`。以下指令在 checkout 根目錄執行：

```bash
git pull --ff-only                 # 更新來源
bash mac/install.sh --preview     # 初始化管理工具、顯示會變更的路徑
chezmoi diff --include=files      # 檢查實際內容差異
bash mac/install.sh --config-only # 驗證、備份、套用配置
chezmoi verify --include=files    # 離開碼 0 表示檔案一致
```

**Git 忽略規則**　每台 Mac 首次更新用上面的 `--config-only`。若 `~/.gitconfig` 指向只含 `.DS_Store` 的 `~/.gitignore_global`，安裝器會備份後切換到 `~/.config/git/ignore`，驗證生效後才移除舊檔。其他自訂來源留在原處。之後用 `chezmoi diff` 和 `chezmoi apply` 即可補齊規則。

全域規則保留現有註解和自訂內容，排除 Codex、Claude Code、Qoder 和 Antigravity CLI（`agy`）的本機資料。專案的 `AGENTS.md`、`GEMINI.md`、`.agents/skills/` 和 `.agents/rules/` 仍可提交。忽略規則不會取消已追蹤的檔案。

遇到已存在且內容不同的檔案，首次接管會逐項詢問；非互動模式遇到現存檔案的差異就先停止。可用 `chezmoi merge ~/.zshrc` 合併本機和來源內容，再預覽。安裝器遇到符號連結會列出路徑供核對。自訂 `XDG_CONFIG_HOME`、`ZDOTDIR`、`CODEX_HOME` 或 `CLAUDE_CONFIG_DIR` 時，先用 `chezmoi managed` 檢視適用目標。自訂 Zellij 目錄可繼續使用獨立入口。

模板按作業系統及 CPU 選路徑。裝置類型初次依內置電池設成 `laptop` 或 `desktop`，可用 `chezmoi edit-config` 修改本機的 `data.deviceType`。需要個別設定時，在 `~/.config/dotfiles/roles/<裝置類型>.zsh` 或 `~/.config/dotfiles/hosts/<主機名>.zsh` 加入內容。主機名用 `chezmoi execute-template '{{ .chezmoi.hostname }}'` 查詢。

**回滾。** 安裝器在 `~/.local/state/dotfiles-backups/apply-*/` 存下這次改動前的檔案；自訂 `XDG_STATE_HOME` 時會跟隨該路徑。舉例，將安裝器印出的備份目錄設為 `backup` 後，執行 `cp -p "$backup/files/.zshrc" ~/.zshrc` 即可還原該檔。`new-files.txt` 列出原先不存在的目標，依實際套用結果逐項核對。要讓共用版本也回退，在 Git 還原對應來源變更後重新預覽及套用。

**系統偏好。** `bash mac/defaults.sh --check` 可查閱顯示副檔名、Finder 路徑列及 Dock 自動隱藏。用 `--apply` 套用，或在完整安裝加上 `--defaults`。用 `bash mac/defaults.sh --restore 備份檔` 還原這次調整的鍵。第二台 Mac 啟用「遠端登入」後，可透過 `ssh -t 使用者@新Mac` 登入，再執行同一條 Mac 安裝指令。

公開倉庫只收錄逐檔審查過的配置。SSH 金鑰、Keychain、API key、Tailscale 身份、`~/.codex/auth.json` 和本機覆寫都由各裝置保管。Git commit 和 push 由使用者明確執行。

## Ubuntu 日常使用

```bash
tom       # 進入個人 Bash
nvim      # 個人 LazyVim
zellij    # 個人 Zellij
codex     # 首次使用依提示登入
claude    # Claude Code，首次使用依提示登入
agy       # Google Antigravity CLI
exit      # 返回原本 Shell
```

預設手動執行 `tom`。安裝器會備份原本的 `~/.bashrc`，保留內容並在末尾追加自動進入開關；重跑不重複追加，也不重設你的選擇。編輯 `~/.bashrc` 中這一行，重新開啟終端生效：

```bash
TOM_AUTO_START=0  # 0：手動啟用；1：本機終端自動進入 tom
```

電腦和機器人都支援此開關，SSH、非互動腳本及已在 `tom` 內的 Shell 不會自動進入。若先前手動加入過自動啟動 `tom` 的段落，請移除該段，只保留安裝器加入的開關段落。

`exit` 返回原本 Shell；即使開啟自動進入，也不會立即再次啟動 `tom`。套件、輸入法、keyd 及 Tailscale 獨立運作。在 Zellij 內 `exit` 只關閉窗格，離開 Zellij 後再退出個人 Shell。

個人設定位於 `~/.config/tom/`，Neovim 位於 `~/.config/nvim-tom/`（支援自訂 XDG 目錄）。原有 Bash、Neovim、Zellij 及 Codex 設定會保留。

電腦和機器人的 `tom` 都先載入原本 `~/.bashrc`，再套用 `~/.config/tom/bashrc` 的個人設定。提示符保留原本顏色與格式，只在前面加上 `[tom]` 標記，`exit` 後回到原本提示符。原有 ROS 設定、alias 及函式會保留，同名項目以 `tom` 為準。原本的啟動指令會再執行一次；機器人仍會清除代理環境變數。

`tom` 保留原本 PATH 的順序，沿用 Python 虛擬環境／Conda 和目前 Node／nvm，不強制切換最新 Node；尚無 Node 時才使用 nvm 的 `default`。已有 ROS／工作空間時不再載入 Humble；只有電腦模式在未載入 ROS 時補上已安裝的 Humble。原本 `.bashrc` 自己的環境切換指令仍會執行。

命令歷史預設共用 `~/.bash_history`，也會沿用已匯出或原本 `~/.bashrc` 設定的 `HISTFILE`。進入前可執行 `history -a; tom`，讓尚未存檔的命令也能讀取；另一個已開啟的 Bash 可用 `history -a; history -n` 同步。

`tom` 內使用個人歷史規則，`exit` 後回到原本 Bash 的規則；已寫入共用歷史檔的紀錄仍會保留。

重新執行安裝器可更新設定，完成後重新進入 `tom` 生效。

Zellij 的 autolock 固定使用 [0.3.0](https://github.com/fresh2dev/zellij-autolock/releases/tag/0.3.0)，需要 Zellij ≥ 0.45。Mac、Ubuntu 及獨立 Zellij 安裝器會先驗證 WebAssembly 標頭與 SHA-256，再存入各自設定目錄的 `plugins/`；設定使用本機路徑，啟動時不再下載。重跑會沿用驗證通過的檔案；下載錯誤或收到 HTML 時保留原設定。更新後請開新 session，首次載入依畫面允許外掛所需權限。

電腦安裝 Fcitx5 後，**登出圖形桌面再登入**；`Ctrl+Space` 切換輸入法，`fcitx5-configtool` 管理拼音。keyd 會備份並部署 [default.conf](ubuntu/keyd/default.conf)，立即啟用並設定開機自啟；按住 `Tab` 配合 `h/j/k/l` 輸入方向鍵，單按仍是 Tab。

RustDesk 僅在電腦模式安裝，使用[官方 `.deb`](https://rustdesk.com/docs/en/client/linux/)，自動選擇 amd64／arm64。首次安裝下載最新穩定版；重跑保留既有版本及設定，並確保背景服務已啟用、開機自啟。關閉視窗或退出 `tom` 不會停止服務。

```bash
rustdesk                                  # 開啟介面，查看 ID 及設定連線權限
systemctl status rustdesk.service          # 查看背景服務
sudo systemctl disable --now rustdesk.service  # 停止並取消開機自啟
sudo systemctl enable --now rustdesk.service   # 啟動並恢復開機自啟
```

背景服務不代表所有桌面都能無人值守連線；Wayland 可能需要本機授權，遠端登入畫面的限制見[官方說明](https://rustdesk.com/docs/en/client/linux/#login-screen)。

## Tailscale

Mac 完整安裝會詢問是否啟用 Tailscale，按 Enter 略過。啟用後會再詢問是否使用 Hetzner（`100.78.131.72`）作為出口節點。輸入 `y` 會同時允許存取本地 LAN，按 Enter 則保留目前的出口及 LAN 設定。`bash mac/install.sh --tailscale` 跳過第一問。非互動執行時，只有明確加上 `--tailscale` 才會啟用連線，並沿用目前出口。

Ubuntu 的 `--computer` 和 `--robot` 最後會詢問是否啟用 Tailscale，預設否。選擇啟用後，兩種模式都會啟動背景服務、設定開機自啟，並檢查服務狀態。`--user` 會略過這一步。

- **電腦**：另外詢問是否選用 **`hetzner`（`100.78.131.72`）** 作為 exit node，預設否。選用時允許存取本地 LAN；不選則保留現有出口設定。
- **機器人**：只作遠端連線，不提供出口節點選項。新裝及重跑都清除既有 exit node，設定 `--accept-dns=false`、`--accept-routes=false`，上網沿用原有網路出口與 DNS。保留登入身份及其他未指定的偏好，不使用 `proxy_on` 或 Mac 代理。

機器人曾出現訂製核心缺少策略路由／`connmark` 支援，選用出口節點後無法上網的情況；因此機器人模式固定不使用出口節點。這個安裝設定不會修補核心相容問題，也不代表已驗證 ROS／DDS 或模型性能。

已安裝及登入的機器人，可只套用網絡設定，不必重跑完整安裝：

```bash
sudo systemctl start tailscaled
sudo tailscale set --exit-node= --exit-node-allow-lan-access=false --accept-dns=false --accept-routes=false
sudo tailscale up
sudo systemctl enable tailscaled
tailscale status
```

`--exit-node-allow-lan-access=false` 只與使用出口節點時的 LAN 行為有關；沒有出口節點時不會封鎖本地 LAN。設定會保存，重開機後不必重設；機器人仍需連上有互聯網的網路，才能供外部遠端連線。每台機器人須各自登入 Tailscale，不要複製其他機器人的 Tailscale 狀態檔。

臨時停止背景服務，或恢復運行：

```bash
sudo systemctl stop tailscaled           # 停止本次服務，下次開機仍會自啟
sudo systemctl start tailscaled          # 恢復服務
sudo systemctl disable --now tailscaled  # 停止並取消開機自啟
```

停止服務會中斷經 Tailscale 建立的連線。若使用過 `sudo tailscale down`，重新啟動服務後還需執行 `sudo tailscale up`；`tom`／`exit` 不會切換 Tailscale。

以下出口節點切換只適用於**電腦**：

```bash
# 關閉 exit node，恢復使用本機網路出口
sudo tailscale set --exit-node= --exit-node-allow-lan-access=false

# 開啟 Hetzner exit node，並保留本地 LAN 存取
sudo tailscale set --exit-node=hetzner --exit-node-allow-lan-access=true
```

建議在 Mac 上使用 Codex，現場透過網線 SSH、遠端透過各台機器人的 Tailscale IP 開發；需要機器人環境的編譯及測試仍在機器人執行。首次啟用開機自啟後，應檢查上網、網線／Tailscale SSH 及原有機器人功能；執行模型或控制程式時避免大量遠端傳輸。

## 清理備份

```bash
bash scripts/clean-backups.sh --all --dry-run   # 完整預覽，不刪除
bash scripts/clean-backups.sh --all             # 清理全部可辨識的安裝備份
bash scripts/clean-backups.sh --all --user      # 只清理目前帳戶，免 sudo
bash scripts/clean-backups.sh --chezmoi         # 只清理配置套用備份，包含 Git 遷移
```

各模式都可加 `--dry-run`。預設清理一般設定備份，`--all` 另包含 chezmoi、macOS 偏好和舊主機名還原資料。完整清理會失去這些還原點。加上 `--user` 可略過共用的 keyd 和 tinyproxy。清理器保留現用設定、無法辨識的目錄和標記為進行中的備份。

## 安裝流程檢查

```bash
bash -n ubuntu/install.sh
python3 -m unittest discover -s tests -v
```

測試需安裝 chezmoi，Mac 測試另需 Zellij ≥ 0.45。臨時家目錄測試涵蓋 Mac 安裝與衝突、Ubuntu 多帳戶隔離、Tailscale 模式選擇與失敗處理、Zellij 外掛驗證及備份。桌面遠端連線、開機服務與機器人 ROS／DDS 需要實機驗證。
