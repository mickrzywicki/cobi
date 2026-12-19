# shellcheck shell=bash
# shellcheck disable=SC2153,SC2034  # NAME and the other task globals come from task_of (core.sh); callers read tres, tsha
# Tester: the project's tests on the agent's committed work, in a fresh container, after the reviewer's Ship and before
# the senior review (senior_due waits for tester_passed).
# State, in the task dir (host side, outside the clone): test-result "<pass|fail|timeout|no-command|cut> <sha> <time>
# <exit>", test.log (the output: the agent's text), test-command, test.lock/ (pid, sha while it runs), test-rounds
# (messages sent to the agent), test-runs (runs in all, for ls --json), test-auto (automatic runs), test-skipped (a
# verdict it cannot test, or whose automatic run died without a result: the senior is not held back for it).

# The same Go setup as box/claude-clean, so the agent's go and the tester's go are one.
# shellcheck disable=SC2016  # $PATH expands in the container
TEST_PRELUDE='if [ -x /opt/go/bin/go ]; then export PATH="/opt/go/bin:$PATH" GOTOOLCHAIN=local; fi; '

# True while the tests of the task run (lock_running: not a crash's lock, not this run itself).
tester_running() { lock_running test; }

# Sets the caller's tres (pass, fail, timeout, running or none) and tsha (the commit it is about, or empty).
tester_read() {
  local r='' s=''
  tres=none tsha=''
  if tester_running; then
    tres=running
    [[ ! -f $T/test.lock/sha ]] || read -r tsha < "$T/test.lock/sha" || true
  else
    [[ ! -f $T/test-result ]] || read -r r s _ < "$T/test-result" || true
    case $r in pass|fail|timeout) tres=$r tsha=$s ;; esac
  fi
  [[ $tsha =~ ^[0-9a-f]{40}$ ]] || tsha=''
}

# Sets the caller's trounds: the failures sent to the agent since your last message (review-gate writes .task/asked).
tester_count() {
  trounds=0
  [[ ! -f $T/test-rounds ]] || read -r trounds < "$T/test-rounds" || true
  [[ $trounds =~ ^[0-9]{1,4}$ && ! $D/.task/asked -nt $T/test-rounds ]] || trounds=0
}

# Cheap check for watch (no git): the reviewer said Ship on a commit nobody tested. The senior waits for this
# (senior_due asks tester_passed), so the order is: Ship, tests, senior. Not while tests or a senior review run,
# not more than TEST_AUTO_MAX times. A Ship the senior has already reviewed is finished work (a task from before the
# tester, or a senior run by hand): not tested afterwards.
tester_due() {
  local sha='' ship='' r='' s='' last='' rounds=0
  tester_running && return 1
  ! senior_running && read_verdict && [[ $ship == true ]] || return 1
  senior_count
  [[ $sha != "$last" ]] || return 1
  (( $(read_count "$T/test-auto") < TEST_AUTO_MAX )) || return 1
  [[ $sha != "$(cat "$T/test-skipped" 2>/dev/null)" ]] || return 1
  [[ ! -f $T/test-result ]] || read -r r s _ < "$T/test-result" || true
  [[ $s != "$sha" ]]   # once per commit, however it ended
}

# True when the senior may review commit $1: the tests passed on it, or the project has no test command (the tester
# wrote that down), or the tester cannot test it (a .coi it refuses, TEST_AUTO_MAX runs used, an automatic run that
# died without a result: test-skipped, and you were told). Red and timeout hold the senior back: the agent fixes first. So does cut (twice no result): you look first.
tester_passed() {
  local r='' s=''
  [[ ! -f $T/test-result ]] || read -r r s _ < "$T/test-result" || true
  [[ $s != "$1" ]] || { [[ $r == pass || $r == no-command ]]; return; }   # a result for this commit decides
  (( $(read_count "$T/test-auto") < TEST_AUTO_MAX )) || return 0
  [[ $1 == "$(cat "$T/test-skipped" 2>/dev/null)" ]]
}

