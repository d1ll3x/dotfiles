# Engineering Workflow

## Changes

- Inspect relevant code, tests, documentation, tooling, and worktree state before editing.
- Make the smallest complete change, preserve unrelated work, and follow established patterns.
- Document rationale, constraints, and operations only when they are not discoverable from code or configuration.
- For substantial or risky work, state the approach, material trade-offs, and verification plan before editing. For straightforward work, proceed directly.
- For production or persistent-state changes, account for compatibility, security, recovery, and failure modes.
- Prefer the repository's package manager, scripts, and maintained tooling over custom machinery. Add dependencies only when required, assessing maintenance, security, and compatibility costs.

## Code comments

- Explain why; the code shows what.
- Max 80 characters wide. Inline comments take 1 line, blocks at most 3; move anything longer to docs.

## Docs

- Keep each README.md to at most 300 lines, ideally 200; beyond that, move a topic into a README.md in a subdirectory.
- Put one-time steps (cutovers, cleanups, manual KV edits) in a GitHub Task issue, not a README. Follow the engineering-task template (`~/projects/github-issue-templates/.github/ISSUE_TEMPLATE/04-engineering-task.yml`): Objective, Scope, Acceptance criteria, Dependencies, Implementation notes.

## Verification

- Run the tightest relevant formatter, linter, test, build, or dry-run checks first. Expand checks when failures or risk justify it.
- Review the final diff for correctness, scope, unintended changes, and security. Report passed, failed, or unavailable checks.
