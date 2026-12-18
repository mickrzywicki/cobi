package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// gotUse gives the model one read of cobi top --json.
func gotUse(t *testing.T, m *model) {
	t.Helper()
	cmd := m.topCmd()
	if cmd == nil {
		t.Fatal("no read started")
	}
	msg, ok := cmd().(topMsg)
	if !ok || msg.err != nil || len(msg.use) != 2 {
		t.Fatalf("%+v", msg)
	}
	m.Update(msg)
}

func TestParseTopKeepsOnlyPlainNumbers(t *testing.T) {
	good := `{"v":1,"project":"p","id":"a","cpu":1.5,"mem_mb":10,"mem_limit_mb":100,"disk_r":0,"disk_w":0,"net_rx":0,"net_tx":0}`
	data := strings.Join([]string{
		good,
		`{"v":1,"project":"p","id":"b","cpu":"1","mem_mb":10,"mem_limit_mb":100,"disk_r":0,"disk_w":0,"net_rx":0,"net_tx":0}`,
		`{"v":1,"project":"p","id":"c","cpu":-1,"mem_mb":10,"mem_limit_mb":100,"disk_r":0,"disk_w":0,"net_rx":0,"net_tx":0}`,
		`{"v":1,"project":"p","id":"d","cpu":1e999,"mem_mb":10,"mem_limit_mb":100,"disk_r":0,"disk_w":0,"net_rx":0,"net_tx":0}`,
		`{"v":2,"project":"p","id":"e","cpu":1,"mem_mb":10,"mem_limit_mb":100,"disk_r":0,"disk_w":0,"net_rx":0,"net_tx":0}`,
		`{"v":1,"project":"../x","id":"f","cpu":1,"mem_mb":10,"mem_limit_mb":100,"disk_r":0,"disk_w":0,"net_rx":0,"net_tx":0}`,
		`not json`, ``,
	}, "\n")
	got := parseTop([]byte(data))
	if len(got) != 1 || got["p/a"].CPU != 1.5 || got["p/a"].MemLimitMB != 100 {
		t.Errorf("%+v", got)
	}
}