# The project's test command, from the files of origin/$MAIN (never the agent's branch). Sets TCMD and TWHY; false
# when there is none.
tester_command() {
  local f=$STATE/test-commands/$P ref=refs/remotes/origin/$MAIN blob
  TCMD='' TWHY=''
  [[ ! -s $f ]] || IFS= read -r TCMD < "$f" || true
  [[ -z $TCMD ]] || { TWHY="set with cobi test --set"; return 0; }
  if [[ $(git -C "$TOP" ls-tree "$ref" -- test.sh 2>/dev/null) == "100755 blob "* ]]; then
    TCMD=./test.sh TWHY="guessed: executable test.sh in origin/$MAIN"
  elif blob=$(tester_blob Makefile) && grep -Eq '^test[[:space:]]*:([^=]|$)' <<< "$blob"; then
    TCMD='make test' TWHY="guessed: Makefile with a test target in origin/$MAIN"
  elif blob=$(tester_blob package.json) && jq -e 'try (.scripts.test | type == "string" and length > 0) catch false' >/dev/null <<< "$blob"; then
    TCMD='npm install && npm test' TWHY="guessed: package.json with scripts.test in origin/$MAIN"
    # A fresh clone has no node_modules.
    ! git -C "$TOP" cat-file -e "$ref:package-lock.json" 2>/dev/null || TCMD='npm ci && npm test'
  elif git -C "$TOP" cat-file -e "$ref:go.mod" 2>/dev/null; then
    TCMD='go test ./...' TWHY="guessed: go.mod in origin/$MAIN"
  else
    return 1
  fi
}

tester_blob() { git -C "$TOP" cat-file blob "refs/remotes/origin/$MAIN:$1" 2>/dev/null | head -c 1048576; }

no_test_command() {
  echo "nothing found in origin/$MAIN (an executable test.sh, a Makefile with a test: target, a package.json with
scripts.test, a go.mod). Set one: cobi test --set '<command>'"
}

