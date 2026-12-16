# shellcheck shell=bash
# Senior review: a fresh headless Claude on a fresh clone, started by the host.

# Cheap check for watch (no git): the reviewer said Ship on a commit the senior has not reviewed yet,
# no senior run is going on, and the senior has not sent notes back SENIOR_ROUNDS times since your last message.
senior_due() {
  local sha='' ship='' last='' rounds=0
  [[ ! -d $T/senior.lock ]] && read_verdict || return 1
  (( $(cat "$T/senior-auto" 2>/dev/null || echo 0) < SENIOR_AUTO_MAX )) || return 1
  senior_count
  # senior-unreviewed: cmd_senior could not review this Ship: it is for an older commit than the agent's tip (--auto
  # found that), or the commit changes .coi/.
  [[ $ship == true && $sha != "$last" && $sha != "$(cat "$T/senior-unreviewed" 2>/dev/null)" ]] && (( rounds < SENIOR_ROUNDS ))
}

# True while a senior review of the task runs. A lock left by a crash does not count.
senior_running() { kill -0 "$(cat "$T/senior.lock/pid" 2>/dev/null)" 2>/dev/null; }

# Sets the caller's sha and ship: the reviewer's last verdict. Agent-controlled, so checked.
read_verdict() {
  read -r sha ship < <(agent_read "$D/.task/verdict.json" | jq -r '"\(.sha) \(.ship)"' 2>/dev/null) || return 1
  [[ $sha =~ ^[0-9a-f]{40}$ ]]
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

# Senior review: one headless Claude (Opus, high effort) in a fresh coi container on a fresh clone of the
# agent's committed branch. The host starts it, so the agent can neither skip nor steer it.
# --auto (from watch): only when senior_due and the reviewer's verdict is for the agent's current tip.
cmd_senior() {
  [[ $# -eq 1 || ( $# -eq 2 && $2 == --auto ) ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local auto=${2:-} S=$T/senior-clone tip base own last='' rounds=0 verdict win runs sha='' ship=''
  [[ -z $auto ]] || senior_due || return 0
  mkdir "$T/senior.lock" 2>/dev/null || die "a senior review of $P/$1 is already running"
  # shellcheck disable=SC2064  # expand now: these are this task's paths. SENIOR_OWN: set once coi may run on $S.
  trap "rm_workspace '$S' \"\${SENIOR_OWN:-}\" || true; rm -rf '$T/senior.lock'" EXIT
  echo $$ > "$T/senior.lock/pid"
  fetch_agent
  tip=$(git -C "$TOP" rev-parse "$REF/agent")
  if [[ -n $auto ]]; then
    read_verdict || sha=''
    verdict=$sha
    if [[ $verdict != "$tip" ]]; then
      # The agent committed after the reviewer's Ship: the senior must not see unreviewed work. Remember this
      # verdict, so it is not due any more (watch would show "senior" for ever), and ask for a review: its Ship starts the senior.
      echo "$verdict" > "$T/senior-unreviewed"
      "$R/bin/cobi" say "$1" "Review gate (from cobi): you committed after the reviewer's last Ship (on ${verdict:0:9}; your branch is at ${tip:0:9}), so the senior review cannot start. Run the reviewer subagent on the branch now, fix what is real, and finish as your review gate says." >/dev/null 2>&1 \
        || notify "$P/$1" unreviewed "$(win_of "$1")"
      return 0
    fi
  fi
  base=$(git -C "$TOP" merge-base "$tip" "refs/remotes/origin/$MAIN") || die "branch has no common base with origin/$MAIN"
  # Fresh repo from your repo's copy of the agent's commits (fsck'd by fetch_agent): no agent config, no remotes.
  rm_workspace "$S" '' || die "cannot delete the last senior review's clone $S (locked files? lsattr -d $S/.git/hooks)"
  git init -q -b "$BRANCH" "$S"
  git -C "$S" fetch -q --no-tags "$TOP" "$REF/agent:refs/senior/tip"
  git -C "$S" branch -q "$MAIN" "$base"
  git -C "$S" reset -q --hard refs/senior/tip
  git -C "$S" update-ref -d refs/senior/tip
  # coi would read the agent's committed .coi/ as config of this workspace. Checked on disk, after the checkout: a
  # .gitattributes of the agent's can change what gets written.
  if ! { own=$(coi_base) && coi_files_ok "$S" "$own"; }; then
    echo "$tip" > "$T/senior-unreviewed"   # not due again for this commit
    notify "$P/$1" senior_coi "$(win_of "$1")"
    die "no senior review: .coi in $BRANCH (${tip:0:9}) is not the project's own, and coi would read it as config (cobi diff $1)"
  fi
  SENIOR_OWN=1
  [[ -z $auto ]] || echo $(( $(cat "$T/senior-auto" 2>/dev/null || echo 0) + 1 )) > "$T/senior-auto"
  sed -e "s#@BRANCH@#$BRANCH#g" -e "s#@MAIN@#$MAIN#g" "$R/box/senior-prompt.md" > "$T/senior-prompt.md"
  echo "senior review of $P/$1: $BRANCH ${tip:0:9}, whole branch since $MAIN ${base:0:9} ..."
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
  runs=$(read_count "$T/senior-runs"); echo $((runs + 1)) > "$T/senior-runs"
  coi run -w "$S" --prompt-file "$T/senior-prompt.md" > "$T/senior.jsonl" 2> "$T/senior.log" \
    || { grep -q '"type":"tool_use"' "$T/senior.jsonl" || echo "$runs" > "$T/senior-runs"
         notify "$P/$1" senior_error "$(win_of "$1")"; die "senior run failed (see $T/senior.log)"; }
  jq -Rr 'fromjson? | objects | select(.type == "result") | .result // empty' "$T/senior.jsonl" > "$T/senior.md"
  senior_count
  [[ -n $auto ]] || rounds=0   # a manual run starts a fresh count
  verdict=$(grep -Eo '^`*SENIOR VERDICT: (LGTM|CHANGES)' "$T/senior.md" | tail -n1 | grep -Eo 'LGTM|CHANGES' || true)
  case $verdict in
    LGTM) echo "$tip 0" > "$T/senior"; notify "$P/$1" senior_ok "$(win_of "$1")" ;;
    CHANGES)
      rounds=$((rounds + 1)); echo "$tip $rounds" > "$T/senior"
      # The last notes go to the agent too; you are called once, when it is done (watch_check).
      { printf 'Senior review of the whole branch (round %s/%s, fresh checkout, no shared history).\n' "$rounds" "$SENIOR_ROUNDS"
        printf 'Fix what is real and commit; your review gate runs again.\n'
        (( rounds < SENIOR_ROUNDS )) || printf 'This was the last senior review. In your final message list every note below: fixed, or why not. If one needs the user to decide, ask there.\n'
        printf 'Notes:\n\n'; cat "$T/senior.md"
      } | "$R/bin/cobi" say "$1" \
        || { notify "$P/$1" senior_undelivered "$(win_of "$1")"; die "could not send the notes to the agent (see $T/senior.md)"; } ;;
    *) echo "$tip $rounds" > "$T/senior"; notify "$P/$1" senior_error "$(win_of "$1")"; die "no SENIOR VERDICT line (see $T/senior.md)" ;;
  esac
  echo "senior: ${verdict} (report: $T/senior.md)"
}
