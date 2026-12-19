# shellcheck shell=bash
# shellcheck disable=SC2015  # "A && B || die" is meant: die when A or B fails
# The agent session: new, start, attach, say, rm.

# coi reads .coi/ in the workspace as project config, and part of it applies even untrusted (image, limits,
# monitoring). So before coi runs on a clone, its .coi must be the project's own: the same files and folders as in
# origin/$MAIN at the task's base, or none like there.

# The commit of origin/$MAIN whose .coi the agent's work may have: the newest one in its branch, but never one older
# than what you have from it ($REF/applied, at first the task's start). The agent can reset its branch to an old main.
coi_base() {
  local floor base
  floor=$(git -C "$TOP" merge-base "$REF/applied" "refs/remotes/origin/$MAIN") \
    && base=$(git -C "$TOP" merge-base "$REF/agent" "refs/remotes/origin/$MAIN") || return 1
  git -C "$TOP" merge-base --is-ancestor "$floor" "$base" || base=$floor
  echo "$base"
}

# True when $1/.coi is exactly the .coi of commit $2. Read from disk, no git runs in $1. A symlink never passes.
coi_files_ok() {
  local dir=$1 base=$2 c=$1/.coi f rel want
  if [[ -e $c || -L $c ]]; then
    [[ -d $c && ! -L $c ]] || return 1
    # -r, -x: find skips what it cannot list, while coi could still open a file in there by name.
    while IFS= read -r -d '' f; do
      rel=${f#"$dir/"}
      [[ ! -L $f && -r $f ]] || return 1
      if [[ -d $f ]]; then
        [[ -x $f && $(git -C "$TOP" cat-file -t "$base:$rel" 2>/dev/null) == tree ]] || return 1
        continue
      fi
      [[ -f $f ]] && (( $(stat -c %s -- "$f") <= 65536 )) || return 1
      want=$(git -C "$TOP" rev-parse -q --verify "$base:$rel") \
        && [[ $want == "$(git -C "$TOP" hash-object --no-filters -- "$f")" ]] || return 1
    done < <(find -P "$c" -print0)
  fi
  while IFS= read -r -d '' f; do [[ -f $dir/$f ]] || return 1; done \
    < <(git -C "$TOP" ls-tree -r -z --name-only "$base" -- .coi)
}

# The agent's clone, or $1. No .coi there nor in main: nothing to compare, and the agent's branch is not needed.
clone_coi_ok() {
  local dir=${1:-$D} base
  [[ -e $dir/.coi || -L $dir/.coi ]] || git -C "$TOP" rev-parse -q --verify "refs/remotes/origin/$MAIN:.coi" >/dev/null || return 0
  fetch_agent 2>/dev/null && base=$(coi_base) && coi_files_ok "$dir" "$base"
}

# Deletes $1, a workspace coi ran on. coi locks protected paths in it (chattr +i) while a container runs, and a forced
# kill or a crash skips the unlock: then a no-op run on it makes coi lock and unlock them again. Not when it has a .coi
# that is not known to be the project's own ($2 empty): coi would read it as config.
rm_workspace() {
  local dir=$1 own=$2
  [[ -e $dir || -L $dir ]] || return 0
  rm -rf -- "$dir" 2>/dev/null && return 0
  [[ -n ${COBI_NO_COI:-} ]] || [[ -z $own && ( -e $dir/.coi || -L $dir/.coi ) ]] \
    || { [[ -n ${COI_CONFIG:-} ]] || coi_env; coi run -w "$dir" -- true >/dev/null 2>&1; } || true
  rm -rf -- "$dir"
}

start_session() {
  [[ -z ${COBI_NO_COI:-} ]] || return 0
  clone_coi_ok || die "not starting coi: $D/.coi is not the project's own, and coi would read it as config.
Make it the same as in origin/$MAIN again (delete it if the project has none), then: cobi start ${T##*/}"
  rm -f -- "$D/.task/status.json" "$T/frozen-by-user"   # stale state from the previous session
  coi_env
  [[ -z $NET_NOTE ]] || echo "$NET_NOTE"
  [[ -n ${START_DETACHED:-} ]] || experimental_config   # no terminal to ask: no
  hide_inner_status
  if [[ -n ${START_DETACHED:-} ]]; then
    # From a command that starts the agent itself: every container cobi creates lives in the agents session.
    ensure_agents_session
    tmux -L cobi new-window -d -t agents: -n "$P/$1" -e "COI_CONFIG=$COI_CONFIG" coi shell -w "$D" --slot 1 "${@:2}"
  elif [[ -n ${TMUX:-} ]]; then
    tmux new-window -n "$P/$1" -e "COI_CONFIG=$COI_CONFIG" coi shell -w "$D" --slot 1 "${@:2}"
  else
    exec coi shell -w "$D" --slot 1 "${@:2}"
  fi
}

# coi/experimental.toml, while it exists: asks for every container whether to add it to COI_CONFIG. No answer (no
# terminal) is no.
experimental_config() {
  local x=$R/coi/experimental.toml ans='' cfg new
  [[ -f $x ]] || return 0
  echo "EXPERIMENTAL config available for this container: no sudo, no Docker, fewer kernel calls ($x)"
  read -rp "use it for this container? [y/N] " ans || true
  [[ $ans == [yY] ]] || return 0
  cfg=${COI_CONFIG%.toml}.experimental.toml
  new=$(mktemp "$cfg.XXXXXX")
  cat "$COI_CONFIG" "$x" > "$new" && mv -f -- "$new" "$cfg"
  export COI_CONFIG=$cfg
  echo "EXPERIMENTAL config on for this container"
}

# The agent runs in coi's own tmux inside the container; hide its status bar so only ours shows.
# Runs in the background because coi creates that session a few seconds after we start it.
hide_inner_status() {
  ( for _ in {1..30}; do
      in_box tmux set -t "=coi-$NAME:" status off >/dev/null 2>&1 && exit 0
      sleep 2
    done ) </dev/null >/dev/null 2>&1 &
}

cmd_new() {
  [[ $# -ge 1 && $# -le 2 ]] || usage 1
  project; task_of "$P" "$1"
  local branch=${2:-ai/$1} base
  [[ $branch != -* ]] && git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "bad branch name '$branch'"
  is_protected "$branch" && die "refusing protected branch '$branch'"
  [[ ! -e $T ]] || die "task '$P/$1' already exists"
  git -C "$TOP" fetch -q origin
  image_refresh new   # before the task exists: a failed build leaves nothing behind
  base=$(git -C "$TOP" rev-parse --verify -q "refs/remotes/origin/$MAIN^{commit}") || die "no origin/$MAIN"

  mkdir -p "$T"
  trap '[[ -f $T/meta ]] || rm -rf -- "$T"' EXIT   # a failed setup must not leave a task that new and rm both refuse
  # Fresh repo + fetch: own object store (no hardlinks to yours), only main, no remotes to push to.
  git init -q -b "$branch" "$D"
  git -C "$D" fetch -q --no-tags "$TOP" "$base:refs/heads/$MAIN"
  git -C "$D" reset -q --hard "$MAIN"
  # Not your name on commits you did not make; `git log` tells them apart.
  git -C "$D" config user.name "cobi agent"; git -C "$D" config user.email "agent@cobi.invalid"
  mkdir -p "$D/.task"
  printf '%s\n' /.claude/settings.local.json /.task/ >> "$D/.git/info/exclude"
  # Baseline for review-gate: the untouched clone counts as reviewed (same key format as box/review-gate).
  printf '%s %s\n' "$base" "$(printf '' | sha256sum | cut -c1-16)" > "$D/.task/reviewed"
  printf 'branch=%s\nmain=%s\ncreated=%s\n' "$branch" "$MAIN" "$(date +%s)" > "$T/meta"
  git -C "$TOP" update-ref "$REF/applied" "$base"
  echo "task $P/$1: clone on '$branch' from origin/$MAIN (${base:0:9})"
  start_session "$1"
}

cmd_start() {
  [[ $# -eq 1 || ( $# -eq 2 && $2 == --resume ) ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  if [[ -n $(container_state "$NAME") ]]; then
    ! in_box pgrep -x claude >/dev/null || die "agent is running: cobi attach $1"
    # /exit leaves a shell in the container. Close it, so that coi saves the conversation and removes the container.
    if in_box tmux send-keys -t "=coi-$NAME:" C-u 'exit' Enter 2>/dev/null; then
      for _ in {1..60}; do [[ -n $(container_state "$NAME") ]] || break; sleep 1; done
    fi
    coi shutdown "$NAME" >/dev/null 2>&1 || true   # container left behind after Claude exited; the clone stays
    # Nothing may write to the clone between the .coi check and coi's start.
    [[ -z $(container_state "$NAME") ]] || die "container $NAME still exists: cobi kill $1"
  fi
  image_refresh start
  start_session "$@"
}

cmd_attach() {
  [[ $# -eq 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"; coi_env
  exec coi attach "$NAME"
}

agent_running() {
  # </dev/null: incus exec would swallow what comes on stdin.
  in_box pgrep -x claude </dev/null >/dev/null 2>&1
}

# Types $1 into the agent's prompt and submits it. Pasted as one block (bracketed paste) so newlines do not submit
# half a message; nothing is written into the clone. Needs a running agent: after /exit a shell is left in that
# window, and it would run the text as commands.
tell_agent() {
  local sess="=coi-$NAME:"   # coi's tmux session (exact match), its current window
  printf '%s' "$1" | in_box tmux load-buffer -b cobi -
  in_box tmux paste-buffer -p -d -b cobi -t "$sess"
  sleep 0.5   # let Claude take the paste before submitting it
  in_box tmux send-keys -t "$sess" Enter
}

# Text comes from the arguments, or from stdin (cobi say t1 < review.md).
cmd_say() {
  [[ $# -ge 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"; shift
  local msg
  agent_running || die "the agent is not running: cobi start ${T##*/} --resume"
  if [[ $# -gt 0 ]]; then msg=$*; else [[ ! -t 0 ]] || die "give text or pipe it: cobi say <id> < file"; msg=$(cat); fi
  [[ -n ${msg//[[:space:]]/} ]] || die "empty message"
  tell_agent "$msg"
}

# The agent must run for a hand-over: starts it like `cobi start <id> --resume` when it does not (a window in the agents
# tmux, not this terminal), and waits until Claude runs in it. $1: what to run again when that does not work out.
ensure_agent() {
  local i id=${T##*/}
  ! agent_running || return 0
  # incus exec fails in a frozen container too: cobi start would shut it down. Only you (or an unfreeze) decide that.
  [[ $(container_state "$NAME") != FROZEN ]] || die "$P/$id is frozen (cobi audit shows why if coi did it): cobi unfreeze $id first, then $1 again"
  echo "the agent is not running: starting it (cobi start $id --resume)"
  START_DETACHED=1 cmd_start "$id" --resume
  for ((i = 0; i < START_WAIT; i++)); do
    if agent_running; then sleep "$START_SETTLE"; return 0; fi   # Claude is up, its prompt takes a moment
    sleep 1
  done
  die "the agent did not start within $START_WAIT s: look with cobi attach $id, or cobi start $id --resume, then $1 again"
}

# Hands the agent a commit of yours: a git bundle of $2 in its clone, as $3, and a message $5 telling it what to do.
# $1 is shown to you ("origin/main"), $4 is the command to run again when the agent cannot be started (ensure_agent).
# The clone is the agent's: its .git/config and hooks are its own, so the host runs no git there. The only write is one
# file in the clone's root (never a subfolder: .task could be a symlink). It is made outside first, because git bundle
# create follows a symlink at its target and would write through a link the agent planted; mv -T renames over the
# name: a link or a file there is replaced, a directory makes it fail.
# The commit is written down in $REF/synced (the last one) and $REF/handed/ (all of them): it is not the agent's work,
# and apply must not take it for that (see apply_base and the check in cmd_apply).
# $5: how to merge. When only Markdown files would conflict, the agent is told to skip the tests and the reviewer
# (box/review-gate checks the merge itself) and $T/docs-merge marks it for ls --json.
hand_to_agent() {
  local what=$1 ref=$2 file=$3 again=$4 sha files msg
  [[ -d $D && ! -L $D ]] || die "no clone for $P/${T##*/}"
  [[ $(stat -c %d "$T") == "$(stat -c %d "$D")" ]] || die "the clone is on another file system than $T"   # rename must not copy
  sha=$(git -C "$TOP" rev-parse --verify -q "$ref^{commit}") || die "no $ref"
  git -C "$TOP" bundle create -q "$T/$file" "$ref" || die "cannot write the bundle"
  mv -fT -- "$T/$file" "$D/$file" || { rm -f -- "$T/$file"; die "cannot write $D/$file"; }
  git -C "$TOP" update-ref "$REF/synced" "$sha"
  git -C "$TOP" update-ref "$REF/handed/$sha" "$sha"
  echo "$what (${sha:0:9}) is in the clone as $file"
  ensure_agent "$again"
  fetch_agent || die "cannot read agent branch"
  files=$(merge_conflicts "$sha")
  if [[ -n $files ]] && ! grep -qv '\.md$' <<< "$files"; then
    rm -f -- "$T/merge-only"
    echo "$sha" > "$T/docs-merge"
    echo "only Markdown files conflict: no tests, reviewer or senior for this merge"
    msg="Docs-only merge (from cobi) of $sha: $5
Only Markdown files conflict (${files//$'\n'/, }). Resolve them, delete the bundle (rm /workspace/$file: it must not be committed) and commit the merge. Do not run the tests or the reviewer, and leave .task/commit-msg as it is: it still describes the whole branch."
  else
    rm -f -- "$T/docs-merge" "$T/merge-only"
    msg=$5
    if [[ -n $files && $(cat "$T/senior-ok" 2>/dev/null) == "$(git -C "$TOP" rev-parse "$REF/agent")" \
          && ! $D/.task/asked -nt $T/senior-ok ]]; then
      # Conflicts in code, in work the senior has passed (LGTM on this very commit) and you have asked nothing new of
      # since (.task/asked newer than the pass: that request is work the senior has not seen): the reviewer and the tests run on the merge as usual, the senior
      # does not (senior_due). The prefix tells box/review-gate this is not a new request of yours (that would end the
      # mark: .task/asked). Work the senior has not seen yet keeps its review, merge included.
      echo "$sha" > "$T/merge-only"
      msg="Merge (from cobi) of $sha: $5"
      echo "conflicts in code: reviewer and tests as usual, no senior review for this merge"
    fi
    msg+="
Resolve the conflicts, keeping what both sides changed, delete the bundle (rm /workspace/$file: it must not be committed), run the tests and commit. Then update .task/commit-msg so that it is still ONE message for the whole branch: never add a second one."
  fi
  tell_agent "$msg"
  echo "told the agent to merge it"
}

# Files that conflict when the agent merges $1 into its branch ($2: that ref, $REF/agent unless given), one per line; nothing when it merges cleanly (or git
# fails). Computed on your repo's copy of the agent's commits: no checkout, nothing of the agent's is run. Names that
# git quotes (odd characters) end in a quote, so they never pass as Markdown.
merge_conflicts() {
  local out rc=0
  # A time limit: the watch checks run it on every new commit of every agent, and rename detection can take long.
  out=$(timeout 30 git -C "$TOP" merge-tree --write-tree --name-only --no-messages "${2:-$REF/agent}" "$1" 2>/dev/null) || rc=$?
  (( rc != 1 )) || tail -n +2 <<< "$out" | sed '/^$/d' | sort -u
}

# Hands the agent the newest main, the way cmd_new takes it: origin's, which is what is merged, not your local branch.
cmd_sync() {
  [[ $# -eq 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local ref=refs/remotes/origin/$MAIN
  git -C "$TOP" fetch -q origin || die "cannot fetch origin"
  git -C "$TOP" rev-parse --verify -q "$ref^{commit}" >/dev/null || die "no origin/$MAIN"
  # Another ref than main: coi does not let the agent move its main branch.
  hand_to_agent "origin/$MAIN" "$ref" cobi-main.bundle "cobi sync $1" "Merge the newest $MAIN: the host put it into /workspace/cobi-main.bundle. Run: git fetch /workspace/cobi-main.bundle +$ref:refs/remotes/host/$MAIN && git merge host/$MAIN"
}

# What k in cobi-tui does: kill the container at once. The clone stays; cobi start <id> brings the agent back.
cmd_kill() {
  [[ $# -eq 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  coi_env
  rm -f -- "$T/frozen-by-user"
  coi kill --force "$NAME"
}

# What p in cobi-tui does. A frozen container stops its processes at once and keeps their memory. The marker (host
# side, outside the clone) tells watch that you did it: it alarms when coi's monitoring freezes a container.
cmd_freeze() {
  [[ $# -eq 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  # Not over a freeze by coi's monitoring: the marker would make it read as yours.
  [[ $(container_state "$NAME") != FROZEN ]] || die "$P/$1 is already frozen (cobi audit shows why, if coi did it)"
  coi_env
  : > "$T/frozen-by-user"
  coi freeze "$NAME" || { rm -f -- "$T/frozen-by-user"; return 1; }
}

cmd_unfreeze() {
  [[ $# -eq 1 ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  coi_env
  coi unfreeze "$NAME" && rm -f -- "$T/frozen-by-user"
}

cmd_rm() {
  [[ $# -ge 1 && $# -le 2 ]] || usage 1
  [[ ${2:-} == "" || $2 == --force ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  # Its clone has files locked by coi while the review runs.
  ! senior_running || die "a senior review of '$1' is running: wait for it (about a minute), then retry"
  ! tester_running || die "tests of '$1' are running: wait for them (at most $((TEST_MAX / 60)) min), then retry"
  if [[ -z ${2:-} ]]; then
    fetch_agent || die "cannot read agent branch; use --force to drop the task"
    git -C "$TOP" diff --quiet "$REF/applied" "$REF/agent" \
      || die "agent has commits you have not applied (cobi diff $1); --force drops them"
  fi
  if [[ -z ${COBI_NO_COI:-} ]]; then
    coi_env
    coi shutdown "$NAME" >/dev/null 2>&1 || true
    [[ -z $(container_state "$NAME") ]] || die "container $NAME still exists: cobi kill $1"
    # A senior or tester run that was killed (a crash, a reboot) leaves its container behind. Through coi, which also
    # drops its own state of the container (the allowlist's rules); incus only for one that coi refuses.
    local c
    for c in $(task_containers); do
      coi kill --force "$c" >/dev/null 2>&1 || incus delete --force -- "$c" >/dev/null 2>&1 || true
    done
  fi
  # Clones first, refs next, meta last: if deleting fails, the task is still there to retry.
  local own='' sown='' town=''
  ! clone_coi_ok || own=1   # asked while the clone is whole: the check fetches from it
  ! clone_coi_ok "$T/senior-clone" || sown=1
  ! clone_coi_ok "$T/test-clone" || town=1
  # The senior's first: while the agent's clone is there, a retry can still check it.
  rm_workspace "$T/senior-clone" "$sown" || die "could not delete $T/senior-clone (locked files? lsattr -d $T/senior-clone/.git/hooks)"
  rm_workspace "$T/test-clone" "$town" || die "could not delete $T/test-clone (locked files? lsattr -d $T/test-clone/.git/hooks)"
  rm_workspace "$D" "$own" || die "could not delete $D (locked files? lsattr -d $D/.git/hooks)"
  git -C "$TOP" update-ref -d "$REF/agent" 2>/dev/null || true
  git -C "$TOP" update-ref -d "$REF/applied" 2>/dev/null || true
  git -C "$TOP" update-ref -d "$REF/pending" 2>/dev/null || true
  git -C "$TOP" update-ref -d "$REF/watch" 2>/dev/null || true
  git -C "$TOP" for-each-ref --format='delete %(refname)' "$REF/synced" "$REF/handed" | git -C "$TOP" update-ref --stdin
  rm -rf -- "$T"
  echo "removed $P/$1 (uncommitted work in the clone, if any, is gone)"
}
