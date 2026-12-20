# shellcheck shell=bash
# shellcheck disable=SC2153  # NAME and the other task globals come from task_of (core.sh)
# Read-only commands for frontends. Their output is a contract, version 1 (tests/contract/): keep names and types.
# Everything in .task/ and on the agent's screen is written by the agent: treat it as hostile.

# One task of ls --json.
json_task() {
  # shellcheck disable=SC2034  # senior_count also sets last
  local win beat=null sha='' ship='' last='' rounds=0 verdict=null status=$CS running=false by_user=false tres tsha docs=false conflicts sverdict ssha state noagree=false
  win=$(win_of "$1"); [[ $win =~ ^[0-9]+$ ]] || win=null
  [[ $BEAT == - ]] || beat=${BEAT%m}
  [[ $status != - ]] || status=''
  read_verdict && verdict=$(jq -nc --arg sha "$sha" --arg ship "$ship" '{ship: ($ship == "true"), sha: $sha}')
  senior_count
  tester_read
  senior_read
  ! senior_running || running=true
  [[ $CS != FROZEN || ! -f $T/frozen-by-user ]] || by_user=true
  [[ ! -f $T/docs-merge ]] || docs=true
  conflicts=$(conflicts_read)
  state=$(shown_state "$(live_state)")
  [[ $state != idle ]] || ! unagreed || noagree=true
  jq -nc --arg project "$P" --arg id "$1" --arg branch "$BRANCH" --arg state "$state" \
    --argjson beat "$beat" --arg container "$NAME" --arg status "$status" --argjson win "$win" \
    --argjson verdict "$verdict" --argjson rounds "$((10#$rounds))" \
    --argjson reviews "$(read_count "$D/.task/reviews")" --argjson runs "$(read_count "$T/senior-runs")" --argjson truns "$(read_count "$T/test-runs")" --argjson running "$running" --argjson by_user "$by_user" --argjson docs "$docs" \
    --arg test "$tres" --arg test_sha "$tsha" --argjson conflicts "$conflicts" --arg sverdict "$sverdict" --arg ssha "$ssha" --argjson not_agreed "$noagree" \
    '{project: $project, id: $id, branch: $branch, state: $state, beat_min: $beat, container: $container,
      container_status: $status, window: $win, verdict: $verdict, senior_rounds: $rounds,
      reviews: $reviews, senior_runs: $runs, tester_runs: $truns, senior_running: $running, frozen_by_user: $by_user,
      docs_merge: $docs, test: $test, test_sha: (if $test_sha == "" then null else $test_sha end),
      conflicts: $conflicts, senior_verdict: (if $sverdict == "" then null else $sverdict end),
      senior_sha: (if $ssha == "" then null else $ssha end), not_agreed: $not_agreed}'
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
    jq -Rr 'gsub("\t"; " ") | gsub("\\p{C}"; "") | .[:1000]' | tail -n 200
}

# Callback of each_task for top --json: "project id container" of a task whose container exists and is not stopped.
top_name() { [[ $CS != RUNNING && $CS != FROZEN ]] || printf '%s %s %s\n' "$P" "$1" "$NAME"; }

# Resource use of the agents' containers, JSON lines (contract version 1, mem and limit in MB, rates in MB/s):
#   {"v":1,"project":..,"id":..,"cpu":..,"mem_mb":..,"mem_limit_mb":..,"disk_r":..,"disk_w":..,"net_rx":..,"net_tx":..}
# One coi call for all containers, joined to the tasks by container name; containers that are not cobi's are left
# out, and so is a row where any number is not a plain number. No lines when nothing runs; it fails when coi fails or is slow.
top_json() {
  local names usage
  names=$(each_task top_name)
  [[ -n $names ]] || return 0
  usage=$(timeout 15 coi top --json -i 1 2>/dev/null | head -c 1048576) || die "coi top failed or timed out"
  # coi's output comes on stdin, not in an argument: one argument is at most 128 KB. Empty or broken: no lines.
  printf '%s' "$usage" | jq -nc --rawfile names <(printf '%s\n' "$names") '
    (try input catch null) as $usage
    | def num: type == "number" and . >= 0 and . < 1e12;
    ($names | split("\n") | map(split(" ") | select(length == 3) | {key: .[2], value: {project: .[0], id: .[1]}}) | from_entries) as $mine
    | ($usage | if type == "array" then .[] else empty end)
    | select(type == "object" and (.name | type) == "string") | . as $u | $mine[$u.name] // empty
    | {v: 1, project, id, cpu: $u.cpu_percent, mem_mb: $u.memory_mb, mem_limit_mb: $u.memory_limit_mb,
       disk_r: $u.disk_read_mb_per_sec, disk_w: $u.disk_write_mb_per_sec,
       net_rx: $u.net_rx_mb_per_sec, net_tx: $u.net_tx_mb_per_sec}
    | select([.cpu, .mem_mb, .mem_limit_mb, .disk_r, .disk_w, .net_rx, .net_tx] | all(num))'
}

# The processes in a task's container, busiest first, as a table. Their command lines are the agent's: one line each,
# control characters gone, cut to the terminal's width (200 characters when the output is not a terminal).
top_procs() {
  local cols out cmdw=200
  if [[ -t 1 ]]; then   # 27 columns are the numbers before the command
    cols=$(tput cols 2>/dev/null) || cols=80
    [[ $cols =~ ^[0-9]+$ ]] && cmdw=$(( cols - 27 < 20 ? 20 : (cols - 27 > 200 ? 200 : cols - 27) ))
  fi
  [[ -n $(container_state "$NAME") ]] || die "no container for $P/$1 (cobi start $1)"
  coi_env
  out=$(timeout 15 coi top "$NAME" --json -i 1 2>/dev/null | head -c 4194304) || die "coi top $NAME failed or timed out"
  [[ -n $out ]] || die "coi top $NAME printed nothing"
  jq -r --argjson cmdw "$cmdw" '
    def num: type == "number" and . >= 0 and . < 1e12;
    def pad($n): tostring | if length >= $n then . else (" " * ($n - length)) + . end;
    def one: . * 10 | round / 10;
    [.[]? | select(type == "object" and (.pid | num) and (.cpu_percent | num) and (.memory_mb | num))]
    | sort_by(-.cpu_percent, -.memory_mb) | .[:100]
    | ("\("PID" | pad(8))  \("CPU%" | pad(6))  \("MEM MB" | pad(7))  COMMAND"),
      (.[] | "\(.pid | floor | pad(8))  \(.cpu_percent | one | pad(6))  \(.memory_mb | one | pad(7))  "
        + (.command // "" | tostring | gsub("\\s+"; " ") | gsub("\\p{C}"; "") | ltrimstr(" ") | .[:$cmdw]))' \
    <<< "$out" || die "coi top printed something unreadable"
}

# For frontends: cobi top --json (all tasks). For people: cobi top <id> (the processes of one task).
cmd_top() {
  if [[ ${1:-} == --json && $# -eq 1 ]]; then top_json; return; fi
  [[ $# -eq 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  top_procs "$1"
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
