"""Git access with fixed argv; never through a shell."""

import os
import subprocess
from pathlib import Path

GIT_TIMEOUT = 5.0


class GitError(Exception):
    pass


def run_git(path: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    env = {**os.environ, "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0"}
    try:
        proc = subprocess.run(
            ["git", "-C", str(path), *args],
            shell=False,
            capture_output=True,
            text=True,
            env=env,
            timeout=GIT_TIMEOUT,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        raise GitError(type(e).__name__) from e
    if check and proc.returncode != 0:
        raise GitError(f"git {args[0]} rc={proc.returncode}")
    return proc
