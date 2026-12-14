# One line per coi security event of one task (--arg l: its proj/id), with what the agent ran then.
# Event text quotes agent command lines (kilobytes, newlines, maybe ESC): one line, no control characters, capped.
def clean($n): tostring | gsub("[\u0000-\u001f\u007f-\u009f]+"; " ") | gsub("  +"; " ")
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
def who($e; $ps): pid_of($e) as $p
  | ([$ps[] | select($p != null and .pid == $p) | .command | cmd] | first) as $c
  | if $c then ["↳ process: " + $c]
    elif $p then ["↳ process (ended): " + ($e.evidence.process.command // $e.evidence.proc_event.command // "" | cmd)]
    else [ran($ps)[] | "↳ running: " + .] | if length > 0 then . else ["↳ (no agent process running)"] end end;
# Without auto-pause coi repeats an alert every 2 s while it lasts: one line per 60 s for the same alert with the
# same processes; new processes show at once.
# shortcut: seconds of the day, so a burst across midnight prints twice.
def emit($e): ($e.timestamp | stamp) as $t
  | ($t | split(":") | map(tonumber) | .[0] * 3600 + .[1] * 60 + .[2]) as $s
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
    elif ($e.title and $e.action != "deduplicated") then
      pid_of($e) as $p
      | if $p != null and ([.ps[] | .pid == $p] | any | not) then .wait += [$e] else emit($e) end
    else . end;
  .out[])
