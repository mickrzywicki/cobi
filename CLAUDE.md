# cobi

Bash tool that runs Claude Code agents in coi (Incus) containers, one private git clone per task. Backend in bash,
terminal UI in Go. README.md is for users; this file is the map for working on the code. Read only what the task needs.

## Map

- `bin/cobi`: entry point, usage text, command dispatch (`cmd_<name>` in lib/), the RISKY path list for diff/apply.
- `lib/core.sh`: shared helpers: task paths and names (`task_of`, `$T` state dir, `$D` clone, `$REF` refs), container,
  `coi_env` (per-project coi config), agent-written status, colors.
- `lib/session.sh`: new, start, attach, say, rm (incl. the `.coi/` guard). `lib/review.sh`: diff, try, apply.
- `lib/senior.sh`: senior review (host-started headless Claude on a fresh clone) and `senior_due` for watch; after the last notes a narrower check run (`box/senior-check.md`).
- `lib/tester.sh`: `cobi test`: the project's tests on a fresh clone of the agent's work (like the senior), the test command (set or guessed from origin/main), `tester_due` for watch, the red message to the agent.
- `lib/conflicts.sh`: early warning of conflicts (task vs origin/main and vs the other tasks), computed by the watch checks.
- `lib/watch.sh`: ls, watch, notifications. `lib/api.sh`: `ls --json`, `peek`, `events` for frontends.
- `lib/tmux.sh`: cobi's own tmux server (`tmux -L cobi`, session `agents`). `lib/audit.sh`: coi security events.
- `lib/image.sh` + `lib/versions.py` + `coi/build.sh` + `coi/registries`: `cobi build`, the per-project image.
- `lib/doctor.sh`: doctor, version. `lib/*.jq`, `lib/tick.pl`: helpers for activity, audit and the senior pane.
- `box/`: everything here runs INSIDE the container (hooks, Claude launchers, prompts, mounted read-only).
- `cmd/cobi-tui/`: the Go TUI (bubbletea). It only runs cobi commands and reads their JSON; it never reads state files.
- `coi/config.toml`: coi config template (network allowlist, mounts). `tmux/tmux.conf`: cobi's tmux config.
- `docs/instrukcja.md`: Polish user guide. `docs/tui-contract.md` + `tests/contract/`: JSON contract v1 with examples.

## Checks

- `./test.sh`: everything CI runs (shellcheck, gofmt, go vet, go test and the bash self-check), no coi/Incus needed. It
  must end with `PASS` on the final commit; do not report a check you did not run. New logic gets a case there (see its
  `check` helper), a new check goes into this file, never only into CI.
- While you work: `go test ./...` from the repo root (go.mod at root, Go 1.27.5).
- Keep timeouts short in tests and scripts.

## Rules

- Security first: cobi exists for isolation. No secrets, tokens, SSH agent or host sockets into containers. Network
  allowlist changes are the user's decision.
- Everything the agent writes is hostile: `.task/`, its clone, its screen, its activity log. No symlinks, cap sizes,
  validate (digits only, sha regex), strip control characters before printing (see `read_verdict`, `read_count`).
- The host never runs git inside an agent's clone. Read agent work through `$REF/agent` refs fetched into the user repo.
- JSON contract v1 (`ls --json`, `events`): only add fields, never rename or retype. Update tests/contract/ and
  cmd/cobi-tui/client.go together.
- Never install anything into users' projects (no git hooks, no files outside cobi's state).
- Every container cobi creates lives in the `agents` session of `tmux -L cobi`.
- A user-facing change updates README.md, docs/instrukcja.md (Polish) and CHANGELOG.md (Unreleased).
- Bash style: `set -euo pipefail`, small functions, comments only for the why, GNU tools on Linux.

## Commits and pull requests

Every commit message in this repo has this form (the same sections as .github/pull_request_template.md, so a
one-commit pull request and its merge commit read the same). English, a subject line of at most 72 characters, wrap the
body at 120:

    <subject: what changed, imperative or "area: what">

    ## Why This Change:
    The problem or motivation, and context a reader of `git log` needs later.

    ## Summary of Key Changes:
    - The changes at a high level: commands, files, JSON fields, tests.

    ## Technical Details / Notes:
    Anything that needs a walkthrough: trade-offs, limits, what was not tested. "None." when there is nothing.

The `##` lines are part of the message: commit with `git commit -m`/`-F`, or with `commit.cleanup=scissors` (git's
default cleanup in the editor drops lines that start with `#`). An agent writes this form into `.task/commit-msg` too.

