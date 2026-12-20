package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
)

const testNow = 1797272000 // "now" in testdata/ls.json

func testModel(t *testing.T) (*model, func() []string) {
	t.Helper()
	c, calls := fake(t)
	t.Setenv("TMUX", "/tmp/tmux-1000/cobi,1,0")
	m := newModel(context.Background(), c, make(chan tea.Msg), fixture(t))
	m.now = func() time.Time { return time.Unix(testNow, 0) }
	m.since = testNow - 60
	m.Update(tea.WindowSizeMsg{Width: 120, Height: 36})
	return m, calls
}

func keyMsg(s string) tea.KeyPressMsg {
	codes := map[string]rune{"up": tea.KeyUp, "down": tea.KeyDown, "enter": tea.KeyEnter, "esc": tea.KeyEscape, "tab": tea.KeyTab}
	if c, ok := codes[s]; ok {
		return tea.KeyPressMsg{Code: c}
	}
	if rest, ok := strings.CutPrefix(s, "ctrl+"); ok {
		return tea.KeyPressMsg{Code: []rune(rest)[0], Mod: tea.ModCtrl}
	}
	return tea.KeyPressMsg{Code: []rune(s)[0], Text: s}
}

// press sends keys and returns the command of the last one.
func press(m *model, keys ...string) (cmd tea.Cmd) {
	for _, k := range keys {
		_, cmd = m.Update(keyMsg(k))
	}
	return cmd
}

// finish runs an action's command and gives its result to the model.
func finish(t *testing.T, m *model, cmd tea.Cmd) doneMsg {
	t.Helper()
	if cmd == nil {
		t.Fatalf("no command (status: %q)", m.status)
	}
	done, ok := cmd().(doneMsg)
	if !ok {
		t.Fatal("not an action")
	}
	m.Update(done)
	return done
}

func expect(t *testing.T, calls func() []string, want ...string) {
	t.Helper()
	if got := strings.Join(calls(), "\n"); got != strings.Join(want, "\n") {
		t.Errorf("calls:\n%s\nwant:\n%s", got, strings.Join(want, "\n"))
	}
}

func isQuit(cmd tea.Cmd) bool {
	if cmd == nil {
		return false
	}
	_, ok := cmd().(tea.QuitMsg)
	return ok
}

func TestSelection(t *testing.T) {
	m, _ := testModel(t)
	press(m, "up")
	if m.sel != 0 {
		t.Fatal("moved above the first task")
	}
	m.peeking = peek{}
	if cmd := press(m, "down"); m.selKey != "gnome-windows/small-info-on-icon" || cmd == nil {
		t.Fatalf("selected %q, peek %v", m.selKey, cmd != nil)
	}
	s := fixture(t)
	s.Tasks = append(s.Tasks[2:], s.Tasks[:2]...) // cobi lists them in another order now
	m.Update(listMsg{snap: s})
	if m.selKey != "gnome-windows/small-info-on-icon" || m.sel != 3 {
		t.Errorf("selection lost: %d %q", m.sel, m.selKey)
	}
	s.Tasks = s.Tasks[:1] // and it is gone
	m.Update(listMsg{snap: s})
	if t2, ok := m.selected(); !ok || m.selKey != t2.key() {
		t.Errorf("selection not on a task: %d %q", m.sel, m.selKey)
	}
	m.Update(listMsg{snap: snapshot{}})
	press(m, "down", "enter", "s", "k", "r", "m", "d", "o") // no task: nothing happens
	if m.dlg.kind != dlgNone {
		t.Error("a dialog without a task")
	}
}

