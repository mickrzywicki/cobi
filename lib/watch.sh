# shellcheck shell=bash
# shellcheck disable=SC2153  # NAME and the other task globals come from task_of (core.sh)
# ls and watch: the task table, desktop notifications, the tester and senior start.

row() {
  # shellcheck disable=SC2034  # tester_read sets tsha too
  local st=$ST tres tsha
  [[ $CS != FROZEN ]] || st=frozen   # the agent's last report says working, but nothing runs
  tester_read
  # Tabs between the cells: the conflicts column has spaces in it ("main:3 x-task:1").
  printf '%s\t' "$P/$1" "$BRANCH" "$st" "$BEAT" "$NAME" "$CS" "$(win_of "$1")" "$tres"
  conflicts_text
}

cmd_ls() {
  if [[ ${1:-} == --json ]]; then ls_json; return; fi
  { printf '%s\t' TASK BRANCH STATE BEAT CONTAINER STATUS WINDOW TESTS; echo CONFLICTS; each_task row; } | column -t -s $'\t'
}

# GNOME ignores the notification sound hint, so play the sound ourselves.
# Args: sound name, optional max seconds (cuts long sounds short).
play_sound() {
  local f=/usr/share/sounds/freedesktop/stereo/$1.oga max=${2:-30} p
  for p in pw-play paplay; do
    command -v "$p" >/dev/null || continue
    timeout "$max" "$p" "$f" </dev/null >/dev/null 2>&1 &
    return 0
  done
  printf '\a'
}

# Desktop notification that says what happened and exactly where to go; clicking "Show" selects the window.
# Args: task key (proj/id), state, tmux window index or "-".
notify() {
  # Most of these need you: the alarm, cut short. The calm ones (done, ready) say so with calm.
  local key=$1 state=$2 win=$3 where title body urg=normal snd=alarm-clock-elapsed max=2.1
  local id=${key#*/} cd="cd ${PROJECTS/#$HOME/\~}/${key%%/*} &&"
  calm() { snd=complete max=30; }
  where="cobi tmux → window $win ($key)"
  [[ $win == - ]] && where="$cd cobi attach $id"
  case $state in
    needs_input) title="⚠ $key needs your approval"; body="Claude is waiting for your yes/no."; urg=critical ;;
    idle)        title="✓ $key is done"; body="Waiting for your next instruction."; calm ;;
    exited)      title="$key: Claude exited"; body="Restart with: cobi start $id"; where=; calm ;;
    gone)        title="$key: the agent is gone"; body="The container restarted without Claude. In cobi-tui press s, or: cobi start $id"; where=; calm ;;
    stale)       title="$key: no activity for $STALE_MIN min"; body="Check whether the agent is stuck." ;;
    senior_ok)   title="✓ $key is ready"; body="The senior says LGTM."$'\n'"Next: cobi diff $id, then cobi try $id"; where=; calm ;;
    ready)       title="✓ $key is ready"; body="The reviewer agreed with the answer to the senior's last notes. The senior did not check it: no automatic runs left."$'\n'"Next: cobi diff $id, then cobi try $id"; where=; calm ;;
    open)        title="⚠ $key needs your decision"; body="Some review notes are still open. The agent explains them in its last message: answer it there." ;;
    senior_undelivered) title="⚠ $key: the agent is not running, senior notes not sent"; where=
                 body="Send them: $cd cobi start $id --resume, then cobi say $id < $T/senior.md" ;;
    senior_open) title="⚠ $key needs your decision: the senior still has notes"; where=
                 body="They were not sent to the agent. Read $T/senior.md. Send them: $cd cobi say $id < $T/senior.md" ;;
    unreviewed)  title="⚠ $key: commits after the reviewer's Ship"; where=
                 body="The senior review waits for a review of them, and the agent is not running. Start it: $cd cobi start $id --resume, then ask it to run the reviewer." ;;
    senior_coi)  title="⚠ $key: no senior review, .coi changed"; where=
                 body="The agent's commits change coi's config (.coi/). See: $cd cobi diff $id" ;;
    test_failed) title="⚠ $key: tests still fail"; where=
                 body="The agent was told the failures $TEST_ROUNDS times and the tests still do not pass. See: $cd cobi test $id, or $T/test.log" ;;
    test_error)  title="⚠ $key: the tests could not run"; where=
                 body="Nothing came of the automatic run (it stopped before the tests ended). See: $cd cobi test $id" ;;
    test_old)    title="$key: tests failed on an older commit"; where=; calm
                 body="The agent has moved on (a new commit or a message of yours): the failure was not sent to it. See $T/test.log" ;;
    test_undelivered) title="⚠ $key: the agent is not running, test failure not sent"; where=
                 body="Tests failed. See $T/test.log, or: $cd cobi start $id --resume" ;;
    test_coi)    title="⚠ $key: no tests, .coi changed"; where=
                 body="The agent's commits change coi's config (.coi/). See: $cd cobi diff $id" ;;
    not_shipped) title="⚠ $key: the reviewer did not agree"
                 body="The agent stopped without the reviewer's Ship, so no tests and no senior review ran. Read its last message. To run the senior review anyway: in cobi-tui press v, or $cd cobi senior $id" ;;
    senior_dead) title="⚠ $key: the senior review could not start"; where=
                 body="Nothing came of the run (it stopped before the review started). Run it by hand: $cd cobi senior $id" ;;
    senior_error) title="⚠ $key: senior review failed"; body="See $T/senior.log" ;;
    frozen)      title="⛔ $key frozen by coi security monitoring"; body="See why: cobi audit. Kill it: $cd cobi kill $id"
                 urg=critical; where= ;;
  esac
  [[ -n $where ]] && body+=$'\n→ '"$where"
  [[ -z ${COBI_NO_COI:-} ]] || return 0   # offline self-test: no sounds, no desktop pop-ups
  play_sound "$snd" "$max"
  if ! command -v notify-send >/dev/null; then printf '\a'; return 0; fi
  ( action=$(notify-send -a cobi -u "$urg" -A open="Show window" --wait "$title" "$body") || true
    [[ $action == open && $win != - ]] && tmux -L cobi select-window -t "agents:$win" ) </dev/null >/dev/null 2>&1 &
}

