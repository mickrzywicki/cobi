# Changelog

Versions follow [Semantic Versioning](https://semver.org). Before 1.0 a minor version may change commands or config.

## Unreleased

- The reviewer's "no" is no longer a plain "is done". When the agent stops (after its review rounds) and the reviewer's
  last verdict is not a Ship, no tests and no senior review run (they need the Ship), and `watch` now says so: "the
  reviewer did not agree", with the way on (`v` in `cobi-tui`, or `cobi senior <id>`), in the loud alarm sound. Not
  without a verdict (the agent only answered, or the verdict is from before your last message), not after the senior's
  last notes (`ready` and `needs your decision` keep their meaning), and not when a senior review ended after the
  verdict. The senior still never starts by itself without a Ship.
- `ls --json`: new field per task, `not_agreed` (an idle task with such a verdict; the same rule as the notification,
  computed once in bash). `cobi-tui` shows `⚠ reviewer did not agree · v runs the senior` in the list entry and in the
  panel of such a task.
- `cobi-tui`: `v` runs `cobi senior <id>` for the selected task, after a y/n question (it uses your Claude limits and
  sends notes to the agent). It runs in the background, outside the task's one-action-at-a-time rule: message, kill and
  freeze stay available, and quitting the TUI does not end the review. Refused, with a message, while a senior review or
  the tests of the task run. New `cobi senior <id> --detached` (what `v` starts): like a run by hand, but its output goes
  nowhere, and a run that dies before the review started now sends the "senior review could not start" notification,
  as an automatic one does. That notification no longer says "automatic".
- Security: the two settings of `coi/experimental.toml` are now in `coi/config.toml` (`[security]`): no sudo for the
  agent (`passwordless_sudo = false`) and fewer kernel calls (`reduce_kernel_surface = true`, which also turns Docker
  off). They hold in every container cobi starts: agents, senior reviews and test runs. `coi/experimental.toml` and the
  question `cobi new` and `cobi start` asked for it are gone. A project whose tests need Docker or sudo cannot run them
  in a container any more. The network allowlist is unchanged.

## 1.2.0 - 2026-12-19

The project's tests run on a fresh clone between the reviewer and the senior, conflicts between tasks show up early, the TUI shows and freezes containers, and the review's verdicts can be trusted.

- Fix: a test run that was cut (the computer went down, the container was killed, coi failed) was recorded as `fail`. A run counts only when the test command itself ended (the container's script prints a last line that says so); a cut automatic run is repeated once for that commit. Cut again, it holds the senior and `apply` back, and you are told.
- The reviewer takes what the agent tells it as unproven claims, runs linters and the tests of the changed part itself and lists them (`Checks run:`); the gate tells the agent to send only the task and the commits. Before, agents told it "tests and shellcheck are green; do not rerun them", and it obeyed.
- Fix: the review gate took "Verdict: Ship after fixing 1" and "Ship, unless ..." for a Ship.
- After the second senior review with notes the senior runs once more and only checks the answers to them (`box/senior-check.md`). Still notes: you decide, the agent gets nothing more. Before, nobody checked the answers to the last notes.
- `ls --json`: new fields per task, `senior_verdict` (`lgtm`, `changes` or `null`) and `senior_sha`. `cobi-tui` shows them (`senior: LGTM @ a1b2c3d`, `senior: has notes @ ...`) in the list and the panel; the run count alone read like approvals.
- Agents name the commit each reported check ran on (`box/cobi-CLAUDE.md`).
- `cobi apply` looks at the tester's result for the commit it takes: after `fail` or `timeout` it refuses, shows the end of the log and changes nothing; `cobi apply <id> --force` (also `--here --force`) takes the work anyway. No result for that commit is only a warning. Handing conflicts to the agent is not held back.
- `cobi-tui`: the live tab wraps lines wider than the panel instead of cutting them, and shows a horizontal rule as one row. `cobi peek` passes on up to 1000 characters of a line (was 300, less than a wide terminal).
- `./test.sh` is now all of CI: shellcheck, gofmt, `go vet` and `go test` run in it too, and CI runs only that file. It needs shellcheck and Go. CI runs on `ubuntu-26.04`, the system of the agents' containers: its older shellcheck (0.9.0) reported warnings that the containers' 0.11.0 does not, so work that was clean for the agent, the reviewer and the tester was red in CI.
- Early warning of conflicts, for many tasks at once. The `cobi watch` checks (host side, no agent involved) run `git merge-tree --write-tree --name-only` in your repo on each task's copy of the agent's commits (`refs/task/<project>/<id>/agent`, never git in a clone): the task against `origin/main` and against every other task of its project. The result is the task's `conflicts` file, with a key of the shas it depends on, so it is computed again only when one changed; a task's branch is fetched at most once a minute into the checks' own ref `refs/task/<project>/<id>/watch` (so they never move the `agent` ref that the senior, the tester and `apply` read), and what was computed for a pair of commits is kept (`conflicts.pairs`), so one new commit costs only its own pairs. cobi never runs `git fetch origin` for this: the warning follows what you pulled, or what `cobi sync` and `cobi new` fetched. File names are the agent's: control characters removed, at most 120 characters, 30 a list, 10 other tasks. `ls --json`: new field per task, `conflicts` (`{"main": [file, ...], "tasks": [{"id": ..., "files": [...]}]}`, `null` before the first computation); `cobi ls` has a CONFLICTS column (`main:3 x-task:1`, `-` for none); `cobi-tui` marks the entry (`⚠ main 3 · x-task 1`, red) and lists the file names in the live panel. No notification. Syncing stays manual.
- `cobi apply <id>` with conflicts no longer only lists `--agent` and `--here`: it does what `--agent` does at once, says so, and says that `cobi apply <id>` applies cleanly when the agent is done. `--agent` and `--here` (with `--resolved`) stay as explicit options.
- A hand-over (`cobi apply`, `cobi apply --agent`, `cobi sync`) to an agent that is not running starts it first, like `cobi start <id> --resume`, as a window in the `agents` session of `tmux -L cobi` (made, with the TUI window, when it is not there), waits up to 90 seconds until Claude runs in it, then sends the message. When it does not come up you are told what to run, and the bundle is in the clone. The new tmux server is started without the hand-over's own variables and the project's coi config, which it would keep for every pane. A frozen container is never started by a hand-over (`cobi unfreeze` first). Before, the bundle was written and you had to start the agent yourself and run the command again.
- Lighter review after a merge of conflicts in code: when `apply` or `sync` handed over conflicts in code, in work the senior had already passed with LGTM on that very commit (`senior-ok`) and you have asked nothing new since (`.task/asked` not newer than the pass; work it has not seen, or left notes on, keeps its review, merge included), the reviewer and the tests run on the agent's merge as usual, but the automatic senior review does not (the task's `merge-only` mark; `senior_due`). A message from you (`.task/asked` newer than the mark), a successful `apply` or `--resolved` ends it (an apply also marks the reviewer's Ship as tried, so the senior does not start on work you just took); `cobi senior <id>` by hand always works. The hand-over message now starts with `Merge (from cobi) of <sha>:`, which `box/review-gate` does not take for a new request of yours (it re-arms the gate only). Docs-only merges stay as they were.
- The tester: `cobi test <id>` runs the project's tests on the agent's committed work, in a fresh container on a fresh clone (the senior's way: no git in the agent's clone, the `.coi/` check, the same allowlist, image and limits; no Claude), at most 10 minutes (coi's `max_duration` in a config variant, `coi-test.toml`, plus a `timeout` on the host as a backstop). The command is set with `cobi test --set '<command>'` (kept in `state/`, never in the repo; `''` clears it; `--show` prints it), or guessed from `origin/main`: an executable `test.sh`, a `Makefile` with a `test:` target, a `package.json` with `scripts.test`, `go.mod`. The result (`pass`, `fail`, `timeout`, `no command`, the commit, the time, the exit code) is in the task's `test-result`, the output in `test.log`; everything shown or sent has control characters removed and only the last 80 lines of 200 characters.
- The review order is now: the reviewer's Ship, the tests, the senior. `cobi watch` runs the tests by itself for a commit the reviewer shipped (once per commit, when the agent is idle, at most 6 times per task); the senior starts for that commit only when they pass, or when the project has no test command. Red (`fail`, `timeout`) goes to the agent as `Tests (from cobi): ...` (at most 2 per message of yours, then only a notification, and no senior for that commit); after its fix, the review gate, the reviewer and the tests run again. A failure is not sent when the agent has moved on meanwhile. `box/review-gate` treats that message like the senior's notes, not as a new request. The state `senior` covers the tests before the senior.
- The senior's prompt (`@TESTS@` in `box/senior-prompt.md`) says that the host ran the command on that exact commit and it passed, so it must not run the tests again. Without a tester run it keeps its instruction to run them.
- `ls --json`: new fields per task, `test` (`pass`, `fail`, `timeout`, `running` or `none`), `test_sha` and `tester_runs` (test runs in all, like `senior_runs`). `cobi ls` has a TESTS column.
- `cobi-tui`: the result in each task's entry (`tests ✓` green, `tests ✗` red, `testing`), `tests running` in the state before the senior, the commit in the panel, the counters `review N · senior M · tester K` (top right corner and each entry), and `x` runs `cobi test <id>` in the pager.
- An automatic test run is counted, and the verdict marked as tried, before anything that can fail (fetch, clone): a branch that breaks them is not retried every 5 seconds, and when no result comes of a run you get a "tests could not run" notification. The automatic senior review follows the same rule: it is counted and marked as tried (`senior-unreviewed`) before it can fail, a run that stops before its review sends `senior_dead` ("could not start", run `cobi senior` by hand), and the mark goes when a verdict came.
- A Ship the senior has already reviewed is not tested afterwards: tasks finished before the tester, or a `cobi senior` by hand, get no surprise test run when `cobi watch` starts.
- `cobi rm` waits for a running test and deletes the tester's clone.
- Conflicts only in `*.md` files (`cobi sync`, `cobi apply --agent`): the agent is told to merge without tests and without the reviewer, so no senior review either. Its review gate lets the merge through only when it merges the commit cobi handed over on top of the reviewed state and only Markdown was edited by hand (`git show --cc`); anything else gets the usual review. `ls --json`: new field per task, `docs_merge`; the TUI shows `docs-only merge, no review`.
- Fix: `cobi apply` proposed every agent commit's message glued together after the agent had merged a newer main, so one commit could carry several messages. It now always proposes the agent's `.task/commit-msg`, one message for the whole branch, and the merge instructions tell the agent to keep it that way.
- `cobi top --json`: CPU, memory, disk and network of every running agent's container, one JSON object a line (contract version 1, new, documented in `docs/tui-contract.md`). One `coi top` call for all containers, joined to the tasks by container name; containers that are not cobi's and rows with a value that is not a plain number are left out.
- `cobi top <id>`: the processes in a task's container, busiest first, as a table. Their command lines are the agent's, so control characters are removed and each is one line, cut to the terminal's width or 200 characters.
- `cobi freeze <id>` and `cobi unfreeze <id>` (`coi freeze` and `coi unfreeze` with cobi's coi config). `cobi freeze` refuses a container that is already frozen, so a freeze by coi never reads as yours. `cobi ls` now shows `frozen` in the state column of a frozen container, as `ls --json` and `watch` did. A freeze you ordered raises no "frozen by coi security monitoring" alarm in `watch`; `cobi unfreeze`, `start`, `kill` and `rm` forget it, and so does `watch` when the marker is two minutes old and the container runs again, so a stale marker never hides a freeze by coi. `ls --json`: new field per task, `frozen_by_user`.
- `cobi-tui`: a resource line under the live screen (`cpu 140% ▁▃▇█▆  mem 2.1G/8G  disk r 3 w 40 MB/s  net 0.1 MB/s`, the sparkline the last 20 CPU readings) and `cpu 140% 2.1G` in each task's list entry, from one `cobi top --json` every 5 seconds, never two at once. A slow or failing coi shows nothing and says nothing. Keys: `t` shows `cobi top <id>` in the pager, `p` freezes or resumes the container (asks first; resuming a task coi froze warns you to read the audit pane). A task you froze reads `frozen by you`.
- Each agent container has at most 8 GiB of memory and 2000 processes, so one agent cannot take the whole machine.
- Experimental: `coi/experimental.toml` (no sudo, no Docker, fewer kernel calls in the container). While it exists,
  `cobi new` and `cobi start` ask for every container whether to use it; no answer is no. Delete it to drop the
  experiment.
- `cobi diff` in a terminal and `d` in the TUI use [delta](https://github.com/dandavison/delta) when it is installed: side by side, with syntax colors. delta drops escape sequences found in the agent's text, and the diff always opens in `less -R`, also when it is short.
- `cobi doctor` lists optional programs as `opt` lines that say what is missing without them (delta, notify-send, Go for the TUI), and ends with one `sudo apt install` line for all missing packages. `notify-send` is now optional: without it you get a terminal bell. It also checks `perl`.
- Fix: a senior review cut off by a reboot or a `kill -9` left its lock behind, and the task stayed `senior` for good,
  with no more automatic tests or senior reviews. The senior and the tester now share one lock: one whose process is
  gone is taken over.
- Fix: `cobi diff` in a terminal without delta printed the agent's commit subjects raw, escape sequences included. It
  now always shows the diff in `less -R`, which passes on only colors. `cobi apply` lists conflicting files as git
  quotes them and strips control characters from git's error lines, so an agent's file name cannot carry them either.
- Fix: `cobi rm` left behind the containers of senior and test runs that were killed; it now deletes every container
  of the task's clones.
- Fix: a project whose tests exit with 124 themselves (their own `timeout`) was reported as a cobi timeout ("ran longer
  than 10 minutes"). A run is a `timeout` now only when it took the whole limit, else a `fail`.

## 1.1.0 - 2026-12-16

Each project can have its own image with its language versions, the TUI shows the senior review live, and a hostile agent can no longer stall the host or leave locked clones behind.

- `watch` by hand is now only a plain task table with the checks (notifications, the senior start): the keys `o`, `s`, `k`, `r` are gone. It is the fallback for when `cobi-tui` cannot be built; the commands do the rest.
- Fix: `rm` deletes a senior review's clone that coi left locked (`chattr +i`) after a killed run. Before, the task vanished from `ls` but its folder and refs stayed, and `new` refused that id. A senior review also cleans up such a clone before it starts.
- Fix (security): the host reads the agent's status, verdict, limits and commit message files without following a symlink or waiting on a fifo. An agent could swap one in and stall `ls`, `watch`, the TUI and the senior.
- Fix: coi's config files are written whole and then renamed, so a senior started by watch and a `start` at the same moment cannot leave a broken file.
- `events` parses an agent's activity log only when it changed, and all task loops ask Incus once per round instead of once per task.
- `cobi audit` and `events` forget alerts quiet for an hour, so a long-running TUI does not grow without end.
- `cobi-tui`: a third tab, "senior", shows the last senior review live. The panel switches to it when a review of the selected task starts and back to live 5 seconds after it ends, unless you changed the tab or the task meanwhile.
- `cobi-tui`: the task list gives each task several lines and wraps long values instead of cutting them. `senior due` and `senior running` are now told apart.
- `cobi-tui`: `d` shows the diff in color. `diff <id> --color` colors it also into a pipe.
- `peek <id> --senior`: the log of the last senior review as plain text, for frontends.
- `ls --json`: new field per task, `senior_running`.
- `cobi-tui`: the "review" tab is gone. The right panel's title line counts the task's reviewer and senior runs in all (`review N · senior M`). Tasks from before this start at 0.
- `ls --json`: two new fields per task, `reviews` and `senior_runs`.
- Security: an agent can no longer change coi's config through its clone. `start` and the senior review refuse a `.coi/` that is not the project's own (same as in `main` at the task's base; any at all when the project has none), the senior with a notification. `diff`, `try` and `apply` flag `.coi/`.
- `build`: inside a project, builds its own image `cobi-<project>`: `coi-default`, shellcheck and the language versions declared on `origin/main` (`.tool-versions`, `mise.toml` `[tools]`, `.ruby-version` and the like, `go.mod`), installed by mise. Only tool names and versions, read and written anew on the host (`lib/versions.py`, needs Python 3.11+), reach the build. That project's agents and senior use it; without it nothing changes. `doctor` in a project warns when there is no image or those files changed since the build, and stays `ready`.
- `new` and `start` rebuild a project's image first when its versions or `coi/build.sh` changed, and stop if that fails. A project that never ran `build` is not built by itself.
- Network allowlist per project: the manifests at the root of `origin/main` add their official registries from `coi/registries` (Ruby, Rust, PHP, Elixir, Dart, Java). `new` and `start` print what was added.

## 1.0.0 - 2026-12-15

The agents are watched in a new terminal UI (`cobi-tui`, in Go) on top of a JSON backend in bash; `apply` handles conflicts.

- `tmux`: window 1 is `cobi-tui`, built on the host when missing or older than its sources. Without Go, or when the build fails, it says why in one line and opens `watch` + `audit` as before. The notifications and the senior start run in the same window (`watch --tui`), once, and end with it. `watch` typed by hand is unchanged.
- `ls --json`: every task and the usage limits as one JSON document, for frontends.
- `peek`: the agent's current screen as plain text, for frontends.
- `events`: task states, the agent's tool calls (logged by a new hook) and security events as a JSON stream, for frontends.
- `kill <id>`: kills the task's container at once, what `k` in `watch` does; `watch` now calls it.
- `sync <id>`: gives the agent the newest `origin/main` as a git bundle in its clone and tells it to merge it.
- `apply` remembers what `sync` handed the agent: when the agent merged `main` and your branch has it too, it takes only the agent's own work instead of offering main's changes again and conflicting with them. `diff` and `try` show the same.
- `apply` tries first, on a copy of the index. With conflicts it changes nothing, lists the files and offers `--agent` (your branch goes to the agent as a bundle, like `sync`; it merges and resolves, then `apply` is clean) or `--here` (conflict markers in your files, as `apply` used to do).
- `apply --resolved` refuses while conflict markers are left in the files, staged ones included, and names them. No hook is installed in your repo.
- Fix: when the agent committed after the reviewer's Ship, the task showed `senior` for ever while no senior review ran (it only reviews a tip the reviewer approved). cobi now asks the agent to review those commits (or notifies you when it is not running), and the next Ship starts the senior.
- `cobi-tui`, a terminal UI in Go (`cmd/cobi-tui`): tasks, live screen, activity, review and audit, with the `watch` actions.

## 0.2.0 - 2026-12-14

- `ls` and `watch` show `gone` when a container came back after a reboot without its agent, instead of its last state.
- `watch`: `s` starts a task's agent again, `o` opens a window for an agent that has none.
- Code split by topic: commands in `lib/*.sh`, what goes into the containers in `box/` (was `lib/`).

## 0.1.1 - 2026-12-14

- coi's monitoring no longer freezes the container, it only alerts: installing dependencies froze agents mid-task.
- `audit` shows what was running when an alert fired, and folds repeats.
- `diff` and `try` also flag files that test and build tools run on their own, such as `conftest.py`.
- At most 6 automatic senior reviews per task.
- Fixed: a failed `new` left a task that neither `new` nor `rm` could handle.

## 0.1.0 - 2026-12-13

First public version.

- One private clone and one coi container per task: `new`, `start [--resume]`, `attach`, `say`, `rm`.
- Taking over work without the agent ever committing to your repo: `diff`, `try`, `apply` with a proposed commit message.
- Review loop: reviewer subagent in the agent's container, then a senior review on a fresh clone in a throwaway container.
- `tmux` workspace with a live task list, coi's security events and Claude's usage limits.
- Claude configuration of its own, separate from the one on the host.
- `doctor` checks that the machine is ready.
