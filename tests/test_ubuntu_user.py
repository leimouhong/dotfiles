"""Run the Ubuntu installer with disposable accounts and offline package fixtures."""

import hashlib
from pathlib import Path
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import unittest

ROOT = Path(__file__).resolve().parents[1]
WASM = b"\x00asm\x01\x00\x00\x00"
PLUGIN_SHA = "217e071b785981efda480b279d1a98e86da21971cf0bc7edd45f8b7c6359ab02"


class UbuntuUserTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.repo = self.root / "checkout"
        self.tools = self.root / "bin"
        self.tools.mkdir()
        self.account = self.root / "new user"
        self.account.mkdir()
        self.log = self.root / "calls"
        for name in ("ubuntu", "zellij"):
            shutil.copytree(ROOT / name, self.repo / name)
        self.script = self.repo / "ubuntu/install.sh"
        # Substitute the Ubuntu filesystem and plugin digest in the disposable checkout.
        release = self.root / "os-release"
        release.write_text("ID=ubuntu\nVERSION_CODENAME=noble\n")
        source = self.script.read_text().replace("/etc/os-release", str(release))
        source = source.replace("/usr/local/bin", str(self.tools))
        self.script.write_text(source.replace(PLUGIN_SHA, hashlib.sha256(WASM).hexdigest()))
        shutil.copy2(ROOT / "ubuntu/tom", self.tools / "tom")
        (self.tools / "python3").symlink_to(sys.executable)
        self.env = dict(HOME=str(self.account), PATH=f"{self.tools}:/usr/bin:/bin",
                        FIXTURE=str(self.repo), LOG=str(self.log), TMPDIR=str(self.root))
        for name in ("sudo", "apt", "apt-get", "systemctl", "tailscale", "im-config", "pipx"):
            self.stub(name, "exit 91")
        for name in ("gawk", "eza", "fd", "rg", "fzf"):
            self.stub(name, "exit 0")
        self.stub("uname", "echo Linux")
        self.stub("dpkg", "echo amd64")
        self.stub("zellij", 'echo "zellij 0.45.1"')
        self.stub("nvim", '[[ "$1" == --headless ]]')
        self.stub("git", r'''
case "$*" in
  *leimouhong/dotfiles.git*) cp -R "$FIXTURE" "${!#}" ;;
  *akinomyoga/ble.sh.git*) mkdir "${!#}" ;;
  *) exit 92 ;;
esac''')
        self.stub("make", r'''
[[ "$4" == "PREFIX=$HOME/.local" ]]
mkdir -p "$HOME/.local/share/blesh"
touch "$HOME/.local/share/blesh/ble.sh"''')
        self.stub("curl", r'''
out="${!#}"
case "$out" in
  */main/ubuntu/install.sh) cat "$FIXTURE/ubuntu/install.sh" ;;
  */.agy.*/install.sh)
    if [[ ${TEST_AGY:-} == html ]]; then
      echo '<html>unavailable</html>' > "$out"
      exit 0
    fi
    cat > "$out" <<'INSTALL'
#!/bin/bash
set -eu
[[ "$1" == --dir ]]
mkdir -p "$2"
echo "bootstrap init" >> "$HOME/.bashrc"
printf '#!/bin/bash\n[[ "$1" == --version ]] && echo 1.6.4\n' > "$2/agy"
chmod +x "$2/agy"
INSTALL
    ;;
  */zoxide-install.sh) echo '[[ "$1" == --sudo=false ]]' > "$out" ;;
  */nvm-install.sh) echo 'echo "nvm() { return 0; }" > "$NVM_DIR/nvm.sh"' > "$out" ;;
  */*.wasm) printf '\000asm\001\000\000\000' > "$out" ;;
  *) exit 93 ;;
esac''')
        self.stub("uv", r'''
case "$1 $2" in
  "python install") ;;
  "tool install")
    ln -s /usr/bin/true "$UV_TOOL_BIN_DIR/pynvim-python"
    ;;
  *) exit 94 ;;
esac''')
        self.stub("npm", r'''
[[ "$npm_config_prefix" == "$HOME/.local" ]]
case "${!#}" in
  @openai/codex@latest) name=codex ;;
  @anthropic-ai/claude-code@latest) name=claude ;;
  neovim|tree-sitter-cli) exit 0 ;;
  *) exit 95 ;;
esac
printf '#!/bin/bash\nexit 0\n' > "$HOME/.local/bin/$name"
chmod +x "$HOME/.local/bin/$name"''')

    def stub(self, name, script):
        binary = self.tools / name
        binary.write_text('#!/bin/bash\nset -eu\necho "${0##*/} $*" >> "$LOG"\n' + script + "\n")
        binary.chmod(0o755)

    def install(self, *args, ok=True, **options):
        result = subprocess.run(["bash", str(self.script), *args], cwd=self.root, env=self.env,
                                capture_output=True, text=True, timeout=15, **options)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        return result

    def test_new_account_and_repeat(self):
        original = self.account / ".bashrc"
        original.write_text("export MY_LOCAL_SETTING=1\n")
        config = self.account / ".config"
        for relative in ("nvim/init.lua", "zellij/config.kdl", "../.codex/config.toml"):
            path = config / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("keep\n")
        self.install("--user")
        self.assertEqual((config / "tom/profile").read_text(), "computer\n")
        self.assertIn(f'default_shell "{self.tools}/tom"', (config / "tom/zellij/config.kdl").read_text())
        self.assertTrue((config / "nvim-tom/init.lua").exists())
        for name in ("codex", "claude", "agy"):
            self.assertTrue((self.account / ".local/bin" / name).exists())
        original.write_text(original.read_text().replace("TOM_AUTO_START=0", "TOM_AUTO_START=1"))
        self.install("--user")
        self.assertIn("TOM_AUTO_START=1", original.read_text())
        self.assertEqual(original.read_text().count("# >>> tom auto-start >>>"), 1)
        self.assertNotIn("bootstrap init", original.read_text())
        self.assertEqual(self.log.read_text().count("antigravity.google/cli/install.sh"), 1)
        self.assertFalse(list((self.account / ".local/bin").glob(".agy.*")))
        self.assertEqual(len(list(self.account.glob(".bashrc.backup.*"))), 1)
        self.assertFalse(list(config.glob("nvim-tom.backup.*")))
        for relative in ("nvim/init.lua", "zellij/config.kdl", "../.codex/config.toml"):
            self.assertEqual((config / relative).read_text(), "keep\n")
        result = subprocess.run(["tom", "-c", 'echo "$TOM_PROFILE $NVIM_APPNAME $ZELLIJ_CONFIG_DIR"'],
                                env=self.env, text=True, capture_output=True, check=True)
        self.assertEqual(result.stdout.strip(), f"computer nvim-tom {config}/tom/zellij")
        self.assertNotRegex(self.log.read_text(), r"(?m)^(sudo|apt|apt-get|systemctl|tailscale|im-config|pipx) ")

    def download(self, answer, *flags):
        command = 'bash <(curl -fsSL https://raw.githubusercontent.com/leimouhong/dotfiles/main/ubuntu/install.sh) "$@"'
        master, slave = pty.openpty()
        with os.fdopen(master, "wb", buffering=0) as keyboard, os.fdopen(slave, "rb") as tty:
            keyboard.write(answer.encode() + b"\n")
            return subprocess.run(["bash", "-c", command, "bash", *flags], cwd=self.root, env=self.env,
                                  stdin=tty, capture_output=True, text=True, timeout=40)

    def test_download_entry_and_interactive_user(self):
        result = self.download("9\n3")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("請輸入 1、2、3 或 4", result.stderr)
        self.assertIn("Ubuntu / 新帳戶", result.stdout)
        self.assertNotIn("\033[", result.stdout)
        self.assertIn("leimouhong/dotfiles.git", self.log.read_text())
        self.assertNotIn("Tailscale", result.stdout + result.stderr)
        self.assertTrue((self.account / ".config/tom/bashrc").is_file())

    def test_invalid_agy_download_leaves_no_binary_and_can_retry(self):
        self.env["TEST_AGY"] = "html"
        result = self.install("--user", ok=False)
        self.assertIn("Antigravity CLI", result.stderr)
        self.assertIn("部分工具需重試", result.stderr)
        self.assertIn("bash <(curl -fsSL https://antigravity.google/cli/install.sh)", result.stderr)
        self.assertFalse((self.account / ".local/bin/agy").exists())
        self.assertTrue((self.account / ".config/tom/bashrc").exists())
        del self.env["TEST_AGY"]
        self.install("--user")
        self.assertTrue((self.account / ".local/bin/agy").is_file())

    def test_menu_respects_column_width_and_color_preferences(self):
        def render(**env):
            master, slave = pty.openpty()
            with os.fdopen(master, "rb") as terminal, os.fdopen(slave, "wb") as output:
                # Render just the menu in the PTY. Full UTF-8 help exceeds the macOS PTY buffer.
                subprocess.run(["bash", "-c", 'source "$1"; show_profiles', "bash", str(self.script)],
                               env=dict(self.env, TERM="xterm", **env), stdout=output,
                               stderr=subprocess.PIPE, check=True, timeout=10)
                return os.read(terminal.fileno(), 4096).decode()

        self.assertIn("\033[1;36m", render(COLUMNS="80"))
        compact = render(COLUMNS="38", NO_COLOR="1")
        self.assertNotIn("\033[", compact)
        self.assertIn("1) 電腦        需 sudo", compact)
        self.assertIn("2) 機器人      需 sudo", compact)
        self.assertIn("3) 新帳戶      免 sudo", compact)
        self.assertIn("4) 檢查與補裝  檢查免 sudo", compact)
        rows = [line for line in self.install("--help").stdout.splitlines() if ") " in line and "--" in line]
        self.assertEqual(len(rows), 4)
        for columns in (("--computer", "--robot", "--user", "--check"),
                        ("系統", "系統", "僅個人", "先檢查"),
                        ("需 sudo", "需 sudo", "免 sudo", "檢查免 sudo")):
            widths = [sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1
                          for ch in line[:line.index(column)]) for line, column in zip(rows, columns)]
            self.assertEqual(len(set(widths)), 1, widths)

    def checked_account(self):
        self.install("--user")
        for cmd in ("bat", "dust", "delta", "lazygit", "zoxide", "node", "neovim-node-host", "tree-sitter"):
            self.stub(cmd, "exit 0")
        self.stub("dpkg-query", "printf installed")
        self.stub("systemctl", 'case "$1" in is-active) echo active ;; is-enabled) echo enabled ;; *) exit 99 ;; esac')
        self.log.write_text("")

    def check_download(self, answer, *flags):
        return self.download(answer, "--check", *flags)

    def test_check_menu_aliases_default_to_user_without_a_device_profile(self):
        for choice in ("4", "check", "--check"):
            with self.subTest(choice=choice):
                result = self.download(choice + "\n")
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("4) 檢查與補裝", result.stdout)
                self.assertIn("目前帳戶 (--user)", result.stdout)
                self.assertIn("未作任何變更", result.stdout)
                self.assertEqual(result.stderr.count("[y/N]"), 1)
                self.assertNotIn("sudo", result.stderr)
                self.assertEqual(list(self.account.iterdir()), [])
        self.assertNotRegex(self.log.read_text(), r"(?m)^(sudo|dpkg|apt|systemctl|tailscale|git|npm)")

    def test_menu_enter_keeps_computer_default(self):
        # The sudo stub blocks the first APT operation.
        result = self.download("")
        self.assertIn("Ubuntu / 電腦  (--computer)", result.stdout)
        self.assertIn("sudo env LC_ALL=C apt-get", self.log.read_text())

    def test_check_robot_repairs_only_missing_agy_after_confirmation(self):
        self.checked_account()
        profile = self.account / ".config/tom/profile"
        profile.write_text("robot\n")
        agy = self.account / ".local/bin/agy"
        agy.unlink()
        before = {p: p.read_bytes() for p in self.account.rglob("*") if p.is_file()}
        result = self.download("4\n")
        self.assertIn("選擇模式", result.stderr)
        self.assertIn("補裝缺少的個人工具？", result.stderr)
        direct = self.check_download("")
        self.assertEqual(result.stdout.split("Ubuntu 檢查", 1)[1], direct.stdout.split("Ubuntu 檢查", 1)[1])
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("機器人 (--robot)", result.stdout)
        self.assertIn("個人工具    缺少 agy", result.stdout)
        self.assertIn("未作任何變更", result.stdout)
        self.assertNotRegex(result.stdout, "RustDesk|Fcitx5|keyd|libopencv|ros-humble")
        self.assertFalse(agy.exists())
        self.assertNotIn("antigravity.google", self.log.read_text())
        result = self.download("4\ny")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stderr.count("[y/N]"), 1)
        self.assertNotIn("sudo", result.stderr)
        self.assertIn("重新檢查", result.stdout)
        self.assertTrue(agy.is_file())
        self.assertEqual(before, {p: p.read_bytes() for p in self.account.rglob("*") if p.is_file() and p != agy})
        self.assertEqual(self.log.read_text().count("antigravity.google/cli/install.sh"), 1)
        self.assertNotRegex(self.log.read_text(), r"(?m)^(sudo|npm|git|apt-get|tailscale|systemctl (?!is-))")
        self.assertNotIn("[y/N]", self.check_download("y").stderr)

    def test_check_user_does_not_modify_shared_tools_or_read_piped_yes(self):
        self.checked_account()
        (self.account / ".config/tom/profile").unlink()
        (self.tools / "tom").unlink()
        (self.account / ".local/bin/agy").unlink()
        result = self.install("--check", ok=False, input="y\n")
        self.assertIn("未記錄設備類型", result.stdout)
        self.assertIn("共用工具    缺少", result.stdout)
        self.assertNotIn("[y/N]", result.stderr)
        self.assertFalse((self.account / ".local/bin/agy").exists())
        result = self.check_download("y", "--user")
        self.assertEqual(result.returncode, 1)  # Missing shared binary and profile still need review.
        self.assertTrue((self.account / ".local/bin/agy").exists())
        self.assertNotRegex(self.log.read_text(), r"(?m)^(sudo|dpkg|apt|systemctl|tailscale|git)")

    def test_check_computer_reports_disabled_service_and_bad_plugin_without_repair(self):
        self.checked_account()
        for cmd in ("code", "rustdesk", "keyd"):
            self.stub(cmd, "exit 0")
        self.stub("systemctl", 'if [[ $1 == is-active ]]; then echo inactive; else echo disabled; fi; exit 1')
        plugin = self.account / ".config/tom/zellij/plugins/zellij-autolock-0.3.0.wasm"
        plugin.write_bytes(b"<html>")
        result = self.check_download("y", "--computer")
        self.assertEqual(result.returncode, 1)
        self.assertIn("rustdesk 未啟動，未設開機自啟", result.stdout)
        self.assertIn("keyd 未啟動，未設開機自啟", result.stdout)
        self.assertIn("zellij-autolock.wasm", result.stdout)
        self.assertEqual(plugin.read_bytes(), b"<html>")
        self.assertNotIn("[y/N]", result.stderr)
        self.assertNotRegex(self.log.read_text(), r"(?m)^(sudo|apt|systemctl (?!is-)|tailscale|git)")

    def test_check_installs_only_missing_robot_package(self):
        self.checked_account()
        self.stub("dpkg-query", 'if [[ ${!#} == btop && ! -e "$TMPDIR/btop" ]]; then exit 1; fi; printf installed')
        self.stub("sudo", 'exec "$@"')
        self.stub("apt-get", """
case "$*" in
    *"update -qq") ;;
    *"install --no-remove --no-upgrade -y btop") touch "$TMPDIR/btop" ;;
    *) exit 97 ;;
esac""")
        result = self.check_download("y", "--robot")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("需 sudo", result.stderr)
        self.assertEqual(result.stderr.count("[y/N]"), 1)
        calls = self.log.read_text()
        self.assertEqual(calls.count("sudo env LC_ALL=C apt-get"), 2)
        self.assertNotRegex(calls, "libopencv|ros-humble|fcitx|rustdesk|keyd|python-is-python3")
        self.assertNotRegex(calls, r"(?m)^(git|tailscale|npm|systemctl (?!is-))")

    def test_status_colors_and_alignment(self):

        script = 'source "$1"; for name in INFO OK WARN ERROR; do message "$name" text; done'
        args = ["bash", "-c", script, "bash", str(self.script)]
        plain = subprocess.check_output(args, env=dict(self.env, TERM="xterm"), text=True)
        self.assertEqual(plain.splitlines(), ["[INFO]   text", "[OK]     text", "[WARN]   text", "[ERROR]  text"])
        master, slave = pty.openpty()
        with os.fdopen(master, "rb") as terminal, os.fdopen(slave, "wb") as output:
            subprocess.run(args, env=dict(self.env, TERM="xterm"), stdout=output, check=True, timeout=10)
            colored = os.read(terminal.fileno(), 4096).decode()
        for code in (36, 32, 33, 31):
            self.assertIn(f"\033[1;{code}m", colored)

    def test_two_accounts_share_tools_only(self):
        self.install("--user")
        first = self.account / ".config/tom/bashrc"
        first.write_text("first account\n")
        second = self.root / "second"
        second.mkdir()
        self.env["HOME"] = str(second)
        self.env["XDG_CONFIG_HOME"] = str(second / "settings")
        self.install("--user")
        self.assertEqual(first.read_text(), "first account\n")
        self.assertEqual((second / "settings/tom/bashrc").read_bytes(), (ROOT / "ubuntu/.bashrc").read_bytes())
        self.assertEqual((self.tools / "tom").read_bytes(), (ROOT / "ubuntu/tom").read_bytes())
        config = second / ".codex/config.toml"
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)
        self.assertNotIn("danger-full-access", config.read_text())
        self.assertFalse((second / ".codex/auth.json").exists())

    def test_missing_shared_tool_fails_before_install(self):
        (self.tools / "tom").unlink()
        result = self.install("--user", ok=False)
        self.assertIn("缺少共用工具", result.stderr)
        self.assertNotIn("sudo ", self.log.read_text())
        self.assertEqual(list(self.account.iterdir()), [])

    def test_reject_shared_bashrc_and_config(self):
        shared = self.root / "shared"
        shared.mkdir()
        external = shared / "bashrc"
        external.write_text("keep\n")
        link = self.account / ".bashrc"
        link.symlink_to(external)
        self.assertIn("路徑必須位於目前帳戶的家目錄內", self.install("--user", ok=False).stderr)
        link.unlink()
        self.env["XDG_CONFIG_HOME"] = str(shared)
        self.assertIn("路徑必須位於目前帳戶的家目錄內", self.install("--user", ok=False).stderr)
        self.assertEqual(external.read_text(), "keep\n")
        self.assertEqual(list(shared.iterdir()), [external])

    def test_existing_robot_keeps_its_profile(self):
        profile = self.account / ".config/tom/profile"
        profile.parent.mkdir(parents=True)
        profile.write_text("robot\n")
        self.install("--user")
        self.assertEqual(profile.read_text(), "robot\n")

    def test_user_cleanup_is_confined_to_account(self):
        suffix = ".backup.20261225_010203.AbCd12"
        backup = self.account / (".bashrc" + suffix)
        backup.touch()
        other = self.root / "other" / "tom"
        other.mkdir(parents=True)
        external = other / ("bashrc" + suffix)
        external.touch()
        (self.account / ".config").symlink_to(other.parent)
        self.stub("brew", "exit 96")
        command = ["bash", str(ROOT / "scripts/clean-backups.sh"), "--user"]
        for flag in (["--dry-run"], []):
            result = subprocess.run(command + flag, env=self.env, capture_output=True,
                                    text=True, check=True, timeout=10)
            self.assertIn(str(backup), result.stdout)
            self.assertNotIn(str(external), result.stdout)
            self.assertEqual(backup.exists(), bool(flag))
            self.assertTrue(external.exists())
        self.assertFalse(self.log.exists())

    def test_profiles_are_exclusive_and_full_modes_enter_system_setup(self):
        for flag in ("--computer", "--robot"):
            self.assertIn("請只選擇一種", self.install("--user", flag, ok=False).stderr)
            self.install(flag, ok=False)
        self.assertEqual(self.log.read_text().count("sudo env LC_ALL=C apt-get -o DPkg::Lock::Timeout=0 update -qq"), 2)

    def test_cleanup_all_preview_and_scope(self):
        state = self.account / ".local/state/dotfiles-backups"
        def fixture(name, contents="test"):
            path = state / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(contents)
            return path

        new = fixture("apply-20261225-010203-AbCd12/.dotfiles-apply")
        old = fixture("apply-20261224-010203-AbCd12/files/.config/git/ignore")
        defaults = fixture("defaults-AbCd12", "com.apple.dock\tautohide\t0\n")
        host = fixture("hostname-20261207-211908-abcde123/names.json")
        fixture("hostname-20261207-211908-abcde123/.zshrc")
        shell = self.account / ".bashrc.backup.20261225_010203.AbCd12"
        shell.touch()
        keep = [fixture("apply-manual/files/.zshrc"), fixture("defaults-Manual", "unrelated"),
                fixture("apply-20261226-010203-AbCd12/.pending"),
                fixture("apply-20261226-010203-AbCd12/new-files.txt"),
                fixture("apply-20261227-010203-AbCd12/unrelated")]
        link = state / "apply-20261228-010203-AbCd12"
        link.symlink_to(keep[0].parents[1], target_is_directory=True)
        command = ["bash", str(ROOT / "scripts/clean-backups.sh")]
        def clean(*args):
            return subprocess.run(command + list(args), env=self.env, capture_output=True,
                                  text=True, check=True, timeout=10).stdout

        self.assertIn("共找到 5 個", clean("--all", "--user", "--dry-run"))
        self.assertTrue(all(p.exists() for p in (new, old, defaults, host, shell)))
        self.assertIn("已刪除 2 個", clean("--chezmoi"))
        self.assertFalse(new.exists() or old.exists())
        self.assertTrue(all(p.exists() for p in (defaults, host, shell)))
        self.assertIn("已刪除 3 個", clean("--all", "--user"))
        self.assertFalse(any(p.exists() for p in (defaults, host, shell)))
        self.assertIn("沒有找到", clean("--user", "--all"))
        self.assertTrue(all(p.exists() for p in keep))
        self.assertTrue(link.is_symlink())
        self.assertFalse(self.log.exists())

    def run_apt(self, error, *args, failures=1, status=100):
        self.log.write_text("")
        self.stub("sudo", 'exec "$@"')
        self.stub("sleep", '[[ "$1" == 5 ]]')
        self.stub("apt-get", r'''
[[ "$LC_ALL" == C && "$1" == -o && "$2" == DPkg::Lock::Timeout=0 ]]
if (( $(grep -c '^apt-get ' "$LOG") <= FAILURES )); then
    echo "$ERROR" >&2
    exit "$STATUS"
fi
echo "APT success"''')
        env = dict(self.env, ERROR=error, STATUS=str(status), FAILURES=str(failures), WORK_DIR=str(self.root))
        return subprocess.run(["bash", "-c", 'source "$1"; shift; apt_get "$@"', "bash",
                               str(self.script), *args], env=env, capture_output=True, text=True, timeout=15)

    def test_apt_waits_for_each_busy_lock_then_continues(self):
        for path in ("lib/apt/lists/lock", "lib/dpkg/lock-frontend", "lib/dpkg/lock", "cache/apt/archives/lock"):
            args = ("update", "-qq") if "lists" in path else ("install", "-y", "/tmp/local file.deb")
            error = f"E: Could not get lock /var/{path}. It is held by process 2807 (packagekitd)"
            result = self.run_apt(error, *args, failures=4)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("2807 (packagekitd)", result.stdout)
            self.assertIn("15 / 300", result.stdout)
            self.assertIn("APT success", result.stdout)
            self.assertIn("APT 已解除鎖定", result.stdout)
            self.assertEqual(self.log.read_text().count("sleep 5\n"), 4)
            self.assertEqual(result.stderr, "")

    def test_apt_timeout_and_unrelated_errors(self):
        lock = "E: Could not get lock /var/lib/apt/lists/lock - open (11: Resource temporarily unavailable)"
        result = self.run_apt(lock, "update", failures=99)
        self.assertEqual(result.returncode, 100)
        self.assertIn("300 秒", result.stderr)
        self.assertIn(lock, result.stderr)
        self.assertEqual(self.log.read_text().count("sleep 5\n"), 60)
        for status, error in [(100, "E: Failed to fetch URL"),
                              (100, "E: Could not open lock file /var/lib/dpkg/lock (13: Permission denied)"),
                              (100, "E: Could not get lock /var/lib/dpkg/lock - open (13: Permission denied)"),
                              (1, lock)]:
            result = self.run_apt(error, "install", "-y", "git", status=status)
            self.assertEqual(result.returncode, status)
            self.assertIn(error, result.stderr)
            self.assertNotIn("sleep ", self.log.read_text())


if __name__ == "__main__":
    unittest.main()
