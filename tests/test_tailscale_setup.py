"""Exercise installer decisions without sudo, network access, or service changes."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


INSTALLER = Path(__file__).resolve().parents[1] / "ubuntu" / "install.sh"
ROBOT_FLAGS = {
    "--exit-node=",
    "--exit-node-allow-lan-access=false",
    "--accept-dns=false",
    "--accept-routes=false",
}

MOCKS = r'''
source "$TAILSCALE_TEST_INSTALLER"
INSTALL_PROFILE="$TAILSCALE_TEST_PROFILE"
record() {
  { printf '%s' "$1"; shift; printf '\t%s' "$@"; printf '\n'; } >> "$TAILSCALE_TEST_LOG"
}
sudo() { "$@"; }
systemctl() {
  record systemctl "$@"
  [[ "$TAILSCALE_TEST_FAIL" != "systemctl $1" ]] || return 53
}
tailscale() {
  record tailscale "$@"
  [[ "$TAILSCALE_TEST_FAIL" != "tailscale $1" ]] || return 53
  if [[ "$1" == status && ${2:-} == --json ]]; then
    printf '{"BackendState":"%s"}\n' "$TAILSCALE_TEST_BACKEND"
  fi
}
'''

CONFIRM = r'''
confirm() {
  record confirm "$1"
  if [[ "$1" == *"exit node"* ]]; then
    [[ "$TAILSCALE_TEST_EXIT" == yes ]]
  else
    [[ "$TAILSCALE_TEST_OPT_IN" == yes ]]
  fi
}
'''


class TailscaleSetupTests(unittest.TestCase):
    def run_setup(self, profile="robot", backend="Running", opt_in="yes",
                  exit_node="yes", fail="", interactive=True):
        with tempfile.TemporaryDirectory(prefix="dotfiles-tailscale-test-") as tmp:
            log = Path(tmp) / "calls.tsv"
            env = dict(os.environ, TAILSCALE_TEST_INSTALLER=str(INSTALLER),
                       TAILSCALE_TEST_PROFILE=profile, TAILSCALE_TEST_LOG=str(log),
                       TAILSCALE_TEST_BACKEND=backend, TAILSCALE_TEST_OPT_IN=opt_in,
                       TAILSCALE_TEST_EXIT=exit_node, TAILSCALE_TEST_FAIL=fail)
            script = MOCKS + (CONFIRM if interactive else "") + "\nconfigure_tailscale\n"
            result = subprocess.run(["bash"], input=script, env=env, text=True,
                                    capture_output=True, timeout=10)
            calls = [line.split("\t") for line in log.read_text().splitlines()] if log.exists() else []
        return result, calls

    def test_declining_preserves_existing_settings(self):
        for profile in ("robot", "computer"):
            with self.subTest(profile=profile):
                result, calls = self.run_setup(profile=profile, opt_in="no")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual([c for c in calls if c[0] != "confirm"], [])

    def test_noninteractive_does_not_change_networking(self):
        for profile in ("robot", "computer"):
            with self.subTest(profile=profile):
                result, calls = self.run_setup(profile=profile, interactive=False)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(calls, [])

    def test_first_login_keeps_robot_network_policy(self):
        for backend in ("NeedsLogin", "NoState"):
            with self.subTest(backend=backend):
                result, calls = self.run_setup(backend=backend)
                self.assertEqual(result.returncode, 0, result.stderr)
                for action in ("set", "up"):
                    call = next(c for c in calls if c[:2] == ["tailscale", action])
                    self.assertEqual(set(call[2:]), ROBOT_FLAGS)

    def test_existing_robot_clears_exit_before_reconnecting_and_enabling_boot(self):
        for backend in ("Running", "Stopped", "NeedsMachineAuth"):
            with self.subTest(backend=backend):
                result, calls = self.run_setup(backend=backend)
                self.assertEqual(result.returncode, 0, result.stderr)
                policy = next(c for c in calls if c[:2] == ["tailscale", "set"])
                self.assertEqual(set(policy[2:]), ROBOT_FLAGS)
                # Reconnect without resetting unrelated saved preferences.
                self.assertIn(["tailscale", "up"], calls)
                self.assertLess(calls.index(policy), calls.index(["tailscale", "up"]))
                self.assertLess(calls.index(["tailscale", "up"]),
                                calls.index(["systemctl", "enable", "tailscaled"]))

    def test_robot_never_offers_or_selects_hetzner(self):
        result, calls = self.run_setup(exit_node="yes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len([c for c in calls if c[0] == "confirm"]), 1)
        self.assertFalse(any("100.78.131.72" in arg for c in calls for arg in c))
        self.assertFalse(any(c[:2] == ["systemctl", "disable"] for c in calls))

    def test_computer_can_still_select_hetzner_with_lan_access(self):
        result, calls = self.run_setup(profile="computer", exit_node="yes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(["systemctl", "enable", "--now", "tailscaled"], calls)
        self.assertIn(["tailscale", "up"], calls)
        self.assertIn(["tailscale", "set", "--exit-node=100.78.131.72",
                       "--exit-node-allow-lan-access=true"], calls)
        self.assertFalse(any(arg.startswith("--accept-") for c in calls for arg in c))

    def test_computer_keeps_existing_exit_when_declined(self):
        result, calls = self.run_setup(profile="computer", exit_node="no")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(c[:2] == ["tailscale", "set"] for c in calls))

    def test_robot_setup_failures_do_not_proceed_to_enable_boot(self):
        for fail in ("systemctl start", "tailscale set", "tailscale status", "tailscale up"):
            with self.subTest(fail=fail):
                result, calls = self.run_setup(fail=fail)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(["systemctl", "enable", "tailscaled"], calls)

    def test_service_state_is_checked_for_both_profiles(self):
        for profile in ("robot", "computer"):
            with self.subTest(profile=profile):
                result, calls = self.run_setup(profile=profile)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(["systemctl", "is-enabled", "--quiet", "tailscaled"], calls)
                self.assertIn(["systemctl", "is-active", "--quiet", "tailscaled"], calls)

    def test_service_verification_failures_are_reported(self):
        for fail in ("systemctl enable", "systemctl is-enabled", "systemctl is-active"):
            with self.subTest(fail=fail):
                result, _ = self.run_setup(fail=fail)
                self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
