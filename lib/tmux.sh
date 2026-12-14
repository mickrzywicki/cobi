# shellcheck shell=bash
# shellcheck disable=SC2015,SC2153  # "A && B || die" is meant; NAME comes from task_of (core.sh)
# cobi's own tmux server: the agents session, task windows, the limits segment.

tmux_window() {
  [[ $CS == RUNNING && $ST != gone ]] || return 0   # coi attach to a container without the agent closes at once
  tmux list-windows -F '#W' | grep -qxF "$P/$1" && return 0
  hide_inner_status
  tmux new-window -d -n "$P/$1" -e "COI_CONFIG=$COI_CONFIG" coi attach "$NAME"
}

# tmux plugins for the cobi tmux server, pinned to reviewed commits (third-party code on your host).
TMUX_PLUGINS=(tmux-sensible@25cb91f42d020f675bb0a2ce3fbd3a5d96119efa tmux-yank@acfd36e4fcba99f8310a7dfb432111c242fe7392)
tmux_plugins() {
  local p name rev dir
  for p in "${TMUX_PLUGINS[@]}"; do
    name=${p%@*} rev=${p#*@} dir=$STATE/tmux/$name
    [[ -d $dir ]] && continue
    rm -rf -- "$dir.tmp"
    git clone -q "https://github.com/tmux-plugins/$name" "$dir.tmp" && git -C "$dir.tmp" checkout -q "$rev" \
      && mv -- "$dir.tmp" "$dir" || die "could not fetch tmux plugin $name"
  done
}

# Outside tmux: start (or resume) the `agents` session on cobi's own tmux server, window 1 = watch.
# Inside tmux: open a window for every running task that has none yet.
cmd_tmux() {
  if [[ -z ${TMUX:-} ]]; then
    local t=(tmux -L cobi) sock
    if ! "${t[@]}" has-session -t agents 2>/dev/null; then
      tmux_plugins
      COBI_ROOT=$R "${t[@]}" -f "$R/tmux/tmux.conf" new-session -d -s agents -n watch "$WATCH_CMD"
      watch_panes
    else
      ensure_watch
    fi
    sock=$("${t[@]}" display -p '#{socket_path}')
    # shellcheck disable=SC2030  # TMUX points at the cobi server only for this subshell
    ( export TMUX="$sock,0,0"; coi_env; each_task tmux_window )
    exec "${t[@]}" attach -t agents
  fi
  # shellcheck disable=SC2031
  [[ $TMUX == */cobi,* ]] && ensure_watch   # inside the agents tmux itself
  coi_env
  each_task tmux_window
}

# tmux bar segment: Claude usage limits (account-wide) from the freshest .task/limits.json any agent wrote.
# Agent-controlled input: only plain numbers get through. Colors follow the tmux/tmux.conf palette.
# Sets the caller's h, hr, d (as written, check before use) and bt (report time, 0 = no report) from the freshest
# .task/limits.json.
read_limits() {
  local f best='' ts
  bt=0
  for f in "$STATE"/tasks/*/*/clone/.task/limits.json; do
    [[ -f $f && ! -L $f ]] || continue
    ts=$(head -c 4096 "$f" | jq -r '.ts // 0' 2>/dev/null) || continue
    [[ $ts =~ ^[0-9]{1,12}$ ]] && (( 10#$ts > bt )) && { bt=$((10#$ts)); best=$f; }
  done
  [[ -n $best ]] || return 0
  { read -r h; read -r hr; read -r d; } < <(head -c 4096 "$best" | jq -r '.h, .hr, .d' 2>/dev/null) || true
}

cmd_limits() {
  local h='' hr='' d='' bt=0 now out c
  read_limits
  (( bt )) || return 0
  now=$(date +%s); out=''
  pct() {   # $1 label, $2 value -> colored "label N%" or nothing
    [[ $2 =~ ^[0-9]{1,3}(\.[0-9]+)?$ ]] || return 0
    local n=${2%.*}
    if (( n >= 90 )); then c='#b3412f'; elif (( n >= 70 )); then c='#d97757'; else c='#e8e6e3'; fi
    out+="#[fg=#9a9893]$1 #[fg=$c]$n%"
  }
  if [[ $hr =~ ^[0-9]{1,12}$ ]] && (( hr <= now )); then
    out+='#[fg=#9a9893]5h #[fg=#5c5a56]reset'   # window rolled over since the last report
  else
    pct 5h "$h"
    [[ $hr =~ ^[0-9]{1,12}$ && -n $out ]] && out+="#[fg=#5c5a56] ↻$(( (hr - now) / 3600 ))h$(( (hr - now) % 3600 / 60 ))m"
  fi
  [[ -n $out ]] && out+='#[fg=#3a3936] · '
  pct 7d "$d"
  (( now - bt > 600 )) && out+="#[fg=#5c5a56] ($(( (now - bt) / 60 ))m ago)"
  [[ -n $out ]] && printf '%s #[fg=#3a3936]│ ' "$out"
  return 0
}

# If the watch window was closed, put it back as the first window of the agents session.
ensure_watch() {
  tmux -L cobi list-windows -t agents -F '#W' 2>/dev/null | grep -qx watch && return 0
  tmux -L cobi new-window -d -b -t 'agents:^' -n watch "$WATCH_CMD"
  watch_panes
}

# Window 1: the watch table on top, the audit log of all tasks below. Quitting watch closes the window,
# so ensure_watch rebuilds both panes. No activity marker: watch redraws every few seconds.
WATCH_CMD="'$R/bin/cobi' watch; tmux kill-window -t \"\$TMUX_PANE\""
watch_panes() {
  tmux -L cobi set -w -t agents:watch monitor-activity off
  tmux -L cobi split-window -d -v -l 35% -t agents:watch "'$R/bin/cobi' audit"
}
