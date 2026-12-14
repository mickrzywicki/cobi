# shellcheck shell=bash
# shellcheck disable=SC2015  # "A && B || die" is meant: die when A or B fails
# Getting the agent's work to you: diff, try, apply.

# fsck rejects crafted objects (.git/.. tree entries, bad .gitmodules) from the agent repo.
fetch_agent() { git -C "$TOP" -c transfer.fsckObjects=true fetch -q --no-tags "$D" "+refs/heads/$BRANCH:$REF/agent"; }

# Prints a warning block for risky paths, new symlinks and executable bits between two commits.
risky() {
  local hits modes
  hits=$(git -C "$TOP" diff --name-only "$1" "$2" | grep -E "$RISKY" || true)
  modes=$(git -C "$TOP" diff --summary "$1" "$2" | grep -E 'mode (change|120000|100755)' || true)
  [[ -z $hits$modes ]] && return 0
  printf '\n!! review carefully: these run on your machine or change file types\n'
  [[ -z $hits ]] || printf '%s\n' "$hits"
  [[ -z $modes ]] || printf '%s\n' "$modes"
  echo
}

cmd_diff() {
  [[ $# -eq 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"; fetch_agent
  echo "== agent commits not applied yet ($BRANCH)"
  git -C "$TOP" --no-pager log --oneline "$REF/applied..$REF/agent"
  risky "$REF/applied" "$REF/agent"
  git -C "$TOP" diff --stat -p "$REF/applied" "$REF/agent"
}

# Test the agent's work on your machine without accepting it: while this runs, your checkout is on the agent's commit
# (detached), with your .env, dependencies and databases. Nothing is staged and the applied bookmark stays.
# It always goes back to your branch at the end: a branch created on the agent's commit would contain its commits.
# Only a closed terminal (logging out to test) leaves the checkout there; apply says how to go back.
cmd_try() {
  [[ $# -ge 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local id=$1 from cur risk ans='' rc=0; shift
  git -C "$TOP" diff --quiet && git -C "$TOP" diff --cached --quiet || die "working tree has changes: commit or stash first"
  fetch_agent
  # Your branch, to go back to. Kept in .git for a try that starts where a closed terminal left the last one.
  from=$(try_from_file)
  if cur=$(git -C "$TOP" symbolic-ref -q --short HEAD); then echo "$cur" > "$from"; fi
  [[ -s $from ]] || echo "$MAIN" > "$from"
  cur=$(< "$from")
  # No hooks: with core.hooksPath inside the repo, the agent's version of a hook would run here.
  git -C "$TOP" -c core.hooksPath=/dev/null switch -q --detach "$REF/agent" || die "could not switch to the agent's code"
  trap : INT   # Ctrl-C ends the command or the question, not the way back
  echo "your checkout now has the agent's code ($(git -C "$TOP" rev-parse --short HEAD)), nothing accepted"
  risk=$(risky "$REF/applied" "$REF/agent"); [[ -z $risk ]] || printf '%s\n\n' "$risk"
  if [[ $# -eq 0 ]]; then
    read -rp "test it, also in other terminals. Enter = done, back to '$cur': " ans || true
  elif [[ -n $risk ]] && { read -rp "run '$*' on your machine with the files above? [y/N] " ans || true; [[ $ans != [yY] ]]; }; then
    rc=1
  else
    (cd "$TOP" && "$@") 2>&1 | tee "$T/try.log" || rc=${PIPESTATUS[0]}
    if (( rc == 0 )); then printf '\npassed\n'; else try_report "$id" "$rc" "$@"; fi
  fi
  try_back "$cur" || return 1
  if [[ $# -gt 0 ]] && (( rc != 0 )); then return "$rc"; fi
  if is_protected "$cur"; then echo "accept the work: git switch -c <feature>, then cobi apply $id"; else echo "accept the work: cobi apply $id"; fi
  echo "not yet: cobi say $id \"what is wrong\", then cobi try again"
}

try_from_file() { git -C "$TOP" rev-parse --path-format=absolute --git-path cobi-try-from; }

# Back to branch $1 after a try, unless you switched to some branch yourself in the meantime.
try_back() {
  local head
  if head=$(git -C "$TOP" symbolic-ref -q --short HEAD); then echo "you are on '$head' already, not switching"; return 0; fi
  if ! git -C "$TOP" -c core.hooksPath=/dev/null switch -q "$1"; then
    echo "still on the agent's code: files changed while testing. Drop those changes and go back: git restore . && git switch $1" >&2
    return 1
  fi
  echo "back on '$1'"
  git -C "$TOP" diff --quiet || { echo "files changed while testing (to drop them: git restore .):"; git -C "$TOP" diff --name-only; }
}

# After a failed command: offer to send the end of its output to the agent. Args: id, exit code, command.
try_report() {
  local id=$1 rc=$2 ans=''; shift 2
  printf '\nfailed (exit %s). Full output: %s\n' "$rc" "$T/try.log"
  read -rp "send the last 150 lines to the agent? check them for secrets first [y/N] " ans || true
  [[ $ans == [yY] ]] || return 0
  # No escape codes: they could end the paste early and submit half a message.
  { printf 'I ran "%s" on my machine on your commit %s and it failed (exit %s). Find the cause and fix it. End of the output:\n\n' \
      "$*" "$(git -C "$TOP" rev-parse --short HEAD)" "$rc"
    tail -n 150 "$T/try.log" | jq -Rrs 'gsub("\u001b\\[[0-9;?]*[A-Za-z]"; "") | gsub("[^\\P{C}\\n\\t]"; "")'
  } | "$R/bin/cobi" say "$id" || { echo "not sent" >&2; return 0; }
  echo "sent. When the agent is done, run the same command again."
}

# Puts a proposed commit message where `git commit` (and VS Code) picks it up; you edit it and commit yourself.
# First apply: the agent's .task/commit-msg about the whole branch. Later ones: the messages of the new commits.
# Agent-written text: size-limited, control and invisible characters removed. Call before $REF/applied moves.
propose_msg() {
  local f=$D/.task/commit-msg msg='' clean='gsub("[^\\P{C}\\n\\t]"; "") | sub("^\\s+"; "") | sub("\\s+$"; "")'
  if [[ -f $f && ! -L $f && $(git -C "$TOP" rev-parse "$REF/applied") == "$(git -C "$TOP" merge-base "$1" "refs/remotes/origin/$MAIN")" ]]; then
    msg=$(head -c 4096 "$f" | jq -Rrs "$clean") || msg=''
  fi
  [[ -n $msg ]] || msg=$(git -C "$TOP" log --reverse --format=%B "$REF/applied..$1" | jq -Rrs ".[:4096] | $clean")
  printf '%s\n' "$msg" > "$(git -C "$TOP" rev-parse --path-format=absolute --git-path MERGE_MSG)"
  printf 'proposed commit message (git commit opens it for editing):\n\n%s\n\n' "    ${msg//$'\n'/$'\n'    }"
}

cmd_apply() {
  [[ $# -eq 1 || ( $# -eq 2 && $2 == --resolved ) ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local cur tip shared
  if [[ ${2:-} == --resolved ]]; then
    tip=$(git -C "$TOP" rev-parse -q --verify "$REF/pending") || die "no conflicted apply pending for $P/$1"
    [[ -z $(git -C "$TOP" diff --name-only --diff-filter=U) ]] || die "unresolved conflicts left: fix them, git add, then retry"
    propose_msg "$tip"
    git -C "$TOP" update-ref "$REF/applied" "$tip"
    git -C "$TOP" update-ref -d "$REF/pending"
    echo "marked as applied. Review: git diff --cached   then commit and push yourself."
    return 0
  fi
  cur=$(git -C "$TOP" symbolic-ref -q --short HEAD) || die "detached HEAD (left by cobi try?): git switch $(cat "$(try_from_file)" 2>/dev/null || echo "<your branch>") first"
  is_protected "$cur" && die "you are on '$cur': git switch -c <feature> first"
  git -C "$TOP" diff --quiet && git -C "$TOP" diff --cached --quiet || die "working tree has changes: commit or stash first"
  fetch_agent
  tip=$(git -C "$TOP" rev-parse "$REF/agent")
  # The agent's own commits must never be on your branch: you commit its work yourself.
  shared=$(git -C "$TOP" merge-base HEAD "$tip") || die "'$cur' has no common base with the agent's work"
  if ! git -C "$TOP" merge-base --is-ancestor "$shared" "refs/remotes/origin/$MAIN"; then
    die "'$cur' contains the agent's commits (was it created while on the agent's code?). Take them off your branch, then apply again:
  git rebase --onto $(git -C "$TOP" merge-base "$shared" "refs/remotes/origin/$MAIN" | cut -c1-12) ${shared:0:12}
  git update-ref $REF/applied $(git -C "$TOP" merge-base "$tip" "refs/remotes/origin/$MAIN" | cut -c1-12)"
  fi
  if git -C "$TOP" diff --quiet "$REF/applied" "$tip"; then echo "nothing new from $P/$1"; return 0; fi
  risky "$REF/applied" "$tip"
  # --3way merges around your own edits since the last apply; the agent's blobs are here thanks to fetch_agent.
  if ! git -C "$TOP" diff --binary "$REF/applied" "$tip" | git -C "$TOP" apply -q --3way; then
    git -C "$TOP" update-ref "$REF/pending" "$tip"
    die "conflicts on '$cur' (see: git status). Abort: git reset --hard.  Or fix, git add, then: cobi apply $1 --resolved"
  fi
  propose_msg "$tip"
  git -C "$TOP" update-ref "$REF/applied" "$tip"
  git -C "$TOP" update-ref -d "$REF/pending" 2>/dev/null || true
  echo "staged on '$cur'. Review: git diff --cached   then commit and push yourself."
}
