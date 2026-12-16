## Why This Change:
Explain the motivation for this change and any additional context that would be helpful to the reviewer.
This also captures important details for the commit message, which is very helpful when going through
past commits.

## Summary of Key Changes:
A high-level summary of introduced changes: new commands, files in lib/ or box/, fields in the JSON contract, tests.

## Technical Details / Notes:
If anything could benefit from an extended walkthrough, talk about it here!

- [ ] Isolation holds: no secrets, sockets or new network domains reach the containers, and everything the agent
  writes (`.task/`, its clone, its screen) is read as hostile (no symlinks, size caps, validated, control characters
  stripped).
- [ ] The JSON contract (`ls --json`, `events`) only gains fields; `tests/contract/` and `cmd/cobi-tui` match.
- [ ] README.md, docs/instrukcja.md and CHANGELOG.md say what changed for the user.