func TestPeekOnlyOnTheLiveTab(t *testing.T) {
	m, calls := testModel(t)
	cmd := m.peekCmd()
	if m.peekCmd() != nil {
		t.Error("a second peek while one runs")
	}
	m.Update(cmd())
	if !strings.Contains(m.screen, "esc to interrupt") {
		t.Errorf("screen %q", m.screen)
	}
	press(m, "tab")
	if m.tab != tabActivity || m.peekCmd() != nil {
		t.Error("peek on the activity tab")
	}
	senior := press(m, "tab")
	if m.tab != tabSenior || senior == nil {
		t.Fatal("on senior: read at once")
	}
	m.Update(senior())
	if got := text(m); !strings.Contains(got, "◆ senior review  opus") || strings.Contains(got, "now running") {
		t.Errorf("senior tab:\n%s", got)
	}
	if cmd := press(m, "tab"); m.tab != tabLive || cmd == nil {
		t.Error("back on live: read at once")
	}
	expect(t, calls, "ticketing_app|cobi peek export-csv", "ticketing_app|cobi peek export-csv --senior")
	m.Update(peekMsg{key: "other/task", screen: "stale"})
	if m.screen == "stale" {
		t.Error("kept the screen of a task no longer selected")
	}
}

func TestEnter(t *testing.T) {
	m, calls := testModel(t)
	calls = callsWithoutDir(calls)
	finish(t, m, press(m, "enter"))
	expect(t, calls, "|tmux -L cobi select-window -t agents:3")
	press(m, "down", "down")
	if cmd := press(m, "enter"); cmd != nil || !strings.Contains(m.status, "no window") {
		t.Errorf("status %q", m.status)
	}
}

// callsWithoutDir drops the directory of the commands that have none of their own.
func callsWithoutDir(calls func() []string) func() []string {
	return func() []string {
		got := calls()
		for i, line := range got {
			dir, cmd, _ := strings.Cut(line, "|")
			if !strings.HasPrefix(cmd, "cobi ") {
				dir = ""
			}
			got[i] = dir + "|" + cmd
		}
		return got
	}
}

func TestStart(t *testing.T) {
	for keys, want := range map[string]string{
		"y":     "ticketing_app|cobi start export-csv --resume",
		"enter": "ticketing_app|cobi start export-csv --resume",
		"n":     "ticketing_app|cobi start export-csv",
	} {
		m, calls := testModel(t)
		press(m, "s")
		if m.dlg.kind != dlgStart {
			t.Fatal("no question")
		}
		finish(t, m, press(m, keys))
		expect(t, calls, want)
	}
	m, calls := testModel(t)
	if cmd := press(m, "s", "esc"); cmd != nil || m.dlg.kind != dlgNone {
		t.Error("esc did not cancel")
	}
	expect(t, calls)

	// Outside tmux cobi takes over the terminal.
	t.Setenv("TMUX", "")
	if cmd := press(m, "s", "y"); cmd == nil || m.busy["ticketing_app/export-csv"] != "start" {
		t.Error("not started")
	}
}

func TestKill(t *testing.T) {
	m, calls := testModel(t)
	for _, other := range []string{"n", "enter", "esc", "k"} {
		if cmd := press(m, "k", other); cmd != nil || m.dlg.kind != dlgNone {
			t.Errorf("%q confirmed a kill", other)
		}
	}
	expect(t, calls)
	finish(t, m, press(m, "k", "y"))
	expect(t, calls, "ticketing_app|cobi kill export-csv")
}

func TestSync(t *testing.T) {
	m, calls := testModel(t)
	for _, other := range []string{"n", "enter", "esc", "u"} {
		if cmd := press(m, "u", other); cmd != nil || m.dlg.kind != dlgNone {
			t.Errorf("%q confirmed a sync", other)
		}
	}
	expect(t, calls)
	finish(t, m, press(m, "u", "y"))
	expect(t, calls, "ticketing_app|cobi sync export-csv")
}

