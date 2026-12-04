"""Assessment wire-format constants (contract §15)."""

SCHEMA_ID = "issue-reconciler/assessment/v1"
OUTCOMES = ("none", "progress", "blocker", "complete")
MARKER_KIND = {"progress": "progress", "blocker": "blocker", "complete": "completion"}
STATUSES = ("met", "partial", "unmet", "unknown")
LEVELS = ("proposed", "implemented", "committed", "pushed", "merged", "verified")
EVIDENCE_KINDS = ("commit", "merged_pr", "ci", "tool_call", "decision")
BLOCKER_KEY_RE = r"^[a-z0-9][a-z0-9-]{0,39}$"
MILESTONE_KEY_RE = BLOCKER_KEY_RE
REF_RE = {
    "commit": r"^[0-9a-f]{40}$",
    "merged_pr": r"^[1-9][0-9]*$",
    "ci": r"^ci:(check_run|status):[1-9][0-9]*$",
    "tool_call": r"^copilot:[0-9a-f-]{36}:[A-Za-z0-9_.:-]{1,128}$",
    "decision": r"^(comment:[1-9][0-9]*|prompt:[0-9a-f-]{36}:[A-Za-z0-9_.:-]{1,128})$",
}
MAX_ASSESSMENT_BYTES = 65536