// The output of the real command: ./test.sh checks that tests/contract/top.jsonl is what lib/api.sh prints.
func TestTopContractWithCobi(t *testing.T) {
	data, err := os.ReadFile("../../tests/contract/top.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	got := parseTop(data)
	if u, ok := got["proj/login-fix"]; len(got) != 2 || !ok || u.CPU != 140.5 || u.MemMB != 2100.25 || u.MemLimitMB != 8192 || u.DiskW != 1.5 || u.NetRx != 0.25 || u.NetTx != 0.125 {
		t.Errorf("%+v", got)
	}
}

func TestBarAndListField(t *testing.T) {
	m, calls := testModel(t)
	if got := text(m); strings.Contains(got, "cpu ") {
		t.Errorf("a bar before any read:\n%s", got)
	}
	m.Update(m.peekCmd()())
	gotUse(t, m)
	if got := strings.Join(calls(), "\n"); !strings.HasPrefix(got, "ticketing_app|cobi peek export-csv\n") || !strings.HasSuffix(got, "|cobi top --json") {
		t.Errorf("calls %q", got)
	}
	got := text(m)
	for _, want := range []string{
		"cpu 140%  mem 2.1G/8G  disk r 3 w 40 MB/s  net 0.1 MB/s", // under the live pane, no sparkline from one sample
		"cpu 140%", "cpu 0%", // the list
	} {
		if !strings.Contains(got, want) {
			t.Errorf("screen lacks %q:\n%s", want, got)
		}
	}
	if f := m.usageField(m.tasks[1].key()); f != "cpu 0% 512M" {
		t.Errorf("list field %q", f)
	}
	// Other tabs and a task that has no numbers show none.
	press(m, "tab")
	if got := text(m); strings.Contains(got, "disk r") {
		t.Errorf("the bar is on another tab:\n%s", got)
	}
	press(m, "tab", "tab", "down", "down", "down")
	if got := text(m); strings.Contains(got, "disk r") {
		t.Errorf("the bar of a task with no container:\n%s", got)
	}
}

func TestBarLeavesOutWhatDoesNotFit(t *testing.T) {
	m, _ := testModel(t)
	gotUse(t, m)
	key := m.tasks[0].key()
	for _, c := range []struct {
		w    int
		want string
	}{
		{80, "cpu 140% mem 2.1G/8G disk r 3 w 40 MB/s net 0.1 MB/s"},
		{50, "cpu 140% mem 2.1G/8G disk r 3 w 40 MB/s"},
		{30, "cpu 140% mem 2.1G/8G"},
		{12, "cpu 140%"},
		{5, "cpu …"},
	} {
		got := sgr.ReplaceAllString(m.resourceBar(key, c.w), "")
		if strings.Join(strings.Fields(got), " ") != c.want {
			t.Errorf("width %d: %q, want %q", c.w, got, c.want)
		}
	}
}

func TestSparkline(t *testing.T) {
	for _, c := range []struct {
		in   []float64
		want string
	}{
		{[]float64{0, 50, 100}, "▁▅█"},
		{[]float64{50, 200}, "▃█"}, // above 100% the largest sample is the top
		{[]float64{1, 1, 1}, "▁▁▁"},
		{nil, ""},
	} {
		if got := sparkline(c.in); got != c.want {
			t.Errorf("%v: %q, want %q", c.in, got, c.want)
		}
	}
}

func TestCPUHistoryKeepsTheLastSamples(t *testing.T) {
	m, _ := testModel(t)
	key := m.tasks[0].key()
	for i := range 25 {
		m.gotTop(topMsg{use: map[string]usage{key: {Project: m.tasks[0].Project, ID: m.tasks[0].ID, CPU: float64(i)}, "gone/task": {CPU: 1}}})
	}
	got := m.cpu[key]
	if len(got) != cpuSamples || got[0] != 5 || got[len(got)-1] != 24 {
		t.Errorf("%v", got)
	}
	m.gotTop(topMsg{use: map[string]usage{"gone/task": {CPU: 1}}})
	if _, ok := m.cpu[key]; ok {
		t.Error("the history of a container that no longer runs stays")
	}
	gotUse(t, m)
	gotUse(t, m)
	if bar := sgr.ReplaceAllString(m.resourceBar(key, 80), ""); !strings.HasPrefix(bar, "cpu 140% ██  mem") {
		t.Errorf("%q", bar)
	}
}

// One read at a time: a slow coi top must not make them pile up.
func TestTopReadsDoNotOverlap(t *testing.T) {
	m, calls := testModel(t)
	first := m.topCmd()
	if first == nil || m.topCmd() != nil {
		t.Fatal("a second read started while the first was on its way")
	}
	m.ticks = topEvery - 1
	m.Update(tickMsg{})
	if !m.topping {
		t.Error("no read at the tick")
	}
	m.Update(first())
	if m.topping {
		t.Error("the read is over")
	}
	if m.topCmd() == nil {
		t.Error("no new read after the last one ended")
	}
	if got := calls(); len(got) != 1 || !strings.HasSuffix(got[0], "|cobi top --json") {
		t.Errorf("calls %q", got)
	}

	// Not at every tick: one in topEvery.
	m, _ = testModel(t)
	for range topEvery - 1 {
		m.Update(tickMsg{})
		if m.topping {
			t.Fatal("a read at a tick that is not the fifth")
		}
	}
	m.Update(tickMsg{})
	if !m.topping {
		t.Error("no read at the fifth tick")
	}
}

// A failing coi top shows nothing new and says nothing; the numbers go away when they are old.
func TestTopFailureIsQuiet(t *testing.T) {
	m, _ := testModel(t)
	now := time.Unix(testNow, 0)
	m.now = func() time.Time { return now }
	gotUse(t, m)
	t.Setenv("FAKE_TOP_FAIL", "1")
	cmd := m.topCmd()
	msg := cmd().(topMsg)
	if msg.err == nil {
		t.Fatal("no error")
	}
	m.Update(msg)
	if m.status != "" || m.topping {
		t.Errorf("status %q, topping %v", m.status, m.topping)
	}
	if _, ok := m.usageOf(m.tasks[0].key()); !ok {
		t.Error("the numbers went at the first failure")
	}
	now = now.Add(topFresh + time.Second)
	if _, ok := m.usageOf(m.tasks[0].key()); ok || strings.Contains(text(m), "disk r") || strings.Contains(text(m), "cpu 140%") {
		t.Error("old numbers are still shown")
	}
}

func TestTopKey(t *testing.T) {
	m, calls := testModel(t)
	if cmd := press(m, "t"); cmd == nil || m.status != "" {
		t.Errorf("no pager (status %q)", m.status)
	}
	p, err := m.be.command(m.tasks[0], "top")
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	pg := newPager(p)
	pg.SetStdout(&out)
	if err := pg.Run(); err != nil || !strings.Contains(out.String(), "CPU%") {
		t.Errorf("%q %v", out.String(), err)
	}
	got := strings.Join(calls(), "\n")
	if !strings.Contains(got, "ticketing_app|cobi top export-csv") || !strings.Contains(got, "|less -R") {
		t.Errorf("calls %q", got)
	}
	// A task with no container: said, not run.
	press(m, "down", "down", "down")
	if cmd := press(m, "t"); cmd != nil || !m.statusErr || !strings.Contains(m.status, "no container") {
		t.Errorf("%q", m.status)
	}
}

func TestFreezeAndResume(t *testing.T) {
	m, calls := testModel(t)
	for _, other := range []string{"n", "enter", "esc", "p"} {
		if cmd := press(m, "p", other); cmd != nil || m.dlg.kind != dlgNone {
			t.Errorf("%q confirmed a freeze", other)
		}
	}
	expect(t, calls)
	if press(m, "p"); m.dlg.kind != dlgFreeze || !strings.Contains(text(m), "Its processes stop at once") {
		t.Errorf("dialog %v:\n%s", m.dlg.kind, text(m))
	}
	press(m, "esc")
	finish(t, m, press(m, "p", "y"))
	expect(t, calls, "ticketing_app|cobi freeze export-csv")

	// Frozen by you: p resumes it.
	m.tasks[0].State, m.tasks[0].ContainerStatus, m.tasks[0].FrozenByUser = "frozen", "FROZEN", true
	if got := text(m); !strings.Contains(got, "■ export-csv") || !strings.Contains(got, "frozen by you") {
		t.Errorf("a frozen task does not read frozen:\n%s", got)
	}
	press(m, "p")
	if m.dlg.kind != dlgUnfreeze || strings.Contains(text(m), "not frozen by you") {
		t.Errorf("dialog %v:\n%s", m.dlg.kind, text(m))
	}
	finish(t, m, press(m, "y"))
	expect(t, calls, "ticketing_app|cobi freeze export-csv", "ticketing_app|cobi unfreeze export-csv")

	// Frozen by coi's monitoring: the dialog says so before it resumes.
	m.tasks[0].FrozenByUser = false
	press(m, "p")
	if got := text(m); !strings.Contains(got, "not frozen by you") || !strings.Contains(got, "audit") {
		t.Errorf("no warning:\n%s", got)
	}
	press(m, "esc")

	// Nothing to freeze without a container.
	press(m, "down", "down", "down")
	if cmd := press(m, "p"); cmd != nil || m.dlg.kind != dlgNone || !m.statusErr {
		t.Errorf("dialog %v, status %q", m.dlg.kind, m.status)
	}
}

func TestFreezeKeysAreListed(t *testing.T) {
	m, _ := testModel(t)
	press(m, "?")
	got := text(m)
	for _, want := range []string{"processes in its container", "freeze its container, or resume it"} {
		if !strings.Contains(got, want) {
			t.Errorf("help lacks %q", want)
		}
	}
	press(m, "x")
	if got := text(m); !strings.Contains(got, "t top") || !strings.Contains(got, "p freeze") {
		t.Errorf("the key line lacks t and p:\n%s", got)
	}
}

func TestFakeTopFileIsUsed(t *testing.T) {
	m, _ := testModel(t)
	file := filepath.Join(t.TempDir(), "top")
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_TOP", file) // coi said nothing at all: no containers, no error
	msg := m.topCmd()().(topMsg)
	if msg.err != nil || len(msg.use) != 0 {
		t.Errorf("%+v", msg)
	}
}