func TestRemoveOffersForceOnlyAfterARefusal(t *testing.T) {
	m, calls := testModel(t)
	if press(m, "r", "n") != nil {
		t.Fatal("n removed")
	}
	finish(t, m, press(m, "r", "y"))
	if m.dlg.kind != dlgForce || !strings.Contains(m.dlg.why, "not applied") || !strings.Contains(m.status, "not applied") {
		t.Fatalf("dialog %d, status %q", m.dlg.kind, m.status)
	}
	if cmd := press(m, "enter"); cmd != nil {
		t.Fatal("enter forced it")
	}
	finish(t, m, press(m, "r", "y"))
	finish(t, m, press(m, "y"))
	if m.dlg.kind != dlgNone || !strings.Contains(m.status, "removed") {
		t.Errorf("dialog %d, status %q", m.dlg.kind, m.status)
	}
	expect(t, calls,
		"ticketing_app|cobi rm export-csv",
		"ticketing_app|cobi rm export-csv",
		"ticketing_app|cobi rm export-csv --force")
}

func TestOpen(t *testing.T) {
	m, calls := testModel(t)
	calls = callsWithoutDir(calls)
	finish(t, m, press(m, "o"))
	expect(t, calls, "|tmux -L cobi list-windows -t agents -F #I #W",
		"|tmux -L cobi new-window -t agents -n ticketing_app/export-csv -c "+m.be.projects+"/ticketing_app -e COBI_PROJECTS="+
			m.be.projects+" "+m.be.cobi+" attach export-csv")
	press(m, "down", "down")
	finish(t, m, press(m, "o")) // gone: says to press s
	if !strings.Contains(m.status, "press s") {
		t.Errorf("status %q", m.status)
	}
}

func TestMessage(t *testing.T) {
	m, calls := testModel(t)
	stdin := os.Getenv("FAKE_STDIN")
	press(m, "m")
	if cmd := press(m, "ctrl+s"); cmd != nil || m.dlg.kind != dlgMessage {
		t.Fatal("sent an empty message")
	}
	// The keys of the list are text here.
	press(m, "q", "k", "r", "enter")
	m.Update(tea.PasteMsg{Content: "second $(line)"})
	if m.input.Value() != "qkr\nsecond $(line)" {
		t.Fatalf("input %q", m.input.Value())
	}
	press(m, "esc")
	press(m, "m")
	if m.input.Value() != "qkr\nsecond $(line)" {
		t.Fatal("the draft is lost")
	}
	finish(t, m, press(m, "ctrl+s"))
	expect(t, calls, "ticketing_app|cobi say export-csv")
	if got, _ := os.ReadFile(stdin); string(got) != "qkr\nsecond $(line)" {
		t.Errorf("stdin %q", got)
	}
	if len(m.drafts) != 0 {
		t.Error("a sent message stayed as a draft")
	}

	// A failed send keeps the text.
	press(m, "m", "x")
	m.be.cobi = "/bin/false"
	finish(t, m, press(m, "ctrl+s"))
	press(m, "m")
	if m.input.Value() != "x" || !m.statusErr {
		t.Errorf("input %q, status %q", m.input.Value(), m.status)
	}
}

func TestBadNamesAreNotActedOn(t *testing.T) {
	m, calls := testModel(t)
	s := fixture(t)
	s.Tasks[0].ID = "--force"
	m.Update(listMsg{snap: s})
	m.selectTask(0)
	for _, k := range []string{"enter", "o", "s", "m", "d", "k", "r", "u", "v"} {
		m.status = ""
		if cmd := press(m, k); cmd != nil || m.dlg.kind != dlgNone || !strings.Contains(m.status, "refusing") {
			t.Errorf("%q: dialog %d, status %q", k, m.dlg.kind, m.status)
		}
	}
	expect(t, calls)
}

func TestOneActionPerTaskAndQuit(t *testing.T) {
	m, _ := testModel(t)
	if !isQuit(press(m, "q")) || !isQuit(press(m, "ctrl+c")) {
		t.Fatal("does not quit")
	}
	first := press(m, "s", "y")
	if cmd := press(m, "s", "y"); cmd != nil || !strings.Contains(m.status, "still running") {
		t.Errorf("second start: status %q", m.status)
	}
	finish(t, m, press(m, "enter")) // going to the window is not an action
	if m.busy["ticketing_app/export-csv"] != "start" {
		t.Error("enter freed the task")
	}
	if isQuit(press(m, "q")) {
		t.Fatal("quit while starting, without a second q")
	}
	if !isQuit(press(m, "q")) {
		t.Fatal("the second q did not quit")
	}
	finish(t, m, first)
	if len(m.busy) != 0 {
		t.Error("still busy")
	}
}

