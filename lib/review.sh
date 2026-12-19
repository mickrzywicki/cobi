# shellcheck shell=bash
# shellcheck disable=SC2015  # "A && B || die" is meant: die when A or B fails
# shellcheck disable=SC2119,SC2120  # fetch_agent takes an optional ref: the watch checks (conflicts.sh) pass one, the rest do not
# Getting the agent's work to you: diff, try, apply.

# Lines of text that may hold the agent's file names, without control or invisible characters.
strip_cntrl() { jq -Rr 'gsub("\\p{C}"; "")'; }

# fsck rejects crafted objects (.git/.. tree entries, bad .gitmodules) from the agent repo. A time limit (FETCH_MAX,
# seconds; the watch checks use a short one): a huge repo of the agent's must not hold them up. $1: the ref to write,
# $REF/agent unless the watch checks ask: they must not move the ref that senior, tester and apply read. Never
# FETCH_HEAD: a background fetch must not change what your own `git merge FETCH_HEAD` would take.
fetch_agent() { timeout "${FETCH_MAX:-300}" git -C "$TOP" -c transfer.fsckObjects=true fetch -q --no-tags --no-write-fetch-head "$D" "+refs/heads/$BRANCH:${1:-$REF/agent}"; }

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

# The commit or tree the agent's work is diffed from ($1: the agent's tip), for diff, try and apply.
# $REF/applied is the agent commit you took last; $REF/synced the commit the host last gave the agent (cobi sync:
# origin/main, apply --agent: your branch). The agent's tip contains what it was given, so a diff from applied alone
# offers that again, and a file both sides touched then conflicts with itself. Which base is right:
#  - no sync, or the agent has not merged it yet (not in its tip), or it is inside applied already (you took work that
#    had it): applied, as before.
#  - in its tip but not in your HEAD (you did not merge main into your branch): applied. Main's changes come with the
#    work, as a merge would bring them.
#  - in its tip and in your HEAD (you merged main, or it is your own branch, and you may have committed more since,
#    that is your side of the 3-way merge): you have it, so applied + synced merged into one tree. What you took
#    before stays taken, and what you left out of your own branch stays out. When the two clash (the agent resolved
#    that in its merge): synced alone, the diff is then all the agent has beyond what it was given.
apply_base() {
  local a=$REF/applied s t
  s=$(git -C "$TOP" rev-parse -q --verify "$REF/synced^{commit}") || { echo "$a"; return 0; }
  if git -C "$TOP" merge-base --is-ancestor "$s" "$1" && git -C "$TOP" merge-base --is-ancestor "$s" HEAD \
      && ! git -C "$TOP" merge-base --is-ancestor "$s" "$a"; then
    if t=$(git -C "$TOP" merge-tree --write-tree --no-messages "$a" "$s" 2>/dev/null); then echo "$t"; else echo "$s"; fi
  else
    echo "$a"
  fi
}

# True for a commit the host gave the agent: in origin/main, or in something handed over by hand_to_agent.
handed() {
  local r
  git -C "$TOP" merge-base --is-ancestor "$1" "refs/remotes/origin/$MAIN" && return 0
  while read -r r; do git -C "$TOP" merge-base --is-ancestor "$1" "$r" && return 0; done \
    < <(git -C "$TOP" for-each-ref --format='%(refname)' "$REF/handed")
  return 1
}

# Would applying base..tip on your HEAD conflict? Tries it with the same git apply --3way, on a copy of the index:
# no file, ref or real index is touched. Prints the files and returns 0 when it would, returns 1 when it is clean.
apply_conflicts() {
  local idx=$T/apply.index files
  rm -f -- "$idx"; GIT_INDEX_FILE=$idx git -C "$TOP" read-tree HEAD
  if git -C "$TOP" diff --binary "$1" "$2" | GIT_INDEX_FILE=$idx git -C "$TOP" apply --cached --3way 2>"$T/apply.err"; then
    rm -f -- "$idx" "$T/apply.err"; return 1
  fi
  # Without -z git quotes names with control characters (the agent names its files).
  files=$(GIT_INDEX_FILE=$idx git -C "$TOP" ls-files -u | cut -f2 | sort -u)
  # No unmerged entry: the patch did not apply at all (a file you deleted, say); git names the file in its error.
  [[ -n $files ]] || files=$(sed -n 's/^error: //p' "$T/apply.err" | strip_cntrl)
  rm -f -- "$idx" "$T/apply.err"
  printf '%s\n' "${files:-(git did not say which)}"
}

