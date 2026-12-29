"""Check the launchers against their public contract and generated lockfiles."""

import shutil
import tomllib
import unittest

from integration_helpers import Machine, ROOT, WINDOWS


def toml(file):
    return tomllib.loads(file.read_text(encoding="utf-8"))


class Pins(unittest.TestCase):
    def test_every_tool_has_the_right_global_lock(self):
        declared = {}
        for file in ROOT.glob("conf.d/*/mise*.toml"):
            manifest = toml(file)
            # Keep bootstrap tasks out of modules so staging cannot trigger them.
            self.assertNotIn("bootstrap", manifest.get("tasks", {}))
            if tools := manifest.get("tools"):
                declared.setdefault(file.with_suffix(".lock").name, {}).update(tools)
        self.assertEqual(set(declared), {p.name for p in ROOT.glob("mise*.lock")})
        for name, tools in declared.items():
            lock = toml(ROOT / name)["tools"]
            self.assertEqual({k: [v["version"] for v in rows] for k, rows in lock.items()},
                             {k: [v] for k, v in tools.items()}, name)
        self.assertEqual(set(declared["mise.personal.lock"]), {"bitwarden", "bitwarden-secrets-manager"})
        self.assertFalse(set(declared["mise.lock"]) & set(toml(ROOT / ".config/mise.toml")["tools"]))

    def test_launcher_versions(self):
        minimum = toml(ROOT / "conf.d/base/mise.toml")["min_version"]
        tools = toml(ROOT / "conf.d/cli-tools/mise.toml")["tools"]
        for suffix in ("sh", "ps1"):
            for name in ("install", "dotfiles"):
                script = (ROOT / "bin" / f"{name}.{suffix}").read_text(encoding="utf-8")
                self.assertIn(minimum, script)
            self.assertIn(tools["gum"], script)
            if suffix == "sh":
                self.assertIn(tools["jq"], script)
        self.assertIn(minimum, (ROOT / ".github/workflows/bootstrap.yml").read_text())


class Commands(Machine):
    def test_public_interface(self):
        shells = []
        if not WINDOWS:
            shells.append((["bash"], "sh", "--help", "--plain", "--yes"))
        ps = shutil.which("powershell" if WINDOWS else "pwsh")
        if ps:
            shells.append(([ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File"],
                           "ps1", "-Help", "-Plain", "-Yes"))
        self.assertTrue(shells)
        for shell, suffix, help_flag, plain, yes in shells:
            with self.subTest(shell=suffix):
                cli = [*shell, str(ROOT / "bin" / ("dotfiles." + suffix))]
                install = [*shell, str(ROOT / "bin" / ("install." + suffix))]
                help_text = self.run_cmd(*cli, help_flag).stdout.lower()
                for word in ("apply", "update", "upgrade", "status", "preview", "doctor",
                             "purpose", "logs", plain.lower(), yes.lower()):
                    self.assertIn(word, help_text)
                self.assertNotEqual(self.run_cmd(*cli, "unknown", ok=False).returncode, 0)
                purpose = "--purpose" if suffix == "sh" else "-Purpose"
                for args in ([yes], [yes, purpose, "personal", purpose, "work"]):
                    result = self.run_cmd(*install, *args, ok=False)
                    self.assertNotEqual(result.returncode, 0, args)
                    self.assertIn("purpose", result.stderr.lower(), args)
                self.assertFalse(self.config.exists())


if __name__ == "__main__":
    unittest.main()
