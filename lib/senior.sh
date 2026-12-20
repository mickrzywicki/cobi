# shellcheck shell=bash
# Senior review: a fresh headless Claude on a fresh clone, started by the host.

# $T/senior-ok: the commit the senior last passed (LGTM); gone after notes or a run with no verdict. hand_to_agent asks it.
# Its time is the start of the run (the lock's pid file), when the tip was read: a request of yours during the run is newer.
# True after the agent was handed code conflicts to merge (hand_to_agent wrote $T/merge-only): the reviewer and the
# tests run as usual, the senior does not. A message from you (review-gate writes .task/asked) ends it, as does an apply.
merge_only() { [[ -f $T/merge-only && ! $D/.task/asked -nt $T/merge-only ]]; }

# Cheap check for watch (no git): the reviewer said Ship on a commit the senior has not reviewed yet, the tester
# passed it (or has nothing to run: tester_passed), no senior run or test run is going on, and the senior has not
# sent notes back SENIOR_ROUNDS times since your last message and then checked the answer to the last ones (one more run).
senior_due() {
  local sha='' ship='' last='' rounds=0
  ! senior_running && ! tester_running && ! merge_only && read_verdict || return 1
  (( $(read_count "$T/senior-auto") < SENIOR_AUTO_MAX )) || return 1
  senior_count
  # senior-unreviewed: cmd_senior could not review this Ship: it is for an older commit than the agent's tip (--auto
  # found that), or the commit changes .coi/.
  [[ $ship == true && $sha != "$last" && $sha != "$(cat "$T/senior-unreviewed" 2>/dev/null)" ]] && (( rounds <= SENIOR_ROUNDS )) \
    && tester_passed "$sha"
}

# True while a senior review of the task runs. A lock left by a crash does not count.
senior_running() { lock_running senior; }

# Sets the caller's sha and ship: the reviewer's last verdict. Agent-controlled, so checked.
read_verdict() {
  read -r sha ship < <(agent_read "$D/.task/verdict.json" | jq -r '"\(.sha) \(.ship)"' 2>/dev/null) || return 1
  [[ $sha =~ ^[0-9a-f]{40}$ ]]
}

# True when the agent stopped on a reviewer verdict that is no Ship: nothing started the tests or the senior review, and
# that is yours to decide. Not without a verdict, not for one from before your last message (the agent only answered:
# review-gate writes .task/asked), not when a senior review ended after it (you ran one by hand: its result counts),
# and not after the last senior notes (idle_kind says ready or open then). One rule for watch and ls --json.
unagreed() {
  local sha='' ship='' last='' rounds=0 v=$D/.task/verdict.json
  read_verdict && [[ $ship != true ]] || return 1
  [[ ! $D/.task/asked -nt $v && ! $T/senior-verdict -nt $v ]] || return 1
  senior_count
  (( rounds < SENIOR_ROUNDS ))
}

# Sets the caller's sverdict (lgtm, changes or empty) and ssha: what the senior last said, and on which commit.
senior_read() {
  local v=''
  sverdict='' ssha=''
  [[ ! -f $T/senior-verdict ]] || read -r v ssha < "$T/senior-verdict" || true
  case $v in LGTM|CHANGES) sverdict=${v,,} ;; esac
  [[ -n $sverdict && $ssha =~ ^[0-9a-f]{40}$ ]] || sverdict='' ssha=''
}