# cobi test --set '<command>' and --show: the project's test command, kept in cobi's state, never in the repo.
tester_config() {
  project
  local f=$STATE/test-commands/$P new
  case $1 in
    --show)
      [[ $# -eq 1 ]] || usage 1
      if tester_command; then echo "$P: $TCMD   ($TWHY)"; else echo "$P: no test command: $(no_test_command)"; fi ;;
    --set)
      [[ $# -eq 2 ]] || usage 1
      [[ $2 != *[[:cntrl:]]* && ${#2} -le 1000 ]] || die "the command must be one line of at most 1000 characters"
      if [[ -z $2 ]]; then rm -f -- "$f"; echo "$P: no test command set (cobi guesses from origin/$MAIN)"; return 0; fi
      mkdir -p "$STATE/test-commands"
      new=$(mktemp "$f.XXXXXX")
      printf '%s\n' "$2" > "$new" && mv -f -- "$new" "$f"
      echo "$P: test command set: $2" ;;
  esac
}

# The end of the log. It is the agent's text (its tests print it): no control characters, 80 lines of 200 characters.
tester_tail() {
  [[ -f $T/test.log ]] || return 0
  tail -c 1048576 "$T/test.log" | tail -n 80 | jq -Rr 'gsub("\\p{C}"; "") | .[:200]'
}

# <result> <sha> <exit>, written whole and renamed: watch and ls read it at any time.
tester_record() {
  local new
  new=$(mktemp "$T/test-result.XXXXXX")
  printf '%s %s %s %s\n' "$1" "$2" "$(date +%s)" "$3" > "$new"
  mv -f -- "$new" "$T/test-result"
}

# The tests passed, or there are none: the senior goes next (watch starts it). When it cannot (its rounds are used up),
# the work is done for now: you are told, as when an agent stops.
tester_green() {
  senior_due || notify "$P/$1" "$(idle_kind)" "$(win_of "$1")"
}

# What an automatic run does with its result: green lets the senior start (or, when it cannot, tells you the work is
# done); red goes to the agent, TEST_ROUNDS times per request of yours, and then to you.
tester_after() {   # id, result, sha, exit
  local trounds=0 n
  if [[ $2 == pass ]]; then tester_green "$1"; return 0; fi
  tester_count
  # The agent moved on while the tests ran (a new commit reviewed, or a message of yours): its work is not what failed.
  local sha='' ship=''
  if ! read_verdict || [[ $sha != "$3" || $D/.task/asked -nt $T/test.lock/pid ]]; then
    notify "$P/$1" test_old "$(win_of "$1")"; return 0
  fi
  if (( trounds >= TEST_ROUNDS )); then notify "$P/$1" test_failed "$(win_of "$1")"; return 0; fi
  n=$((trounds + 1))
  { printf "Tests (from cobi): the project's tests did not pass on your branch (%s), round %s/%s.\n" "${3:0:9}" "$n" "$TEST_ROUNDS"
    printf 'Command: %s\n' "$TCMD"
    if [[ $2 == timeout ]]; then printf 'Result: timeout, it ran longer than %s minutes.\n' "$((TEST_MAX / 60))"; else printf 'Result: fail, exit code %s.\n' "$4"; fi
    printf 'The last lines of the output (what your tests printed):\n\n'; tester_tail
    printf '\nIf this output is an error of coi or the container, not of your tests, say so in your final message and stop.\n'
    printf 'Otherwise fix what is real and commit; your review gate and the reviewer run again, then the tests, then the senior.\n'
    (( n < TEST_ROUNDS )) || printf 'This was the last time cobi sends you test failures. In your final message say what still fails and why, or ask the user.\n'
  } > "$T/test-message"
  if "$R/bin/cobi" say "$1" < "$T/test-message" >/dev/null 2>&1; then echo "$n" > "$T/test-rounds"
  else notify "$P/$1" test_undelivered "$(win_of "$1")"; fi
}

# EXIT trap of cmd_test: an automatic run that ended with no result (it stopped before the tests started) tells you.
# Not for a run that watch repeats (no test-skipped: see cmd_test).
tester_exit() {
  [[ -z ${TEST_AUTO:-} || -n ${TEST_DONE:-} || ! -e $T/test-skipped ]] || notify "$P/${T##*/}" test_error "$(win_of "${T##*/}")"
}

# What the container runs for TCMD. The last line of its output is proof that the command ended by itself: without it
# (the computer went down, the container was killed, coi failed) an exit code says nothing about the tests.
# setsid: a command that cleans up with `kill 0` must not take this script with it.
TEST_ENDED='cobi: the test command ended, exit'
tester_script() { printf '%s' "${TEST_PRELUDE}setsid -w bash -c ${TCMD@Q}; rc=\$?; echo; echo '$TEST_ENDED '\$rc; exit \$rc"; }

# Tests of the agent's committed branch in one fresh coi container, on a fresh clone (as the senior review). The host
# runs it, so the agent can neither skip nor steer it. --auto (from watch): only when tester_due.
# Exit: 0 passed (and always with --auto), 1 anything else.
cmd_test() {
  case ${1:-} in --set|--show) tester_config "$@"; return ;; esac
  [[ $# -eq 1 || ( $# -eq 2 && $2 == --auto ) ]] || usage 1
  project; task_of "$P" "$1"; need_task "$1"
  local auto=${2:-} S=$T/test-clone tip base sha='' ship='' res rc=0 started
  [[ -z $auto ]] || tester_due || return 0
  ! senior_running || die "a senior review of $P/$1 is running: tests wait for it"
  lock_take test || die "tests of $P/$1 are already running"
  # shellcheck disable=SC2064  # expand now: these are this task's paths. TEST_OWN: set once coi may run on $S.
  trap "tester_exit; rm_workspace '$S' \"\${TEST_OWN:-}\" || true; rm -rf '$T/test.lock'" EXIT
  echo $$ > "$T/test.lock/pid"
  if [[ -n $auto ]]; then
    read_verdict || sha=''
    # Until there is a result an automatic run that dies (fetch, clone, merge-base) is not repeated for this verdict, and it
    # is counted before anything that can fail. TEST_AUTO: tester_exit tells you when no result came of it.
    echo "$sha" > "$T/test-skipped"
    count_add "$T/test-auto" 1
    TEST_AUTO=1
  fi
  fetch_agent
  tip=$(git -C "$TOP" rev-parse "$REF/agent")
  echo "$tip" > "$T/test.lock/sha"
  if [[ -n $auto && $sha != "$tip" ]]; then
    # The agent committed after the reviewer's Ship: that work is not reviewed. Nothing was tested: the run is given back.
    count_add "$T/test-auto" -1
    TEST_DONE=1; tester_green "$1"; return 0
  fi
  if ! tester_command; then
    tester_record no-command "$tip" 0; TEST_DONE=1
    echo "no test command for $P: $(no_test_command)"
    if [[ -n $auto ]]; then tester_green "$1"; return 0; fi
    return 1
  fi
  if ! review_clone "$S" "$tip"; then
    TEST_DONE=1
    echo "$tip" > "$T/test-skipped"
    echo "$tip" > "$T/senior-unreviewed"   # the senior would refuse it too: one alarm, this one
    [[ -z $auto ]] || notify "$P/$1" test_coi "$(win_of "$1")"
    die "no tests: .coi in $BRANCH (${tip:0:9}) is not the project's own, and coi would read it as config (cobi diff $1)"
  fi
  TEST_OWN=1
  printf '%s\n' "$TCMD" > "$T/test-command"
  # Every run of the task, for ls --json (as senior-runs).
  count_add "$T/test-runs" 1
  echo "tests of $P/$1: $BRANCH ${tip:0:9}, at most $((TEST_MAX / 60)) min"
  echo "command: $TCMD   ($TWHY)"
  if [[ -z ${COBI_NO_COI:-} ]]; then coi_env; export COI_CONFIG=$COI_TEST_CONFIG; fi
  # coi ends the run after TEST_MAX (exit 124); the host's timeout is the backstop. The log keeps the last 1 MB.
  # An automatic run that gets cut is repeated once: the mark that stops a repeat goes, until this commit was cut before.
  if [[ -n $auto && $(cat "$T/test-cut" 2>/dev/null) != "$tip" ]]; then echo "$tip" > "$T/test-cut"; rm -f "$T/test-skipped"; fi
  started=$SECONDS
  set +o pipefail
  timeout "$TEST_BACKSTOP" coi run -w "$S" -- bash -c "$(tester_script)" </dev/null 2>&1 | tail -c 1048576 > "$T/test.log"
  rc=${PIPESTATUS[0]}
  set -o pipefail
  res=fail
  (( rc != 0 )) || res=pass
  # 124 is also what a project's own `timeout` returns: a timeout only when the run took the whole limit.
  (( rc != 124 || SECONDS - started < (TEST_MAX < TEST_BACKSTOP ? TEST_MAX : TEST_BACKSTOP) )) || res=timeout
  if [[ $res != timeout ]] && ! tail -n 30 "$T/test.log" | grep -aq "^$TEST_ENDED [0-9]"; then
    echo "no result: the run was cut before the test command ended (exit $rc). This says nothing about the tests."
    echo "the end of the output (log: $T/test.log):"; echo
    tester_tail
    # Cut before on this commit: not repeated (tester_exit tells you), and it holds the senior and apply like red does,
    # or tests that kill their own run would get past both.
    [[ -z $auto || ! -e $T/test-skipped ]] || tester_record cut "$tip" "$rc"
    [[ -n $auto ]]; return
  fi
  tester_record "$res" "$tip" "$rc"; TEST_DONE=1
  echo "result: $res (exit $rc), on ${tip:0:9}"
  echo "the end of the output (log: $T/test.log):"; echo
  tester_tail
  if [[ -n $auto ]]; then tester_after "$1" "$res" "$tip" "$rc"; return 0; fi
  [[ $res == pass ]]
}
