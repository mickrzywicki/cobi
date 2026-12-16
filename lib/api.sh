# shellcheck shell=bash
# shellcheck disable=SC2153  # NAME and the other task globals come from task_of (core.sh)
# Read-only commands for frontends. Their output is a contract, version 1 (tests/contract/): keep names and types.
# Everything in .task/ and on the agent's screen is written by the agent: treat it as hostile.

# One task of ls --json.
json_task() {
  # shellcheck disable=SC2034  # senior_count also sets last
  local win beat=null sha='' ship='' last='' rounds=0 verdict=null status=$CS running=false
  win=$(win_of "$1"); [[ $win =~ ^[0-9]+$ ]] || win=null
  [[ $BEAT == - ]] || beat=${BEAT%m}
  [[ $status != - ]] || status=''
  read_verdict && verdict=$(jq -nc --arg sha "$sha" --arg ship "$ship" '{ship: ($ship == "true"), sha: $sha}')
  senior_count
  ! senior_running || running=true
  jq -nc --arg project "$P" --arg id "$1" --arg branch "$BRANCH" --arg state "$(shown_state "$(live_state)")" \
    --argjson beat "$beat" --arg container "$NAME" --arg status "$status" --argjson win "$win" \
    --argjson verdict "$verdict" --argjson rounds "$((10#$rounds))" \
    --argjson reviews "$(read_count "$D/.task/reviews")" --argjson runs "$(read_count "$T/senior-runs")" --argjson running "$running" \
    '{project: $project, id: $id, branch: $branch, state: $state, beat_min: $beat, container: $container,
      container_status: $status, window: $win, verdict: $verdict, senior_rounds: $rounds,
      reviews: $reviews, senior_runs: $runs, senior_running: $running}'
}

# limits of ls --json: the freshest report, plain numbers only; null when there is none.
json_limits() {
  local h='' hr='' d='' bt=0
  read_limits
  jq -nc --arg h "$h" --arg hr "$hr" --arg d "$d" --argjson ts "$bt" '
    def pct: test("^[0-9]{1,3}(\\.[0-9]+)?$");
    if $ts > 0 and ($h | pct) and ($d | pct) then
      {h: ($h | tonumber), hr: (if $hr | test("^[1-9][0-9]{0,11}$") then $hr | tonumber else null end),
       d: ($d | tonumber), ts: $ts}
    else null end'
}

ls_json() {
  local tasks limits
  tasks=$(each_task json_task)
  limits=$(json_limits)
  jq -cs --argjson now "$(date +%s)" --argjson limits "$limits" '{v: 1, now: $now, tasks: ., limits: $limits}' <<< "$tasks"
}

