package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
)

// fake sets up a client on testdata/fakecobi, with the fixture projects and fake tmux, coi and less
// on PATH. calls returns what was run, "project|name args" per line.
func fake(t *testing.T) (c *client, calls func() []string) {
	t.Helper()
	script, err := filepath.Abs("testdata/fakecobi")
	if err != nil {
		t.Fatal(err)
	}
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	bin, projects, log := filepath.Join(dir, "bin"), filepath.Join(dir, "workspace"), filepath.Join(dir, "log")
	for _, p := range []string{bin, projects + "/ticketing_app", projects + "/gnome-windows", projects + "/esp-idf-x"} {
		if err := os.MkdirAll(p, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"cobi", "tmux", "coi", "less"} {
		if err := os.Symlink(script, filepath.Join(bin, name)); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", bin+":"+os.Getenv("PATH"))
	t.Setenv("COBI_BIN", filepath.Join(bin, "cobi"))
	t.Setenv("COBI_PROJECTS", projects)
	t.Setenv("FAKE_LOG", log)
	t.Setenv("FAKE_STDIN", filepath.Join(dir, "stdin"))
	t.Setenv("FAKE_WINDOWS", "")
	for _, name := range []string{"COBI_STATE", "COI_CONTAINER_PREFIX"} {
		t.Setenv(name, "") // restored after the test
		os.Unsetenv(name)
	}
	c, err = newClient()
	if err != nil {
		t.Fatal(err)
	}
	return c, func() []string {
		data, _ := os.ReadFile(log)
		var lines []string
		for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
			if pwd, cmd, ok := strings.Cut(line, "|"); ok {
				lines = append(lines, strings.TrimPrefix(pwd, projects+"/")+"|"+cmd)
			}
		}
		return lines
	}
}

func fixture(t *testing.T) snapshot {
	t.Helper()
	data, err := os.ReadFile("testdata/ls.json")
	if err != nil {
		t.Fatal(err)
	}
	s, err := parseSnapshot(data)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestList(t *testing.T) {
	c, _ := fake(t)
	s, err := c.list(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(s.Tasks) != 4 || s.Limits == nil || s.Limits.H != 58 || s.Limits.D != 31.5 || *s.Limits.HR != 1797276320 {
		t.Fatalf("got %+v", s)
	}
	if c := s.Tasks[0].Conflicts; c == nil || len(c.Main) != 1 || len(c.Tasks) != 1 || c.Tasks[0].ID != "small-info-on-icon" || len(c.Tasks[0].Files) != 2 || s.Tasks[1].Conflicts != nil {
		t.Errorf("conflicts: %+v %+v", c, s.Tasks[1].Conflicts)
	}
	a, gone, stopped := s.Tasks[0], s.Tasks[2], s.Tasks[3]
	if a.key() != "ticketing_app/export-csv" || *a.BeatMin != 2 || *a.Window != 3 || !a.Verdict.Ship || a.Reviews != 3 || a.SeniorRuns != 1 {
		t.Errorf("first task: %+v", a)
	}
	if gone.Window != nil || gone.Verdict != nil || stopped.BeatMin != nil {
		t.Errorf("nulls: %+v %+v", gone, stopped)
	}
}

func TestOtherContractVersionRefused(t *testing.T) {
	for _, data := range []string{`{"v":2,"tasks":[]}`, `{"v":"1","tasks":[]}`, `{"tasks":[]}`, `{"v":null}`} {
		var version versionError
		if _, err := parseSnapshot([]byte(data)); !errors.As(err, &version) {
			t.Errorf("%s: %v, want a version error", data, err)
		}
	}
	if _, err := parseSnapshot([]byte("TASK BRANCH STATE")); err == nil {
		t.Error("a table is not a snapshot")
	}
	c, _ := fake(t)
	newer := filepath.Join(t.TempDir(), "ls.json")
	if err := os.WriteFile(newer, []byte(`{"v":2}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_LS", newer)
	if _, err := c.list(context.Background()); err == nil || !strings.Contains(err.Error(), "contract version") {
		t.Errorf("got %v", err)
	}
}

func TestPeekRunsInTheProject(t *testing.T) {
	c, calls := fake(t)
	out, err := c.peek(context.Background(), fixture(t).Tasks[0])
	if err != nil || !strings.Contains(out, "esc to interrupt") {
		t.Fatalf("%q %v", out, err)
	}
	if got := calls(); len(got) != 1 || got[0] != "ticketing_app|cobi peek export-csv" {
		t.Errorf("calls: %q", got)
	}
}

func TestBadNamesRefused(t *testing.T) {
	c, calls := fake(t)
	good := fixture(t).Tasks[0]
	for name, change := range map[string]func(*task){
		"option as id":         func(x *task) { x.ID = "--force" },
		"shell in id":          func(x *task) { x.ID = "a;rm" },
		"long id":              func(x *task) { x.ID = strings.Repeat("a", 32) },
		"parent as project":    func(x *task) { x.Project = ".." },
		"path in project":      func(x *task) { x.Project = "a/b" },
		"newline after the id": func(x *task) { x.ID = "a\n" },
	} {
		bad := good
		change(&bad)
		if _, err := c.command(bad, "start"); err == nil {
			t.Errorf("%s: command accepted", name)
		}
		if _, err := c.peek(context.Background(), bad); err == nil {
			t.Errorf("%s: peek accepted", name)
		}
		if _, err := c.openWindow(bad); err == nil {
			t.Errorf("%s: open accepted", name)
		}
	}
	if got := calls(); len(got) != 0 {
		t.Errorf("something ran: %q", got)
	}
}

func TestOpenWindow(t *testing.T) {
	c, calls := fake(t)
	tasks := fixture(t).Tasks
	running, gone := tasks[0], tasks[2]

	t.Setenv("COBI_STATE", "/data/cobi state")
	if _, err := c.openWindow(running); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_WINDOWS", "7 "+running.key())
	if _, err := c.openWindow(running); err != nil {
		t.Fatal(err)
	}
	if _, err := c.openWindow(gone); err == nil || !strings.Contains(err.Error(), "press s") {
		t.Errorf("gone: %v", err)
	}
	var got []string
	for _, line := range calls() {
		_, cmd, _ := strings.Cut(line, "|")
		got = append(got, cmd)
	}
	list := "tmux -L cobi list-windows -t agents -F #I #W"
	want := []string{
		list,
		fmt.Sprintf("tmux -L cobi new-window -t agents -n ticketing_app/export-csv -c %s/ticketing_app -e COBI_PROJECTS=%s -e COBI_STATE=/data/cobi state %s attach export-csv",
			c.projects, c.projects, c.cobi),
		list,
		"tmux -L cobi select-window -t agents:7",
		list,
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("calls:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

func TestParseEvents(t *testing.T) {
	f, err := os.Open("testdata/events.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	var kinds []string
	err = readLines(f, func(line []byte) error {
		e, ok, err := parseEvent(line)
		if ok {
			kinds = append(kinds, e.Kind+e.Phase)
		}
		return err
	})
	// The malformed, unknown, version-less and badly named lines are not there.
	want := "state activitypre activitypost activitypre activitypost audit activitypre"
	if got := strings.Join(kinds, " "); got != want {
		t.Errorf("got %q, want %q (%v)", got, want, err)
	}
	var version versionError
	if _, _, err := parseEvent([]byte(`{"v":2,"ts":1,"task":"a/b","kind":"state"}`)); !errors.As(err, &version) {
		t.Errorf("version 2: %v", err)
	}
}

func TestOverlongLineSkipped(t *testing.T) {
	in := "a\n" + strings.Repeat("x", 3*maxLine) + "\nb\n\nc"
	var got []string
	_ = readLines(strings.NewReader(in), func(line []byte) error {
		got = append(got, string(line))
		return nil
	})
	if strings.Join(got, ",") != "a,b,c" {
		t.Errorf("got %d lines", len(got))
	}
}

func next(t *testing.T, ch <-chan tea.Msg) tea.Msg {
	t.Helper()
	select {
	case m := <-ch:
		return m
	case <-time.After(10 * time.Second):
		t.Fatal("no message")
		return nil
	}
}

func TestStreamRestarts(t *testing.T) {
	c, _ := fake(t)
	ctx, cancel := context.WithCancel(context.Background())
	ch := make(chan tea.Msg, 100)
	done := make(chan struct{})
	go func() { c.streamEvents(ctx, ch); close(done) }()
	for _, want := range []int{7, 7} { // the fake ends after the fixture, so it comes again
		events := 0
		for {
			m := next(t, ch)
			if _, ok := m.(eventMsg); ok {
				events++
				continue
			}
			if s, ok := m.(streamMsg); !ok || s.err == nil {
				t.Fatalf("got %#v", m)
			}
			break
		}
		if events != want {
			t.Fatalf("%d events, want %d", events, want)
		}
	}
	cancel()
	<-done
}

func TestStreamEndsItsChildren(t *testing.T) {
	c, _ := fake(t)
	pidFile := filepath.Join(t.TempDir(), "pid")
	t.Setenv("FAKE_HOLD", "60")
	t.Setenv("FAKE_PID", pidFile)
	ctx, cancel := context.WithCancel(context.Background())
	ch := make(chan tea.Msg, 100)
	done := make(chan struct{})
	go func() { c.streamEvents(ctx, ch); close(done) }()
	next(t, ch)
	var pid int
	for i := 0; pid == 0 && i < 500; i++ {
		data, _ := os.ReadFile(pidFile)
		pid, _ = strconv.Atoi(strings.TrimSpace(string(data)))
		time.Sleep(10 * time.Millisecond)
	}
	if pid == 0 {
		t.Fatal("the fake did not start its child")
	}
	cancel()
	<-done
	for i := 0; i < 500; i++ {
		// Gone, or a zombie nobody has collected yet.
		stat, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/stat")
		if err != nil || strings.Contains(string(stat), ") Z ") {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	_ = syscall.Kill(pid, syscall.SIGKILL)
	t.Error("the child of cobi events is still running")
}

func TestStreamRefusesOtherVersion(t *testing.T) {
	c, _ := fake(t)
	newer := filepath.Join(t.TempDir(), "events.jsonl")
	if err := os.WriteFile(newer, []byte(`{"v":2,"ts":1,"task":"a/b","kind":"state"}`+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_EVENTS", newer)
	ch := make(chan tea.Msg, 10)
	c.streamEvents(context.Background(), ch) // returns by itself
	if _, ok := next(t, ch).(fatalMsg); !ok {
		t.Error("no fatal message")
	}
}

// The output of the real commands: ./test.sh checks that tests/contract/ is what lib/api.sh prints.
func TestContractWithCobi(t *testing.T) {
	data, err := os.ReadFile("../../tests/contract/ls.json")
	if err != nil {
		t.Fatal(err)
	}
	s, err := parseSnapshot(data)
	if err != nil || s.Now == 0 || len(s.Tasks) != 4 {
		t.Fatalf("%+v %v", s, err)
	}
	for _, task := range s.Tasks {
		if err := task.check(); err != nil || task.Branch == "" || task.State == "" {
			t.Errorf("task %+v: %v", task, err)
		}
	}
	if c := s.Tasks[0].Conflicts; c == nil || len(c.Main) != 1 || c.Main[0] != "src/export.py" || len(c.Tasks) != 1 || c.Tasks[0].ID != "docs" || s.Tasks[1].Conflicts != nil {
		t.Errorf("conflicts %+v", c)
	}
	docs, login, old := s.Tasks[1], s.Tasks[2], s.Tasks[3]
	if docs.Verdict == nil || !docs.Verdict.Ship || docs.Verdict.SHA == "" || login.Window == nil ||
		login.BeatMin == nil || login.ContainerStatus != "RUNNING" || old.BeatMin != nil {
		t.Errorf("tasks %+v", s.Tasks)
	}
	if l := s.Limits; l == nil || l.H != 42.3 || l.D != 95 || l.HR == nil || l.TS == 0 {
		t.Errorf("limits %+v", l)
	}

	data, err = os.ReadFile("../../tests/contract/events.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	kinds := map[string]int{}
	for _, line := range bytes.Split(bytes.TrimSpace(data), []byte("\n")) {
		e, ok, err := parseEvent(line)
		filled := map[string]bool{
			"state":    e.State != "",
			"activity": e.Phase != "" && e.Tool != "",
			"audit":    e.Level != "" && e.Title != "" && e.Description != "" && len(e.Suspects) > 0,
		}[e.Kind]
		if !ok || err != nil || !filled {
			t.Errorf("event %s: %v %v", line, ok, err)
		}
		kinds[e.Kind]++
	}
	if len(kinds) != 3 {
		t.Errorf("kinds %v", kinds)
	}
}

// A cobi from before the counts: they are 0.
func TestSnapshotWithoutCounts(t *testing.T) {
	s, err := parseSnapshot([]byte(`{"v":1,"tasks":[{"project":"p","id":"a","senior_rounds":2}]}`))
	if err != nil || len(s.Tasks) != 1 || s.Tasks[0].Reviews != 0 || s.Tasks[0].SeniorRuns != 0 {
		t.Errorf("%+v %v", s.Tasks, err)
	}
}

// An action has no terminal: git or ssh asking for a password would draw over the screen.
func TestActionsHaveNoTerminal(t *testing.T) {
	out, err := output(exec.Command("sh", "-c", `echo "$$ $(ps -o sid= -p $$)"`))
	var pid, sid int
	if _, serr := fmt.Sscan(out, &pid, &sid); err != nil || serr != nil || pid != sid {
		t.Errorf("not a session of its own: %q %v %v", out, err, serr)
	}
}

// The tester's result is in ls --json, from the same files that test.sh checks.
func TestTestFieldsInTheContract(t *testing.T) {
	data, err := os.ReadFile("../../tests/contract/ls.json")
	if err != nil {
		t.Fatal(err)
	}
	s, err := parseSnapshot(data)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]string{}
	for _, task := range s.Tasks {
		got[task.ID] = task.Test
		if task.ID == "docs" && task.TesterRuns != 2 {
			t.Errorf("docs: tester_runs %d, want 2", task.TesterRuns)
		}
		if (task.Test == "none") != (task.TestSHA == "") {
			t.Errorf("%s: test %q, sha %q", task.ID, task.Test, task.TestSHA)
		}
	}
	want := map[string]string{"api": "running", "docs": "pass", "login-fix": "none", "old": "none"}
	if len(got) != len(want) {
		t.Fatalf("tasks %v", got)
	}
	for id, test := range want {
		if got[id] != test {
			t.Errorf("%s: test %q, want %q", id, got[id], test)
		}
	}
}

// A cobi from before the tester: no result.
func TestSnapshotWithoutTest(t *testing.T) {
	s, err := parseSnapshot([]byte(`{"v":1,"tasks":[{"project":"p","id":"a"}]}`))
	if err != nil || s.Tasks[0].Test != "" || s.Tasks[0].TestSHA != "" || testText(s.Tasks[0]) != "" {
		t.Errorf("%+v %v", s.Tasks, err)
	}
}
