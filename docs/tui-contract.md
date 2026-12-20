# What cobi-tui needs from cobi: contract version 1

`cobi-tui` reads four commands of [`lib/api.sh`](../lib/api.sh). Examples of their output, written by `test.sh` from the
real commands, are in [`tests/contract/`](../tests/contract/): `ls.json`, `events.jsonl`, `peek.txt`, `top.jsonl`. `go test`
reads them too.

Times are Unix seconds. Every JSON object starts from `"v":1` (the number): another version stops the TUI. A command
that fails exits non-zero; the last line it wrote to stderr is shown to the user.

Names: a project matches `^[A-Za-z0-9][A-Za-z0-9._-]*$`, an id `^[a-z0-9][a-z0-9-]{0,30}$`, a container
`^[A-Za-z0-9][A-Za-z0-9-]{0,62}$`. The TUI shows other names but refuses to act on them.

## `cobi ls --json`

Run every 2 s, in any directory, at most 20 s. Prints one object, at most 4 MB:

```
{"v":1, "now":int,
 "tasks":[{"project":str, "id":str, "branch":str, "state":str, "beat_min":int|null,
           "container":str, "container_status":str, "window":int|null,
           "verdict":{"ship":bool,"sha":str}|null, "senior_rounds":int, "reviews":int, "senior_runs":int, "senior_running":bool,
           "frozen_by_user":bool, "docs_merge":bool, "test":str, "test_sha":str|null, "tester_runs":int,
           "senior_verdict":"lgtm"|"changes"|null, "senior_sha":str|null, "not_agreed":bool,
           "conflicts":{"main":[str], "tasks":[{"id":str, "files":[str]}]}|null}],
 "limits":{"h":number, "hr":int|null, "d":number, "ts":int}|null}
```

| Field | Meaning |
|---|---|
| `state` | `working`, `needs_input`, `idle`, `senior`, `stale`, `frozen`, `exited`, `gone`, `stopped` or `starting`; anything else shows as `starting` |
| `beat_min` | whole minutes since the agent last reported, `null` if unknown |
| `senior_rounds` | senior reviews with notes in a row; starts over with your next message |
| `reviews`, `senior_runs`, `tester_runs` | reviewer, senior and tester runs of the task in all, 0 to 9999; a cobi without them counts as 0 |
| `senior_verdict`, `senior_sha` | what the senior last said (`lgtm`, or `changes`: it has notes) and the commit it said it on (40 hex digits); `null` before its first verdict, after a run without one, and for a cobi without the fields. The commit can be older than the agent's tip |
| `senior_running` | true while a senior review of the task runs (its process is alive); `state` `senior` alone can also mean it is due, or that the tests which come before the senior run (`test` is `running`). A cobi without it counts as false |
| `not_agreed` | true when `state` is `idle` and the reviewer's last verdict is no Ship: the agent stopped, no tests and no senior review ran, and starting one is the user's decision. False without a verdict, for a verdict from before the user's last message, after the senior's last notes, and when a senior review ended after the verdict. The same rule as `watch`'s "the reviewer did not agree" notification, computed once in `lib/senior.sh` (`unagreed`). A cobi without it counts as false |
| `frozen_by_user` | true while `state` is `frozen` and `cobi freeze` did it; false when coi's security monitoring (or a `coi freeze` by hand) did. A cobi without it counts as false |
| `test` | the tester's result for the task (`cobi test`): `pass`, `fail`, `timeout`, `running` while its tests run, or `none` (no result yet, or the project has no test command). Anything else shows nothing. A cobi without it counts as `none` |
| `test_sha` | the commit `test` is about (40 hex digits), `null` for `none`. The result can be for an older commit than the agent's tip |
| `docs_merge` | true from a hand-over (`cobi sync`, `cobi apply --agent`) where only `*.md` files conflict until the next hand-over or apply: the agent merges without tests, reviewer and senior. A cobi without it counts as false |
| `conflicts` | the early warning of `cobi watch`: the files of the task that would conflict with `origin/main` (`main`) and with each other task of its project (`tasks`, only those with files). `null` until `watch` has computed it, and for a cobi without it. Computed by the watch checks, never by `ls --json` itself: it reads a host file. The names are the agent's: no control characters, at most 120 characters, 30 files in a list, 10 tasks; the TUI cleans them again. `main` is as new as your last `git fetch`: cobi does not fetch `origin`. A `merge-tree` that fails or runs into its time limit counts as no conflicts until one of the two commits changes, so an empty list is not proof on a very large repo |
| `window` | index of the task's window in the `agents` session of `tmux -L cobi`, `null` if it has none |
| `limits.h`, `limits.d` | percent used (0 to 100) of the 5 hour and the 7 day limit |
| `limits.hr` | when the 5 hour window resets |
| `limits.ts` | when the numbers were reported |

