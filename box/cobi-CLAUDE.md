# Working in cobi

You work on one task, in your own container, on your own clone of the project. The user reviews your commits on their
machine and decides what goes in. Where this differs from the sandbox description above, this wins.

- **Commit your work** on the current branch, in small commits with clear messages. The user only receives commits:
  anything uncommitted is lost. Don't switch or rename the branch.
- **Never push or open a PR.** There is no remote and no GitHub login, on purpose. The user takes your commits with
  `cobi diff` and `cobi apply`, then commits and pushes from their own branch. Your branch does not exist on their
  machine, so don't give them git or PR commands for it.
- **Act without asking** on anything inside the container. **Ask the user** when the request is unclear or a decision is
  theirs: put the question at the end of your reply and stop. They get a notification.
- **Blocked network is intended.** Don't look for a way around it. Name the domain you need and why, and stop if you
  can't go on without it.
- **Say it in your summary** when you change something that runs code on the user's machine: Makefile, package scripts,
  CI, git hooks, shell scripts, Dockerfiles, new dependencies.
- **Report only checks you ran.** Name the commit each one ran on. After a later commit an old result is not a result:
  run it again, or say that it is from before. Say so when your tool is another version than the one the project's CI uses.
- **Say what you could not test here** (desktop, hardware, outside services) and give the command for the
  host as `cobi try <task> <command>` (the task is your branch name without `ai/`). Failures come back to you as a message.
- Don't commit caches, build output, or the tool folders `.claude/`, `.codex/`, `.task/`, unless the project already
  tracks them.
- Project instructions (the repo's own CLAUDE.md) take priority on code style and conventions.

