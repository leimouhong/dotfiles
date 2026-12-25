# 維護 dotfiles

- Mac 的 chezmoi 來源為 `home/`，由 `.chezmoiroot` 指定。套件放在 `mac/Brewfile`，系統偏好放在 `mac/defaults.sh`。本機及 GitHub 下載入口共用 `mac/install.sh`。
- Ubuntu 共用 `ubuntu/install.sh`。`--computer` 和 `--robot` 安裝系統及個人環境，`--user` 只安裝目前帳戶，禁止提權、寫入共用目錄或設定服務。修改共用的 `zellij/config.kdl` 或 `ubuntu/nvim/config/` 時，同時驗證 Mac 和 Ubuntu。維持機器人的 ROS、系統 Python 和 Tailscale 路由策略。
- 新增管理項目前，比對本機與來源，逐檔挑選可公開內容。Codex 和 Claude 只從允許的偏好建立新設定。現有的混合設定、認證、歷史、SSH、Keychain、Tailscale 身份和主機補充檔保留在本機。
- 使用臨時 HOME 測試。核對 `chezmoi managed`、`chezmoi diff --include=files`、首次套用及重跑結果。實機套用前預覽及備份，保留使用者的軟件和現有工作階段。
- 執行 `python3 -m unittest discover -s tests -v` 和 `shellcheck mac/install.sh mac/defaults.sh`。發布前以 `git diff --cached --check` 和 `gitleaks dir --redact .` 檢查待提交檔案，取得使用者確認後推送。