func testEvent(t *testing.T, fields map[string]any) eventMsg {
	t.Helper()
	all := map[string]any{"v": 1, "ts": testNow, "task": "ticketing_app/export-csv"}
	for k, v := range fields {
		all[k] = v
	}
	data, err := json.Marshal(all)
	if err != nil {
		t.Fatal(err)
	}
	e, ok, err := parseEvent(data)
	if !ok || err != nil {
		t.Fatalf("bad test event %s", data)
	}
	return eventMsg{e}
}

func alert(t *testing.T, task, level, title string, ts int) eventMsg {
	return testEvent(t, map[string]any{"ts": ts, "task": task, "kind": "audit", "level": level, "title": title})
}

func TestAlertPopup(t *testing.T) {
	m, calls := testModel(t)
	const other = "gnome-windows/small-info-on-icon"
	m.Update(alert(t, other, "warning", "Slow", testNow))
	m.Update(alert(t, other, "high", "Old news", testNow-3600))
	if m.dlg.kind != dlgNone || len(m.hist.audit) != 2 {
		t.Fatal("popup for a warning or an old event")
	}

	// Waits while a message is typed: the k below is text.
	press(m, "m")
	m.Update(alert(t, other, "high", "Big write", testNow))
	m.Update(alert(t, other, "high", "Big write", testNow+1)) // a repeat
	press(m, "k")
	if m.dlg.kind != dlgMessage || m.input.Value() != "k" || len(m.alerts) != 1 {
		t.Fatalf("dialog %d, %d waiting", m.dlg.kind, len(m.alerts))
	}
	press(m, "esc")
	if m.dlg.kind != dlgAlert || m.dlg.alert.TS != testNow+1 {
		t.Fatalf("no popup: %d", m.dlg.kind)
	}
	press(m, "r", "q", "s", "enter") // not keys of the popup
	if m.dlg.kind != dlgAlert {
		t.Fatal("closed by another key")
	}
	press(m, "k") // kill: asks first, for the alert's task
	if m.dlg.kind != dlgKill || m.dlg.task.key() != other || m.selKey != other {
		t.Fatalf("dialog %d for %q", m.dlg.kind, m.dlg.task.key())
	}
	expect(t, calls)
	press(m, "n")

	m.Update(alert(t, other, "critical", "Leak", testNow+2))
	press(m, "m")
	if m.dlg.kind != dlgMessage || m.dlg.task.key() != other {
		t.Fatalf("dialog %d for %q", m.dlg.kind, m.dlg.task.key())
	}
	press(m, "esc")

	again := alert(t, other, "critical", "Leak again", testNow+3)
	m.Update(again)
	press(m, "esc")
	m.Update(streamMsg{errors.New("it ended")})
	m.Update(again) // the restarted stream sends it again
	if m.dlg.kind != dlgNone || len(m.hist.audit) != 6 || m.hist.audit[0].Title != "Leak again" {
		t.Errorf("dialog %d, %d in audit", m.dlg.kind, len(m.hist.audit))
	}

	m.Update(alert(t, "no/such-task", "high", "Ghost", testNow+4))
	if cmd := press(m, "k"); cmd != nil || m.dlg.kind != dlgNone || !strings.Contains(m.status, "no task") {
		t.Errorf("status %q", m.status)
	}
}

