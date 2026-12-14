# One line per coi security event of one task (--arg l: its proj/id), with what the agent ran then.
<<<<<<< ours
# Event text quotes agent command lines (kilobytes, newlines, maybe ESC): one line, no control characters, capped.
def clean($n): tostring | gsub("[\u0000-\u001f\u007f-\u009f]+"; " ") | gsub("  +"; " ")
=======
# --arg fmt json: a JSON object instead, for cobi events; --argjson since: only those from that unix time on.
# Event text quotes agent command lines (kilobytes, newlines, maybe ESC): one line, capped, no control characters and
# nothing invisible or direction-changing (U+202E would disguise a command).
def clean($n): tostring | gsub("[\u0000-\u001f\u007f-\u009f]+"; " ") | gsub("\\p{C}"; "") | gsub("  +"; " ")
>>>>>>> theirs
  | if length > $n then .[:$n] + "…" else . end;
# Claude Code runs each command as `bash -c "source <shell snapshot> && ... && eval '<command>' < /dev/null && pwd ..."`:
# keep only <command>.
def cmd: tostring | (capture("&& eval '(?<c>[\\s\\S]*)' < /dev/null").c // .) | gsub("'\"'\"'"; "'") | clean(150);
def stamp: if endswith("Z") then (.[:19] + "Z" | fromdate | strflocaltime("%H:%M:%S")) else .[11:19] end;
def pid_of($e): $e.evidence.process.pid // $e.evidence.proc_event.pid;
# Innermost processes of the agent user, also ones started in the background: the suspects when coi names no process.
def ran($ps): ([$ps[] | select(.name == "claude") | .user][0]) as $u
  | [$ps[] | select(.user == $u) | select(.pid as $p | [$ps[] | .ppid == $p] | any | not)
    | .command | select(test("^(tmux |claude )") | not) | cmd] | unique;
# The process coi names, from the process snapshot (coi cuts the command in the event itself), else the suspects.
<<<<<<< ours
def who($e; $ps): pid_of($e) as $p
  | ([$ps[] | select($p != null and .pid == $p) | .command | cmd] | first) as $c
  | if $c then ["↳ process: " + $c]
    elif $p then ["↳ process (ended): " + ($e.evidence.process.command // $e.evidence.proc_event.command // "" | cmd)]
    else [ran($ps)[] | "↳ running: " + .] | if length > 0 then . else ["↳ (no agent process running)"] end end;
=======
def who($e; $ps; $gone): pid_of($e) as $p
  | ([$ps[] | select($p != null and .pid == $p) | .command | cmd] | first) as $c
  | if $c then ["↳ process: " + $c]
    elif $p then ["↳ process (\($gone)): " + ($e.evidence.process.command // $e.evidence.proc_event.command // "" | cmd)]
    else [ran($ps)[] | "↳ running: " + .] | if length > 0 then . else ["↳ (no agent process running)"] end end;
# coi's timestamp ("Z", with an offset, or local time) as unix seconds.
def epoch: capture("^(?<t>[0-9-]{10}T[0-9:]{8})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-9]{2})?$")
  | (.t + "Z" | fromdate) as $u
  | if .z == "Z" then $u
    elif .z then $u - (if .z[:1] == "-" then -1 else 1 end)
      * ((("1" + .z[1:3] | tonumber) - 100) * 3600 + (("1" + .z[4:] | tonumber) - 100) * 60)
    else $u - (($u | localtime | mktime) - $u) end;
# The event for cobi events; suspects are who()'s commands without the "↳ ...: " in front.
def object($e; $w; $n): {v: 1, ts: ([$e.timestamp | epoch][0] // (now | floor)), task: $l, kind: "audit",
  level: ($e.level // "" | clean(20)), title: ($e.title | clean(100)),
  description: ($e.description // "" | clean(200)),
  suspects: (if $e.level == "info" then [] else
    [$w[] | select(startswith("↳ (") | not) | sub("^↳ [^:]*: "; "") | select(test("\\S"))][:20] end),
  repeats: $n};
>>>>>>> theirs
# Without auto-pause coi repeats an alert every 2 s while it lasts: one line per 60 s for the same alert with the
# same processes; new processes show at once.
# shortcut: seconds of the day, so a burst across midnight prints twice.
def emit($e): ($e.timestamp | stamp) as $t
  | ($t | split(":") | map(tonumber) | .[0] * 3600 + .[1] * 60 + .[2]) as $s
<<<<<<< ours
  | who($e; .ps) as $w | ($e.title + "|" + ($w | join("|"))) as $k
  | if $s - (.last[$k] // -999) < 60 then .skipped[$k] += 1
    else .last[$k] = $s | .skipped[$k] as $n | .skipped[$k] = 0
      | .out += ["\($t)  \($l)  \($e.level | clean(20))  \($e.title | clean(100))"
          + (if ($n // 0) > 0 then "  (+\($n) more since the last one)" else "" end)
          + if $e.level == "info" then "" else
              "\n            \($e.description // "" | clean(200))" + ($w | map("\n            " + .) | add)
            end]
    end;
# An alert often comes before the snapshot that shows its process: it waits for the next snapshot (2 s).
foreach inputs as $e ({ps: [], last: {}, skipped: {}, wait: []};
  .out = []
  | if $e.processes.processes then .ps = $e.processes.processes | reduce .wait[] as $w (.wait = []; emit($w))
=======
  | who($e; .ps; .gone) as $w | ($e.title + "|" + ($w | join("|"))) as $k
  | if $s - (.last[$k] // -999) < 60 then .skipped[$k] += 1
    else .last[$k] = $s | .skipped[$k] as $n | .skipped[$k] = 0
      | .out += [if $ARGS.named.fmt == "json" then object($e; $w; $n // 0) else "\($t)  \($l)  \($e.level | clean(20))  \($e.title | clean(100))"
          + (if ($n // 0) > 0 then "  (+\($n) more since the last one)" else "" end)
          + if $e.level == "info" then "" else
              "\n            \($e.description // "" | clean(200))" + ($w | map("\n            " + .) | add)
            end end]
    end;
# An alert often comes before the snapshot that shows its process: it waits for the next snapshot (2 s), or for a tick
# (tick.pl: the file went quiet, so none is coming).
foreach inputs as $e ({ps: [], last: {}, skipped: {}, wait: []};
  .out = []
  | if $e.processes.processes or $e.tick then .ps = ($e.processes.processes // .ps)
      # After a tick the process may be alive in a paused container: do not call it ended.
      | .gone = (if $e.tick then "no snapshot of it" else "ended" end) | reduce .wait[] as $w (.wait = []; emit($w))
>>>>>>> theirs
    elif ($e.title and $e.action != "deduplicated") then
      pid_of($e) as $p
      | if $p != null and ([.ps[] | .pid == $p] | any | not) then .wait += [$e] else emit($e) end
    else . end;
<<<<<<< ours
  .out[])
=======
  .out[] | select($ARGS.named.fmt != "json" or .ts >= ($ARGS.named.since // 0)))
>>>>>>> theirs