# The number in $1 (reviewer and senior run totals), 0 when there is none. .task/ is the agent's: never follow a
# symlink or wait on a fifo, digits only, at most 4.
read_count() {
  local n=''
  # shellcheck disable=SC2015  # read fails on a file without a newline: n is checked below
  [[ -f $1 && ! -L $1 ]] && read -r n < <(dd if="$1" iflag=nofollow,nonblock bs=16 count=1 status=none 2>/dev/null) || true
  [[ $n =~ ^[0-9]{1,4}$ ]] || n=0
  echo $((10#$n))
}

# Sets the caller's last (commit the senior saw) and rounds (reviews with notes in a row). A message from you
# (review-gate writes .task/asked) starts a new count.
senior_count() {
  last='' rounds=0
  [[ ! -f $T/senior ]] || read -r last rounds < "$T/senior"
  [[ $rounds =~ ^[0-9]+$ && ! $D/.task/asked -nt $T/senior ]] || rounds=0
}

# A fresh repo $1 from your repo's copy of the agent's commits (fsck'd by fetch_agent): no agent config, no remotes.
# $2 is the commit it takes as $MAIN. Used by the senior review and the tester.
fresh_clone() {
  rm_workspace "$1" '' || die "cannot delete the last clone $1 (locked files? lsattr -d $1/.git/hooks)"
  # Chained, not one per line: review_clone runs inside `if !`, where set -e does not stop at a failed step.
  if ! { git init -q -b "$BRANCH" "$1" \
      && git -C "$1" fetch -q --no-tags "$TOP" "$REF/agent:refs/senior/tip" \
      && git -C "$1" branch -q "$MAIN" "$2" \
      && git -C "$1" reset -q --hard refs/senior/tip \
      && git -C "$1" update-ref -d refs/senior/tip; }; then
    die "cannot build the clone $1"
  fi
}

# The clone a senior or tester run works on: fresh_clone of the agent's tip $2 into $1, its $MAIN at the merge base
# (sets the caller's base). False when the clone's .coi is not the project's own: coi would read it as config of this
# workspace. Checked on disk, after the checkout: a .gitattributes of the agent's can change what gets written.
review_clone() {
  local own
  base=$(git -C "$TOP" merge-base "$2" "refs/remotes/origin/$MAIN") || die "branch has no common base with origin/$MAIN"
  fresh_clone "$1" "$base"
  own=$(coi_base) && coi_files_ok "$1" "$own"
}

# The senior's prompt for commit $1; with $2 (the commit of its last notes) the check of the answers to them. When the tester passed exactly that commit, the senior is told not to run the tests
# again. Cut and joined with ${%%}/${#}, not replaced: the command may hold & or \ and bash replaces those.
senior_prompt() {
  local text t cmd='' r='' s='' tpl
  text='Do the tests pass from this clean checkout? Run them if there is an obvious command.'
  [[ ! -f $T/test-result ]] || read -r r s _ < "$T/test-result" || true
  [[ ! -f $T/test-command ]] || IFS= read -r cmd < "$T/test-command" || true
  if [[ $r == pass && $s == "$1" && -n $cmd && $cmd != *[[:cntrl:]]* ]]; then
    text="The host already ran \`$cmd\` on this exact commit from a clean checkout and it passed: do NOT run the tests again, judge the code."
  fi
  tpl=$(sed -e "s#@BRANCH@#$BRANCH#g" -e "s#@MAIN@#$MAIN#g" "$R/box/senior-prompt.md")
  [[ -z ${2:-} ]] || tpl=$(sed -e "s#@BRANCH@#$BRANCH#g" -e "s#@MAIN@#$MAIN#g" -e "s#@LAST@#$2#g" "$R/box/senior-check.md")
  t=${tpl%%@TESTS@*}
  printf '%s%s%s\n' "$t" "$text" "${tpl#*@TESTS@}"
  [[ -z ${2:-} ]] || { echo; head -c 65536 "$T/senior.md"; }
}

# EXIT trap of cmd_senior: a run nobody watches (automatic, or --detached from cobi-tui) that stopped before the review
# started (fetch, clone, merge-base) tells you.
senior_exit() {
  [[ -z ${SENIOR_UNWATCHED:-} || -n ${SENIOR_DONE:-} ]] || notify "$P/${T##*/}" senior_dead "$(win_of "${T##*/}")"
}

# Senior review: one headless Claude (Opus, high effort) in a fresh coi container on a fresh clone of the
# agent's committed branch. The host starts it, so the agent can neither skip nor steer it.
# --auto (from watch): only when senior_due and the reviewer's verdict is for the agent's current tip.
# --detached (from cobi-tui, which may quit meanwhile): a run by hand, with output nobody reads and failures notified.
cmd_senior() {
  [[ $# -eq 1 || ( $# -eq 2 && ( $2 == --auto || $2 == --detached ) ) ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local auto='' S=$T/senior-clone tip base last='' rounds=0 verdict win sha='' ship='' check=''
  [[ ${2:-} != --auto ]] || auto=--auto
  [[ -z $auto ]] || senior_due || return 0
  lock_take senior || die "a senior review of $P/$1 is already running"
  # shellcheck disable=SC2064  # expand now: these are this task's paths. SENIOR_OWN: set once coi may run on $S.
  trap "senior_exit; rm_workspace '$S' \"\${SENIOR_OWN:-}\" || true; rm -rf '$T/senior.lock'" EXIT
  echo $$ > "$T/senior.lock/pid"
  [[ ${2:-} != --detached ]] || SENIOR_UNWATCHED=1
  if [[ -n $auto ]]; then
    # Until it has been reviewed, an automatic run that dies (fetch, clone) is not repeated for this verdict, and it
    # is counted before anything that can fail. SENIOR_UNWATCHED: senior_exit tells you when no review came of it.
    read_verdict || sha=''
    echo "$sha" > "$T/senior-unreviewed"
    count_add "$T/senior-auto" 1
    SENIOR_UNWATCHED=1
  fi
  fetch_agent
  tip=$(git -C "$TOP" rev-parse "$REF/agent")
  if [[ -n $auto ]]; then
    read_verdict || sha=''
    verdict=$sha
    [[ -z $sha ]] || echo "$sha" > "$T/senior-unreviewed"   # the Ship may have changed during the fetch
    if [[ $verdict != "$tip" ]]; then
      # The agent committed after the reviewer's Ship: the senior must not see unreviewed work. Remember this
      # verdict, so it is not due any more (watch would show "senior" for ever), and ask for a review: its Ship starts the senior.
      echo "$verdict" > "$T/senior-unreviewed"
      count_add "$T/senior-auto" -1   # nothing was reviewed
      SENIOR_DONE=1
      "$R/bin/cobi" say "$1" "Review gate (from cobi): you committed after the reviewer's last Ship (on ${verdict:0:9}; your branch is at ${tip:0:9}), so the senior review cannot start. Run the reviewer subagent on the branch now, fix what is real, and finish as your review gate says." >/dev/null 2>&1 \
        || notify "$P/$1" unreviewed "$(win_of "$1")"
      return 0
    fi
  fi
  if ! review_clone "$S" "$tip"; then
    echo "$tip" > "$T/senior-unreviewed"   # not due again for this commit
    SENIOR_DONE=1
    notify "$P/$1" senior_coi "$(win_of "$1")"
    die "no senior review: .coi in $BRANCH (${tip:0:9}) is not the project's own, and coi would read it as config (cobi diff $1)"
  fi
  SENIOR_OWN=1 SENIOR_DONE=1   # from here on a failure says so itself (senior_error)
  senior_count
  # After the last round of notes the senior only checks the answer to them.
  [[ -z $auto || ! -s $T/senior.md ]] || (( rounds < SENIOR_ROUNDS )) || check=$last
  senior_prompt "$tip" "$check" > "$T/senior-prompt.md"
  if [[ -n $check ]]; then echo "senior check of $P/$1: $BRANCH ${tip:0:9}, the answers to its notes on ${check:0:9} ..."
  else echo "senior review of $P/$1: $BRANCH ${tip:0:9}, whole branch since $MAIN ${base:0:9} ..."; fi
  if [[ -z ${COBI_NO_COI:-} ]]; then coi_env; export COI_CONFIG=$COI_SENIOR_CONFIG; fi
  : > "$T/senior.jsonl"
  # Live view next to the agent. Ends with this process, then closes after 30 s, a click or a key.
  # shortcut: tail --pid is GNU only, use an end marker in the file when macOS is supported.
  win=$(win_of "$1")
  if [[ -z ${COBI_NO_COI:-} && $win != - ]]; then
    tmux -L cobi split-window -d -h -l 45% -t "agents:$win" \
      "echo 'senior: starting a fresh container...'; tail --pid=$$ -n +1 -f '$T/senior.jsonl' | jq -Rr --unbuffered -f '$R/lib/senior-view.jq'
       printf '\n\033[1mreview ended\033[0m, closes in 30 s (or click / press a key)\033[?1000h'
       exec bash -c 'read -rsn1 -t 30'" || true
  fi
  # Every senior run of the task, for ls --json. Taken back when it failed before Claude used a tool (no container, usage limit): no review started.
  count_add "$T/senior-runs" 1
  coi run -w "$S" --prompt-file "$T/senior-prompt.md" > "$T/senior.jsonl" 2> "$T/senior.log" \
    || { grep -q '"type":"tool_use"' "$T/senior.jsonl" || count_add "$T/senior-runs" -1
         notify "$P/$1" senior_error "$(win_of "$1")"; die "senior run failed (see $T/senior.log)"; }
  jq -Rr 'fromjson? | objects | select(.type == "result") | .result // empty' "$T/senior.jsonl" > "$T/senior.md"
  senior_count
  [[ -n $auto ]] || rounds=0   # a manual run starts a fresh count
  verdict=$(grep -Eo '^`*SENIOR VERDICT: (LGTM|CHANGES)' "$T/senior.md" | tail -n1 | grep -Eo 'LGTM|CHANGES' || true)
  # An automatic run's mark only stops a run that died before its review; a manual run leaves what is there.
  [[ -z $auto || -z $verdict ]] || rm -f "$T/senior-unreviewed"
  if [[ -n $verdict ]]; then echo "$verdict $tip" > "$T/senior-verdict"; else rm -f "$T/senior-verdict"; fi
  case $verdict in
    LGTM) echo "$tip 0" > "$T/senior"; echo "$tip" > "$T/senior-ok"; touch -r "$T/senior.lock/pid" "$T/senior-ok"; notify "$P/$1" senior_ok "$(win_of "$1")" ;;
    CHANGES)
      rounds=$((rounds + 1)); echo "$tip $rounds" > "$T/senior"; rm -f "$T/senior-ok"
      # Still notes after the check of the last round: no more rounds between the two, you decide.
      if (( rounds > SENIOR_ROUNDS )); then
        notify "$P/$1" senior_open "$(win_of "$1")"
        echo "senior: CHANGES after the last round, not sent to the agent (report: $T/senior.md)"; return 0
      fi
      { printf 'Senior review of the whole branch (round %s/%s, fresh checkout, no shared history).\n' "$rounds" "$SENIOR_ROUNDS"
        printf 'Fix what is real and commit; your review gate runs again.\n'
        (( rounds < SENIOR_ROUNDS )) || printf 'This was the last full senior review. After your commits the senior only checks that every note below is answered. It sees your commits, not your messages: when you leave a note as it is, give the reason in a code comment or a commit message. In your final message list every note: fixed, or why not. If one needs the user to decide, ask there.\n'
        printf 'Notes:\n\n'; cat "$T/senior.md"
      } | "$R/bin/cobi" say "$1" \
        || { notify "$P/$1" senior_undelivered "$(win_of "$1")"; die "could not send the notes to the agent (see $T/senior.md)"; } ;;
    *) echo "$tip $rounds" > "$T/senior"; rm -f "$T/senior-ok"; notify "$P/$1" senior_error "$(win_of "$1")"; die "no SENIOR VERDICT line (see $T/senior.md)" ;;
  esac
  echo "senior: ${verdict} (report: $T/senior.md)"
}
