"""Comment text rules: marker, length, plain-text checks, secrets (contract §8)."""

import re
import unicodedata
from typing import NamedTuple

MARKER_RE = re.compile(
    r"^<!-- issue-reconciler:v1 kind=(progress|blocker|completion) "
    r"m=([0-9a-f]{16}) fp=([0-9a-f]{16}) id=([0-9a-f]{32}) -->$"
)
MARKER_SEP = "\n\n"
LIMITS = {"progress": 150, "blocker": 150, "completion": 350}
MAX_LINES = 3


class MarkerFields(NamedTuple):
    kind: str
    m: str
    fp: str
    id: str


def format_marker(kind: str, m: str, fp: str, intent_id: str) -> str:
    marker = f"<!-- issue-reconciler:v1 kind={kind} m={m} fp={fp} id={intent_id} -->"
    if not MARKER_RE.fullmatch(marker):
        raise ValueError("invalid marker fields")
    return marker


def with_marker(text: str, marker: str) -> str:
    return text + MARKER_SEP + marker


def _split(body: str) -> tuple[str, MarkerFields | None]:
    body = body.replace("\r\n", "\n")
    visible, sep, last = body.rpartition(MARKER_SEP)
    if sep and (match := MARKER_RE.fullmatch(last)):
        return visible, MarkerFields(*match.groups())
    return body, None


def parse_marker(body: str) -> MarkerFields | None:
    """Marker fields when the body ends with exactly one trailing marker line."""
    return _split(body)[1]


def visible_body(body: str) -> str:
    return _split(body)[0]


def visible_length(s: str) -> int:
    return len(s)


# Secrets in comment text; first match wins.
SECRET_RULES: list[tuple[str, re.Pattern[str]]] = [
    ("github_token", re.compile(r"\b(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})")),
    ("aws_key_id", re.compile(r"\b(AKIA|ASIA)[0-9A-Z]{16}\b")),
    ("private_key", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY")),
    ("jwt", re.compile(r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")),
    ("url_credentials", re.compile(r"[A-Za-z][A-Za-z0-9+.-]*://[^\s/@:]+:[^\s/@]+@")),
    ("assignment", re.compile(r"(?i)(password|secret|token|apikey)\s*[:=]\s*\S+")),
]


def secret_scan(text: str) -> str | None:
    return next((name for name, rx in SECRET_RULES if rx.search(text)), None)


MENTION_RE = re.compile(r"(?<![\w.])@[A-Za-z0-9][A-Za-z0-9-]*")
_BIDI = set("\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069")
_MARKUP = [
    re.compile(r"<!--"),
    re.compile(r"</?[A-Za-z][A-Za-z0-9-]*(\s[^<>]*)?/?>"),
    re.compile(r"(?m)^ {0,3}#{1,6}(\s|$)"),
    re.compile(r"```|~~~"),
    re.compile(r"(?m)^\s*\|.*\|\s*$"),
    re.compile(r"(?m)^\s*\|?\s*:?-{3,}:?\s*\|"),
    re.compile(r"!\["),
    re.compile(r"\*\*|__"),
]


def _has_control(text: str) -> bool:
    return any((unicodedata.category(c) == "Cc" and c != "\n") or c in _BIDI for c in text)


def check_plain(text: str, limit: int) -> str | None:
    """Reason code why text is not an acceptable plain comment, or None."""
    if secret_scan(text):
        return "leak_detected"
    if not text or text != text.strip() or _has_control(text):
        return "format_invalid"
    if len(text.split("\n")) > MAX_LINES:
        return "format_invalid"
    if any(rx.search(text) for rx in _MARKUP):
        return "format_invalid"
    if MENTION_RE.search(text):
        return "mention"
    if visible_length(text) > limit:
        return "overlength"
    return None


_TITLE_DROP = set("*_`[]#<>|\\")
TITLE_MAX = 80


def sanitize_title(s: str) -> str:
    kept = []
    for c in s:
        if c.isspace():
            kept.append(" ")
        elif c not in _TITLE_DROP and c not in _BIDI and unicodedata.category(c) != "Cc":
            kept.append(c)
    title = " ".join("".join(kept).split())
    if len(title) > TITLE_MAX:
        title = title[: TITLE_MAX - 1].rstrip() + "…"
    return title
