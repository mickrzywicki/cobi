# cobi

**One task, one AI agent, one throwaway machine. You alone commit and push.**

cobi runs [Claude Code](https://code.claude.com) agents in isolated [coi](https://github.com/coipond/coi) containers on
Linux. Every task gets its own private git clone and its own container. The agent works and commits in there, a reviewer
and a "senior" check its work, and you get one notification when it is ready. Then you test it on your machine, take it
over as staged changes and commit it under your own name.

```mermaid
flowchart TD
    start(["You: cobi new login-fix"]) --> agent["Agent writes and commits<br/>in its own clone and container"]
    agent --> reviewer{"Reviewer<br/>checks the changes"}
    reviewer -->|"notes, at most 3 rounds"| agent
    reviewer -->|"Ship"| senior{"Senior checks the whole branch<br/>in a fresh container"}
    senior -->|"notes, at most 2 reviews"| agent
    senior -->|"LGTM"| ready(["Notification: is ready"])
    reviewer -->|"Ship, after the 2nd senior review"| ready
    agent -.->|"notes still open"| decide(["Notification: needs your decision"])
    decide -->|"You: cobi say"| agent
    ready --> test{"You: cobi diff, cobi try"}
    test -->|"not good yet: cobi say"| agent
    test -->|"good"| apply["You: cobi apply<br/>changes land staged on your branch"]
    apply --> push["You: git commit, git push"]
    push --> remove(["You: cobi rm login-fix"])
```

- **No keys in the container.** No SSH agent, no GitHub token, no git remote. The agent cannot push anywhere.
- **Network allowlist.** Only the Anthropic API and the npm and PyPI registries, until you add more.
- **Your repo stays yours.** The agent's commits never land on your branches, and cobi never commits or pushes.
- **Several tasks at once**, side by side in tmux.

## How it fits together

```mermaid
flowchart LR
    you(["You"])
    remote[("Your git remote")]
    net["Allowlist: Anthropic API,<br/>npm, PyPI"]

    subgraph host["Your machine"]
        cobi["cobi"]
        repo["Your repo"]
        clone["Private clone"]
        coi["coi"]
        incus["Incus"]
    end
    subgraph box["Task container"]
        agent["Claude Code:<br/>agent and reviewer"]
    end
    subgraph fresh["Senior container, removed after the review"]
        senior["Claude Code:<br/>senior"]
    end

    you -->|"commands"| cobi
    you -->|"commit"| repo
    repo -->|"push, only you"| remote
    cobi -->|"fetch, stage"| repo
    cobi -->|"creates"| clone
    cobi --> coi
    coi --> incus
    incus --> agent
    incus --> senior
    clone <-->|"mounted"| agent
    agent --> net
    senior --> net
```

Every task has its own clone and container. The senior gets a fresh copy of the agent's commits. Neither container has
your repo, your keys or a git remote in it.

## Install

You need Linux (developed on Debian 13), and a Claude subscription. macOS is not supported yet.

**1. Tools and Claude Code**

```bash
sudo apt install git jq tmux bsdextrautils libnotify-bin curl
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

`cobi doctor` checks everything above and prints a fix for whatever is missing. Go on when it says `ready`.

Your projects must be directly in `~/workspace` and have an `origin` remote. Other directory:
`export COBI_PROJECTS=~/code` in your shell's rc file.

## Your first task

```bash
cobi tmux                        # the agents' tmux; window 1 lists the tasks: keep it running
                                 # Ctrl-b c opens a new window for the rest:
cd ~/workspace/my-app
cobi new login-fix               # clone + container, Claude opens in its own window: tell it what to do
```

Write the request in the agent's window, or `cobi say login-fix "..."`. Then do something else. A desktop notification
tells you when it **is ready** or **needs your decision**.

```bash
cobi diff login-fix              # read the changes; files that could run on your machine are flagged
cobi try login-fix bin/test      # run something on the agent's code, with your .env and database
cobi say login-fix "the button should be on the right"    # not good yet? back to the agent, repeat

git switch -c feature/login-fix  # good: your own branch
cobi apply login-fix             # the changes land staged, not committed
git commit                       # opens with a commit message proposed by the agent
git push -u origin feature/login-fix
cobi rm login-fix                # removes the container and the clone
```

A longer guide in Polish: [docs/instrukcja.md](docs/instrukcja.md).

## Commands

| Command | What it does |
|---|---|
| `cobi new <id> [branch]` | start a task: private clone of `origin/main` and a container with Claude |
| `cobi start <id> [--resume]` | start it again after `/exit` or a reboot; `--resume` continues the conversation |
| `cobi attach <id>` | open the agent's session in this terminal |
| `cobi say <id> [text]` | send a message; without text it reads stdin: `cobi say <id> < notes.md` |
| `cobi diff <id>` | commits you have not applied yet, risky files flagged |
| `cobi try <id> [command]` | your checkout on the agent's code while you test, then back to your branch |
| `cobi apply <id>` | stage the new changes on your branch, merged around your own edits |
| `cobi apply <id> --resolved` | after you fixed the conflicts of an apply |
| `cobi senior <id>` | run a senior review now |
| `cobi rm <id> [--force]` | remove the task; refuses while there is work you have not applied |
| `cobi ls`, `cobi watch`, `cobi tmux` | list of tasks, live list with notifications, the whole tmux workspace |
| `cobi audit`, `cobi limits` | coi's security events, Claude usage limits (both are part of `cobi tmux`) |
| `cobi doctor`, `cobi version` | check this machine, show the version |

## How the review works

| Role | Model | Where | Configured in |
|---|---|---|---|
| Agent | Sonnet 5.5, high effort | the task's container | `lib/claude-settings.json` |
| Reviewer | Opus 5.5, medium effort | same container, own context | `lib/agents.json` |
| Senior | Opus 5.5, high effort | fresh container, fresh clone | `lib/senior-claude`, `lib/senior-prompt.md` |

1. When the agent finishes, a hook sends it to the reviewer. It fixes what the reviewer finds, at most 3 rounds.
2. After the reviewer's "Ship", `cobi watch` starts the senior, who looks at the whole branch and runs the tests. A pane
   next to the agent shows it live.
3. The senior's notes go to the agent, at most 2 senior reviews per message of yours. Then you are called.

The reviews use your Claude limits too. They are a quality step, not a security control: read the diff yourself.

## Make it yours

- **Rules for the agent:** `lib/cobi-CLAUDE.md`. Every agent gets it, plus the project's own `CLAUDE.md`.
- **Network:** `allowed_domains` in `coi/config.toml`, for example `rubygems.org`. Every domain is also a way out for data.
- **Models:** see the table above.

Changes apply from the next start: `/exit` in the agent's window, then `cobi start <id> --resume`. Your own `~/.claude`
settings, hooks, plugins and MCP servers are neither used nor changed.

## Security

- The host never runs git inside a clone the agent can write to; it only fetches commits from it. Task metadata lives
  outside the container.
- `cobi try`, and anything you run after `cobi apply`, executes the agent's code **on your machine**. Read `cobi diff` first.
- Don't open `state/` in an IDE and don't `cd` into it: editors and shell tools may run files the agent wrote.
- The agent can read its own copy of your Claude login and use your limits. Nothing else of yours is in there.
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
| the agent cannot download something | its domain is not on the allowlist, see "Make it yours" |
| `frozen` in the task list | coi's monitoring paused the container: `coi audit` says why, `coi kill <container>` ends it |
| the senior never starts | `cobi watch` (window 1 of `cobi tmux`) must be running |

## Update and develop

```bash
git pull && cobi doctor
./test.sh               # offline, needs no coi; run shellcheck bin/cobi too
```

cobi was developed with coi 0.19.0, Incus 7.7 and Claude Code 2.1.345. Changes are listed in [CHANGELOG.md](CHANGELOG.md);
versions are git tags. All its files stay in this directory (`state/` holds clones and reports), next to what coi keeps in `~/.coi`.

## Credits

- **[coi (Code on Incus)](https://github.com/coipond/coi)**, created by **[Maciej Mensfeld](https://github.com/mensfeld)**.
  The isolation, the network allowlist, the protected files and the monitoring are all coi. cobi is a workflow on top of
  it and an independent project, not affiliated with coi.
- **[agent-machines](https://github.com/K4sku/agent-machines)** by Cezary Kłos: the idea of one machine per task and of
  reviewing an agent like a colleague. It does this on macOS with OrbStack.
- **[ponytail](lib/ponytail-plugin)** by Dietrich Gebert: the review skills (MIT, included without its hooks).
- **[andrej-karpathy-skills](https://github.com/multica-ai/andrej-karpathy-skills)** by forrestchang: the coding guidelines
  in `lib/karpathy-guidelines.md` (MIT according to its README), based on Andrej Karpathy's observations.

## License

[MIT](LICENSE)