# What an agent that stopped means for you. Before the last senior notes: idle, or not_shipped (the reviewer did not
# agree). After them: ready (fixed, reviewer agreed) or open.
idle_kind() {
  local sha='' ship='' last='' rounds=0
  senior_count
  if (( rounds < SENIOR_ROUNDS )); then unagreed && echo not_shipped || echo idle
  elif read_verdict && [[ $ship == true && $sha != "$last" ]]; then echo ready
  else echo open; fi
}

# The state rules, from what each_task set. No side effects: watch and the frontend commands share them.
live_state() {
  local cur=$ST
  [[ $ST == working && $BEAT != - && ${BEAT%m} -ge $STALE_MIN ]] && cur=stale
  [[ $CS == FROZEN ]] && cur=frozen   # coi monitoring paused the container
  # Reviewer said Ship: the tests, then the senior review, before you are called (state senior covers both).
  [[ $cur == idle ]] && { senior_due || tester_due || tester_running; } && cur=senior
  echo "$cur"
}

# What the screen shows for live state $1: no container is stopped, anything unknown is still starting.
shown_state() {
  if [[ $CS == - ]]; then echo stopped; return; fi
  case $1 in working|needs_input|idle|senior|stale|frozen|exited|gone) echo "$1" ;; *) echo starting ;; esac
}

