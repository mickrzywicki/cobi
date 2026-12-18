# Changelog

Versions follow [Semantic Versioning](https://semver.org). Before 1.0 a minor version may change commands or config.

## Unreleased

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
