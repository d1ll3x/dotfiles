"""Repository and issue identifiers, and the path components built from them."""

import re
from dataclasses import dataclass

_COMPONENT = re.compile(r"[a-z0-9._-]{1,100}")


def safe_component(s: str) -> str:
    """Return s if it is safe as a single state path component, else raise."""
    if not isinstance(s, str) or not _COMPONENT.fullmatch(s) or s in {".", ".."}:
        raise ValueError("unsafe path component")
    return s


@dataclass(frozen=True)
class RepoIdentity:
    host: str
    owner: str
    repo: str
    remote: str = "origin"

    def __post_init__(self) -> None:
        for name in ("host", "owner", "repo"):
            value = getattr(self, name)
            if not isinstance(value, str):
                raise ValueError(f"{name} must be a string")
            object.__setattr__(self, name, safe_component(value.lower()))

    @property
    def slug(self) -> str:
        return f"{self.owner}/{self.repo}"

    @property
    def gh_repo(self) -> str:
        return f"{self.host}/{self.owner}/{self.repo}"


@dataclass(frozen=True)
class IssueRef:
    repo: RepoIdentity
    number: int

    def __post_init__(self) -> None:
        if isinstance(self.number, bool) or not isinstance(self.number, int) or self.number < 1:
            raise ValueError("issue number must be a positive integer")

    @property
    def key(self) -> str:
        return f"{self.repo.gh_repo}#{self.number}"
