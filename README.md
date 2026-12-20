# cobi

**One task, one AI agent, one throwaway machine. You alone commit and push.**

cobi runs [Claude Code](https://code.claude.com) agents in isolated [coi](https://github.com/coipond/coi) containers on
Linux. Every task gets its own private git clone and its own container. The agent works and commits in there. A reviewer
checks each change, the project's tests run on a fresh copy, a "senior" reviews the whole branch, and what they find
goes back to the agent by itself. You get one notification when it is ready. Then you test it on your machine, take it
over as staged changes and commit it under your own name.

![You give a task; an agent writes it in an isolated container, a reviewer checks each change, the tests run on a fresh copy and a senior checks the whole branch; you test it, take it over, commit and push](docs/workflow.svg)

- **No keys in the container.** No SSH agent, no GitHub token, no git remote. The agent cannot push anywhere.
- **Network allowlist.** Only the Anthropic API, the npm, PyPI and Go module registries and those of your project's
  other package managers ([table](coi/registries)), until you add more.
- **Your repo stays yours.** The agent's commits never land on your branches, and cobi never commits or pushes.
- **Several tasks at once**, side by side in tmux.

## Install

You need Linux (developed on Debian 13), and a Claude subscription. macOS is not supported yet.

**1. Tools and Claude Code**

```bash
sudo apt install git jq tmux bsdextrautils curl
sudo apt install git-delta libnotify-bin   # optional: readable diffs, desktop notifications
curl -fsSL https://claude.ai/install.sh | bash
claude        # log in once, then leave with /exit: the containers get a copy of this login
```

**2. coi and Incus**

```bash
curl -fsSL https://raw.githubusercontent.com/coipond/coi/master/install.sh -o coi-install.sh
less coi-install.sh     # it asks for sudo, so have a look first
bash coi-install.sh     # say yes to Incus from Zabbly, the incus-admin group and the nft sudo rule
```

Log out and back in (for the new group), then build the container image. It takes a few minutes:

```bash
coi build
```

More in coi's own [documentation](https://github.com/coipond/coi/wiki).

**3. cobi**

```bash
git clone https://github.com/mickrzywicki/cobi.git ~/cobi
mkdir -p ~/.local/bin && ln -s ~/cobi/bin/cobi ~/.local/bin/cobi     # ~/.local/bin must be in your PATH
cobi doctor
```

`cobi doctor` checks everything above and prints a fix for whatever is missing, with one `apt install` line for all
missing packages. Go on when it says `ready`; `opt` lines are optional and say what you lose without them.

Optional, once per project: `cobi build` for its language versions, see [Language versions](#language-versions).

Optional: Go 1.27.5 or newer (for example from [mise](https://mise.jdx.dev)) for the terminal UI, see [TUI](#tui). Without
it cobi shows a simpler task list. The agents get the same Go, read-only, for Go projects.

Your projects must be directly in `~/workspace` and have an `origin` remote. Other directory:
`export COBI_PROJECTS=~/code` in your shell's rc file.

## Your first task

```bash
cobi tmux                        # the agents' tmux; window 1 lists the tasks (cobi-tui): keep it running
                                 # Ctrl-b c opens a new window for the rest:
cd ~/workspace/my-app
cobi test --show                 # once per project: the test command cobi guessed; another one: cobi test --set '...'
cobi new login-fix               # clone + container, Claude opens in its own window: tell it what to do
```

Write the request in the agent's window, or `cobi say login-fix "..."`. Then do something else. From here it runs by
itself ([details](#how-the-review-works)):

1. The agent works and commits. When it stops, its reviewer checks the changes, and it fixes what is found.
2. On the reviewer's "Ship", cobi runs the project's tests on that commit in a fresh container. Red goes back to the
   agent, which fixes it, and the reviewer and the tests run again.
3. Green: a senior reviews the whole branch in another fresh container. Its notes go back to the agent too.
4. A desktop notification tells you when it **is ready** or **needs your decision**. The task list in window 1 shows
   where each task is (`working`, `senior`, `tests ✓`, `your turn`).

```bash
cobi diff login-fix              # read the changes; files that could run on your machine are flagged
cobi try login-fix bin/test      # run something on the agent's code, with your .env and database
cobi say login-fix "the button should be on the right"    # not good yet? back to the agent: steps 1-4 again

git switch -c feature/login-fix  # good: your own branch
cobi apply login-fix             # the changes land staged, not committed
git commit                       # opens with the agent's one commit message for the whole branch
git push -u origin feature/login-fix
cobi rm login-fix                # removes the containers and the clones
```

- **Many tasks at once?** While `cobi watch` (the TUI window) runs, cobi checks every task against your `origin/main`
  and against the other tasks of the project, and warns early about the files that would conflict: the `CONFLICTS`
  column of `cobi ls` (`main:3 x-task:1`) and a red `⚠ main 3 · x-task 1` in the TUI, with the file names in the live
  panel. It reads only your repo's copy of the agents' commits, and never fetches `origin` itself: `main` is as new as
  your last `git fetch`, `cobi sync` or `cobi new`. No notification, only the marks.
- **`apply` says it would conflict?** Your files are unchanged. cobi hands your branch to the agent, which merges it
  and resolves the conflicts (starting the agent first, in the agents tmux, when it is not running), and says so; when
  it is done, `cobi apply login-fix` applies cleanly. The reviewer and the tests run on that merge as usual; the senior
  review does not (when it had already passed the agent's work and you have asked nothing new since), until you write to the agent. To do it yourself: `--here`, then `--resolved`. When only Markdown
  files conflict, the agent merges without tests and reviews.
- **`main` moved on while the agent works?** `cobi sync login-fix` (or `u` in the TUI) gives it the newest
  `origin/main` to merge, the same way. Nothing syncs by itself.
- **More work on the same task?** `cobi say` again. Only the new commits are offered at the next `diff` and `apply`.

A longer guide in Polish: [docs/instrukcja.md](docs/instrukcja.md).

## Commands

| Command | What it does |
|---|---|
| `cobi new <id> [branch]` | start a task: private clone of `origin/main` and a container with Claude |
| `cobi start <id> [--resume]` | start it again after `/exit` or a reboot; `--resume` continues the conversation |
| `cobi attach <id>` | open the agent's session in this terminal |
| `cobi say <id> [text]` | send a message; without text it reads stdin: `cobi say <id> < notes.md` |
| `cobi sync <id>` | give the agent the newest `origin/main`: a git bundle in its clone, and a message telling it to merge it (it deletes the bundle); `apply` knows what it handed over and does not offer it back as the agent's work; with no agent running, cobi starts it first (like `cobi start <id> --resume`, in a window of the agents tmux), waits until Claude runs, then sends the message; when it does not come up in 90 seconds you are told what to run |
| `cobi kill <id>` | kill the container at once (what `k` in `cobi-tui` does); the clone stays, `cobi start <id>` brings the agent back |
| `cobi freeze <id>`, `cobi unfreeze <id>` | freeze the container (`p` in `cobi-tui`): its processes stop at once and keep their memory, no CPU is used; unfreeze resumes them. `freeze` refuses a container that is already frozen. `ls`, `watch` and the TUI show `frozen`. Your own freeze raises no alarm; one by coi's security monitoring still does |
| `cobi top <id>` | the processes in the task's container, busiest first: PID, CPU %, memory, command (`t` in `cobi-tui`). The command lines are the agent's: control characters are removed, and each is cut to one line |
| `cobi diff <id>` | commits you have not applied yet, risky files flagged; with [delta](https://github.com/dandavison/delta) installed, side by side with syntax colors (its options from `[delta]` in your gitconfig), else in `less -R`: in a terminal the agent's text never reaches it raw |
| `cobi try <id> [command]` | your checkout on the agent's code while you test, then back to your branch; offers to send a failing command's output to the agent |
| `cobi apply <id>` | stage the new changes on your branch, merged around your own edits. It tries first: with conflicts it changes nothing of yours, lists the files and does what `--agent` does, at once (see below); when the agent is done, run it again |
| `cobi apply <id> [--here] --force` | take the work although the project's tests did not pass on it. Without `--force`, `apply` refuses after `fail` or `timeout` on that commit and shows the end of the log; a commit with no test result only gets a warning |
| `cobi apply <id> --agent` | hand your current branch to the agent (a bundle, like `sync`), which merges it and resolves the conflicts; then `cobi apply <id>` applies cleanly. This is what plain `apply` does when it finds conflicts. When only `*.md` files conflict (here or in `sync`), the agent is told to merge without tests, reviewer and senior: its review gate checks that only Markdown was edited by hand in the merge, and the TUI shows `docs-only merge, no review`. With conflicts in code in work the senior had already passed, and you have asked nothing new since, the reviewer and the tests run as usual but the senior does not (`cobi senior <id>` still works): until you write to the agent or apply. A frozen container is not started by a hand-over: `cobi unfreeze <id>` first. In every case the agent keeps one commit message for the whole branch, which `apply` proposes |
| `cobi apply <id> --here` | put the conflict markers into your files and resolve them yourself |
| `cobi apply <id> --resolved` | after `--here` and your fixes; refuses while conflict markers are still in the files (also staged ones) |
| `cobi senior <id>` | run a senior review now (`v` in `cobi-tui`) |
| `cobi test <id>` | run the project's tests on the agent's committed work, in a fresh container with the agent's network and image (at most 10 minutes; `x` in `cobi-tui`); [more below](#the-tester). `cobi test --set '<command>'` sets the test command of the project (`''` clears it), `cobi test --show` prints the one that is used |
| `cobi rm <id> [--force]` | remove the task: its containers (also ones left by killed senior and test runs) and clones; refuses while there is work you have not applied |
| `cobi ls`, `cobi watch`, `cobi tmux` | list of tasks (with the `CONFLICTS` column: the files that would conflict with `main` and other tasks, `-` for none), a plain live table with notifications (the fallback when `cobi-tui` cannot be built), the whole tmux workspace |
| `cobi audit`, `cobi limits` | coi's security events, Claude usage limits (`cobi tmux` shows both: the limits in the status bar, the events in `cobi-tui` or, without it, in a pane under `cobi watch`) |
| `cobi ls --json` | for frontends: every task and the usage limits as one JSON document |
| `cobi top --json` | for frontends: CPU, memory, disk and network of every running agent's container, one JSON object a line (one `coi top` call for all) |
| `cobi peek <id> [--senior]` | for frontends: the agent's current screen (`--senior`: the last senior review's log) as plain text |
| `cobi events [--since <unix-ts>]` | for frontends: task states, the agent's tool calls and security events, one JSON object a line, until killed |
| `cobi build` | optional, in a project: build, or rebuild, its image with its [language versions](#language-versions) |
| `cobi doctor`, `cobi version` | check this machine, show the version |

The JSON is a contract, version 1, with examples in [tests/contract/](tests/contract/). `events` first sends every
task's state, and the last 20 tool calls and the latest security events of each (with `--since`: all of them from that
time). It sends nothing when a task is removed: `ls --json` shows that. The state `senior` means a review is due or
running (the tests that come before it count too); only the checks of `cobi watch` start them (`cobi tmux` runs them for you, also with `cobi-tui`).

## Language versions

Containers start from `coi-default`. A project that needs another language, or a certain version, gets its own image:

```bash
cd ~/workspace/my-app && cobi build     # once; later cobi new and start rebuild it when needed
```

`cobi-my-app` is `coi-default` plus shellcheck plus the versions that `origin/main` declares in `.tool-versions`,
`mise.toml` (its `[tools]`), `.ruby-version`, `.node-version`, `.nvmrc`, `.python-version`, `.go-version`,
`.java-version` and the `go` line of `go.mod`, installed by [mise](https://mise.jdx.dev). That project's agents and
senior use it; if it has a Go of its own, yours is not mounted.

Once a project has an image, cobi keeps it current: when those versions (or `coi/build.sh`) change, `cobi new` and
`cobi start` build it again first, which takes a few minutes, and stop if the build fails. `cobi doctor` in the project
says the same without building. A project you never ran `cobi build` in is never built by itself. After you rebuild
`coi-default`, run `cobi build` again yourself: nothing notices that.

- Only versions reach the build. cobi reads these files (`lib/versions.py`, with Python's TOML parser, so `cobi build`
  needs Python 3.11+ on your machine) and writes new ones with nothing but tool names and versions. Comments and other
  tables of `mise.toml` (`[env]`, `[tasks]`, ...) are dropped. Anything else in `[tools]` or `.tool-versions` stops the
  build: options or a table for a tool, a template, a backend prefix (`npm:`, `cargo:`, `asdf:<url>`). The other
  files hold one version, `.python-version` one a line.
- Dependencies are installed by the agent, through the [network allowlist](#network-allowlist). Names that
  [mise's registry](https://mise.jdx.dev/registry.html) resolves to a package (`prettier`) are left out of the image.
- The build has open network. Some languages (`php`) are mise plugins, which run their own scripts there.
- Of several versions of a tool, the first listed is the default `node`, `python3` and so on; the others are there
  under their own names (`python3.12`).
- Programs installed later with `pip`, `gem` or `npm -g` are not on the agent's PATH: use `python -m`, `bundle exec`,
  `npx`.

**Why the build script runs as root:** `coi build` runs it as root inside a throwaway build container, because installing
system packages (apt) needs root there. It is not root on your machine: coi's containers are unprivileged, so root inside
is an ordinary unused user id on the host (Incus idmap, isolated per container). The build is the only place cobi runs
anything as root: agents, senior and tester run as `code`, which has no sudo (see Security). The boundary is the
container. Only cobi's fixed steps run as root (apt, a directory with the version files, links into `/usr/local/bin`); `mise install` with the
project's versions runs as `code`, after `lib/versions.py` has rewritten them. What the build does carry: it downloads
from the internet (Ubuntu packages, language versions from their usual sources), and what it installs ends up in every
agent's and senior's container of the project, so trust it as you would on your own machine. Nothing of yours is in the
build container: no keys, no tokens, and of your repo only the tool names and versions.

## Network allowlist

Every container may reach the domains in `coi/config.toml` (Anthropic, npm, PyPI, Go). A project also gets the
registries of the manifests at the root of its `origin/main`, from [coi/registries](coi/registries): a `Gemfile` adds
rubygems.org, a `Cargo.toml` crates.io, and so on. `cobi new` and `cobi start` print what was added, and the senior gets
the same list. Domains come only from that table, never from a project's file, so a private registry named in a
`Gemfile` is not added.

## TUI

`cobi-tui` is a fuller screen for the same tasks. It only shows what cobi's commands say ([what it expects](docs/tui-contract.md)) and runs cobi's commands; windows are handled with tmux.
`cobi tmux` runs it as window 1, instead of `cobi watch` + `cobi audit`. It builds `bin/cobi-tui` itself when that is
missing or older than `cmd/cobi-tui/*.go`, `go.mod` or `go.sum` (Go 1.27.5 or newer, from `COBI_GOROOT`, mise or `PATH`;
no toolchain downloads). Without Go, or when the build fails, it says why in one line and opens the old `watch` +
`audit` panes: cobi works without Go.

The TUI does not notify you or start the senior. Window 1 therefore also runs the checks of `cobi watch` without a
screen (`cobi watch --tui`), exactly once: they end with that window. If you quit the TUI, the window closes;
`cobi tmux` brings it back. Typed by hand, `cobi watch` shows a plain task table, refreshed every 5 s, with the same checks: no keys, everything else is a command. Build or run the TUI yourself:

```bash
cd ~/cobi && go build -o bin/cobi-tui ./cmd/cobi-tui
bin/cobi-tui          # uses `cobi` from PATH, or $COBI_BIN; no notifications then
```

It shows your Claude limits, the tasks, coi's security events (a high or critical one opens a popup) and, for the
selected task, one of three tabs: its live screen (with the reviewer's verdict), a timeline of its tool calls, or the log
of its last senior review. Lines wider than the panel are wrapped, not cut; when the screen is then taller than the panel,
you see its end (`enter` goes to the whole window).

Each task takes several lines in the list, wrapped to the pane, so nothing is cut: id, project, state (with the time since
the last heartbeat, the activity of the last 15 minutes and the window), branch, and the reviewer's verdict with the
review counts (`review N · senior M · tester K`). `◇ senior due` means a senior review is waiting to start, `◆ senior running` that one runs. The tester's
result is in its state line: `tests ✓`, `tests ✗` or `testing`; the panel names the commit (`tests: pass @ a1b2c3d`).

An idle task whose reviewer did not say Ship (the agent stopped after its review rounds with the verdict still open) shows
`⚠ reviewer did not agree · v runs the senior` in its list entry and in the panel: no tests and no senior review ran, and
whether to run one is yours to decide.

When a senior review of the selected task starts, the panel switches to the senior tab by itself, and goes back to live 5
seconds after it ends, unless you changed the tab or the task in the meantime. A review of another task changes nothing.

The top right corner of that panel counts the task's reviews: `review N · senior M · tester K`, all
reviewer, senior and tester runs since it started (`r3 s1 t2` when narrow, nothing when there is no room). Each task's
entry has the same counters.

Resources: under the live screen one line shows what the task's container uses, as `cobi top --json` reports it every 5
seconds (one read at a time; if coi is slow or fails, the numbers just go away after 20 s):
`cpu 140% ▁▃▇█▆  mem 2.1G/8G  disk r 3 w 40 MB/s  net 0.1 MB/s`. The sparkline is the last 20 CPU readings (100% is one
core; it scales up when the container uses more). In a narrow panel the right end is left out. The task list shows
`cpu 140% 2.1G` in each task's state line. A frozen task reads `■ frozen` (`frozen by you` when `p` did it).

| Key | What it does |
|---|---|
| `↑` `↓` | choose a task |
| `tab` | live screen, activity, senior review |
| `enter` | go to the task's window in cobi tmux |
| `o` | open a window for a running agent that has none |
| `m` | write the agent a message, `ctrl+s` sends it |
| `s` | start its agent again, asks whether to continue the conversation |
| `d` | `cobi diff` in `less`, in color; in delta when it is installed |
| `t` | `cobi top`: the processes in its container, busiest first, in `less` |
| `x` | `cobi test`: the project's tests on its commits, in `less`; the result also shows in its list entry (`tests ✓` green, `tests ✗` red, `testing`) |
| `v` | `cobi senior`: a senior review of its commits now (asks first: it uses your Claude limits and sends its notes to the agent). It runs by itself, in the background: the TUI stays usable, also for this task's other keys, and quitting does not end it. Refused while a senior review or the tests of the task run. A run that dies sends a notification |
| `p` | freeze its container, or resume it when frozen (asks first). Resuming a task coi's monitoring froze warns you to read the audit pane first |
| `u` | sync: give the agent the newest `origin/main` to merge (`cobi sync`), asks first |
| `k`, `r` | kill the container, remove the task; both ask first |
| `?`, `q` | help, quit |

## How the review works

| Role | Model | Where | Configured in |
|---|---|---|---|
| Agent | Sonnet 5.5, high effort | the task's container | `box/claude-settings.json` |
| Reviewer | Opus 5.5, medium effort | same container, own context | `box/agents.json` |
| Senior | Opus 5.5, high effort | fresh container, fresh clone | `box/senior-claude`, `box/senior-prompt.md` |

1. When the agent finishes, a hook sends it to the reviewer. It fixes what the reviewer finds, at most 3 rounds. The
   reviewer treats what the agent tells it (tests are green, a problem is known) as unproven, runs linters and tests of
   the changed part itself, and lists them under `Checks run:`. Only a plain `Verdict: Ship` counts, not "Ship after fixing 1".
2. After the reviewer's "Ship", `cobi watch` runs the project's tests on that commit (the tester, below). Red: the agent
   gets the failure and fixes it, no senior looks at that commit, and when the reviewer says "Ship" again the tests run
   again. At most 2 such failure messages per message of yours; then only you are told.
3. Green, or no test command: `cobi watch` starts the senior for the same commit, who looks at the whole branch. The
   tests already passed on it, so the senior does not run them again (without a tester run it is told to). A pane next
   to the agent shows it live.
   If the agent committed after the reviewer's "Ship", cobi first asks it for a review of those commits.
4. The senior's notes go to the agent, at most 2 senior reviews per message of yours and 6 per task in all (then only `cobi senior`). An automatic senior review that stops before it starts reviewing (fetch, clone, merge-base) is
   not repeated for that commit: you get "the senior review could not start" and run `cobi senior <id>` by hand.
5. After the second review with notes the senior runs once more, only to check that each note is answered and that the
   fixes broke nothing (`box/senior-check.md`). LGTM: you are called. Still notes: they are not sent to the agent, you get
   "needs your decision". The TUI shows the senior's last word and its commit (`senior: LGTM @ a1b2c3d`, `senior: has notes @ ...`).
6. No "Ship" at all: when the agent stops (after its review rounds) and the reviewer's last verdict is not a Ship, no
   tests and no senior review run, and you get "the reviewer did not agree" instead of "is done". Read the agent's last
   message, then decide: `v` in the TUI or `cobi senior <id>` runs the senior anyway. Not when the agent only answered
   something (no verdict after your last message), and not when a senior review ended after that verdict (the one you
   ran by hand counts then). `ls --json` has the same rule as `not_agreed`.

### The tester

`cobi test <id>` takes the agent's committed branch from your repo (the host never runs git in the agent's clone), makes
a fresh clone of it, and runs the project's test command there in a fresh container, as `coi run -w <clone> -- bash -c
'<command>'`: no Claude, the same network allowlist, image and limits as the agent. Go is on `PATH` as for the agent.

- **The command.** Set once per project, inside it: `cobi test --set 'make check'` (kept in cobi's `state/`, never in
  your repo; `--set ''` clears it, `--show` prints it). Without one, cobi guesses from the files in `origin/main`, never
  from the agent's branch, in this order: an executable `test.sh` (`./test.sh`), a `Makefile` with a `test:` target
  (`make test`), a `package.json` with `scripts.test` (`npm ci && npm test` with a `package-lock.json`, else `npm install
  && npm test`: a fresh clone has no `node_modules`), a `go.mod` (`go test ./...`). It says what it chose. Nothing found:
  it says how to set one and the result is `no command`.
- **Time.** At most 10 minutes: coi's `max_duration` ends the run (exit 124), and a `timeout` on the host a minute later
  is the backstop. The result is then `timeout`. An exit 124 before the limit (the project's own `timeout`) is a `fail`.
- **Result.** `pass`, `fail`, `timeout` or `no command`, with the commit, the time and the exit code, in the task's
  folder in `state/` (`test-result`; the output is in `test.log`) and in `cobi ls` and `ls --json` (`test`, `test_sha`;
  `tester_runs` counts the runs).
  The output is the agent's text: whenever it is shown or sent, control characters are removed and only the last 80 lines
  of at most 200 characters are kept.
- **A run that was cut** (the computer went down, the container was killed, coi failed) is no result, neither red nor
  green: cobi counts a run only when the test command itself ended. An automatic run is then repeated once for that commit;
  cut again, you get "the tests could not run", and the
  senior and `apply` wait for a result (`cobi test <id>`), or `apply` for your `--force`.
- **The same tools as CI.** The containers are Ubuntu 26.04. When your CI runs on another system or pins other versions
  (shellcheck, linters, compilers), green here can be red there: use the same versions in both.
- **When, by itself.** From the checks of `cobi watch`, before the senior: the reviewer said "Ship" on a commit nobody
  tested and the agent is idle. Once per commit, not for a commit the senior has already reviewed, never next to a senior review of the task, never more than 6 times per
  task (after that the senior goes without it). The state `senior` in `cobi ls` and the TUI covers the tests too (`tests
  running` in the TUI). The senior waits for them: a pass, or `no command`, lets it start for that commit; `fail` and
  `timeout` do not.
- **Green:** the senior starts, and its prompt says that the host ran `<command>` on this exact commit and it passed:
  it must not run the tests again. With no test command it keeps its instruction to run them. When the senior cannot
  start (its rounds are used up), you get the usual "done" notification. **Red** (`fail` or `timeout`): the agent gets a
  message `Tests (from cobi): ...` with the command and the cleaned end of the output, fixes and commits; its review
  gate and the reviewer run again, then the tests, then the senior. At most 2 such messages per message of yours; after
  that only a notification for you, and no senior for that commit. A run that stops before the tests start (fetch, clone, merge-base)
  is not repeated for that commit; you get a "tests could not run" notification, and the senior is not held back. A manual `cobi test <id>` only prints and records. A failure is sent only while its commit is still
  the reviewer's last Ship and you wrote nothing since; otherwise only you are told. A senior review waits for a run.

The reviews use your Claude limits too. They are a quality step, not a security control: read the diff yourself.

## Make it yours

- **Rules for the agent:** `box/cobi-CLAUDE.md`. Every agent gets it, plus the project's own `CLAUDE.md`.
- **Network:** `allowed_domains` in `coi/config.toml` for all projects, for example `rubygems.org`, or a line in
  `coi/registries` for projects with a certain file: the file name, then the domains. Every domain is also a way out
  for data.
- **Models:** see the table above.
- **Tools in the containers:** add them to `coi/build.sh`, then `cobi build` in each project that should have them.
  Every agent and senior of those projects gets everything in it, so keep it small.

Changes apply from the next start: `/exit` in the agent's window, then `cobi start <id> --resume`. Your own `~/.claude`
settings, hooks, plugins and MCP servers are neither used nor changed.

## Security

- The host never runs git inside a clone the agent can write to; it only fetches commits from it. The only thing it puts
  in there is a git bundle (`cobi sync`, `cobi apply --agent`), made outside and moved in without following links. Task
  metadata lives outside the container.
- coi reads `.coi/` in a workspace as config. `start` and the senior review refuse a `.coi/` that differs from the one
  in your `main` (or any, when the project has none), and `diff`/`apply` flag it.
- `cobi try`, and anything you run after `cobi apply`, executes the agent's code **on your machine**. Read `cobi diff` first.
- Don't open `state/` in an IDE and don't `cd` into it: editors and shell tools may run files the agent wrote.
- The agent can read its own copy of your Claude login and use your limits. Nothing else of yours is in there.
- Each container has at most 8 GiB of memory (above that the kernel kills a process inside it) and 2000 processes
  (`[limits]` in `coi/config.toml`), so one agent cannot take the whole machine.
- The agent cannot become root: no sudo, and no Docker (its socket would give root). Kernel calls that container
  escapes often use (io_uring, bpf, userfaultfd, keyrings) are denied. This is `[security]` in `coi/config.toml`, so it
  holds in every container cobi starts: agents, senior reviews and test runs. Packages come only from the image
  (`cobi build`); a project whose tests need Docker or sudo cannot run them in a container.
- coi needs the `incus-admin` group and a passwordless sudo rule for `nft`. Both give programs running as you
  root-level power on the host. That is coi's design; agents in containers don't get it.

Found a hole? Please open an issue.

## Docker on the same machine

Docker blocks forwarded traffic by default, and that can cut the containers off. The sign: Claude "thinks" forever at
0 tokens, often only after some reboots. `cobi doctor` detects it. The fix lets the containers out, but nobody in (from the
[Incus documentation](https://linuxcontainers.org/incus/docs/main/howto/network_bridge_firewalld/)):

```bash
sudo mkdir -p /etc/systemd/system/docker.service.d
sudo tee /etc/systemd/system/docker.service.d/incus.conf <<'EOF'
[Service]
ExecStartPost=-/usr/sbin/iptables -I DOCKER-USER -i incusbr0 -j ACCEPT
ExecStartPost=-/usr/sbin/iptables -I DOCKER-USER -o incusbr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
EOF
sudo systemctl daemon-reload && sudo systemctl restart docker     # restarts your Docker containers
```

coi may still warn that `the FORWARD chain drops incusbr0's traffic`: it does not see this exception.

## When something is wrong

| What you see | What to do |
|---|---|
| anything after installing or updating | `cobi doctor` |
| Claude thinks forever at 0 tokens | see "Docker on the same machine" |
| `Login expired` in a container | `/exit`, then `cobi start <id> --resume`: it gets a fresh copy of the host's login |
| the agent cannot download something | its domain is not on the allowlist, see "Network allowlist" and "Make it yours" |
| `frozen` in the task list | the container was paused: by you (`p`, `cobi freeze`: `cobi unfreeze <id>` resumes it) or by coi (`auto_pause_on_high = true`): `cobi audit` says why, `cobi kill <id>` ends it |
| the senior never starts | window 1 of `cobi tmux` must be running (it runs the checks, also next to `cobi-tui`); their errors: `state/watch-checks.log` |

## Update and develop

```bash
git pull && cobi doctor
./test.sh               # all that CI runs: shellcheck, gofmt, go vet, the self-check, go test; needs no coi, but shellcheck and Go
                        # COBI_FIXTURES=1 ./test.sh rewrites tests/contract/
go test ./...           # only cobi-tui, against a fake cobi
```

Where things are: `bin/cobi` holds the settings and the command list. The commands live in `lib/` by topic (`session.sh`
new/start/attach/say/sync/kill/rm, `review.sh` diff/try/apply, `senior.sh`, `tester.sh`, `conflicts.sh` the early warning, `watch.sh` ls/watch, `tmux.sh`, `audit.sh`,
`api.sh` the frontend commands, `image.sh` build (and `versions.py`, which reads version files), `doctor.sh`, shared helpers in `core.sh`) and run only on your machine. `box/` is mounted read-only into every container:
what the agents run and read. `cmd/cobi-tui/` is the TUI in Go; `go.mod` ignores `state/`, so `go test ./...`
and `go build ./...` never compile what agents wrote there.

cobi was developed with coi 0.19.0, Incus 7.7 and Claude Code 2.1.345. Changes are listed in [CHANGELOG.md](CHANGELOG.md);
versions are git tags. All its files stay in this directory (`state/` holds clones and reports), next to what coi keeps in `~/.coi`.

## Credits

- **[coi (Code on Incus)](https://github.com/coipond/coi)**, created by **[Maciej Mensfeld](https://github.com/mensfeld)**.
  The isolation, the network allowlist, the protected files and the monitoring are all coi. cobi is a workflow on top of
  it and an independent project, not affiliated with coi.
- **[agent-machines](https://github.com/K4sku/agent-machines)** by Cezary Kłos: the idea of one machine per task and of
  reviewing an agent like a colleague. It does this on macOS with OrbStack.
- **[ponytail](box/ponytail-plugin)** by Dietrich Gebert: the review skills (MIT, included without its hooks).
- **[andrej-karpathy-skills](https://github.com/multica-ai/andrej-karpathy-skills)** by forrestchang: the coding guidelines
  in `box/karpathy-guidelines.md` (MIT according to its README), based on Andrej Karpathy's observations.

## License

[MIT](LICENSE)
