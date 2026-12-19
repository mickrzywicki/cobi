package main

import (
	"bytes"
	"errors"
	"os/exec"
	"strings"
	"testing"
)

func TestTestResultInTheList(t *testing.T) {
	m, _ := testModel(t)
	got := text(m)
	for _, want := range []string{"tests ✓", "testing", "tests ✗"} {
		if strings.Count(got, want) != 1 {
			t.Errorf("the list lacks %q:\n%s", want, got)
		}
	}
	if strings.Count(got, "tests ")+strings.Count(got, "testing") != 3 {
		t.Errorf("a task without a result shows one:\n%s", got)
	}
	// The selected task's panel says which commit.
	if !strings.Contains(got, "tests: pass @ a1b2c3d") {
		t.Errorf("the panel lacks the commit:\n%s", got)
	}
	m.selectTask(2)
	if got := text(m); !strings.Contains(got, "tests: fail @ fedcba9") {
		t.Errorf("the panel of the failing task:\n%s", got)
	}
	// Colors: pass green, fail and timeout red, running in the accent color.
	for test, style := range map[string]string{"pass": green.Render("x"), "fail": red.Render("x"), "timeout": red.Render("x"), "running": accent.Bold(true).Render("x")} {
		got := testText(task{Test: test})
		if !strings.Contains(got, strings.TrimSuffix(style, "x\x1b[m")) {
			t.Errorf("%s: %q does not start with the color of %q", test, got, style)
		}
	}
	// What cobi does not say, or says with control characters, is not shown.
	for _, test := range []string{"", "none", "\x1b]0;pwned\x07", "PASS", "passed"} {
		if got := testText(task{Test: test, TestSHA: "abc"}); got != "" {
			t.Errorf("%q shows as %q", test, got)
		}
	}
	if got := testText(task{Test: "pass", TestSHA: "\x1b]0;pwned\x07abcdef0123456"}); strings.ContainsRune(got, '\a') || strings.Contains(got, "\x1b]") {
		t.Errorf("control characters in the commit: %q", got)
	}
}

func TestTestKey(t *testing.T) {
	m, calls := testModel(t)
	if cmd := press(m, "x"); cmd == nil || m.status != "" {
		t.Fatalf("no pager (status %q)", m.status)
	}
	p, err := m.be.command(m.tasks[0], "test")
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	pg := newPager(p)
	pg.SetStdout(&out)
	if err := pg.Run(); err != nil || !strings.Contains(out.String(), "result: pass") {
		t.Errorf("%q %v", out.String(), err)
	}
	got := strings.Join(calls(), "\n")
	if !strings.Contains(got, "ticketing_app|cobi test export-csv") || !strings.Contains(got, "|less -R") {
		t.Errorf("calls %q", got)
	}
	// A task whose container is stopped can be tested: the tester has a container of its own.
	press(m, "down", "down", "down")
	if cmd := press(m, "x"); cmd == nil || m.statusErr {
		t.Errorf("a stopped task was refused: %q", m.status)
	}
}

// cobi test exits 1 when the tests do not pass: the pager showed that, it is no failure of the action.
func TestFailingTestsAreNoActionFailure(t *testing.T) {
	tk := task{Project: "p", ID: "a"}
	exit := exec.Command("sh", "-c", "exit 1").Run()
	if msg := testDone(tk, exit).(doneMsg); msg.err != nil || msg.verb != "test" {
		t.Errorf("%+v", msg)
	}
	if msg := testDone(tk, errors.New("less: not found")).(doneMsg); msg.err == nil {
		t.Error("another error was swallowed")
	}
	m, _ := testModel(t)
	m.Update(testDone(m.tasks[0], exit))
	if m.statusErr {
		t.Errorf("status %q", m.status)
	}
}

func TestTestKeyIsListed(t *testing.T) {
	m, _ := testModel(t)
	press(m, "?")
	if got := text(m); !strings.Contains(got, "run the project's tests") {
		t.Errorf("help lacks the key:\n%s", got)
	}
	press(m, "esc")
	if got := text(m); !strings.Contains(got, "x test") {
		t.Errorf("the key line lacks x:\n%s", got)
	}
}

// The state "senior" also covers the tests that come before the senior.
func TestTestsRunningBeforeTheSenior(t *testing.T) {
	m, _ := testModel(t)
	m.tasks[0].State, m.tasks[0].Test = "senior", "running"
	got := text(m)
	if !strings.Contains(got, "tests running") || strings.Contains(got, "senior due") {
		t.Errorf("a task whose tests run:\n%s", got)
	}
	for _, l := range strings.Split(got, "\n") {
		if strings.Contains(l, "tests running") && strings.Contains(l, "testing") {
			t.Errorf("the same twice: %q", l)
		}
	}
	m.tasks[0].Test = "pass"
	if got := text(m); !strings.Contains(got, "senior due") {
		t.Errorf("a task whose senior is due:\n%s", got)
	}
}

// The tester's runs are counted like the senior's: last in the counters.
func TestTesterRunsInTheCounters(t *testing.T) {
	m, _ := testModel(t)
	if got := paneText(m.tasksPane(46, 40)); !strings.Contains(got, "reviewer:Ship@a1b2c3d·review3·senior1·tester2") {
		t.Errorf("the row lacks the tester count: %s", got)
	}
	s, err := parseSnapshot([]byte(`{"v":1,"tasks":[{"project":"p","id":"a"}]}`))
	if err != nil || s.Tasks[0].TesterRuns != 0 {
		t.Errorf("a cobi without the count: %+v %v", s.Tasks, err)
	}
}

func TestSeniorVerdict(t *testing.T) {
	m, _ := testModel(t)
	tk := &m.tasks[0]
	tk.SeniorSHA = "a1b2c3d4e5"
	for verdict, want := range map[string]string{"lgtm": "senior: LGTM @ a1b2c3d", "changes": "senior: has notes @ a1b2c3d"} {
		tk.SeniorVerdict = verdict
		if got := text(m); strings.Count(got, want) != 2 { // the list and the panel
			t.Errorf("%s: want %q twice:\n%s", verdict, want, got)
		}
	}
	for _, verdict := range []string{"", "LGTM", "\x1b]0;pwned\x07"} {
		if got := seniorText(task{SeniorVerdict: verdict, SeniorSHA: "abc"}); got != "" {
			t.Errorf("%q shows as %q", verdict, got)
		}
	}
	// A cobi without the field.
	s, err := parseSnapshot([]byte(`{"v":1,"tasks":[{"project":"p","id":"a"},{"project":"p","id":"b","senior_verdict":null,"senior_sha":null}]}`))
	if err != nil || seniorText(s.Tasks[0])+seniorText(s.Tasks[1]) != "" {
		t.Errorf("%+v %v", s.Tasks, err)
	}
}
