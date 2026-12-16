# shellcheck shell=bash
# shellcheck disable=SC2153  # NAME and the other task globals come from task_of (core.sh)
# ls and watch: the task table, desktop notifications and the watch keys.

row() { echo "$P/$1 $BRANCH $ST $BEAT $NAME $CS $(win_of "$1")"; }

cmd_ls() {
  if [[ ${1:-} == --json ]]; then ls_json; return; fi
  { echo TASK BRANCH STATE BEAT CONTAINER STATUS WINDOW; each_task row; } | column -t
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
  local key=$1 state=$2 win=$3 where title body urg=normal snd=complete max=30
  where="cobi tmux → window $win ($key)"
  [[ $win == - ]] && where="cd ${PROJECTS/#$HOME/\~}/${key%%/*} && cobi attach ${key#*/}"
  case $state in
    needs_input) title="⚠ $key needs your approval"; body="Claude is waiting for your yes/no."; urg=critical; snd=alarm-clock-elapsed; max=2.1 ;;
    idle)        title="✓ $key is done"; body="Waiting for your next instruction." ;;
    exited)      title="$key: Claude exited"; body="Restart with: cobi start ${key#*/}"; where= ;;
    gone)        title="$key: the agent is gone"; body="The container restarted without Claude. In cobi watch press s."; where= ;;
    stale)       title="$key: no activity for $STALE_MIN min"; body="Check whether the agent is stuck."; snd=alarm-clock-elapsed; max=2.1 ;;
    senior_ok)   title="✓ $key is ready"; body="The senior says LGTM."$'\n'"Next: cobi diff ${key#*/}, then cobi try ${key#*/}"; where= ;;
    ready)       title="✓ $key is ready"; body="The senior's last notes are fixed and the reviewer agreed."$'\n'"Next: cobi diff ${key#*/}, then cobi try ${key#*/}"; where= ;;
    open)        title="⚠ $key needs your decision"; body="Some review notes are still open. The agent explains them in its last message: answer it there."
                 snd=alarm-clock-elapsed; max=2.1 ;;
    senior_undelivered) title="⚠ $key: the agent is not running, senior notes not sent"; where=
                 body="Send them: cd ${PROJECTS/#$HOME/\~}/${key%%/*} && cobi start ${key#*/} --resume, then cobi say ${key#*/} < $T/senior.md"
                 snd=alarm-clock-elapsed; max=2.1 ;;
    unreviewed)  title="⚠ $key: commits after the reviewer's Ship"; where=
                 body="The senior review waits for a review of them, and the agent is not running. Start it: cd ${PROJECTS/#$HOME/\~}/${key%%/*} && cobi start ${key#*/} --resume, then ask it to run the reviewer."
                 snd=alarm-clock-elapsed; max=2.1 ;;
    senior_coi)  title="⚠ $key: no senior review, .coi changed"; where=
                 body="The agent's commits change coi's config (.coi/). See: cd ${PROJECTS/#$HOME/\~}/${key%%/*} && cobi diff ${key#*/}"
                 snd=alarm-clock-elapsed; max=2.1 ;;
    senior_error) title="⚠ $key: senior review failed"; body="See $T/senior.log"; snd=alarm-clock-elapsed; max=2.1 ;;
    frozen)      title="⛔ $key frozen by coi security monitoring"; body="See why: cobi audit. Kill it: cd ${PROJECTS/#$HOME/\~}/${key%%/*} && cobi kill ${key#*/}"
                 urg=critical; snd=alarm-clock-elapsed; max=2.1; where= ;;
  esac
  [[ -n $where ]] && body+=$'\n→ '"$where"
  [[ -z ${COBI_NO_COI:-} ]] || return 0   # offline self-test: no sounds, no desktop pop-ups
  play_sound "$snd" "$max"
  if ! command -v notify-send >/dev/null; then printf '\a'; return 0; fi
  ( action=$(notify-send -a cobi -u "$urg" -A open="Show window" --wait "$title" "$body") || true
    [[ $action == open && $win != - ]] && tmux -L cobi select-window -t "agents:$win" ) </dev/null >/dev/null 2>&1 &
}