The tasks are listed in the order given.

## `cobi events`

Kept running, in any directory, and started again when it ends. Prints one object per line, for all tasks:

```
{"v":1, "ts":int, "task":"project/id", "kind":"state",    "state":str}
{"v":1, "ts":int, "task":"project/id", "kind":"activity", "phase":"pre"|"post", "tool":str, "summary":str, "ok":bool|null}
{"v":1, "ts":int, "task":"project/id", "kind":"audit",    "level":str, "title":str, "description":str, "suspects":[str], "repeats":int}
```

- A line is at most 64 KB. Longer lines, broken JSON, lines without `v` or a `ts` above 0, unknown kinds and bad task
  names are skipped.
- After a restart, old lines are sent again. A line is dropped while the new run has sent it no more often than the TUI
  already has it (two calls in one second print the same line), among the last 4000. A `state` that did not change adds
  nothing.
- Lines need not come in the order of their `ts`: a task's `state` comes before its older calls.
- A `post` belongs to the `pre` with the same `tool` and `summary`. `Edit`, `Write`, `Read`, `Bash`, `Task` and `Agent`
  have their own icons.
- A `high` or `critical` audit event opens a popup, if it is at most a minute older than the TUI.

## `cobi top --json`

Run every 5 s, never two at once, in any directory, at most 20 s (coi samples for a second). Prints one object per line,
at most 1 MB, for the tasks whose container runs or is frozen, in no fixed order; nothing when there is none:

```
{"v":1, "project":str, "id":str, "cpu":number, "mem_mb":number, "mem_limit_mb":number,
 "disk_r":number, "disk_w":number, "net_rx":number, "net_tx":number}
```

`cpu` is percent of one core (140 means 1.4 cores), memory is in MB, `disk_*` and `net_*` in MB/s, all of
them at least 0. Containers that are not cobi's are left out, and so is a task with any value that is not a plain
number. A line the TUI cannot read is skipped.

The command fails (non-zero) when coi does. The TUI then shows nothing new and says nothing: the numbers on screen are
dropped 20 s after the last good read. The CPU history behind the sparkline (20 reads) lives in the TUI.

## `cobi peek <id>`

Run every 1 s for the selected task while its live screen shows, at most 10 s, in `$COBI_PROJECTS/<project>`. Prints the
agent's screen as plain text. Only the last 64 KB are read.

## `cobi peek <id> --senior`

The same, every 2 s while the senior tab shows. Prints the log of the last senior run as plain text (from the last
256 KB of its `senior.jsonl`), or `no senior review yet`. Lines may be long: the TUI wraps them.

## Other commands the TUI runs

These exist already: `cobi start <id> [--resume]`, `say <id>` (message on stdin), `diff <id> --color` (git colors into the pipe to `less -R`), `rm <id> [--force]` and
`attach <id>`, `kill <id>`, `sync <id>`, `test <id>` (the tests of the task, which end with the result: plain text, control characters removed, into `less -R`; exit 1 when they do not pass), `freeze <id>` and `unfreeze <id>` (a failure's last line on stderr is shown), all in `$COBI_PROJECTS/<project>`; `top <id>` (the processes in the task's container as a plain table, one line each, into `less -R`); and `tmux -L cobi`. The TUI runs no `coi`.
