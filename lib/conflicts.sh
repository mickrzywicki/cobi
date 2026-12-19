# shellcheck shell=bash
# shellcheck disable=SC2153  # D, BRANCH, REF and the other task globals come from task_of (core.sh)
# Early warning: which files of a task would conflict with origin/$MAIN and with the other tasks of its project. Host
# side, no agent involved: merge-tree on your repo's copy of the agent's commits, never git in a clone. That copy is
# $REF/watch, the checks' own ref: they must not move $REF/agent under a senior review or a test run that reads it.
# State, in the task dir: conflicts (JSON, see CONFLICTS_NORM), conflicts.key (the shas it was computed from),
# conflicts.fetched (when its branch was last fetched). watch computes it; ls only reads it.
# origin/$MAIN is whatever you pulled or fetched (cobi sync, cobi new): cobi never fetches origin for this.

# jq filter: the file as written, or null for anything else. The names are the agent's: no control characters, at most
# 120 characters, 30 a list, and at most 10 other tasks.
# shellcheck disable=SC2016  # jq code
CONFLICTS_NORM='def names: if type == "array" then [.[] | strings | gsub("\\p{C}"; "") | .[:120] | select(length > 0)] | .[:30] else [] end;
  if type == "object" then
    {main: ((.main // []) | names),
     tasks: [(.tasks // []) | arrays | .[] | select(type == "object" and (.id | type) == "string" and (.id | test("^[a-z0-9][a-z0-9-]{0,30}$")))
             | {id, files: ((.files // []) | names)} | select(.files | length > 0)] | .[:10]}
  else null end'

# The task's conflicts as one line of JSON; null when nothing was computed yet.
conflicts_read() {
  [[ -f $T/conflicts && ! -L $T/conflicts ]] || { echo null; return; }
  local c
  c=$(head -c 262144 "$T/conflicts" | jq -c "$CONFLICTS_NORM" 2>/dev/null) || c=null
  echo "${c:-null}"   # an empty file makes jq print nothing
}

# For cobi ls: "main:3 x-task:1", or "-".
conflicts_text() {
  local t
  t=$(conflicts_read | jq -r 'if . == null then "" else [(if (.main | length) > 0 then "main:\(.main | length)" else empty end), (.tasks[] | "\(.id):\(.files | length)")] | join(" ") end' 2>/dev/null) || t=''
  echo "${t:--}"
}

# Of conflicts_check, which owns what this reads and sets (its locals own, pairs, fresh): the files that conflict with
# commit $1, as a JSON list in "files", from the cache of the pair or computed now.
# shortcut: a merge-tree that fails or runs into its time limit counts as no conflicts until one of the two shas
# changes (retrying every round could hold the watch loop up for the whole limit each time); show it as unknown if big
# repos hit it.
conflicts_pair() {
  files=${pairs["$own $1"]:-}
  [[ $files == \[*\] ]] || files=$(merge_conflicts "$1" "$own" | jq -Rsc 'split("\n") | map(select(length > 0)) | .[:100]')
  fresh["$own $1"]=$files
}

# shellcheck disable=SC2034  # FETCH_MAX is read by fetch_agent
# Callback of each_task, from the watch checks: refreshes the task's conflicts when a sha it depends on changed.
conflicts_check() {
  # Local: the commands below read them, and a TOP left behind would make coi_env treat the next task as a project.
  local TOP=$PROJECTS/$P MAIN own='' msha='' sha ref id key new entries='[]' files main_files other FETCH_MAX=20
  local -a others=()
  [[ -d $D/.git ]] && git -C "$TOP" rev-parse --git-dir >/dev/null 2>&1 || return 0
  MAIN=$(main_of)
  # A minute between fetches, a failed one included: its old refs stay.
  if [[ -z $(find "$T/conflicts.fetched" -mmin -1 2>/dev/null) ]]; then
    : > "$T/conflicts.fetched"
    fetch_agent "$REF/watch" 2>/dev/null || true
  fi
  while read -r sha ref; do
    case $ref in
      "refs/remotes/origin/$MAIN") msha=$sha ;;
      "$REF/watch") own=$sha ;;
      "refs/task/$P/"*/watch)
        id=${ref#"refs/task/$P/"}; id=${id%/watch}
        [[ $id =~ ^[a-z0-9][a-z0-9-]{0,30}$ && -f $STATE/tasks/$P/$id/meta ]] && others+=("$id $sha") ;;
    esac
  done < <(git -C "$TOP" for-each-ref --format='%(objectname) %(refname)' "refs/task/$P/" "refs/remotes/origin/$MAIN")
  [[ -n $own ]] || return 0
  key=$(printf '%s\n' "main $msha" "own $own" "${others[@]}" | sort | sha256sum | cut -c1-40)
  [[ ! -f $T/conflicts || $key != "$(cat "$T/conflicts.key" 2>/dev/null)" ]] || return 0
  # What was computed for a pair of shas stays valid: one new commit costs its own pairs, not all of them.
  # conflicts.pairs: "<own sha> <other sha> <JSON list of files>" a line (main's sha, or another task's).
  local -A pairs=() fresh=()
  while read -r sha other files; do pairs["$sha $other"]=$files; done < <(head -c 1048576 "$T/conflicts.pairs" 2>/dev/null)
  files='[]'
  [[ -z $msha ]] || conflicts_pair "$msha"
  main_files=$files
  for other in "${others[@]}"; do
    id=${other% *}
    conflicts_pair "${other#* }"
    [[ $files == '[]' ]] || entries=$(jq -c --arg id "$id" --argjson f "$files" '. + [{id: $id, files: $f}]' <<< "$entries") \
      || { rm -f -- "$T/conflicts.pairs"; return 0; }   # a damaged cache line: start it again next round
  done
  new=$(mktemp "$T/conflicts.XXXXXX") || return 0
  for sha in "${!fresh[@]}"; do printf '%s %s\n' "$sha" "${fresh[$sha]}"; done > "$new"
  mv -f -- "$new" "$T/conflicts.pairs"
  # Written whole, then renamed: ls reads it at any time. The key last: a half-done round is done again.
  new=$(mktemp "$T/conflicts.XXXXXX") || return 0
  jq -nc --argjson m "$main_files" --argjson t "$entries" '{main: $m, tasks: $t}' | jq -c "$CONFLICTS_NORM" > "$new" \
    && mv -f -- "$new" "$T/conflicts" && echo "$key" > "$T/conflicts.key"
  rm -f -- "$new"
}