# What an agent that stopped means for you. After the last senior notes: ready (fixed, reviewer agreed) or open.
idle_kind() {
  local sha='' ship='' last='' rounds=0
  senior_count
  if (( rounds < SENIOR_ROUNDS )); then echo idle
  elif read_verdict && [[ $ship == true && $sha != "$last" ]]; then echo ready
  else echo open; fi
}

# The state rules, from what each_task set. No side effects: watch and the frontend commands share them.
live_state() {
  local cur=$ST
  [[ $ST == working && $BEAT != - && ${BEAT%m} -ge $STALE_MIN ]] && cur=stale
  [[ $CS == FROZEN ]] && cur=frozen   # coi monitoring paused the container
  [[ $cur == idle ]] && senior_due && cur=senior   # reviewer said Ship: senior review before you are called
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
  cur=$(live_state)
  if [[ $ST == idle && $cur == senior ]]; then   # due, and not running yet
    ( cd "$PROJECTS/$P" && exec "$R/bin/cobi" senior "$1" --auto ) </dev/null >/dev/null 2>&1 &
  fi
  if [[ ${SEEN[$key]:-} != "$cur" ]]; then
    local win; win=$(win_of "$1")
    # Shown in the tmux status bar next to the window name (see tmux/tmux.conf).
    [[ $win == - ]] || tmux -L cobi set -w -t "agents:$win" @cobi "$cur" 2>/dev/null || true
    # First look after watch starts: only alert on what still needs you, not on old idle/exited states.
    case $cur in
      needs_input|frozen) notify "$key" "$cur" "$win" ;;
      idle) [[ -z ${SEEN[$key]:-} || ${SEEN[$key]} == senior ]] || notify "$key" "$(idle_kind)" "$win" ;;   # senior notifies itself
      exited|stale|gone) [[ -z ${SEEN[$key]:-} ]] || notify "$key" "$cur" "$win" ;;
    esac
    SEEN[$key]=$cur
  fi
}

# Adds a task to the watch screen (FRAME), two lines: state and name, then details. Runs watch_check first, for the
# state to show. Remembers "container task state" per number for the keys.
WATCH_ROWS=() FRAME=''
watch_row() {
  watch_check "$1"
  local st c=$C_MUTED label age=$BEAT win
  st=$(shown_state "${SEEN[$P/$1]}")
  WATCH_ROWS+=("$NAME $P/$1 $st")
  case $st in
    working)     label='● working' c=$C_ACCENT ;;
    needs_input) label='⚑ needs you' c=$C_BOLD$C_ACCENT ;;
    idle)        label='✓ your turn' c=$C_TEXT ;;
    senior)      label='◆ senior' c=$C_ACCENT ;;
    stale)       label='! no activity' c=$C_RED ;;
    frozen)      label='■ frozen' c=$C_BOLD$C_RED ;;
    exited)      label='○ exited' ;;
    gone)        label='○ agent gone' c=$C_RED ;;
    stopped)     label='○ stopped' c=$C_FAINT ;;
    *)           label='· starting' ;;
  esac
  case $BEAT in
    -) age='' ;;
    0m) age='just now · ' ;;
    *) age=${BEAT%m}; if (( age < 60 )); then age="${age}m ago · "; else age="$((age / 60))h ago · "; fi ;;
  esac
  win=$(win_of "$1"); if [[ $win == - ]]; then win=''; else win="window $win · "; fi
  # Padded by hand: printf may count bytes, and the symbols take several.
  FRAME+=$'\n'" $C_FAINT$(printf '%2d' "${#WATCH_ROWS[@]}")  $c$label$C_OFF$(printf '%*s' $((16 - ${#label})) '')"
  FRAME+="$C_MUTED$P/$C_BOLD$C_TEXT$1$C_OFF"$'\n'
  FRAME+="$(printf '%21s' '')$C_FAINT$win$age$NAME · $BRANCH$C_OFF"$'\n'
}

