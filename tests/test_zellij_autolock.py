"""Exercise plugin deployment offline, using real hashes and isolated homes.

Only the pinned digest is substituted for a tiny WASM fixture in test copies.
System installation and unrelated Neovim/Bash setup are stubbed out.
"""

import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
from urllib.parse import unquote


ROOT = Path(__file__).resolve().parents[1]
PLUGIN = "zellij-autolock-0.3.0.wasm"
WASM = b"\x00asm\x01\x00\x00\x00"
DIGEST = hashlib.sha256(WASM).hexdigest()
INSTALLERS = ("mac", "ubuntu", "zellij")


def function(source, name, subshell=False):
    opener, closer = ("(", ")") if subshell else ("{", "}")
    start = source.index(f"{name}() {opener}\n")
    end = source.index(f"\n{closer}\n", start) + 3
    return source[start:end]


class AutolockTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="dotfiles-autolock-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.checkout = self.root / "checkout"
        for relative in ("mac/.zshrc", "mac/.zprofile", "ubuntu/.bashrc",
                         "ubuntu/tom", "zellij/config.kdl"):
            target = self.checkout / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, target)
        nvim = self.checkout / "ubuntu/nvim/install.sh"
        nvim.parent.mkdir()
        nvim.write_text("#!/bin/bash\nexit 0\n")
        self.payload = self.root / "payload"
        self.payload.write_bytes(WASM)
        self.calls = self.root / "downloads"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        mocks = {
            "zellij": '''#!/bin/bash
if [[ "$1" == --version ]]; then
  echo "zellij ${TEST_VERSION:-0.45.1}"
else
  exit "${TEST_CONFIG_FAILURE:-0}"
fi
''',
            "curl": '''#!/bin/bash
printf '%s\n' "$*" >> "$TEST_DOWNLOADS"
[[ ${TEST_CURL_FAIL:-0} == 0 ]] || exit 22
while [[ $# -gt 0 ]]; do
  if [[ "$1" == -o ]]; then cp "$TEST_PAYLOAD" "$2"; exit; fi
  shift
done
exit 91
''',
            "sudo": '''#!/bin/bash
# Only the tom launcher install is allowed, redirected into the test home.
[[ "$*" == "install -m 0755 "*" /usr/local/bin/tom" ]] || exit 92
install -m 0755 "$4" "$HOME/.local/bin/tom"
''',
        }
        for name, body in mocks.items():
            path = self.bin / name
            path.write_text(body)
            path.chmod(0o755)
        self.env = dict(os.environ, HOME=str(self.home),
                        PATH=f"{self.bin}:{os.environ['PATH']}",
                        XDG_CONFIG_HOME=str(self.home / "config #50% space"),
                        TEST_PAYLOAD=str(self.payload), TEST_DOWNLOADS=str(self.calls))
        for name in ("DOTFILES_ZELLIJ_CONFIG_DIR", "ZELLIJ_REINSTALL"):
            self.env.pop(name, None)

    def config_dir(self, mode):
        root = Path(self.env["XDG_CONFIG_HOME"]) / mode
        return root / ("tom/zellij" if mode == "ubuntu" else "zellij")

    def run_installer(self, mode, **overrides):
        source = (ROOT / mode / "install.sh").read_text()
        # Keep the production verification code intact; use an offline fixture.
        source, count = re.subn(r'local expected="[0-9a-f]{64}"',
                               f'local expected="{DIGEST}"', source)
        self.assertEqual(count, 1)
        env = dict(self.env, **overrides)
        env["XDG_CONFIG_HOME"] = str(Path(self.env["XDG_CONFIG_HOME"]) / mode)
        if mode == "zellij":
            script = self.checkout / "zellij/install.sh"
            script.write_text(source)
            env["DOTFILES_ZELLIJ_CONFIG_DIR"] = str(self.config_dir(mode))
            command = ["bash", str(script)]
            body = None
        else:
            env["SCRIPT_DIR"] = str(self.checkout / mode)
            name = "install_mac_configs" if mode == "mac" else "install_personal_environment"
            body = ("set -euo pipefail\n" + function(source, "prepare_zellij_autolock")
                    + function(source, name, subshell=True)
                    + "\ninstall_tom_autostart_switch() { :; }\n" + name + "\n")
            command = ["bash"]
        return subprocess.run(command, input=body, env=env, text=True,
                              capture_output=True, timeout=15)

    def seed(self, mode, content=b"<html>old broken plugin</html>"):
        config = self.config_dir(mode)
        (config / "plugins").mkdir(parents=True, exist_ok=True)
        (config / "plugins" / PLUGIN).write_bytes(content)
        (config / "config.kdl").write_text("// Original config\n")
        return config

    def snapshot(self, directory):
        return {str(p.relative_to(directory)): p.read_bytes()
                for p in directory.rglob("*") if p.is_file()}

    def test_verified_install_reuses_file_offline_and_preserves_backups(self):
        for mode in INSTALLERS:
            with self.subTest(mode=mode):
                config = self.seed(mode)
                result = self.run_installer(mode)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                plugin = config / "plugins" / PLUGIN
                self.assertEqual(plugin.read_bytes(), WASM)
                location = re.search(r'autolock location="file:([^"]+)"',
                                     (config / "config.kdl").read_text()).group(1)
                self.assertEqual(unquote(location), str(plugin))
                backups = list((config / "plugins").glob(PLUGIN + ".backup.*"))
                self.assertEqual(len(backups), 1)
                self.assertEqual(backups[0].read_bytes(), b"<html>old broken plugin</html>")
                before = self.snapshot(config)
                calls = self.calls.read_bytes()
                result = self.run_installer(mode, TEST_CURL_FAIL="1")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.snapshot(config), before)
                self.assertEqual(self.calls.read_bytes(), calls)

    def test_bad_downloads_leave_existing_config_and_plugin_untouched(self):
        for mode in INSTALLERS:
            config = self.seed(mode)
            before = self.snapshot(config)
            for payload, failure in ((b"<html>Unavailable</html>", "0"),
                                     (WASM + b"bad digest", "0"), (WASM, "1")):
                with self.subTest(mode=mode, payload=payload, failure=failure):
                    self.payload.write_bytes(payload)
                    result = self.run_installer(mode, TEST_CURL_FAIL=failure)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(self.snapshot(config), before)

    def test_old_zellij_stops_before_download_or_deployment(self):
        for mode in INSTALLERS:
            with self.subTest(mode=mode):
                config = self.seed(mode)
                before = self.snapshot(config)
                result = self.run_installer(mode, TEST_VERSION="0.44.0")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("需要 Zellij >= 0.45", result.stderr)
                self.assertEqual(self.snapshot(config), before)
                self.assertFalse(self.calls.exists())

    def test_invalid_config_stops_before_deployment(self):
        for mode in INSTALLERS:
            with self.subTest(mode=mode):
                config = self.seed(mode)
                before = self.snapshot(config)
                result = self.run_installer(mode, TEST_CONFIG_FAILURE="1")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.snapshot(config), before)

    def test_plugin_symlink_target_is_preserved(self):
        for mode in INSTALLERS:
            with self.subTest(mode=mode):
                config = self.seed(mode)
                plugin = config / "plugins" / PLUGIN
                plugin.unlink()
                original = self.root / f"original-{mode}.wasm"
                original.write_text("<html>original</html>")
                plugin.symlink_to(original)
                result = self.run_installer(mode)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(original.read_text(), "<html>original</html>")
                self.assertFalse(plugin.is_symlink())
                self.assertEqual(plugin.read_bytes(), WASM)
                backup = next((config / "plugins").glob(PLUGIN + ".backup.*"))
                self.assertTrue(backup.is_symlink())

    def test_cleanup_only_removes_generated_backups(self):
        for mode in ("mac", "ubuntu"):
            config = self.seed(mode, WASM)
            plugin = config / "plugins" / PLUGIN
            Path(str(plugin) + ".backup.20261108_120000.AbCd12").write_text("old")
            Path(str(plugin) + ".backup.manual").write_text("keep")
        script = ('source "$TEST_CLEANER"\n'
                  'cleanup_personal_backups "$XDG_CONFIG_HOME/mac"\n'
                  'cleanup_personal_backups "$XDG_CONFIG_HOME/ubuntu"\n')
        env = dict(self.env, TEST_CLEANER=str(ROOT / "scripts/clean-backups.sh"))
        result = subprocess.run(["bash"], input=script, env=env, text=True,
                                capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        for mode in ("mac", "ubuntu"):
            plugin = self.config_dir(mode) / "plugins" / PLUGIN
            self.assertEqual(plugin.read_bytes(), WASM)
            self.assertTrue(Path(str(plugin) + ".backup.manual").exists())
            self.assertFalse(Path(str(plugin) + ".backup.20261108_120000.AbCd12").exists())


if __name__ == "__main__":
    unittest.main()
