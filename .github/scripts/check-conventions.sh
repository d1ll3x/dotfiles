#!/usr/bin/env bash
# Check the PR title and each non-merge commit subject in BASE_SHA..HEAD_SHA:
# Conventional Commits (hk), then a lowercase description with no trailing
# period, under 72 characters.
set -euo pipefail
: "${PR_TITLE:?}" "${BASE_SHA:?}" "${HEAD_SHA:?}"

msg=$(mktemp)
trap 'rm -f "$msg"' EXIT
fail=0

error() {
  echo "::error::$1: $2"
  fail=1
}

check() {
  local what=$1 subject=$2
  printf '%s\n' "$subject" >"$msg"
  if ! hk util check-conventional-commit "$msg" >/dev/null 2>&1; then
    error "$what" "not a Conventional Commit: $subject"
    return
  fi
  # hk lets fixup!, Merge and Revert subjects through; only style-check typed ones.
  [[ $subject =~ ^[a-z]+(\(.+\))?!?:\ (.*)$ ]] || return 0
  local desc=${BASH_REMATCH[2]}
  ((${#subject} < 72)) || error "$what" "subject is ${#subject} characters, must be under 72: $subject"
  [[ $desc != [A-Z]* ]] || error "$what" "description must start lowercase: $subject"
  [[ $desc != *. ]] || error "$what" "description must not end with a period: $subject"
}

check "PR title" "$PR_TITLE"
while IFS= read -r line; do
  check "commit ${line%% *}" "${line#* }"
done < <(git log --no-merges --format='%h %s' "$BASE_SHA..$HEAD_SHA")

exit "$fail"