# The agent's screen as plain text: no control characters, capped in size.
# --senior: the end of the last senior run's log instead, as its tmux pane shows it, without colors.
cmd_peek() {
  [[ $# -eq 1 || ( $# -eq 2 && $2 == --senior ) ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  if [[ $# -eq 2 ]]; then
    [[ -f $T/senior.jsonl ]] || { echo "no senior review yet"; return 0; }
    # A first line cut in half is not JSON, the filter skips it.
    tail -c 256K "$T/senior.jsonl" | jq -Rr --argjson plain true -f "$R/lib/senior-view.jq"
    return
  fi
  local win
  win=$(win_of "$1")
  [[ $win != - ]] || die "no window for $P/$1 (cobi tmux opens one for a running agent)"
  # Top-left pane: the agent, also while the senior's pane is open next to it.
  tmux -L cobi capture-pane -p -t "agents:$win.{top-left}" |
    jq -Rr 'gsub("\t"; " ") | gsub("\\p{C}"; "") | .[:300]' | tail -n 200
}

# State of cobi events, per task key (proj/id).
declare -A EV_STATE=() EV_CURSOR=() EV_AUDIT=() EV_SEEN=() EV_STAMP=()

# The main loop and the audit pipelines share stdout: one writer at a time, so long lines do not interleave.
emit_lines() {
  local line
  while IFS= read -r line; do
    flock 9
    printf '%s\n' "$line"
    flock -u 9
  done 9< "$EV_LOCK"
}

# The end of the task's activity log, raw, at most 1 MB. The agent owns that path: enter .task for real (not through
# a symlinked directory), then never follow a symlink or wait on a special file. Runs in a subshell (it uses cd).
activity_tail() {
  local base size
  base=$(cd -P -- "$D" && env pwd -P) && cd -P -- "$D/.task" 2>/dev/null && [[ $(env pwd -P) == "$base/.task" ]] || return 0
  [[ -f activity.jsonl && ! -L activity.jsonl ]] || return 0
  size=$(stat -c %s activity.jsonl 2>/dev/null) || return 0
  dd if=activity.jsonl iflag=nofollow,nonblock,fullblock,skip_bytes skip=$(( size > 1048576 ? size - 1048576 : 0 )) \
    bs=64K count=16 status=none 2>/dev/null || true
}

activity_new() {   # key
  local out stamp
  # Unchanged since the last round (size, time to the nanosecond, inode): nothing to parse. stat does not follow a link.
  stamp=$(stat -c '%s %.9Y %i' -- "$D/.task/activity.jsonl" 2>/dev/null) || stamp=''
  [[ ${EV_STAMP[$1]-x} != "$stamp" ]] || return 0
  EV_STAMP[$1]=$stamp
  out=$(activity_tail | jq -Rsr --arg task "$1" --argjson cur "${EV_CURSOR[$1]:-null}" \
    --argjson since "${EV_SINCE:-null}" -f "$R/lib/activity.jq") || return 0
  EV_CURSOR[$1]=${out%%$'\n'*}
  [[ $out != *$'\n'* ]] || emit_lines <<< "${out#*$'\n'}"
}

# coi's security events of one task, like cobi audit. The file is coi's, on the host, so tail may follow it.
# --pid: tail ends with this process, however that dies.
audit_follow() {   # key, file
  local n=20
  [[ -z $EV_SINCE ]] || n=+1
  ( tail --pid=$$ -n "$n" -F "$2" 2>/dev/null | perl "$R/lib/tick.pl" "$AUDIT_WAIT" |
      jq -cn --unbuffered --arg l "$1" --arg fmt json --argjson since "${EV_SINCE:-0}" -f "$R/lib/audit.jq" |
      emit_lines ) &
  EV_AUDIT[$1]=$!
}

# Callback of each_task.
event_task() {
  local key=$P/$1 state
  EV_SEEN[$key]=1
  state=$(shown_state "$(live_state)")
  if [[ ${EV_STATE[$key]:-} != "$state" ]]; then
    EV_STATE[$key]=$state
    jq -nc --argjson ts "$(date +%s)" --arg task "$key" --arg state "$state" \
      '{v: 1, ts: $ts, task: $task, kind: "state", state: $state}' | emit_lines
  fi
  activity_new "$key"
  [[ -n ${EV_AUDIT[$key]:-} ]] || audit_follow "$key" "$HOME/.coi/audit/$NAME.jsonl"
}

events_forget() {   # key of a task that is gone
  local pid=${EV_AUDIT[$1]:-}
  [[ -z $pid ]] || { pkill -P "$pid"; kill "$pid"; } 2>/dev/null || true
  unset "EV_STATE[$1]" "EV_CURSOR[$1]" "EV_AUDIT[$1]" "EV_STAMP[$1]"
}

events_stop() {
  local key
  for key in "${!EV_AUDIT[@]}"; do events_forget "$key"; done
  rm -f -- "$EV_LOCK"
}

# A stream for frontends until killed: task states, agent activity and coi's security events, one JSON object a line.
cmd_events() {
  EV_SINCE=''
  if [[ $# -gt 0 ]]; then
    [[ $# -eq 2 && $1 == --since && $2 =~ ^[0-9]{1,12}$ ]] || usage 1
    EV_SINCE=$((10#$2))
  fi
  EV_LOCK=$(mktemp)
  trap events_stop EXIT
  local key
  while :; do
    EV_SEEN=()
    each_task event_task
    for key in "${!EV_STATE[@]}"; do
      [[ -n ${EV_SEEN[$key]:-} ]] || events_forget "$key"
    done
    sleep 2
  done
}