# Asks for a row number; sets name (container), key (proj/id) and st. Fails on cancel or a bad number.
watch_pick() {
  local n
  ((${#WATCH_ROWS[@]})) || return 1
  read -rp $'\n'"$1 task # (enter = cancel): " n
  [[ $n =~ ^[0-9]+$ ]] && ((n >= 1 && n <= ${#WATCH_ROWS[@]})) || return 1
  read -r name key st <<< "${WATCH_ROWS[n-1]}"
}

# Kills the container of a task (the clone stays).
watch_kill() {
  local ans name key st
  watch_pick "kill container of" || return 0
  read -rp "kill $name ($key)? the clone stays, restart with: cobi start ${key#*/}  [y/N] " ans
  [[ $ans == [yY] ]] || return 0
  (cd "$PROJECTS/${key%%/*}" && "$R/bin/cobi" kill "${key#*/}") || true
  sleep 1
}

# Removes a task like `cobi rm` (container + clone); offers --force only after rm refused.
watch_rm() {
  local ans name key st id dir
  watch_pick "remove (container + clone)" || return 0
  id=${key#*/} dir=$PROJECTS/${key%%/*}
  read -rp "remove $key: stop $name and delete its clone? [y/N] " ans
  [[ $ans == [yY] ]] || return 0
  if ! (cd "$dir" && "$R/bin/cobi" rm "$id"); then
    read -rp "agent work above was NOT applied. Drop it for good with --force? [y/N] " ans
    [[ $ans == [yY] ]] && (cd "$dir" && "$R/bin/cobi" rm "$id" --force)
  fi
  read -rsn1 -t 5 -p "press any key" || true
}

# Starts the agent again (after a reboot, an exit or a kill), in a new window; the clone stays.
watch_start() {
  local ans name key st flag=--resume
  watch_pick "start agent of" || return 0
  read -rp "continue the last conversation? (n = fresh start, same clone) [Y/n] " ans
  [[ $ans == [nN] ]] && flag=
  (cd "$PROJECTS/${key%%/*}" && "$R/bin/cobi" start "${key#*/}" $flag) ||
    read -rsn1 -t 10 -p "press any key" || true
}

# Opens a window for a running agent that has none (its window was closed), or goes to its window.
watch_open() {
  local name key st win
  watch_pick "open window of" || return 0
  win=$(tmux -L cobi list-windows -t agents -F '#I #W' | awk -v n="$key" '$2 == n {print $1; exit}')
  if [[ -n $win ]]; then tmux -L cobi select-window -t "agents:$win"; return 0; fi
  if [[ $st == stopped || $st == gone ]]; then
    read -rsn1 -t 10 -p "no agent runs in $key: press s to start it" || true; return 0
  fi
  coi_env; NAME=$name hide_inner_status
  tmux -L cobi new-window -t agents -n "$key" -e "COI_CONFIG=$COI_CONFIG" coi attach "$name"
}

# What the old watch does besides drawing: state marks in tmux, notifications, the senior start. Runs next to the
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

cmd_watch() {
  local k
  case ${1:-} in
    --tui) watch_tui; return ;;
  esac
  trap 'printf "\e[?7h\e[?25h"' EXIT   # give the cursor and line wrap back
  key() { printf '%s' "$C_ACCENT$C_BOLD$1$C_OFF $C_MUTED$2$C_OFF   "; }
  while :; do
    WATCH_ROWS=() FRAME=''; each_task watch_row
    [[ -n $FRAME ]] || FRAME=$'\n'"  ${C_MUTED}no tasks yet. In a project: ${C_TEXT}cobi new <id>$C_OFF"$'\n'
    # The whole screen at once, so it does not flicker. No wrap: a narrow pane cuts long lines.
    printf '\e[?25l\e[?7l\e[H\e[2J  %s  %s\n%s\n  %s\n' "$C_ACCENT${C_BOLD}✻ tasks$C_OFF" "$C_FAINT$(date '+%H:%M:%S')$C_OFF" \
      "$FRAME" "$(key o 'open window')$(key s 'start agent')$(key k 'kill container')$(key r 'remove task + clone')$(key q quit)"
    k=; read -rsn1 -t 5 k || true
    printf '\e[?7h\e[?25h'
    case $k in
      o|O) watch_open ;;
      s|S) watch_start ;;
      k|K) watch_kill ;;
      r|R) watch_rm ;;
      q|Q) return 0 ;;
    esac
  done
}
