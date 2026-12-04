"""Canonical JSON encoding and the digests built on it (contract §7)."""

import hashlib
import json
from collections.abc import Iterable, Sequence
from typing import Any


def canon(obj: Any) -> bytes:
    return json.dumps(
        obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False
    ).encode("utf-8")


def digest(kind: str, data: Any) -> str:
    return hashlib.sha256(canon({"v": 1, "kind": kind, "data": data})).hexdigest()


def short(d: str) -> str:
    return d[:16]


def sha256_text(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def sorted_canon(items: Iterable[Any]) -> list[Any]:
    """Order an unordered collection by the canonical encoding of each element."""
    return sorted(items, key=canon)


def progress_digest(
    issue: str,
    criteria: str | None,
    *,
    status: Sequence[tuple[int, str]],
    level: str,
    pr: tuple[int, str] | None,
    ops: Iterable[str],
) -> str:
    """status: (index, status) per criterion in issue order; only met and partial count."""
    return digest(
        "progress",
        {
            "issue": issue,
            "criteria": criteria,
            "status": [[i, s] for i, s in status if s in ("met", "partial")],
            "level": level,
            "pr": list(pr) if pr is not None else None,
            "ops": sorted(set(ops)),
        },
    )


def blocker_digest(issue: str, blocker: str, state: str) -> str:
    return digest("blocker", {"issue": issue, "blocker": blocker, "state": state})


def completion_digest(
    issue: str, criteria: str, ac: Sequence[tuple[int, str, Iterable[dict]]], ci: Iterable[dict]
) -> str:
    """ac: (index, status, canonical refs) per criterion in issue order."""
    return digest(
        "completion-evidence",
        {
            "issue": issue,
            "criteria": criteria,
            "ac": [{"i": i, "status": s, "refs": sorted_canon(refs)} for i, s, refs in ac],
            "ci": sorted_canon(ci),
        },
    )


def milestone_id(
    issue: str, kind: str, *, blocker: str | None = None, criteria: str | None = None
) -> str:
    """The 16-hex milestone id m of a marker."""
    data: dict[str, Any] = {"issue": issue, "kind": kind}
    if kind == "blocker":
        data["blocker"] = blocker
    elif kind == "completion":
        data["criteria"] = criteria
    elif kind != "progress":
        raise ValueError("unknown milestone kind")
    return short(digest("milestone", data))
