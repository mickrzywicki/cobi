# Changelog

Versions follow [Semantic Versioning](https://semver.org). Before 1.0 a minor version may change commands or config.

## 0.1.0 - 2026-12-13

First public version.

- One private clone and one coi container per task: `new`, `start [--resume]`, `attach`, `say`, `rm`.
- Taking over work without the agent ever committing to your repo: `diff`, `try`, `apply` with a proposed commit message.
- Review loop: reviewer subagent in the agent's container, then a senior review on a fresh clone in a throwaway container.
- `tmux` workspace with a live task list, coi's security events and Claude's usage limits.
- Claude configuration of its own, separate from the one on the host.
- `doctor` checks that the machine is ready.