func TestTimelineAndRunning(t *testing.T) {
	m, _ := testModel(t)
	const key = "ticketing_app/export-csv"
	f, err := os.ReadFile("testdata/events.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	for range 2 { // the second time as if the stream restarted
		m.Update(streamMsg{errors.New("it ended")})
		_ = readLines(bytes.NewReader(f), func(line []byte) error {
			if e, ok, _ := parseEvent(line); ok {
				m.Update(eventMsg{e})
			}
			return nil
		})
	}
	got := m.hist.timeline[key]
	// state, Read (pre+post in one), Edit, audit, Bash
	if len(got) != 5 || !*got[1].OK || *got[2].OK || got[1].open || !got[4].open {
		t.Fatalf("timeline %+v", got)
	}
	if e, ok := m.hist.running(key); !ok || e.Tool != "Bash" {
		t.Errorf("running %+v %v", e, ok)
	}
	if spark := m.hist.spark(key, testNow); len([]rune(spark)) != 15 || !strings.Contains(spark, "█") {
		t.Errorf("sparkline %q", spark)
	}
	if spark := m.hist.spark(key, testNow+3600); spark != "" {
		t.Errorf("sparkline an hour later: %q", spark)
	}
	m.Update(testEvent(t, map[string]any{"kind": "state", "state": "idle"}))
	if _, ok := m.hist.running(key); ok {
		t.Error("still running after the agent went idle")
	}
}

// The real `cobi events`: whole seconds, so two calls can print the same line; a task's state,
// stamped now, comes before its old calls, and again with a new time after a restart.
func TestRepeatedLines(t *testing.T) {
	m, _ := testModel(t)
	const key = "ticketing_app/export-csv"
	state := func(ts int64, state string) eventMsg {
		return testEvent(t, map[string]any{"ts": ts, "kind": "state", "state": state})
	}
	call := func(phase string) eventMsg {
		return testEvent(t, map[string]any{"kind": "activity", "phase": phase, "tool": "Grep", "summary": ""})
	}
	for run := range int64(2) {
		m.Update(state(testNow+5+run, "working"))
		for _, phase := range []string{"pre", "pre", "post", "post"} {
			m.Update(call(phase))
		}
		// both calls, then the state: by time
		if got := m.hist.timeline[key]; len(got) != 3 || got[0].open || got[1].open || got[2].Kind != "state" {
			t.Fatalf("run %d: timeline %+v", run, got)
		}
		m.Update(streamMsg{errors.New("it ended")})
	}
	m.Update(state(testNow-1, "stopped"))
	m.Update(testEvent(t, map[string]any{"kind": "activity", "phase": "pre", "tool": "Bash", "summary": "lost"}))
	if _, ok := m.hist.running(key); ok {
		t.Error("an old call of a stopped task shows as running")
	}
	before := len(m.hist.timeline[key])
	for _, phase := range []string{"pre", "post"} {
		m.Update(testEvent(t, map[string]any{"kind": "activity", "phase": phase, "tool": "Bash", "summary": "done"}))
	}
	if got := m.hist.timeline[key]; len(got) != before+1 {
		t.Errorf("a finished call of a stopped task: %d rows, want one: %+v", len(got)-before, got)
	}
}

func TestOtherVersionWhileRunning(t *testing.T) {
	m, _ := testModel(t)
	_, cmd := m.Update(listMsg{err: versionError{"2"}})
	if !isQuit(cmd) || m.fatal == nil {
		t.Error("did not stop")
	}
}

func TestListErrorShowsUntilItWorks(t *testing.T) {
	m, _ := testModel(t)
	m.Update(listMsg{err: os.ErrDeadlineExceeded})
	if !m.statusErr || m.status == "" || len(m.tasks) != 4 {
		t.Fatalf("status %q, %d tasks", m.status, len(m.tasks))
	}
	m.Update(listMsg{snap: fixture(t)})
	if m.status != "" {
		t.Errorf("status %q", m.status)
	}
}

