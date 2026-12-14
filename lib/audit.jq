# One line per coi security event of one task (--arg l: its proj/id), with what the agent ran then.
# Innermost processes of the agent user, also ones started in the background: coi does not say
# which one did it, so these are the suspects, not the culprit.
def ran($ps): ([$ps[] | select(.name == "claude") | .user][0]) as $u
  | [$ps[] | select(.user == $u) | select(.pid as $p | [$ps[] | .ppid == $p] | any | not)
    | .command | select(test("^(tmux |claude )") | not) | .[:150]] | unique;
# Without auto-pause coi repeats an alert every 2 s while it lasts: one line per 60 s for the same
# alert with the same suspects; new suspects show at once.
# shortcut: seconds of the day, so a burst across midnight prints twice.
foreach inputs as $e ({ps: [], last: {}, skipped: {}};
  .out = null | .ps = ($e.processes.processes // .ps)
  | if ($e.title and $e.action != "deduplicated") then
      ($e.timestamp | if endswith("Z") then (.[:19] + "Z" | fromdate | strflocaltime("%H:%M:%S")) else .[11:19] end) as $t
      | ($t | split(":") | map(tonumber) | .[0] * 3600 + .[1] * 60 + .[2]) as $s
      | ran(.ps) as $r | ($e.title + "|" + ($r | join("|"))) as $k
      | if $s - (.last[$k] // -999) < 60 then .skipped[$k] += 1
        else .last[$k] = $s | .skipped[$k] as $n | .skipped[$k] = 0
          | .out = "\($t)  \($l)  \($e.level)  \($e.title)"
            + (if ($n // 0) > 0 then "  (+\($n) more since the last one)" else "" end)
            + if $e.level == "info" then "" else
                "\n            \($e.description // "")"
                + ([$r[] | "\n            ↳ running: " + .] | if length > 0 then add else "\n            ↳ (no agent process running)" end)
              end
        end
    else . end;
  .out // empty)
