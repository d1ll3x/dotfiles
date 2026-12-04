"""Classify shell commands as issue-relevant `test` or `ops` work (D5)."""

import re
import shlex
from collections.abc import Mapping, Sequence
from pathlib import PurePosixPath
from typing import Literal

Class = Literal["test", "ops"]

_SPLIT = re.compile(r"&&|\|\||[;|\n]")
_ASSIGN = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")
_RANK = {None: 0, "test": 1, "ops": 2}


def _expand(entries: Sequence[str]) -> list[tuple[str, ...]]:
    """'kubectl apply|rollout' → [('kubectl', 'apply'), ('kubectl', 'rollout')]."""
    out: list[tuple[str, ...]] = []
    for entry in entries:
        *head, last = entry.split()
        out.extend((*head, alt) for alt in last.split("|"))
    return out


BUILTIN: dict[str, list[tuple[str, ...]]] = {
    "test": _expand(
        [
            "pytest",
            "python -m pytest",
            "python3 -m pytest",
            "python -m unittest",
            "python3 -m unittest",
            "go test",
            "cargo test",
            "npm test",
            "npm run test",
            "pnpm test",
            "yarn test",
            "make test|check",
            "mise run test|lint",
            "hk check",
            "ansible-lint",
            "molecule test",
            "terraform validate|plan",
            "tofu plan",
            "helm lint",
            "kubeconform",
            "bats",
        ]
    ),
    "ops": _expand(
        [
            "kubectl apply|rollout|delete|patch|scale|set|replace|create",
            "helm install|upgrade|uninstall|rollback",
            "terraform apply|destroy",
            "tofu apply|destroy",
            "ansible-playbook",
            "talosctl apply-config|upgrade|upgrade-k8s|reset|bootstrap",
            "omnictl apply|delete|cluster",
            "argocd app sync|rollback",
            "flux reconcile",
            "gh workflow run",
            "gh run rerun",
            "systemctl restart|reload|start|stop|enable",
            "docker compose up",
            "podman compose up",
        ]
    ),
}

# Wrapper → options that consume the next token.
_WRAPPERS = {
    "env": {"-u", "--unset", "-C", "--chdir", "-S"},
    "sudo": {"-u", "-g", "-C", "-D", "-h", "-p", "-r", "-t", "-U"},
    "nice": {"-n", "--adjustment"},
    "time": {"-f", "--format", "-o", "--output"},
    "timeout": {"-s", "--signal", "-k", "--kill-after"},
}


def _tokens(segment: str) -> list[str]:
    try:
        return shlex.split(segment)
    except ValueError:
        return segment.split()


def _skip_options(tokens: list[str], with_arg: set[str]) -> list[str]:
    while tokens and tokens[0].startswith("-") and tokens[0] != "--":
        opt = tokens.pop(0)
        if opt in with_arg and tokens:
            tokens.pop(0)
    return tokens


def _strip(tokens: list[str]) -> list[str]:
    """Drop env assignments and wrappers in front of the real command."""
    while tokens:
        head = tokens[0]
        if _ASSIGN.match(head):
            tokens = tokens[1:]
        elif head in _WRAPPERS:
            tokens = _skip_options(tokens[1:], _WRAPPERS[head])
            if head == "timeout" and tokens:
                tokens = tokens[1:]
        elif head == "mise" and len(tokens) > 1 and tokens[1] in ("exec", "x"):
            if "--" not in tokens:
                return []
            tokens = tokens[tokens.index("--") + 1 :]
        else:
            return tokens
    return tokens


def _segment_class(segment: str, table: Mapping[str, list[tuple[str, ...]]]) -> Class | None:
    tokens = _strip(_tokens(segment))
    if not tokens or tokens[0] == "cd":
        return None
    tokens[0] = PurePosixPath(tokens[0]).name
    best: Class | None = None
    for cls in ("test", "ops"):
        if any(tuple(tokens[: len(p)]) == p for p in table[cls]):
            best = cls
    return best


def classify(command: str, extra: Mapping[str, Sequence[str]]) -> Class | None:
    table = {
        cls: BUILTIN[cls] + [tuple(_tokens(e)) for e in extra.get(cls, ()) if e.strip()]
        for cls in ("test", "ops")
    }
    result: Class | None = None
    for segment in _SPLIT.split(command):
        cls = _segment_class(segment, table)
        if _RANK[cls] > _RANK[result]:
            result = cls
    return result
