"""Use real chezmoi, private homes, and a tiny checksum-pinned offline external."""

import hashlib
import json
import os
from pathlib import Path
import pty
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
WASM = b"\x00asm\x01\x00\x00\x00"
DIGEST = "217e071b785981efda480b279d1a98e86da21971cf0bc7edd45f8b7c6359ab02"
URL = "https://github.com/fresh2dev/zellij-autolock/releases/download/0.3.0/zellij-autolock.wasm"
PLUGIN = ".config/zellij/plugins/zellij-autolock-0.3.0.wasm"
ON_MAC = unittest.skipUnless(sys.platform == "darwin", "macOS installer")


class ChezmoiTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.home = self.tmp / "home #50%"
        self.home.mkdir()
        self.repo = self.tmp / "checkout"
        for name in ("home", "mac", "ubuntu/nvim/config", "zellij"):
            shutil.copytree(ROOT / name, self.repo / name)
        shutil.copyfile(ROOT / ".chezmoiroot", self.repo / ".chezmoiroot")
        installer = self.repo / "mac/install.sh"
        self.assertIn(DIGEST, installer.read_text())
        installer.write_text(installer.read_text().replace(DIGEST, hashlib.sha256(WASM).hexdigest()))
        self.asset = self.tmp / "asset.wasm"
        self.asset.write_bytes(WASM)
        manifest = self.repo / "home/dot_config/zellij/.chezmoiexternal.toml.tmpl"
        source = manifest.read_text()
        self.assertEqual(source.count(DIGEST), 1)
        self.assertEqual(source.count(URL), 1)
        manifest.write_text(source.replace(DIGEST, hashlib.sha256(WASM).hexdigest())
                            .replace(URL, self.asset.as_uri()))
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(
            ("XDG_", "CHEZMOI_", "GIT_CONFIG_", "HOMEBREW_BUNDLE_"))}
        for k in ("ZDOTDIR", "CODEX_HOME", "CLAUDE_CONFIG_DIR"):
            self.env.pop(k, None)
        self.env.update(HOME=str(self.home), XDG_CACHE_HOME=str(self.tmp / "cache"),
                        GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0")

    def cmd(self, *args, ok=True, env=None):
        proc = subprocess.run(args, env=self.env if env is None else env, cwd=self.repo,
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=45)
        if ok:
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        else:
            self.assertNotEqual(proc.returncode, 0, proc.stdout)
        return proc.stdout + proc.stderr

    def installer(self, mode="--config-only", **kwargs):
        return self.cmd("bash", "mac/install.sh", mode, **kwargs)

    def test_standalone_check_covers_brewfile(self):
        # The raw installer has no checkout. Keep its offline inventory in sync with Brewfile.
        source = (self.repo / "mac/install.sh").read_text()
        manifest = (self.repo / "mac/Brewfile").read_text()
        groups = re.findall(r"for item in (.*?); do", source, re.S)
        self.assertEqual(len(groups), 2)
        for kind, items in zip(("brew", "cask"), groups):
            declared = set(re.findall(rf'^{kind} "([^"]+)"', manifest, re.M))
            checked = {item.split(":")[-1] for item in items.replace("\\", "").split()}
            self.assertEqual(declared, checked)

    @ON_MAC
    def test_check_download_repairs_only_missing_cask(self):
        self.installer()
        tools = self.home / ".local/bin"
        tools.mkdir(parents=True, exist_ok=True)
        for directory in ("Applications/Ghostty.app", "opt/zinit", "Caskroom/font-jetbrains-mono-nerd-font", ".nvm"):
            (self.home / directory).mkdir(parents=True, exist_ok=True)
        (self.home / ".nvm/nvm.sh").write_text("exit 93\n")
        (self.home / "opt/zinit/zinit.zsh").touch()
        for cmd in ("chezmoi", "bat", "btop", "dust", "delta", "uv", "eza", "fzf", "fd", "zoxide",
                    "starship", "fastfetch", "rg", "nvim", "tree-sitter", "lazygit", "zellij", "codex",
                    "claude", "node", "npm", "neovim-node-host", "pynvim-python"):
            (tools / cmd).symlink_to("/usr/bin/true")
        log = self.home / "installs"
        brew = tools / "brew"
        brew.write_text("""#!/bin/bash
if [[ $1 == --prefix ]]; then echo "$HOME"; exit 0; fi
echo "$*" >> "$HOME/installs"
[[ $* == 'install --cask antigravity-cli' ]] || exit 99
ln -s /usr/bin/true "$HOME/.local/bin/agy"
""")
        brew.chmod(0o755)
        env = dict(self.env, PATH="/usr/bin:/bin", TERM="xterm")
        command = 'bash <(cat mac/install.sh) --check'
        self.assertIn("Tools            Missing agy", self.cmd("bash", "-c", command, env=env, ok=False))
        self.assertFalse(log.exists())
        for answer in (b"\n", b"y\n"):
            master, slave = pty.openpty()
            with os.fdopen(master, "wb", buffering=0) as keyboard, os.fdopen(slave, "rb") as tty:
                keyboard.write(answer)
                proc = subprocess.run(["bash", "-c", command], env=env, stdin=tty, cwd=self.repo,
                                      text=True, capture_output=True, timeout=15)
            self.assertEqual(proc.stderr.count("[y/N]"), 1)
            self.assertNotIn("\033[", proc.stdout + proc.stderr)
            if answer == b"\n":
                self.assertEqual(proc.returncode, 1)
                self.assertFalse(log.exists())
            else:
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertIn("Checking again", proc.stdout)
        self.assertIn("[OK]", self.installer("--check", env=env))
        self.assertEqual(log.read_text(), "install --cask antigravity-cli\n")
        self.cmd("bash", "mac/install.sh", "--check", "--defaults", env=env, ok=False)
        self.cmd("bash", "mac/install.sh", "--check", "--tailscale", env=env, ok=False)

    def test_linux_and_robot_own_no_chezmoi_targets(self):
        self.cmd("chezmoi", "-S", str(self.repo), "init")
        for arch, role in (("amd64", "computer"), ("arm64", "robot")):
            data = json.dumps({"chezmoi": {"os": "linux", "arch": arch}, "deviceType": role})
            self.assertEqual(self.cmd("chezmoi", "--override-data", data, "managed"), "")
        self.assertFalse((self.home / ".zshrc").exists())

    def test_repository_ignore_protects_local_files_without_global_rules(self):
        shutil.copy2(ROOT / ".gitignore", self.repo / ".gitignore")
        self.cmd("git", "init", "-q")
        private = [
            ".env", ".env.local", ".ssh/id_ed25519", ".codex/auth.json", "AGENTS.local.md",
            "home/private_dot_claude/settings.json", "home/private_dot_codex/sessions/run.jsonl",
            "home/private_dot_gemini/antigravity-cli/settings.json", "home/dot_antigravity/extensions/x",
            ".gemini/antigravity-cli/settings.json", "nested/.gemini/google_accounts.json",
            "home/private_dot_ssh/config", "home/dot_config/dotfiles/hosts/pro.zsh",
            "home/private_dot_env", "home/dot_env.local", "home/dot_config/gh/private_hosts.yml",
            "home/private_dot_config/dotfiles/private_hosts/work.zsh",
            "home/dot_gitconfig", "dotfiles-backups/apply-example/files/.gitconfig",
            "home/private_dot_zsh_history", "tailscaled.state", "test.keychain-db",
        ]
        public = [
            ".env.example", "AGENTS.md", "GEMINI.md", ".agents/skills/example/SKILL.md",
            "home/private_dot_codex/create_private_config.toml",
            "home/private_dot_claude/create_private_settings.json",
            "home/.chezmoi.toml.tmpl", "home/dot_config/git/modify_ignore",
            "tests/test_ubuntu_user.py", "ubuntu/nvim/config/lazy-lock.json",
        ]
        ignored = self.cmd("git", "check-ignore", "--no-index", *private, *public).splitlines()
        self.assertEqual(ignored, private)

    @ON_MAC
    def test_fresh_install_repeat_and_device_templates(self):
        self.installer("--preview")
        self.assertFalse((self.home / ".zshrc").exists())
        self.installer()
        self.assertEqual((self.home / PLUGIN).read_bytes(), WASM)
        self.assertIn((self.home / PLUGIN).as_uri().replace("file://", "file:"),
                      (self.home / ".config/zellij/config.kdl").read_text())
        for name in (".codex/config.toml", ".claude/settings.json"):
            self.assertEqual((self.home / name).stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.cmd("chezmoi", "status", "--include=files"), "")
        self.asset.unlink()
        self.installer()
        for arch, prefix in (("amd64", "/usr/local"), ("arm64", "/opt/homebrew")):
            data = json.dumps({"chezmoi": {"arch": arch, "hostname": "test-host"}, "deviceType": "desktop"})
            shell = self.cmd("chezmoi", "--override-data", data, "cat", str(self.home / ".zshrc"))
            self.assertIn("for _prefix in " + prefix, shell)
            self.assertIn("test-host", shell)
            self.assertIn("desktop", shell)

    @ON_MAC
    def test_git_ignore_preserves_local_rules(self):
        ignore = self.home / ".config/git/ignore"
        ignore.parent.mkdir(parents=True)
        ignore.write_text("*.local.md")
        self.installer("--preview")
        managed = self.cmd("chezmoi", "managed", "--include=files").splitlines()
        self.assertIn(".config/git/ignore", managed)
        self.assertEqual(ignore.read_text(), "*.local.md")
        # Accept the first takeover of this existing fixture without a TTY.
        self.cmd("chezmoi", "apply", "--force", str(ignore))
        self.assertTrue(ignore.read_text().startswith("*.local.md\n"))
        for rule in (".DS_Store", "._*", "*.swp", "**/.claude/settings.local.json", "AGENTS.local.md"):
            self.assertEqual(ignore.read_text().splitlines().count(rule), 1)
        with ignore.open("a") as output:
            output.write("notes.tmp\n")
        self.assertEqual(self.cmd("chezmoi", "diff", str(ignore)), "")

    @ON_MAC
    def test_private_targets_never_deployed(self):
        private = {
            "private_dot_ssh/private_key": ".ssh/key",
            "private_dot_codex/auth.json": ".codex/auth.json",
            "private_dot_codex/sessions/chat.jsonl": ".codex/sessions/chat.jsonl",
            "private_dot_claude/settings.local.json": ".claude/settings.local.json",
            "private_dot_gemini/antigravity-cli/settings.json": ".gemini/antigravity-cli/settings.json",
            "dot_antigravity/settings.json": ".antigravity/settings.json",
            "dot_config/dotfiles/hosts/work.zsh": ".config/dotfiles/hosts/work.zsh",
            "dot_config/dotfiles/roles/laptop.zsh": ".config/dotfiles/roles/laptop.zsh",
            "dot_gitconfig": ".gitconfig",
            "dot_zsh_history": ".zsh_history",
            "private_dot_env": ".env",
        }
        for name in private:
            source = self.repo / "home" / name
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text("fixture")
        self.installer()
        self.assertTrue((self.home / ".codex/config.toml").is_file())
        self.assertTrue((self.home / ".claude/settings.json").is_file())
        for target in private.values():
            self.assertFalse((self.home / target).exists(), target)

    @ON_MAC
    def test_git_ignore_switch_checks_rules_before_removing_legacy_file(self):
        legacy = self.home / ".gitignore_global"
        legacy.write_text(".DS_Store\n")
        config = self.home / ".gitconfig"
        self.cmd("git", "config", "--global", "user.name", "Fixture")
        self.cmd("git", "config", "--global", "core.excludesFile", str(legacy))
        before = config.read_bytes()
        self.assertIn(".gitignore_global", self.installer("--preview"))
        self.assertEqual(config.read_bytes(), before)
        self.assertTrue(legacy.exists())
        self.installer()
        self.assertFalse(legacy.exists())
        self.assertNotIn("excludesfile", config.read_text().lower())
        self.assertEqual(self.cmd("git", "config", "--global", "user.name").strip(), "Fixture")
        self.cmd("git", "init", "-q")
        for name in (".DS_Store", "sub/.claude/settings.local.json", "sub/.gemini/antigravity-cli/settings.json",
                     ".gemini/antigravity/html_artifacts/report.html", ".gemini/oauth_creds.json"):
            self.cmd("git", "check-ignore", "-q", "--no-index", name)
        for name in ("AGENTS.md", "GEMINI.md", ".agents/skills/demo/SKILL.md", ".agents/rules/team.md"):
            self.cmd("git", "check-ignore", "-q", "--no-index", name, ok=False)
        self.installer()
        state = self.home / ".local/state/dotfiles-backups"
        self.assertEqual(len(list(state.glob("apply-*"))), 1)
        self.assertEqual(next(state.glob("apply-*/files/.gitconfig")).read_bytes(), before)
        self.assertEqual(next(state.glob("apply-*/files/.gitignore_global")).read_text(), ".DS_Store\n")

    @ON_MAC
    def test_git_ignore_keeps_custom_rules_links_and_negations(self):
        self.installer()
        legacy = self.home / ".gitignore_global"
        config = self.home / ".gitconfig"
        self.cmd("git", "config", "--file", str(config), "core.excludesFile", str(legacy))
        before = config.read_bytes()
        legacy.write_text(".DS_Store\nprivate.txt\n")
        self.assertIn("Keeping custom core.excludesFile", self.installer())
        self.assertEqual(legacy.read_text(), ".DS_Store\nprivate.txt\n")
        legacy.unlink()
        other = self.tmp / "other-ignore"
        other.write_text(".DS_Store\n")
        legacy.symlink_to(other)
        self.assertIn("Keeping custom core.excludesFile", self.installer())
        self.assertTrue(legacy.is_symlink())
        legacy.unlink()
        legacy.write_text(".DS_Store\n")
        with (self.home / ".config/git/ignore").open("a") as f:
            f.write("!.DS_Store\n")
        self.assertIn("Keeping the original core.excludesFile", self.installer())
        self.assertTrue(legacy.exists())
        self.assertEqual(config.read_bytes(), before)

    @ON_MAC
    def test_existing_private_configuration_and_conflict(self):
        for name in (".codex/config.toml", ".codex/auth.json", ".claude/settings.json",
                     ".claude/keybindings.json", ".ssh/config", ".gitconfig", ".zshrc"):
            p = self.home / name
            p.parent.mkdir(mode=0o700, exist_ok=True)
            p.write_text("local-only\n")
        self.installer(ok=False)
        self.assertFalse((self.home / ".config/ghostty/config.ghostty").exists())
        self.assertEqual((self.home / ".zshrc").read_text(), "local-only\n")
        self.assertNotIn("local-only", self.cmd("chezmoi", "diff", str(self.home / ".config/git")))
        managed = self.cmd("chezmoi", "managed", "--include=files").splitlines()
        self.assertFalse(any(x.startswith((".codex/", ".ssh/", ".claude/")) for x in managed))
        (self.home / ".zshrc").unlink()
        self.installer()
        self.assertEqual((self.home / ".codex/config.toml").read_text(), "local-only\n")
        self.assertEqual((self.home / ".claude/settings.json").read_text(), "local-only\n")
        self.assertEqual((self.home / ".codex").stat().st_mode & 0o777, 0o700)

    @ON_MAC
    def test_bad_external_and_link_do_not_modify_home(self):
        self.asset.write_bytes(b"<html>wrong file</html>")
        self.installer(ok=False)
        self.assertFalse((self.home / ".zshrc").exists())
        self.asset.write_bytes(WASM)
        (self.home / ".zshrc").symlink_to(self.asset)
        self.installer(ok=False)
        self.assertTrue((self.home / ".zshrc").is_symlink())
        self.assertEqual(self.asset.read_bytes(), WASM)

    @ON_MAC
    def test_standalone_manages_only_zellij(self):
        self.cmd("bash", "zellij/install.sh")
        self.assertTrue((self.home / PLUGIN).is_file())
        self.assertFalse((self.home / ".zshrc").exists())
        self.assertFalse((self.home / ".config/git/config").exists())

    @ON_MAC
    def test_full_install_tailscale_choices(self):
        self.installer()
        installer = self.repo / "mac/install.sh"
        source = installer.read_text()
        # Redirect the system app lookup before exercising either client.
        self.assertEqual(source.count("app=/Applications/Tailscale.app"), 1)
        installer.write_text(source.replace("app=/Applications/Tailscale.app",
                                            'app="$HOME/system-apps/Tailscale.app"'))
        (self.home / ".nvm").mkdir()
        (self.home / ".nvm/nvm.sh").write_text("nvm() { return 0; }\n")
        tools = self.home / ".local/bin"
        tools.mkdir(parents=True, exist_ok=True)
        app = self.home / "Applications/Tailscale.app/Contents/MacOS/Tailscale"
        log = self.home / "client.log"
        stubs = {
            "brew": """case "$1" in
  bundle|list|services) exit 0 ;;
  --prefix) echo "$HOME/.local" ;;
  *) exit 90 ;;
esac""",
            "sudo": 'export TEST_SUDO=1; exec "$@"',
            "open": 'test "$2" = "$HOME/Applications/Tailscale.app"',
            "tailscale": 'test "$TEST_SUDO" = 1 && echo "formula $*" >> "$HOME/client.log"',
        }
        for name in ("npm", "uv", "pynvim-python"):
            stubs[name] = "exit 0"
        for name, body in stubs.items():
            (tools / name).write_text("#!/bin/sh\n" + body + "\n")
            (tools / name).chmod(0o755)

        select = "set --exit-node=100.78.131.72 --exit-node-allow-lan-access=true"
        cases = [
            ("formula", ["--tailscale"], "y\n", ["formula up", f"formula {select}"]),
            ("app", [], "\n", []),
            ("app", [], None, []),
            ("app", ["--tailscale"], None, ["app up"]),
            ("app", [], "y\n\n", ["app up"]),
            ("app", [], "y\ny\n", ["app up", f"app {select}"]),
        ]
        for client, flags, answers, expected in cases:
            with self.subTest(client=client, flags=flags, answers=answers):
                if client == "app":
                    app.parent.mkdir(parents=True, exist_ok=True)
                    app.write_text('#!/bin/sh\ntest "$TAILSCALE_BE_CLI" = 1 && echo "app $*" >> "$HOME/client.log"\n')
                    app.chmod(0o755)
                log.write_text("")
                master, slave = pty.openpty()
                with os.fdopen(master, "wb", buffering=0) as keyboard, os.fdopen(slave, "rb") as tty:
                    if answers is not None:
                        keyboard.write(answers.encode())
                    proc = subprocess.run(["/bin/bash", str(installer), *flags], env=self.env,
                                          stdin=tty if answers is not None else subprocess.DEVNULL,
                                          capture_output=True, text=True, timeout=45)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertEqual(log.read_text().splitlines(), expected)

    @ON_MAC
    def test_defaults_only_changes_selected_keys_and_restores_absence(self):
        # Keep every read and write inside this fake defaults database.
        tools = self.tmp / "bin"
        tools.mkdir()
        stub = tools / "defaults"
        stub.write_text("""#!/bin/sh
file="$HOME/pref.$2.$3"
case "$1" in
  read) cat "$file" ;;
  read-type) echo 'Type is boolean' ;;
  write) if [ "$5" = true ]; then echo 1; else echo 0; fi > "$file" ;;
  delete) rm "$file" ;;
esac
""")
        stub.chmod(0o755)
        env = dict(self.env, PATH=str(tools) + ":" + self.env["PATH"])
        show = self.home / "pref.com.apple.finder.ShowPathbar"
        dock = self.home / "pref.com.apple.dock.autohide"
        show.write_text("0\n")
        dock.write_text("1\n")
        self.cmd("bash", "mac/defaults.sh", "--check", env=env)
        self.assertEqual(show.read_text(), "0\n")
        self.cmd("bash", "mac/defaults.sh", "--apply", env=env)
        backups = list((self.home / ".local/state/dotfiles-backups").glob("defaults-*"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(show.read_text(), "1\n")
        self.cmd("bash", "mac/defaults.sh", "--restore", str(backups[0]), env=env)
        self.assertEqual(show.read_text(), "0\n")
        self.assertEqual(dock.read_text(), "1\n")
        self.assertFalse((self.home / "pref.NSGlobalDomain.AppleShowAllExtensions").exists())

    @ON_MAC
    def test_keep_existing_chezmoi_source(self):
        other = self.tmp / "personal"
        other.mkdir()
        config = self.home / ".config/chezmoi/chezmoi.toml"
        config.parent.mkdir(parents=True)
        config.write_text(f'sourceDir = "{other}"\n')
        self.assertIn("Another chezmoi source", self.installer(ok=False))
        self.assertEqual(config.read_text(), f'sourceDir = "{other}"\n')
        self.assertFalse((self.home / ".zshrc").exists())

    @ON_MAC
    def test_remote_entry_clones_once_and_reuses_checkout(self):
        # Redirect this one public Git URL to a local committed fixture.
        self.cmd("git", "init", "-q", "-b", "main")
        self.cmd("git", "add", ".")
        self.cmd("git", "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
                 "commit", "-qm", "fixture")
        env = dict(self.env, GIT_CONFIG_COUNT="1",
                   GIT_CONFIG_KEY_0=f"url.{self.repo.as_uri()}.insteadOf",
                   GIT_CONFIG_VALUE_0="https://github.com/leimouhong/dotfiles.git")
        entry = self.tmp / "downloaded.sh"
        shutil.copyfile(self.repo / "mac/install.sh", entry)
        self.cmd("bash", str(entry), "--config-only", env=env)
        self.assertTrue((self.home / ".local/share/chezmoi/.git").is_dir())
        self.cmd("bash", str(entry), "--config-only", env=env)


if __name__ == "__main__":
    unittest.main()
