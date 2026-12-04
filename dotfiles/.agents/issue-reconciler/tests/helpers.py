"""Shared test scaffolding: isolated HOME/XDG dirs and throwaway git repos."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HOST = "ghes.example.test"
OWNER = "octo-org"
REPO = "sandbox"
ACCOUNT = "alice"
REMOTE_URL = f"https://{HOST}/{OWNER}/{REPO}.git"

DEFAULT_CONFIG = f"""\
version = 1

[hosts."{HOST}"]
enabled = true
account = "{ACCOUNT}"
write_modes = ["interactive"]
repos = ["{OWNER}/{REPO}"]
"""

_DROP_ENV = (
    "GH_TOKEN",
    "GITHUB_TOKEN",
    "GH_ENTERPRISE_TOKEN",
    "GITHUB_ENTERPRISE_TOKEN",
    "GH_HOST",
    "GH_REPO",
    "GH_CONFIG_DIR",
    "ISSUE_RECONCILER",
    "ISSUE_RECONCILER_DEBUG",
    "COPILOT_AGENT_SESSION_ID",
    "GIT_DIR",
    "GIT_WORK_TREE",
)


class IsolatedCase(unittest.TestCase):
    """Every test gets a fresh HOME, XDG dirs and COPILOT_HOME under a temp dir."""

    def setUp(self) -> None:
        super().setUp()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.home = self.tmp / "home"
        env = {k: v for k, v in os.environ.items() if k not in _DROP_ENV}
        env.update(
            HOME=str(self.home),
            XDG_CONFIG_HOME=str(self.home / ".config"),
            XDG_STATE_HOME=str(self.home / ".local/state"),
            COPILOT_HOME=str(self.home / ".copilot"),
            GIT_CONFIG_GLOBAL="/dev/null",
            GIT_CONFIG_NOSYSTEM="1",
            GIT_AUTHOR_NAME="Test",
            GIT_AUTHOR_EMAIL="test@example.test",
            GIT_COMMITTER_NAME="Test",
            GIT_COMMITTER_EMAIL="test@example.test",
            PYTHONDONTWRITEBYTECODE="1",
        )
        self.home.mkdir()
        patcher = mock.patch.dict(os.environ, env, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)

    def git(self, repo: Path, *args: str) -> str:
        return subprocess.run(
            ["git", "-C", str(repo), *args], check=True, capture_output=True, text=True
        ).stdout.strip()

    def make_repo(self, remote_url: str = REMOTE_URL, branch: str = "main") -> Path:
        """A repo with one commit on `branch` and remote `origin` at remote_url."""
        repo = Path(tempfile.mkdtemp(dir=self.tmp, prefix="repo-"))
        self.git(repo, "init", "-q", "-b", branch)
        self.git(repo, "commit", "-q", "--allow-empty", "-m", "initial")
        if remote_url:
            self.git(repo, "remote", "add", "origin", remote_url)
        return repo

    def commit(self, repo: Path, message: str) -> str:
        self.git(repo, "commit", "-q", "--allow-empty", "-m", message)
        return self.git(repo, "rev-parse", "HEAD")

    def write_config(self, text: str = DEFAULT_CONFIG) -> Path:
        path = self.home / ".config/issue-reconciler/config.toml"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path
