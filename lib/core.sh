# shellcheck shell=bash
# shellcheck disable=SC2034  # sets globals that the other modules read
# Shared by all commands: task paths and names, the container, the agent-written status, colors.

die() { printf 'cobi: %s\n' "$*" >&2; exit 1; }

valid_id() { [[ $1 =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || die "bad id '$1' (a-z, 0-9, '-', max 31 chars)"; }

# Sets TOP (repo root), P (project name) and MAIN from cwd.
project() {
  TOP=$(git rev-parse --show-toplevel 2>/dev/null) || die "run this inside a project git repo"
  [[ $(dirname "$TOP") == "$PROJECTS" ]] || die "project must live directly in $PROJECTS"
  P=$(basename "$TOP")
  [[ $P =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "unsupported project dir name '$P'"
  MAIN=$(main_of)
}

# The name of the main branch of the project at $TOP: origin's HEAD, else main.
main_of() {
  local m
  m=$(git -C "$TOP" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) && echo "${m#origin/}" || echo main
}

# Sets T (task dir, host only), D (clone = container /workspace), NAME (container), REF, BRANCH.
# Metadata lives in $T/meta, outside the mounted clone, so the agent cannot change it.
task_of() {
  valid_id "$2"
  T=$STATE/tasks/$1/$2 D=$STATE/tasks/$1/$2/clone REF=refs/task/$1/$2
  # coi names containers <prefix><sha256(abs workspace)[:8]>-<slot>; we pin slot 1 (internal/session/naming.go).
  NAME=${COI_CONTAINER_PREFIX:-coi-}$(printf %s "$D" | sha256sum | cut -c1-8)-1
  BRANCH=
  [[ -f $T/meta ]] && BRANCH=$(sed -n 's/^branch=//p' "$T/meta")
  return 0
}

need_task() { [[ -n $BRANCH ]] || die "no task '$P/$1' (see: cobi ls)"; }

is_protected() { case $1 in main|master|production|"$MAIN") return 0 ;; esac; return 1; }

# The host's Go install: COBI_GOROOT, else the newest Go that mise installed (may be a path with no Go in it).
go_root() { printf '%s' "${COBI_GOROOT:-$(readlink -f "$HOME/.local/share/mise/installs/go/latest" 2>/dev/null || true)}"; }

# "cobi-<project>", the name of its image and config files: [a-z0-9-] for Incus, capped. A name that had to be
# changed gets a hash, so two projects never share one.
image_name() {
  local s=${1,,}
  s=${s//[^a-z0-9]/-}
  [[ $s == "$1" && ${#s} -le 40 ]] || s=${s:0:33}-$(printf %s "$1" | sha256sum | cut -c1-6)
  printf 'cobi-%s' "$s"
}

# Sets MANIFESTS (files at the root of origin/$MAIN that coi/registries knows) and REG (their registry domains).
# Only file names come from the project, every domain from the table.
registries() {
  local files line d
  REG=() MANIFESTS=()
  files=$(git -C "$TOP" ls-tree --name-only "refs/remotes/origin/$MAIN" 2>/dev/null) || return 0
  while read -ra line; do
    # shellcheck disable=SC2015  # skip the line when either test fails
    [[ ${#line[@]} -gt 1 && ${line[0]} != \#* ]] && grep -qxF -- "${line[0]}" <<< "$files" || continue
    MANIFESTS+=("${line[0]}")
    for d in "${line[@]:1}"; do
      [[ $d =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || die "coi/registries: bad domain '$d'"
      [[ " ${REG[*]} " == *" $d "* ]] || REG+=("$d")
    done
  done < "$R/coi/registries"
}

# coi reads $COI_CONFIG as trusted config on top of ~/.coi/config.toml. Also sets COI_SENIOR_CONFIG, COI_TEST_CONFIG
# and NET_NOTE.
coi_env() {
  mkdir -p "$STATE"
  local cfg=$STATE/coi.toml senior=$STATE/coi-senior.toml tester=$STATE/coi-test.toml go name img='' add new
  NET_NOTE='' REG=() MANIFESTS=()
  go=$(go_root)
  # A project (project() ran; not a P left over from each_task) can have its own image and registries. They get
  # config files of their own, so projects running side by side do not overwrite each other's.
  if [[ -n ${P:-} && ${TOP:-} == "$PROJECTS/$P" ]]; then
    name=$(image_name "$P")
    registries
    if incus image info "$name" >/dev/null 2>&1; then   # built by cobi build, else coi-default stays
      img=$name
      grep -qx go "$STATE/images/$img" 2>/dev/null && go=   # the image has the project's Go
    fi
    [[ -z $img && ${#REG[@]} == 0 ]] || cfg=$STATE/coi.$name.toml senior=$STATE/coi-senior.$name.toml tester=$STATE/coi-test.$name.toml
  fi
  # Written whole, then renamed: a senior that watch starts may write the same file while you start a task.
  new=$(mktemp "$cfg.XXXXXX")
  sed "s#@BOX@#$R/box#g" "$R/coi/config.toml" > "$new"
  if (( ${#REG[@]} )); then
    printf -v add '"%s", ' "${REG[@]}"
    sed -i "s/^allowed_domains = \[\$/&\n  $add/" "$new"
    NET_NOTE="network: + ${REG[*]} (${MANIFESTS[*]})"
  fi
  # Go for the agents, read-only: the image has none, and the Go proxy sends toolchain downloads to
  # storage.googleapis.com, which would be a way out. COBI_GOROOT, else the newest Go that mise installed.
  [[ -n $go && -x $go/bin/go ]] && printf '\n[[mounts.default]]\nhost = "%s"\ncontainer = "/opt/go"\nreadonly = true\n' "$go" >> "$new"
  [[ -z $img ]] || printf '\n[container]\nimage = "%s"\n' "$img" >> "$new"
  # Senior review: headless `claude -p` (coi prompt mode needs bypass) in a throwaway container, read-only job.
  add=$(mktemp "$senior.XXXXXX")
  sed -e 's#^binary = .*#binary = "/opt/task/senior-claude"#' -e 's#^permission_mode = .*#permission_mode = "bypass"#' \
    "$new" > "$add"
  mv -f -- "$add" "$senior"
  # Tester: the agent's config, and coi ends the run after TEST_MAX (coi run then exits with 124).
  add=$(mktemp "$tester.XXXXXX")
  sed "s/^\\[limits.runtime\\]\$/&\nmax_duration = \"$((TEST_MAX / 60))m\"/" "$new" > "$add"
  mv -f -- "$add" "$tester"
  mv -f -- "$new" "$cfg"
  export COI_CONFIG=$cfg COI_SENIOR_CONFIG=$senior COI_TEST_CONFIG=$tester
}

# Runs as the container's `code` user (coi default uid 1000), no shell in between.
# The start of agent-written file $1, at most 4096 bytes. The agent can swap the file at any time: never follow a
# symlink, never wait on a fifo (nonblocking open and read), fail on anything but a regular file.
agent_read() { [[ -f $1 && ! -L $1 ]] && dd if="$1" iflag=nofollow,nonblock bs=4096 count=1 status=none 2>/dev/null; }

in_box() { incus exec "$NAME" --user 1000 --group 1000 --env HOME=/home/code -- "$@"; }

container_state() { incus list -f csv -c s "^$1\$" 2>/dev/null | head -n1 || true; }

# The containers coi made for this task's clones: the agent's, and those of senior and tester runs (coi run deletes
# its container only when it ends, so a killed run leaves one behind).
task_containers() {
  incus list -f json 2>/dev/null \
    | jq -r --arg t "$T/" '.[] | select((.config["user.coi.workspace"] // "") | startswith($t)) | .name' 2>/dev/null || true
}

# Run locks of the senior review and the tester ($1: senior or test): $T/$1.lock/pid. A lock whose process is gone
# (a crash, a reboot: the EXIT trap never ran) does not count and is taken over. The run itself does not count either
# (the tester asks senior_due while it holds its lock).
lock_running() {
  local pid
  pid=$(cat "$T/$1.lock/pid" 2>/dev/null) || return 1
  [[ -n $pid && $pid != "$$" ]] && kill -0 "$pid" 2>/dev/null
}

# Takes lock $1; false while another run holds it.
lock_take() {
  mkdir "$T/$1.lock" 2>/dev/null && return 0
  # No pid yet: the other run is between mkdir and writing it. Only a lock older than a minute is a crash's.
  if [[ -s $T/$1.lock/pid ]]; then ! lock_running "$1" || return 1
  else [[ -n $(find "$T/$1.lock" -maxdepth 0 -mmin +1 2>/dev/null) ]] || return 1; fi
  rm -rf -- "${T:?}/$1.lock"
  mkdir "$T/$1.lock" 2>/dev/null
}

# Adds $2 (1 or -1) to the run count in host file $1 (read like the agent's counts: never below 0).
count_add() { local n=$(( $(read_count "$1") + $2 )); echo $(( n < 0 ? 0 : n )) > "$1"; }

# Sets ST, TS (time of the last hook, or empty) and BEAT (minutes since it) from the agent-written status file.
# Agent-controlled: only whitelisted values are shown, never sourced or printed raw.
read_status() {
  local s='' ts=''
  ST=- BEAT=- TS=
  IFS=$'\t' read -r s ts < <(agent_read "$D/.task/status.json" | jq -r '[.state // "-", .ts // "-"] | map(tostring) | @tsv' 2>/dev/null) || true
  case $s in working|needs_input|idle|exited) ST=$s ;; *) ST='?' ;; esac
  # 10#: a leading zero would read as octal, and "08" ends the whole command.
  [[ $ts =~ ^[0-9]{1,12}$ ]] && TS=$((10#$ts)) BEAT=$(( ($(date +%s) - 10#$ts) / 60 ))m
  return 0
}

# Calls "$1" once per task with P, id, T, D, NAME, BRANCH, ST, BEAT, CS set.
each_task() {
  local t up n s
  local -A cs=()
  # All containers at once: one incus call a round, not one per task.
  while read -r n s up; do cs[$n]="$s $up"; done < <(incus list -f json 2>/dev/null |
    jq -r '.[] | "\(.name) \(.status | ascii_upcase) \(try (.last_used_at | sub("\\.[0-9]+"; "") | fromdateiso8601) catch 0)"' 2>/dev/null)
  for t in "$STATE"/tasks/*/*/meta; do
    [[ -f $t ]] || continue
    t=${t%/meta}
    P=$(basename "$(dirname "$t")")
    task_of "$P" "$(basename "$t")"
    read_status
    ! senior_running || ST=senior
    read -r CS up <<< "${cs[$NAME]:-- 0}"
    # Claude does not survive a container restart (host reboot), and nothing starts it again: a hook state from
    # before the last start is stale. last_used_at changes only on start, not on exec.
    [[ $CS == RUNNING && -n $TS && ${up:-0} -gt $TS ]] && ST=gone
    "$1" "$(basename "$t")"
  done
}

# tmux window index of task $1 in the cobi agents session, or "-".
win_of() {
  local w
  w=$(tmux -L cobi list-windows -t agents -F '#I #W' 2>/dev/null | awk -v n="$P/$1" '$2 == n {print $1; exit}') || true
  printf '%s' "${w:--}"
}

# Colors for watch and audit: the tmux/tmux.conf accent, with lighter greys and red to stay readable on a
# transparent terminal.
C_ACCENT=$'\e[38;2;240;140;106m' C_TEXT=$'\e[38;2;255;255;255m' C_MUTED=$'\e[38;2;214;211;205m'
C_FAINT=$'\e[38;2;184;181;174m' C_RED=$'\e[38;2;255;122;102m' C_BOLD=$'\e[1m' C_OFF=$'\e[0m'
