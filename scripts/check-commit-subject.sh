#!/usr/bin/env bash
# Check a commit message's subject: a lowercase description with no trailing
# period, under 72 characters. The Conventional Commits format itself is
# checked by hk's check_conventional_commit step.
set -euo pipefail
subject=$(head -n1 "${1:?usage: check-commit-subject.sh <commit-msg-file>}")

# fixup!, Merge and Revert subjects carry no type; only style-check typed ones.
[[ $subject =~ ^[a-z]+(\(.+\))?!?:\ (.*)$ ]] || exit 0
desc=${BASH_REMATCH[2]}

fail=0
error() {
  echo "$1: $subject" >&2
  fail=1
}
((${#subject} < 72)) || error "subject is ${#subject} characters, must be under 72"
[[ $desc != [A-Z]* ]] || error "description must start lowercase"
[[ $desc != *. ]] || error "description must not end with a period"
exit "$fail"
