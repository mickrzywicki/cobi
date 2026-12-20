package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// seniorCall is what v starts, in the task's project.
const seniorCall = "ticketing_app|cobi senior export-csv --detached"

func TestSeniorKeyAsksFirst(t *testing.T) {
	m, calls := testModel(t)
	for _, other := range []string{"n", "enter", "esc", "v"} {
		if cmd := press(m, "v", other); cmd != nil || m.dlg.kind != dlgNone {
			t.Errorf("%q confirmed a senior review", other)
		}
	}
	expect(t, calls)
	press(m, "v")
	if got := text(m); !strings.Contains(got, "senior review") || !strings.Contains(got, "Claude limits") || !strings.Contains(got, "[y/N]") {
		t.Errorf("the dialog does not say what it costs:\n%s", got)
	}
	press(m, "esc")
	finish(t, m, press(m, "v", "y"))
	expect(t, calls, seniorCall)
	if m.statusErr || !strings.Contains(m.status, "ended") || len(m.seniors) != 0 {
		t.Errorf("status %q (error %v), running %v", m.status, m.statusErr, m.seniors)
	}
}

func TestSeniorRefusals(t *testing.T) {
	m, calls := testModel(t)
	m.tasks[0].SeniorRunning = true
	if cmd := press(m, "v"); cmd != nil || m.dlg.kind != dlgNone || !m.statusErr || !strings.Contains(m.status, "already running") {
		t.Errorf("a review is running: dialog %d, status %q", m.dlg.kind, m.status)
	}
	m.tasks[0].SeniorRunning, m.tasks[0].Test = false, "running"
	if cmd := press(m, "v"); cmd != nil || m.dlg.kind != dlgNone || !strings.Contains(m.status, "tests of ticketing_app/export-csv are running") {
		t.Errorf("tests run: dialog %d, status %q", m.dlg.kind, m.status)
	}
	// The dialog was open when the tests started: y asks again.
	m.tasks[0].Test = "pass"
	press(m, "v")
	m.tasks[0].Test = "running"
	if cmd := press(m, "y"); cmd != nil || !strings.Contains(m.status, "are running") {
		t.Errorf("confirmed over running tests: status %q", m.status)
	}
	expect(t, calls)
}

// The review takes minutes: the other keys of the task work meanwhile, a second one is refused, and quitting needs
// no second q (the review does not depend on this program).
func TestSeniorRunsWhileTheTuiIsUsed(t *testing.T) {
	m, calls := testModel(t)
	hold := filepath.Join(t.TempDir(), "hold")
	if err := os.WriteFile(hold, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_SENIOR_HOLD", hold)
	ended := make(chan doneMsg, 1)
	run := press(m, "v", "y")
	go func() { ended <- run().(doneMsg) }()
	for i := 0; len(calls()) == 0 && i < 200; i++ {
		time.Sleep(10 * time.Millisecond)
	}
	expect(t, calls, seniorCall)
	if len(m.busy) != 0 || !m.seniors["ticketing_app/export-csv"] {
		t.Fatalf("busy %v, senior %v", m.busy, m.seniors)
	}

	if cmd := press(m, "v"); cmd != nil || m.dlg.kind != dlgNone || !strings.Contains(m.status, "already running") {
		t.Errorf("a second review: dialog %d, status %q", m.dlg.kind, m.status)
	}
	finish(t, m, press(m, "m", "h", "i", "ctrl+s"))
	finish(t, m, press(m, "p", "y"))
	finish(t, m, press(m, "k", "y"))
	expect(t, calls, seniorCall, "ticketing_app|cobi say export-csv", "ticketing_app|cobi freeze export-csv", "ticketing_app|cobi kill export-csv")
	if !isQuit(press(m, "q")) {
		t.Error("q waits for the review")
	}

	if err := os.Remove(hold); err != nil {
		t.Fatal(err)
	}
	select {
	case done := <-ended:
		m.Update(done)
	case <-time.After(5 * time.Second):
		t.Fatal("the review did not end")
	}
	if m.statusErr || len(m.seniors) != 0 {
		t.Errorf("status %q, running %v", m.status, m.seniors)
	}
}

// A run that fails says so; cobi has sent its own notification.
func TestSeniorFailureIsShown(t *testing.T) {
	m, _ := testModel(t)
	t.Setenv("FAKE_SENIOR_FAIL", "1")
	finish(t, m, press(m, "v", "y"))
	if !m.statusErr || !strings.Contains(m.status, "senior ticketing_app/export-csv failed") || !strings.Contains(m.status, "cobi senior export-csv") || len(m.seniors) != 0 {
		t.Errorf("status %q (error %v), running %v", m.status, m.statusErr, m.seniors)
	}
}

// Nothing ties the review to this program: its own session (closing the terminal does not end it), and no pipe to us
// (cobi's next write after we quit would end it with SIGPIPE).
func TestDetachedRunsOnItsOwn(t *testing.T) {
	file := filepath.Join(t.TempDir(), "out")
	cmd := exec.Command("sh", "-c", `echo "$$ $(ps -o sid= -p $$) $(readlink /proc/$$/fd/1)" > "$1"`, "sh", file)
	if err := detached(cmd); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(file)
	fields := strings.Fields(string(data))
	if len(fields) != 3 || fields[0] != fields[1] || fields[2] != os.DevNull {
		t.Errorf("pid, session, stdout: %q", data)
	}
}

func TestNotAgreedInTheListAndThePanel(t *testing.T) {
	m, _ := testModel(t)
	tk := &m.tasks[0]
	if got := text(m); strings.Contains(got, "did not agree") {
		t.Errorf("a warning without the field:\n%s", got)
	}
	tk.State, tk.NotAgreed = "idle", true
	const warning = "⚠reviewerdidnotagree·vrunsthesenior"
	if list := paneText(m.tasksPane(46, 40)); !strings.Contains(list, warning) {
		t.Errorf("the list lacks the warning: %s", list)
	}
	if panel := paneText(m.panel(90, 30)); !strings.Contains(panel, warning) {
		t.Errorf("the panel lacks the warning: %s", panel)
	}
	tk.State = "working" // the field alone says nothing about a task that works
	if got := text(m); strings.Contains(got, "did not agree") {
		t.Errorf("a working task:\n%s", got)
	}
	tk.State, tk.NotAgreed = "idle", false
	if got := text(m); strings.Contains(got, "did not agree") {
		t.Errorf("an idle task with a Ship or no verdict:\n%s", got)
	}
}

func TestSeniorKeyIsListed(t *testing.T) {
	m, _ := testModel(t)
	press(m, "?")
	if got := text(m); !strings.Contains(got, "senior review of its commits now") {
		t.Errorf("help lacks the key:\n%s", got)
	}
	press(m, "esc")
	if got := text(m); !strings.Contains(got, "v senior") {
		t.Errorf("the key line lacks v:\n%s", got)
	}
}

// A cobi from before not_agreed says nothing; one with it, as written.
func TestNotAgreedInTheContract(t *testing.T) {
	s, err := parseSnapshot([]byte(`{"v":1,"tasks":[{"project":"p","id":"a"},{"project":"p","id":"b","not_agreed":true}]}`))
	if err != nil || s.Tasks[0].NotAgreed || !s.Tasks[1].NotAgreed {
		t.Errorf("%+v %v", s.Tasks, err)
	}
	data, err := os.ReadFile("../../tests/contract/ls.json")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), `"not_agreed":false`) {
		t.Error("the contract example lacks not_agreed")
	}
}