declare -A SEEN=()
watch_check() {
  local key=$P/$1 cur
  # Your freeze ends when the container runs again. A marker that stayed (resumed by hand, a failed unfreeze) must not
  # hide the next freeze by coi's monitoring. Only an old one (find rounds down: two minutes): a freeze takes seconds,
  # and this round may have read the container's state just before cobi freeze got to it.
  [[ $CS != RUNNING ]] || find "$T/frozen-by-user" -mmin +1 -delete 2>/dev/null || true
  cur=$(live_state)
  if [[ $ST == idle && $cur == senior ]]; then   # due, and not running yet: the tests first, then the senior
    if tester_due; then
      ( cd "$PROJECTS/$P" && exec "$R/bin/cobi" test "$1" --auto ) </dev/null >/dev/null 2>&1 &
    elif senior_due; then
      ( cd "$PROJECTS/$P" && exec "$R/bin/cobi" senior "$1" --auto ) </dev/null >/dev/null 2>&1 &
    fi
  fi
  if [[ ${SEEN[$key]:-} != "$cur" ]]; then
    local win; win=$(win_of "$1")
    # Shown in the tmux status bar next to the window name (see tmux/tmux.conf).
    [[ $win == - ]] || tmux -L cobi set -w -t "agents:$win" @cobi "$cur" 2>/dev/null || true
    # First look after watch starts: only alert on what still needs you, not on old idle/exited states.
    case $cur in
      needs_input) notify "$key" "$cur" "$win" ;;
      frozen) [[ -f $T/frozen-by-user ]] || notify "$key" "$cur" "$win" ;;   # your own cobi freeze is no alarm
      idle) [[ -z ${SEEN[$key]:-} || ${SEEN[$key]} == senior ]] || notify "$key" "$(idle_kind)" "$win" ;;   # senior notifies itself
      exited|stale|gone) [[ -z ${SEEN[$key]:-} ]] || notify "$key" "$cur" "$win" ;;
    esac
    SEEN[$key]=$cur
  fi
  conflicts_check "$1"   # last: it fetches and can take a moment
}

# What watch does besides drawing: state marks in tmux, notifications, the senior start. Runs next to the
# TUI, in its window; ends when that pane is gone (window closed, tmux stopped), so it cannot outlive it.
watch_checks() {
  while :; do
    each_task watch_check || true
    tmux -L cobi display-message -p -t "${TMUX_PANE:-}" '' >/dev/null 2>&1 || return 0
    sleep 5
  done
}

# Window 1 of `cobi tmux` when the TUI is used: the checks in the background, the TUI in front.
watch_tui() {
  local pid
  [[ -x $R/bin/cobi-tui ]] || die "bin/cobi-tui is not built: cobi tmux builds it"
  mkdir -p "$STATE"
  watch_checks </dev/null 2>"$STATE/watch-checks.log" &   # stdout stays: the fallback bell of play_sound
  pid=$!
  # shellcheck disable=SC2064  # expand now: pid is local
  trap "kill $pid 2>/dev/null || true" EXIT
  COBI_BIN=$R/bin/cobi "$R/bin/cobi-tui" || read -rsn1 -t 30 -p "cobi-tui stopped with an error (see above): press any key" || true
}

# The fallback when cobi-tui cannot be built (cobi tmux, window 1): the task table every 5 s, and the checks. Anything
# else is a command (attach, start, kill, rm). Ctrl-C ends it.
WATCH_TABLE=''
watch_line() {   # callback of each_task; not in a subshell: watch_check remembers what it notified
  watch_check "$1"
  WATCH_TABLE+="$P/$1 $(shown_state "${SEEN[$P/$1]}") $BEAT $(win_of "$1") $BRANCH"$'\n'
}

cmd_watch() {
  if [[ ${1:-} == --tui ]]; then watch_tui; return; fi
  while :; do
    WATCH_TABLE=$'TASK STATE BEAT WINDOW BRANCH\n'
    each_task watch_line
    printf '\e[H\e[2J  %s  %s\n\n' "$C_ACCENT${C_BOLD}✻ tasks$C_OFF" "$C_FAINT$(date +%H:%M:%S) · no cobi-tui: see cobi tmux$C_OFF"
    column -t <<< "$WATCH_TABLE"
    sleep 5
  done
}
