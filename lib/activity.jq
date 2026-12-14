# The new lines of one task's activity log for cobi events (--arg task: its proj/id). Input: the end of the file as
# one string (-Rs), all of it written by the agent. Prints the cursor for the next call first, then the events.
# --argjson cur: [last line handled, how often it was there], null on the first read.
# --argjson since: only events from that unix time on; null: on the first read only the last 20 lines.
def clean($n): gsub("[\\n\\t]"; " ") | gsub("\\p{C}"; "") | .[:$n];

(split("\n")[:-1] | map(.[:4096])) as $lines   # [:-1]: what follows the last newline is not a whole line yet
# The hook trims the file, so the place is found by the last line, not by a position.
| (if $cur == null then [] else $lines | indices($cur[0]) end) as $at
| (if $lines == [] then $cur // ["", 0] else [$lines[-1], ($lines | indices($lines[-1]) | length)] end | tojson),
  ( (if $at == [] then $lines else $lines[$at[([$cur[1], ($at | length)] | min) - 1] + 1:] end)
    | if $cur == null and $since == null then .[-20:] else . end
    | .[] | fromjson? | objects
    | select((.ts | type) == "number" and .ts >= 0 and .ts < 1e12 and (.phase == "pre" or .phase == "post")
        and (.tool | type) == "string" and (.summary | type) == "string" and (.ok | type | . == "boolean" or . == "null"))
    | select($since == null or .ts >= $since)
    | {v: 1, ts: (.ts | floor), task: $task, kind: "activity", phase: .phase, tool: (.tool | clean(100)),
       summary: (.summary | clean(500)), ok: .ok}
    | tojson )
