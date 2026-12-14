# shellcheck shell=bash
# coi's security events of all tasks.

# coi security events of every task's container, one line each: "time  project/task  level  title".
# Restarts its tail when tasks come or go; a missing log file is picked up once the container writes it.
cmd_audit() {
  local files=() labels=() cur='' pid='' t id i
  trap '[[ -z $pid ]] || { pkill -P "$pid"; kill "$pid"; } 2>/dev/null' EXIT
  echo "  $C_ACCENT${C_BOLD}✻ audit$C_OFF  ${C_FAINT}coi security events, all tasks$C_OFF"
  while :; do
    files=() labels=()
    for t in "$STATE"/tasks/*/*/meta; do
      [[ -f $t ]] || continue
      t=${t%/meta}; id=$(basename "$t"); P=$(basename "$(dirname "$t")"); task_of "$P" "$id"
      files+=("$HOME/.coi/audit/$NAME.jsonl")
      labels+=("$P/$id")
    done
    if [[ "${files[*]}" != "$cur" ]]; then
      [[ -z $pid ]] || { pkill -P "$pid"; kill "$pid"; } 2>/dev/null
      pid='' cur="${files[*]}"
      if (( ${#files[@]} )); then
        # One tail per file: the events do not name their container. Their times mix UTC and local.
        # coi's alerts give only numbers; the process snapshot it logs every 2 s says what was running then.
        ( for i in "${!files[@]}"; do
            tail -n 20 -F "${files[i]}" 2>/dev/null | perl "$R/lib/tick.pl" "$AUDIT_WAIT" | jq -rn --unbuffered --arg l "${labels[i]}" -f "$R/lib/audit.jq" &
          done; wait ) &
        pid=$!
      fi
    fi
    sleep 10
  done
}
