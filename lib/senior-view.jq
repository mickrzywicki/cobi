# Live view of a senior review for its tmux pane: claude's stream-json events -> readable lines.
# Input: one raw line per event (jq -R). With --argjson plain true (cobi peek --senior): no colors.
# Container output: control and escape characters are removed.
def clean: gsub("\u001b\\[[0-9;?]*[A-Za-z]"; "") | gsub("[^\\P{C}\\n\\t]"; "");
def color($c): if $ARGS.named.plain then . else "\u001b[38;2;\($c)m" + . + "\u001b[0m" end;
def short($n): if length > $n then .[:$n] + "…" else . end;
def accent: color("240;140;106");
def faint: color("184;181;174");

fromjson? | objects
| if .type == "system" and .subtype == "init" then
    ("◆ senior review" | accent) + ("  \(.model // "" | tostring | clean)\n" | faint)
  elif .type == "assistant" then
    .message.content[]?
    | if .type == "text" then (.text | clean) + "\n"
      elif .type == "tool_use" then
        ("● \(.name | tostring | clean)" | accent) + " "
        + (.input | (.command // .file_path // .skill // .pattern // "") | tostring | clean | short(300))
      else empty end
  elif .type == "user" then
    .message.content | arrays | .[] | select(.type == "tool_result")
    | (.content | if type == "array" then map(.text? // "") | join("\n") else tostring end) | clean
    | split("\n") | map(select(test("\\S"))) | select(length > 0)
    | (.[:4] | map("  " + short(200)) | join("\n")) + (if length > 4 then "\n  … +\(length - 4) lines" else "" end) + "\n" | faint
  else empty end
