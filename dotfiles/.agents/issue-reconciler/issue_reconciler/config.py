"""Private per-machine configuration and the on/off/dry-run switch (contract §4)."""

import os
import re
import tomllib
from collections.abc import Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Literal

from .git import GitError, run_git
from .ids import RepoIdentity

WRITE_MODES = frozenset({"interactive", "autopilot", "noninteractive"})
CLOSURE = ("manual", "agent")
COMMAND_KEYS = ("test", "ops")
_HOST_KEYS = {"enabled", "account", "write_modes", "repos", "closure"}
_TOP_KEYS = {"version", "hosts", "commands"}
_SLUG = re.compile(r"[a-z0-9._-]{1,100}/[a-z0-9._-]{1,100}")
_HOST = re.compile(r"[a-z0-9.-]{1,253}")

Switch = Literal["on", "off", "dry-run"]


@dataclass(frozen=True)
class HostConfig:
    enabled: bool
    account: str
    write_modes: frozenset[str]
    repos: frozenset[str] | None
    closure: Literal["manual", "agent"]


@dataclass(frozen=True)
class Config:
    hosts: dict[str, HostConfig]
    error: str | None
    commands: dict[str, tuple[str, ...]] = field(default_factory=dict)


class _Invalid(Exception):
    pass


def config_path() -> Path:
    base = os.environ.get("XDG_CONFIG_HOME", "")
    root = Path(base) if base.startswith("/") else Path.home() / ".config"
    return root / "issue-reconciler" / "config.toml"


def _str_list(value: object, what: str) -> list[str]:
    if not isinstance(value, list) or not all(isinstance(v, str) and v.strip() for v in value):
        raise _Invalid(what)
    return value


def _host(raw: object) -> HostConfig:
    if not isinstance(raw, dict) or set(raw) - _HOST_KEYS:
        raise _Invalid("unknown_key")
    enabled = raw.get("enabled", False)
    account = raw.get("account")
    modes = set(_str_list(raw.get("write_modes", []), "write_modes"))
    closure = raw.get("closure", "manual")
    if not isinstance(enabled, bool):
        raise _Invalid("enabled")
    if not isinstance(account, str) or not account.strip():
        raise _Invalid("account")
    if modes - WRITE_MODES:
        raise _Invalid("write_modes")
    if closure not in CLOSURE:
        raise _Invalid("closure")
    repos = None
    if "repos" in raw:
        repos = frozenset(r.lower() for r in _str_list(raw["repos"], "repos"))
        if not all(_SLUG.fullmatch(r) for r in repos):
            raise _Invalid("repos")
    return HostConfig(enabled, account.strip(), frozenset(modes), repos, closure)


def _parse(doc: dict) -> Config:
    if set(doc) - _TOP_KEYS:
        raise _Invalid("unknown_key")
    version = doc.get("version")
    if isinstance(version, bool) or version != 1:
        raise _Invalid("version")
    hosts_raw = doc.get("hosts", {})
    commands_raw = doc.get("commands", {})
    if not isinstance(hosts_raw, dict) or not isinstance(commands_raw, dict):
        raise _Invalid("unknown_key")
    hosts: dict[str, HostConfig] = {}
    for name, raw in hosts_raw.items():
        host = name.lower()
        if host in hosts or not _HOST.fullmatch(host):
            raise _Invalid("host")
        hosts[host] = _host(raw)
    if set(commands_raw) - set(COMMAND_KEYS):
        raise _Invalid("unknown_key")
    commands = {k: tuple(_str_list(v, "commands")) for k, v in commands_raw.items()}
    return Config(hosts=hosts, error=None, commands=commands)


def load_config() -> Config:
    try:
        data = config_path().read_bytes()
    except FileNotFoundError:
        return Config(hosts={}, error=None)
    except OSError:
        return Config(hosts={}, error="unreadable")
    try:
        return _parse(tomllib.loads(data.decode("utf-8")))
    except UnicodeDecodeError, tomllib.TOMLDecodeError:
        return Config(hosts={}, error="toml")
    except _Invalid as e:
        return Config(hosts={}, error=str(e))


def scope_reason(cfg: Config, repo: RepoIdentity) -> str | None:
    """Reason code why writes are disabled for repo, or None when in scope."""
    if cfg.error:
        return "config_invalid"
    host = cfg.hosts.get(repo.host.lower())
    if host is None or not host.enabled:
        return "host_disabled"
    if host.repos is not None and repo.slug.lower() not in host.repos:
        return "repo_not_in_scope"
    return None


def host_scope(cfg: Config, repo: RepoIdentity) -> HostConfig | None:
    if scope_reason(cfg, repo):
        return None
    return cfg.hosts[repo.host.lower()]


def switch_reason(repo_path: Path, env: Mapping[str, str]) -> tuple[Switch, str | None]:
    """The switch state and its reason code (None when on)."""
    value = env.get("ISSUE_RECONCILER", "")
    if value not in ("", "on", "off", "dry-run"):
        return "off", "env_invalid"
    if value == "off":
        return "off", "off"
    try:
        proc = run_git(
            repo_path, "config", "--type=bool", "--get", "issue-reconciler.enabled", check=False
        )
        if proc.returncode == 0 and proc.stdout.strip() == "false":
            return "off", "opt_out"
    except GitError:
        pass
    if value == "dry-run":
        return "dry-run", "dry_run"
    return "on", None


def switch(repo_path: Path, env: Mapping[str, str]) -> Switch:
    return switch_reason(repo_path, env)[0]
