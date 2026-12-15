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
  MAIN=$(git -C "$TOP" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) && MAIN=${MAIN#origin/} || MAIN=main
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

# coi reads $COI_CONFIG as trusted config on top of ~/.coi/config.toml.
coi_env() {
  mkdir -p "$STATE"
  sed "s#@BOX@#$R/box#g" "$R/coi/config.toml" > "$STATE/coi.toml"
  # Go for the agents, read-only: the image has none, and the Go proxy sends toolchain downloads to
  # storage.googleapis.com, which would be a way out. COBI_GOROOT, else the newest Go that mise installed.
  local go; go=$(go_root)
  [[ -x $go/bin/go ]] && printf '\n[[mounts.default]]\nhost = "%s"\ncontainer = "/opt/go"\nreadonly = true\n' "$go" >> "$STATE/coi.toml"
  # Senior review: headless `claude -p` (coi prompt mode needs bypass) in a throwaway container, read-only job.
  sed -e 's#^binary = .*#binary = "/opt/task/senior-claude"#' -e 's#^permission_mode = .*#permission_mode = "bypass"#' \
    "$STATE/coi.toml" > "$STATE/coi-senior.toml"
  export COI_CONFIG=$STATE/coi.toml
}

# Runs as the container's `code` user (coi default uid 1000), no shell in between.
in_box() { incus exec "$NAME" --user 1000 --group 1000 --env HOME=/home/code -- "$@"; }

container_state() { incus list -f csv -c s "^$1\$" 2>/dev/null | head -n1 || true; }

# Sets ST, TS (time of the last hook, or empty) and BEAT (minutes since it) from the agent-written status file.
# Agent-controlled: only whitelisted values are shown, never sourced or printed raw.
read_status() {
  local f=$D/.task/status.json s ts
  ST=- BEAT=- TS=
  [[ -f $f && ! -L $f ]] || return 0
  s=$(head -c 4096 "$f" | jq -r '.state // empty' 2>/dev/null) || s=
  ts=$(head -c 4096 "$f" | jq -r '.ts // empty' 2>/dev/null) || ts=
  case $s in working|needs_input|idle|exited) ST=$s ;; *) ST='?' ;; esac
  # 10#: a leading zero would read as octal, and "08" ends the whole command.
  [[ $ts =~ ^[0-9]{1,12}$ ]] && TS=$((10#$ts)) BEAT=$(( ($(date +%s) - 10#$ts) / 60 ))m
  return 0
}

# Calls "$1" once per task with P, id, T, D, NAME, BRANCH, ST, BEAT, CS set.
each_task() {
  local t up
  for t in "$STATE"/tasks/*/*/meta; do
    [[ -f $t ]] || continue
    t=${t%/meta}
    P=$(basename "$(dirname "$t")")
    task_of "$P" "$(basename "$t")"
    read_status
    [[ -d $T/senior.lock ]] && ST=senior
    CS=- up=0
    read -r CS up < <(incus list -f json "^$NAME\$" 2>/dev/null |
      jq -r '.[0] // empty | "\(.status | ascii_upcase) \(.last_used_at | sub("\\.[0-9]+"; "") | fromdateiso8601)"' 2>/dev/null) || true
    CS=${CS:--}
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