func TestPagerAndForeground(t *testing.T) {
	m, calls := testModel(t)
	deltaName = "no-such-delta"
	defer func() { deltaName = "delta" }()
	p, err := m.diffPager(m.tasks[0])
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	p.SetStdout(&out)
	p.SetStderr(&out)
	if err := p.Run(); err != nil || !strings.Contains(out.String(), "not applied yet") {
		t.Errorf("%q %v", out.String(), err)
	}
	// The fakes run side by side, so their order in the log is not fixed.
	got := strings.Join(calls(), "\n")
	if !strings.Contains(got, "ticketing_app|cobi diff export-csv --color") || !strings.Contains(got, "|less -R") {
		t.Errorf("calls %q", got)
	}

	// With delta on PATH it is the pager, and the diff comes without git's colors.
	deltaName = "fake-delta"
	if err := os.Symlink(m.be.cobi, filepath.Join(filepath.Dir(m.be.cobi), deltaName)); err != nil {
		t.Fatal(err)
	}
	if p, err = m.diffPager(m.tasks[0]); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	p.SetStdout(&out)
	if err := p.Run(); err != nil || !strings.Contains(out.String(), "not applied yet") {
		t.Errorf("%q %v", out.String(), err)
	}
	if got := calls(); !slices.Contains(got, "ticketing_app|cobi diff export-csv") || !strings.Contains(strings.Join(got, "\n"), "|fake-delta --paging=always") {
		t.Errorf("calls %q", got)
	}

	out.Reset()
	rm, _ := m.be.command(m.tasks[0], "rm")
	f := foreground{rm}
	f.SetStdin(strings.NewReader("\n"))
	f.SetStdout(&out)
	f.SetStderr(&out)
	if err := f.Run(); err == nil || !strings.Contains(out.String(), "press Enter") {
		t.Errorf("%q %v", out.String(), err)
	}
}

// listed gives the model a new task list in which the tasks named in running have a senior review.
func listed(t *testing.T, m *model, running ...string) {
	t.Helper()
	s := fixture(t)
	for i := range s.Tasks {
		s.Tasks[i].SeniorRunning = slices.Contains(running, s.Tasks[i].ID)
	}
	m.Update(listMsg{snap: s})
}

func TestSeniorTabFollowsTheSelectedTask(t *testing.T) {
	m, _ := testModel(t)
	const first, second = "export-csv", "small-info-on-icon"
	now := time.Unix(testNow, 0)
	m.now = func() time.Time { return now }
	after := func(d time.Duration) {
		now = now.Add(d)
		m.Update(tickMsg(now))
	}
	onTab := func(want tab, when string) {
		t.Helper()
		if m.tab != want {
			t.Fatalf("%s: tab %d, want %d", when, m.tab, want)
		}
	}

	listed(t, m, second)
	onTab(tabLive, "a review of another task")
	if m.sel != 0 {
		t.Fatal("the selection moved")
	}

	listed(t, m, first, second)
	onTab(tabSenior, "a review of the selected task")
	after(time.Minute)
	onTab(tabSenior, "while it runs")
	listed(t, m)
	after(4 * time.Second)
	onTab(tabSenior, "4 s after the end")
	after(time.Second)
	onTab(tabLive, "5 s after the end")

	// Another run within the 5 s: stay, and count again from its end.
	listed(t, m, first)
	listed(t, m)
	after(3 * time.Second)
	listed(t, m, first)
	after(time.Minute)
	onTab(tabSenior, "a second run")
	listed(t, m)
	after(5 * time.Second)
	onTab(tabLive, "after the second run")

	for name, keys := range map[string][]string{
		"the tab was changed":  {"tab", "tab", "tab"},
		"the task was changed": {"down", "up"},
	} {
		for _, during := range []bool{true, false} { // during the run, or in the 5 s after it
			listed(t, m, first)
			if during {
				press(m, keys...)
			}
			listed(t, m)
			if !during {
				press(m, keys...)
			}
			after(time.Minute)
			onTab(tabSenior, name)
			press(m, "tab") // back to live
			onTab(tabLive, name)
		}
	}

	// On the senior tab by hand: no switch, so no return.
	press(m, "tab", "tab")
	listed(t, m, first)
	listed(t, m)
	after(time.Minute)
	onTab(tabSenior, "opened by hand")

	// Selecting a task whose review already runs shows nothing by itself.
	press(m, "tab")
	listed(t, m, second)
	press(m, "down")
	listed(t, m, second)
	onTab(tabLive, "a review that was already running")
}