cmd_diff() {
  [[ $# -eq 1 || ( $# -eq 2 && $2 == --color ) ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"; fetch_agent
  local base color=(); base=$(apply_base "$REF/agent")
  [[ $# -eq 1 ]] || color=(--color=always)   # for a reader that shows colors from a pipe (cobi-tui's less)
  # On a terminal always through a pager that drops the escape sequences in the agent's text (its commit subjects too):
  # delta, else less -R, which passes on only colors.
  if [[ $# -eq 1 && -t 1 ]] && command -v delta >/dev/null; then
    diff_text "$base" | delta_pager
  elif [[ $# -eq 1 && -t 1 ]]; then
    diff_text "$base" --color=always | LESS='' less -R
  else
    diff_text "$base" "${color[@]}"
  fi
}

diff_text() {   # base, [git color option]
  echo "== agent commits not applied yet ($BRANCH)"
  git -C "$TOP" --no-pager log "${@:2}" --oneline "$REF/applied..$REF/agent"
  risky "$1" "$REF/agent"
  git -C "$TOP" diff "${@:2}" --stat -p "$1" "$REF/agent"
}

# delta (side by side, syntax colors; its options from [delta] in your gitconfig) in less -R, also for a short diff.
# It drops the escape sequences it finds in the agent's text; less -R passes on only colors.
delta_pager() { DELTA_PAGER='less -R' LESS='' delta --paging=always; }

# Test the agent's work on your machine without accepting it: while this runs, your checkout is on the agent's commit
# (detached), with your .env, dependencies and databases. Nothing is staged and the applied bookmark stays.
# It always goes back to your branch at the end: a branch created on the agent's commit would contain its commits.
# Only a closed terminal (logging out to test) leaves the checkout there; apply says how to go back.
cmd_try() {
  [[ $# -ge 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local id=$1 from cur risk base ans='' rc=0; shift
  git -C "$TOP" diff --quiet && git -C "$TOP" diff --cached --quiet || die "working tree has changes: commit or stash first"
  fetch_agent
  base=$(apply_base "$REF/agent")   # before the switch: it asks where your HEAD is
  # Your branch, to go back to. Kept in .git for a try that starts where a closed terminal left the last one.
  from=$(try_from_file)
  if cur=$(git -C "$TOP" symbolic-ref -q --short HEAD); then echo "$cur" > "$from"; fi
  [[ -s $from ]] || echo "$MAIN" > "$from"
  cur=$(< "$from")
  # No hooks: with core.hooksPath inside the repo, the agent's version of a hook would run here.
  git -C "$TOP" -c core.hooksPath=/dev/null switch -q --detach "$REF/agent" || die "could not switch to the agent's code"
  trap : INT   # Ctrl-C ends the command or the question, not the way back
  echo "your checkout now has the agent's code ($(git -C "$TOP" rev-parse --short HEAD)), nothing accepted"
  risk=$(risky "$base" "$REF/agent"); [[ -z $risk ]] || printf '%s\n\n' "$risk"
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
# The agent's .task/commit-msg: one message for the whole branch, which it keeps current, also across merges
# (box/review-gate, hand_to_agent). Without one: the messages of the new commits.
# Agent-written text: size-limited, control and invisible characters removed. Call before $REF/applied moves.
propose_msg() {
  local f=$D/.task/commit-msg msg='' clean='gsub("[^\\P{C}\\n\\t]"; "") | sub("^\\s+"; "") | sub("\\s+$"; "")'
  msg=$(agent_read "$f" | jq -Rrs "$clean") || msg=''
  [[ -n $msg ]] || msg=$(git -C "$TOP" log --reverse --format=%B "$REF/applied..$1" | jq -Rrs ".[:4096] | $clean")
  printf '%s\n' "$msg" > "$(git -C "$TOP" rev-parse --path-format=absolute --git-path MERGE_MSG)"
  printf 'proposed commit message (git commit opens it for editing):\n\n%s\n\n' "    ${msg//$'\n'/$'\n'    }"
}

# An apply ends the merge-only mark (merge_only). The reviewer's Ship it is holding is for work you just took: the senior
# has nothing left to review there, so that Ship counts as tried (senior-unreviewed), as for a verdict cmd_senior gave up on.
# shellcheck disable=SC2034  # read_verdict also sets ship
end_merge_only() {
  local sha='' ship=''   # read_verdict sets both
  if merge_only && read_verdict; then echo "$sha" > "$T/senior-unreviewed"; fi
  rm -f -- "$T/merge-only"
}

# Hands the agent your current branch ($2) to merge into its work. $3: the command to run again when it cannot start.
apply_to_agent() {
  hand_to_agent "branch '$2'" HEAD cobi-branch.bundle "$3" "Merge the user's branch into your work: the host put it into /workspace/cobi-branch.bundle; the user then applies your work again. Run: git fetch /workspace/cobi-branch.bundle +HEAD:refs/remotes/host/branch && git merge host/branch"
  echo "when it is done: cobi apply $1"
}

# The tester's word on commit $1, before it lands on your branch: red (fail, timeout) or cut twice (no result) refuses unless $2 is set, also while
# a new run is going; no result for this very commit is only a warning. Nothing to say without a test command.
apply_tested() {   # sha, force, id, command to repeat
  local r='' s=''
  [[ ! -f $T/test-result ]] || read -r r s _ < "$T/test-result" || true
  if [[ $s != "$1" ]]; then
    ! tester_command || echo "warning: no test result for ${1:0:9}, the commit you are taking (cobi test $3 runs the tests)" >&2
    return 0
  fi
  case $r in fail|timeout) ;; cut) r='the run was cut before they ended, twice' ;; *) return 0 ;; esac
  if [[ -n $2 ]]; then echo "warning: the tests did not pass on ${1:0:9} ($r), applied because of --force" >&2; return 0; fi
  tester_tail >&2
  die "the project's tests did not pass on ${1:0:9} ($r; the end of the output is above, all of it in $T/test.log). Nothing was changed.
Run them again: cobi test $3   Send the agent a message: cobi say $3   Take the work anyway: $4 --force"
}

# apply <id>: stage the agent's new work on your branch, after a dry run. With conflicts it changes nothing in your
# files and does what --agent does (the agent merges your branch and resolves them); --here puts the markers into your
# files instead (then --resolved). --force (alone or after --here): also when the tests are red (apply_tested).
cmd_apply() {
  local force=''
  if [[ ${!#} == --force ]]; then force=1; set -- "${@:1:$#-1}"; fi
  [[ $# -ge 1 && $# -le 2 ]] && [[ -z ${2:-} || $2 == --resolved || $2 == --here || $2 == --agent ]] || usage 1
  [[ -z $force || -z ${2:-} || $2 == --here ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local mode=${2:-} cur tip shared base bad files
  if [[ $mode == --resolved ]]; then
    tip=$(git -C "$TOP" rev-parse -q --verify "$REF/pending") || die "no conflicted apply pending for $P/$1"
    [[ -z $(git -C "$TOP" diff --name-only --diff-filter=U) ]] || die "unresolved conflicts left: fix them, git add, then retry"
    # git add clears the unmerged state whatever is in the file: look for the markers themselves, in the files the apply
    # changed (your tree was clean before it), staged and not. Only the two ends of a conflict: a line of "=======" is
    # also a Markdown heading. No hook for this: cobi installs nothing into your repo.
    bad=$({ git -C "$TOP" diff --name-only -z HEAD | xargs -0 -r git --literal-pathspecs -C "$TOP" grep -lIE --cached -e '^(<<<<<<<|>>>>>>>)( |$)' -- || true
            git -C "$TOP" diff --name-only -z HEAD | xargs -0 -r git --literal-pathspecs -C "$TOP" grep -lIE -e '^(<<<<<<<|>>>>>>>)( |$)' -- || true; } 2>/dev/null | sort -u)
    [[ -z $bad ]] || die "conflict markers are still in:
  ${bad//$'\n'/$'\n  '}
remove them, git add, then cobi apply $1 --resolved again"
    propose_msg "$tip"
    git -C "$TOP" update-ref "$REF/applied" "$tip"
    git -C "$TOP" update-ref -d "$REF/pending"
    end_merge_only
    echo "marked as applied. Review: git diff --cached   then commit and push yourself."
    return 0
  fi
  cur=$(git -C "$TOP" symbolic-ref -q --short HEAD) || die "detached HEAD (left by cobi try?): git switch $(cat "$(try_from_file)" 2>/dev/null || echo "<your branch>") first"
  is_protected "$cur" && die "you are on '$cur': git switch -c <feature> first"
  # --agent hands over commits only; what is not committed does not go, and the apply that follows needs a clean tree.
  [[ $mode == --agent ]] || { git -C "$TOP" diff --quiet && git -C "$TOP" diff --cached --quiet || die "working tree has changes: commit or stash first"; }
  fetch_agent
  tip=$(git -C "$TOP" rev-parse "$REF/agent")
  # The agent's own commits must never be on your branch: you commit its work yourself. What the host gave the agent
  # (origin/main, a bundle of your branch) is not the agent's.
  shared=$(git -C "$TOP" merge-base HEAD "$tip") || die "'$cur' has no common base with the agent's work"
  if ! handed "$shared"; then
    die "'$cur' contains the agent's commits (was it created while on the agent's code?). Take them off your branch, then apply again:
  git rebase --onto $(git -C "$TOP" merge-base "$shared" "refs/remotes/origin/$MAIN" | cut -c1-12) ${shared:0:12}
  git update-ref $REF/applied $(git -C "$TOP" merge-base "$tip" "refs/remotes/origin/$MAIN" | cut -c1-12)"
  fi
  if [[ $mode == --agent ]]; then apply_to_agent "$1" "$cur" "cobi apply $1 --agent"; return 0; fi
  base=$(apply_base "$tip")
  if git -C "$TOP" diff --quiet "$base" "$tip"; then echo "nothing new from $P/$1"; return 0; fi
  risky "$base" "$tip"
  if [[ $mode != --here ]] && files=$(apply_conflicts "$base" "$tip"); then
    echo "applying $P/$1 to '$cur' would conflict in:
  ${files//$'\n'/$'\n  '}
nothing of yours was changed. The agent merges your branch and resolves the conflicts. When it is done,
cobi apply $1 applies cleanly. To do it yourself instead: cobi apply $1 --here, fix, git add, then cobi apply $1 --resolved"
    apply_to_agent "$1" "$cur" "cobi apply $1"
    return 0
  fi
  apply_tested "$tip" "$force" "$1" "cobi apply $1${mode:+ $mode}"
  # --3way merges around your own edits since the last apply; the agent's blobs are here thanks to fetch_agent.
  if ! git -C "$TOP" diff --binary "$base" "$tip" | git -C "$TOP" apply --3way 2>"$T/apply.err"; then
    sed -n 's/^error: /git: /p' "$T/apply.err" | strip_cntrl >&2; rm -f -- "$T/apply.err"
    # Nothing unmerged: it did not apply at all (an untracked file of yours in the way, say). Nothing is pending then,
    # and --resolved must not mark the work as applied.
    [[ -n $(git -C "$TOP" diff --name-only --diff-filter=U) ]] || die "could not apply, nothing was changed (git said what is in the way, above)"
    git -C "$TOP" update-ref "$REF/pending" "$tip"
    die "conflicts on '$cur' (see: git status). Abort: git reset --hard.  Or fix, git add, then: cobi apply $1 --resolved"
  fi
  rm -f -- "$T/apply.err"
  propose_msg "$tip"
  git -C "$TOP" update-ref "$REF/applied" "$tip"
  rm -f -- "$T/docs-merge"
  end_merge_only
  git -C "$TOP" update-ref -d "$REF/pending" 2>/dev/null || true
  echo "staged on '$cur'. Review: git diff --cached   then commit and push yourself."
}
