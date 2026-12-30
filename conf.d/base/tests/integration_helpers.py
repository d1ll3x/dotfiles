"""Public command tests use a fresh home and a local Git origin per case."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
WINDOWS = os.name == "nt"


class Machine(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="dotfiles test ")
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.home = root / "home"
        self.home.mkdir()
        self.config = self.home / ".config/mise"
        self.origin = root / "origin"
        stubs = root / "stubs"
        stubs.mkdir()
        for name in ("sudo", "chsh",
                     "systemctl", "ssh-keygen", "ssh-add", "curl", "wget", "gh"):
            stub = stubs / (name + ".cmd" if WINDOWS else name)
            stub.write_text(("@echo off\necho " + name + ">>calls\nexit /b 97\n") if WINDOWS
                            else f"#!/bin/sh\necho {name} $* >>calls\nexit 97\n")
            stub.chmod(0o755)
        self.env = {k: os.environ[k] for k in ("SystemRoot", "SystemDrive", "WINDIR", "COMSPEC", "PATHEXT", "OS", "LANG", "PROCESSOR_ARCHITECTURE", "ProgramFiles", "ProgramFiles(x86)", "CommonProgramFiles", "ProgramData", "ALLUSERSPROFILE", "PSModulePath")
                    if k in os.environ}
        self.env.update(
            PATH=str(stubs) + os.pathsep + os.environ["PATH"],
            HOME=str(self.home), USERPROFILE=str(self.home), MISE_TILDE_HOME=str(self.home), TEMP=str(root), TMP=str(root),
            TMPDIR=str(root), APPDATA=str(self.home / "roaming"), LOCALAPPDATA=str(self.home / "local"),
            XDG_CONFIG_HOME=str(self.home / ".config"), XDG_CACHE_HOME=str(self.home / ".cache"),
            XDG_STATE_HOME=str(self.home / ".local/state"), XDG_DATA_HOME=str(self.home / ".local/share"),
            MISE_CONFIG_DIR=str(self.config), MISE_SYSTEM_CONFIG_DIR=str(root / "system"),
            MISE_OFFLINE="1", GIT_CONFIG_GLOBAL=str(root / "gitconfig"), GIT_CONFIG_NOSYSTEM="1",
            GIT_TERMINAL_PROMPT="0", DOTFILES_REPO=self.origin.as_uri(),
        )
        for name in ("APPDATA", "LOCALAPPDATA"):
            Path(self.env[name]).mkdir()
        # Copy only the public files needed for bootstrap. Never copy a user's
        # .git, local overrides or saved answers into the test repository.
        self.origin.mkdir()
        for name in ("conf.d", "bin", ".config"):
            shutil.copytree(ROOT / name, self.origin / name,
                            ignore=shutil.ignore_patterns("__pycache__", "*.local.toml"))
        for source in [ROOT / ".gitignore", *ROOT.glob("mise*.lock")]:
            shutil.copy(source, self.origin)
        self.run_cmd("git", "init", "-q", "-b", "main", str(self.origin))
        self.run_cmd("git", "-C", str(self.origin), "add", ".")
        self.run_cmd("git", "-C", str(self.origin), "-c", "user.name=Test",
                     "-c", "user.email=test@example.org", "commit", "-qm", "fixture")

    def run_cmd(self, *args, ok=True, **env):
        result = subprocess.run(args, cwd=self.home, env={**self.env, **env},
                                capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=120)
        if ok and result.returncode:
            self.fail(f"{args} exited {result.returncode}\n{result.stdout}\n{result.stderr}")
        return result

    def mise(self, *args, **env):
        return json.loads(self.run_cmd("mise", *args, "--json", **env).stdout)

    def clone(self, purpose="personal"):
        self.run_cmd("git", "clone", "-q", self.origin.as_uri(), str(self.config))
        (self.config / "miserc.local.toml").write_text(f'auto_env = true\nenv = ["{purpose}"]\n')
