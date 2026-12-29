"""Check actual mise discovery, platform overrides and Git identity preservation."""

import shutil
import sys
import unittest
from integration_helpers import Machine, WINDOWS

COMMON = set("bat claude fd fzf github-cli gum herdr jq lazygit neovim node ripgrep starship worktrunk zoxide".split())
PERSONAL = {"bitwarden", "bitwarden-secrets-manager"}
LAYERS = [
    "unix,linux,arch,linux-x64",
    "unix,linux,debian,linux-x64",
    "unix,linux,arch,wsl,linux-x64",
    "unix,linux,debian,wsl,linux-x64",
    "unix,macos,macos-arm64",
    "windows,windows-x64",
]


class Discovery(Machine):
    def test_native_adoption(self):
        self.assertFalse(self.config.exists())
        self.run_cmd("mise", "-E", "personal", "bootstrap", "--adopt", self.origin.as_uri(),
                     "--save-env", "--only", "task", "--yes", MISE_AUTO_ENV="1")
        # --save-env alone doesn't enable the OS layers. The migration suites
        # exercise the pre-packages hook that persists the second setting.
        local = self.config / "miserc.local.toml"
        with local.open("a") as f:
            f.write("\nauto_env = true\n")
        for purpose in ("personal", "work"):
            if purpose == "work":
                local.write_text('auto_env = true\nenv = ["work"]\n')
            configs = [c["path"].replace("\\", "/") for c in self.mise("config", "ls")]
            platform = "windows" if WINDOWS else "unix"
            self.assertTrue(any(p.endswith(f"/base/mise.{platform}.toml") for p in configs))
            self.assertFalse(any(p.endswith("/.config/mise.toml") for p in configs))
            tools = set(self.mise("ls", "--current"))
            self.assertTrue(COMMON <= tools)
            self.assertEqual(tools & PERSONAL, PERSONAL if purpose == "personal" else set())
            self.assertFalse(tools & {"hk", "shellcheck", "actionlint", "rumdl", "tombi"})
            targets = {f["target"].replace("\\", "/") for f in self.mise("dot", "ls")["files"]}
            self.assertIn("~/.local/bin/dotfiles" + (".ps1" if WINDOWS else ""), targets)
        result = self.run_cmd("mise", "-E", "personal,work", "config", "ls", ok=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("personal or work", result.stderr)

    @unittest.skipUnless(sys.platform == "linux", "simulate the full matrix on Linux")
    def test_platform_matrix(self):
        self.clone()
        # Simulate the environments explicitly. Native auto-detection is tested
        # separately on the runner. No packages, services or keys are changed.
        for layers in LAYERS:
            for purpose in ("personal", "work"):
                with self.subTest(layers=layers, purpose=purpose):
                    env = dict(MISE_AUTO_ENV="0", MISE_ENV=f"{layers},{purpose}")
                    expected = COMMON.copy()
                    if purpose == "personal":
                        expected.update(PERSONAL)
                    if "linux" in layers:
                        expected.update({"btop", "eza"})
                    if "wsl" in layers:
                        expected.add("github:mame/wsl2-ssh-agent")
                    self.assertEqual(set(self.mise("ls", "--current", **env)), expected)
                    plan = self.mise("bootstrap", "plan", "--unprivileged", **env)
                    ids = {(r["id"]["kind"], r["id"]["name"]) for r in plan["resources"]}
                    desktop = {name for kind, name in ids if kind == "package"
                               and ("spotify" in name.lower() or "bitwarden" in name.lower())}
                    apps = set()
                    if "arch" in layers and "wsl" not in layers:
                        apps.add("pacman:spotify-launcher")
                        if purpose == "personal":
                            apps.add("pacman:bitwarden")
                    elif "windows" in layers:
                        apps.add("winget:Spotify.Spotify")
                        if purpose == "personal":
                            apps.add("winget:Bitwarden.Bitwarden")
                    elif "macos" in layers:
                        apps.add("brew-cask:spotify")
                    self.assertEqual(desktop, apps)
                    if "wsl" in layers:
                        self.assertIn(("user-service", "wsl2-ssh-agent"), ids)
                        targets = {f["target"].replace("\\", "/") for f in self.mise("dot", "ls", **env)["files"]}
                        for target in ("nvim/plugin/wsl.lua", "zsh/conf.d/wsl.zsh", "zsh/bin/wsl-open",
                                       "zsh/bin/pbcopy", "zsh/bin/pbpaste"):
                            self.assertIn("~/.config/" + target, targets)

    @unittest.skipUnless(not WINDOWS and shutil.which("zsh"), "requires Zsh")
    def test_new_login_shell_keeps_custom_locations(self):
        self.clone("work")
        # Only shell configuration is deployed. No SSH or package hooks.
        for module in (self.config / "conf.d").iterdir():
            if module.name != "shell":
                module.rename(self.config / module.name)
        (self.config / "config.local.toml").write_text('[vars]\nssh_identity_agent = ""\n')
        custom = str(self.home / "custom config")
        data = str(self.home / "tool data")
        self.run_cmd("mise", "dot", "apply", "--yes")
        output = self.run_cmd("zsh", "-lc",
                              'print -rl -- "$XDG_CONFIG_HOME" "$ZDOTDIR" "$path[1]"',
                              XDG_CONFIG_HOME=custom, MISE_DATA_DIR=data)
        self.assertEqual(output.stdout.splitlines(), [custom, str(self.home / ".config/zsh"), data + "/shims"])

    def test_missing_platform_stops_before_packages(self):
        self.clone()
        # Even a regression in the guard cannot install packages in this test.
        for module in (self.config / "conf.d").iterdir():
            if module.name != "base":
                module.rename(self.config / module.name)
        result = self.run_cmd("mise", "bootstrap", "--only", "packages", "--yes",
                              MISE_AUTO_ENV="0", ok=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("dotfiles installer", result.stderr)
        calls = self.home / "calls"
        if calls.exists():
            self.assertLessEqual(set(calls.read_text().splitlines()), {"sudo -n true"})


class Identity(Machine):
    def test_existing_override_survives_both_purposes(self):
        self.clone()
        # Exercise only Git templates, without invoking the platform SSH setup.
        for fragment in (self.config / "conf.d/ssh").glob("mise.*.toml"):
            fragment.unlink()
        local = self.home / ".config/git/config.local"
        local.parent.mkdir()
        manual = b"[user]\n  name = Machine\n  signingkey = custom\n"
        local.write_bytes(manual)
        for purpose in ("work", "personal"):
            self.run_cmd("mise", "-E", purpose, "dot", "apply", "--yes", "~/.config/git/config.local")
            self.assertEqual(local.read_bytes(), manual)


if __name__ == "__main__":
    unittest.main()
