package main

import (
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"strings"
	"testing"
	"unicode"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

var sgr = regexp.MustCompile("\x1b\\[[0-9;:]*m")

func text(m *model) string { return sgr.ReplaceAllString(m.render(), "") }

// screens calls f with the model showing every tab and every dialog.
func screens(t *testing.T, m *model, f func(name string)) {
	t.Helper()
	for _, tb := range []tab{tabLive, tabActivity, tabSenior} {
		m.tab, m.dlg = tb, dialog{}
		f(fmt.Sprint("tab ", tb))
	}
	m.tab = tabLive
	task, _ := m.selected()
	for _, k := range []dialogKind{dlgHelp, dlgStart, dlgKill, dlgSync, dlgRemove, dlgForce, dlgMessage, dlgAlert, dlgFreeze, dlgUnfreeze} {
		m.dlg = dialog{kind: k, task: task, why: strings.Repeat("why it failed\n", 30)}
		if len(m.hist.audit) > 0 {
			m.dlg.alert = m.hist.audit[0]
			m.dlg.why += m.hist.audit[0].Title
		}
		f(fmt.Sprint("dialog ", k))
	}
	m.dlg = dialog{}
}

func TestScreenShowsTheData(t *testing.T) {
	m, _ := testModel(t)
	m.Update(m.peekCmd()())
	for _, e := range []eventMsg{
		testEvent(t, map[string]any{"kind": "activity", "phase": "pre", "tool": "Bash", "summary": "bundle exec rspec"}),
		testEvent(t, map[string]any{"kind": "audit", "level": "high", "title": "Large container I/O write",
			"description": "434 MB", "suspects": []string{"bundle install"}, "repeats": 4}),
	} {
		m.Update(e)
	}
	popup := text(m)
	for _, want := range []string{"Large container I/O write", "434 MB", "↳ bundle install", "k kill", "m message"} {
		if !strings.Contains(popup, want) {
			t.Errorf("popup lacks %q:\n%s", want, popup)
		}
	}
	press(m, "esc")
	got := text(m)
	for _, want := range []string{
		"✻ cobi", "58% ↻1h12m", "31%", "● export-csv", "ticketing_app", "working · 2m", "w3",
		"⚑ small-info-on-icon", "needs you · just now", "agent gone · 40h · s = start", "○ old-one",
		"ai/small-info-on-icon", "reviewer: no verdict yet · review 0",
		"ticketing_app/export-csv ── live │ activity │ senior ─", "r3 s1 t2 ─╮", "esc to interrupt",
		"branch ai/export-csv · reviewer: Ship @ a1b2c3d", "now running: ▶ bundle exec rspec",
		"export-csv        high  Large container I/O write  ↳ bundle install   (+4 more)",
		"enter go to window",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("screen lacks %q:\n%s", want, got)
		}
	}
	press(m, "tab")
	if got := text(m); !strings.Contains(got, "▶ … bundle exec rspec") || !strings.Contains(got, "⚠   high") {
		t.Errorf("activity:\n%s", got)
	}
}

// The counter is shortened, then dropped; the title before it stays as it was.
func TestReviewCounter(t *testing.T) {
	m, _ := testModel(t)
	for _, c := range []struct {
		width int
		end   string
	}{
		{140, "─ review 3 · senior 1 · tester 2 ─╮"},
		{71, "─ r3 s1 t2 ─╮"},
		{64, "live │ activity │ senior ───────╮"},
	} {
		m.Update(tea.WindowSizeMsg{Width: c.width, Height: 24})
		var title string
		for _, l := range strings.Split(text(m), "\n") {
			if strings.Contains(l, "live │") {
				title = l
			}
		}
		if !strings.Contains(title, "ticketing_app/export-csv ── ") || !strings.HasSuffix(title, c.end) {
			t.Errorf("width %d: %q, want the end %q", c.width, title, c.end)
		}
	}
	m.Update(tea.WindowSizeMsg{Width: minWidth, Height: 24})
	if got := text(m); !strings.Contains(got, "live │ activity │ senior ─╮") {
		t.Errorf("the tabs are cut:\n%s", got)
	}
}

func TestScreenFitsTheTerminal(t *testing.T) {
	m, _ := testModel(t)
	m.Update(m.peekCmd()())
	m.screen = strings.Repeat(strings.Repeat("wide 漢字 ", 40)+"\n", 100)
	data, err := os.ReadFile("testdata/top.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	for range 3 {
		m.gotTop(topMsg{use: parseTop(data)})
	}
	m.tasks[1].State, m.tasks[1].ContainerStatus, m.tasks[1].FrozenByUser = "frozen", "FROZEN", true
	m.tasks[2].DocsMerge = true
	m.tasks[2].Conflicts = clashOf(t, `{"main":["`+strings.Repeat("wide 漢字/", 30)+`"],"tasks":[{"id":"a","files":["x","y"]},{"id":"b","files":["z"]},{"id":"c","files":["z"]}]}`)
	for i := range 40 {
		m.Update(alert(t, "ticketing_app/export-csv", "info", strings.Repeat("long ", 60), testNow+i))
	}
	for _, size := range [][2]int{{40, 12}, {60, 18}, {71, 24}, {72, 24}, {80, 24}, {120, 36}, {250, 70}} {
		w, h := size[0], size[1]
		m.Update(tea.WindowSizeMsg{Width: w, Height: h})
		m.compose(m.tasks[0])
		for sel := range m.tasks {
			m.selectTask(sel)
			screens(t, m, func(name string) {
				lines := strings.Split(m.render(), "\n")
				if len(lines) != h {
					t.Errorf("%dx%d %s: %d lines", w, h, name, len(lines))
				}
				for _, l := range lines {
					if got := lipgloss.Width(l); got > w {
						t.Errorf("%dx%d %s: line of %d columns: %q", w, h, name, got, l)
						return
					}
				}
			})
		}
	}
	m.Update(tea.WindowSizeMsg{Width: 20, Height: 5})
	if got := text(m); got != "terminal too small" {
		t.Errorf("%q", got)
	}
}

func TestPopupKeepsItsKeys(t *testing.T) {
	m, _ := testModel(t)
	m.Update(tea.WindowSizeMsg{Width: 40, Height: 12})
	m.dlg = dialog{kind: dlgForce, task: m.tasks[0], why: strings.Repeat("a long reason of the refusal\n", 30)}
	if got := text(m); !strings.Contains(got, "[y/N]") {
		t.Errorf("no keys:\n%s", got)
	}
}

// Every string of the backend is hostile: nothing but colors may reach the terminal.
func TestHostileStrings(t *testing.T) {
	m, _ := testModel(t)
	const bad = "x\x1b]52;c;cm0=\x07\x1b]0;t\x1b\\\x1b[2J\r\b\x9b31m\u009b\u202e\ny"
	s := fixture(t)
	for i := range s.Tasks {
		x := &s.Tasks[i]
		x.Project, x.ID, x.Branch, x.State, x.Container, x.ContainerStatus = bad, bad+fmt.Sprint(i), bad, bad, bad, bad
		x.Verdict = &verdict{Ship: true, SHA: bad}
	}
	m.Update(listMsg{snap: s})
	key := m.tasks[0].key()
	m.screenKey, m.selKey, m.screen = key, key, bad+"\n"+bad
	for i, e := range []event{
		{Kind: "activity", Phase: "pre", Tool: bad, Summary: bad},
		{Kind: "state", State: bad},
		{Kind: "audit", Level: bad, Title: bad, Description: bad, Suspects: []string{bad}},
		{Kind: "audit", Level: "high", Title: bad, Description: bad, Suspects: []string{bad}},
	} {
		e.Task, e.TS, e.raw = key, testNow, fmt.Sprint(i)
		m.hist.add(e)
	}
	check := func(name string) {
		for _, r := range text(m) {
			if r != '\n' && unicode.In(r, unicode.C) {
				t.Errorf("%s: %U reaches the terminal", name, r)
				return
			}
		}
	}
	screens(t, m, check)
	m.screenErr = bad
	m.say(bad, true)
	screens(t, m, check)
}

func TestMessageInputFitsItsPopup(t *testing.T) {
	m, _ := testModel(t)
	for _, w := range []int{40, 80, 200} {
		m.Update(tea.WindowSizeMsg{Width: w, Height: 30})
		press(m, "m")
		m.Update(tea.PasteMsg{Content: strings.Repeat("word ", 80)})
		for _, l := range strings.Split(m.input.View(), "\n") {
			if got := lipgloss.Width(l); got > m.popupWidth()-4 {
				t.Errorf("width %d: input of %d columns in a popup of %d", w, got, m.popupWidth())
				break
			}
		}
		press(m, "esc")
		m.drafts = map[string]string{}
	}
}

// paneText is what a pane says, without its frame, the wrapping and the spaces.
func paneText(lines []string) string {
	var b strings.Builder
	for _, l := range lines[1 : len(lines)-1] {
		l = strings.TrimSuffix(strings.TrimPrefix(sgr.ReplaceAllString(l, ""), "│ "), " │")
		b.WriteString(strings.Join(strings.Fields(l), ""))
	}
	return b.String()
}

func TestTaskListWrapsAndCutsNothing(t *testing.T) {
	m, _ := testModel(t)
	s := fixture(t)
	x := &s.Tasks[0]
	x.Project = "a-project-with-a-very-long-directory-name_and_more_of_it"
	x.Branch = "feature/a-branch-name-that-does-not-fit-in-any-narrow-pane-at-all"
	x.State, x.SeniorRunning = "senior", true
	m.Update(listMsg{snap: s})
	for _, w := range []int{30, 40, 46} {
		pane := m.tasksPane(w, 40)
		for _, l := range pane {
			if got := lipgloss.Width(l); got != w {
				t.Fatalf("width %d: a line of %d columns: %q", w, got, l)
			}
		}
		got := paneText(pane)
		for _, want := range []string{
			"▸◆export-csv", x.Project, x.Branch, "seniorrunning·2m·w3",
			"reviewer:Ship@a1b2c3d·review3·senior1·tester2", "s=start",
		} {
			if !strings.Contains(got, strings.ReplaceAll(want, " ", "")) {
				t.Errorf("width %d: no %q in %q", w, want, got)
			}
		}
		if strings.Contains(got, "…") {
			t.Errorf("width %d: something is cut: %q", w, got)
		}
	}

	// Due, and running while the state says something else.
	x.SeniorRunning = false
	m.Update(listMsg{snap: s})
	if got := paneText(m.tasksPane(46, 40)); !strings.Contains(got, "◇export-csv") || !strings.Contains(got, "seniordue") {
		t.Errorf("due: %q", got)
	}
	x.State, x.SeniorRunning = "frozen", true
	m.Update(listMsg{snap: s})
	if got := paneText(m.tasksPane(46, 40)); !strings.Contains(got, "frozen·◆seniorrunning") {
		t.Errorf("frozen: %q", got)
	}
}

func TestTaskListScrollsToTheSelection(t *testing.T) {
	m, _ := testModel(t)
	for _, h := range []int{4, 9, 14, 20} {
		for _, i := range []int{0, 1, 2, 3, 1, 0} {
			m.selectTask(i)
			pane := m.tasksPane(30, h)
			id := m.tasks[i].ID
			if got := paneText(pane); len(pane) != h || !strings.Contains(got, "▸") || !strings.Contains(got, id[:6]) {
				t.Errorf("height %d, task %d: %q", h, i, got)
			}
			// By whole tasks: the first line shown is the id line of one.
			if first := sgr.ReplaceAllString(pane[1], ""); strings.HasPrefix(first, "│     ") {
				t.Errorf("height %d, task %d: starts inside a task: %q", h, i, first)
			}
			if block := m.taskLines(m.tasks[i], true, testNow, 26); len(block) <= h-2 {
				if got := paneText(pane); !strings.Contains(got, paneText(box("", block, 30, len(block)+2, line))) {
					t.Errorf("height %d: task %d is not whole: %q", h, i, got)
				}
			}
		}
	}
}

func TestSeniorLogWrapsAndKeepsItsEnd(t *testing.T) {
	m, _ := testModel(t)
	m.tab = tabSenior
	log := "the start\n" + strings.Repeat("old line\n", 100) + "  " + strings.Repeat("word ", 60) + "THE-END\n\n"
	m.Update(peekMsg{key: m.selKey, senior: true, screen: log})
	got := m.senior(m.tasks[0], 30, 8)
	for _, l := range got {
		if lipgloss.Width(l) > 30 {
			t.Errorf("not wrapped: %q", l)
		}
	}
	if len(got) != 8 || !strings.HasSuffix(got[7], "THE-END") || strings.Contains(strings.Join(got, ""), "the start") {
		t.Errorf("%q", got)
	}
	m.Update(peekMsg{key: m.selKey, screen: "the agent's screen"}) // a live read that came late
	if !strings.Contains(text(m), "THE-END") {
		t.Error("the agent's screen replaced the senior's log")
	}
}

func TestLiveScreenWrapsAndCutsNothing(t *testing.T) {
	m, _ := testModel(t)
	rule := strings.Repeat("─", 300)
	m.Update(peekMsg{key: m.selKey, screen: "START " + strings.Repeat("word ", 60) + "END\n" + rule + "\n❯\n" + rule + "\n  auto mode on\n\n\n"})
	pane := m.panel(60, 40)
	for _, l := range pane {
		if got := lipgloss.Width(l); got != 60 {
			t.Fatalf("a line of %d columns: %q", got, l)
		}
	}
	got := paneText(pane)
	row := strings.Repeat("─", 56)
	if want := "START" + strings.Repeat("word", 60) + "END" + row + "❯" + row + "automodeon"; !strings.HasPrefix(got, want) {
		t.Errorf("want %q at the start of %q", want, got)
	}
	// Too tall: the bottom stays.
	if got := paneText(m.panel(60, 12)); strings.Contains(got, "START") || !strings.Contains(got, "automodeon") {
		t.Errorf("%q", got)
	}
}

func TestDocsMergeNote(t *testing.T) {
	m, _ := testModel(t)
	m.tasks[0].DocsMerge = true
	if got := strings.Join(m.taskLines(m.tasks[0], false, testNow, 120), "\n"); !strings.Contains(got, "docs-only merge, no review") {
		t.Errorf("%q", got)
	}
	if got := strings.Join(m.taskLines(m.tasks[1], false, testNow, 120), "\n"); strings.Contains(got, "docs-only") {
		t.Errorf("%q", got)
	}
}

func clashOf(t *testing.T, s string) *clash {
	t.Helper()
	var c clash
	if err := json.Unmarshal([]byte(s), &c); err != nil {
		t.Fatal(err)
	}
	return &c
}

func TestConflictMark(t *testing.T) {
	m, _ := testModel(t)
	tk := m.tasks[1]
	for _, c := range []*clash{nil, clashOf(t, `{"main":[],"tasks":[]}`)} {
		tk.Conflicts = c
		if got := conflictMark(tk); got != "" || len(conflictLines(tk)) != 0 {
			t.Errorf("nothing conflicts: %q %q", got, conflictLines(tk))
		}
	}
	tk.Conflicts = clashOf(t, `{"main":["a","b","c"],"tasks":[{"id":"x-task","files":["d"]}]}`)
	if got := conflictMark(tk); got != "⚠ main 3 · x-task 1" {
		t.Errorf("%q", got)
	}
	if got := strings.Join(m.taskLines(tk, false, testNow, 120), "\n"); !strings.Contains(got, "⚠ main 3 · x-task 1") {
		t.Errorf("not in the list entry: %q", got)
	}
	tk.Conflicts = clashOf(t, `{"main":["a"],"tasks":[{"id":"b","files":["d"]},{"id":"c","files":["d"]},{"id":"d","files":["d"]},{"id":"e","files":["d"]}]}`)
	if got := conflictMark(tk); got != "⚠ main 1 · b 1 · c 1 · +2" {
		t.Errorf("%q", got)
	}
	if got := len(conflictLines(tk)); got != 3 {
		t.Errorf("%d lines for five entries", got)
	}
}

func TestConflictFilesInThePanel(t *testing.T) {
	m, _ := testModel(t)
	tk := m.tasks[0]
	tk.Conflicts = clashOf(t, `{"main":["src/export.py","bad\u001b]0;pwned\u0007name"],"tasks":[{"id":"small-info-on-icon","files":["README.md"]}]}`)
	got := sgr.ReplaceAllString(strings.Join(m.live(tk, 100, 20), "\n"), "")
	for _, want := range []string{"conflicts with main: src/export.py, bad]0;pwnedname", "conflicts with small-info-on-icon: README.md"} {
		if !strings.Contains(got, want) {
			t.Errorf("no %q in\n%s", want, got)
		}
	}
	if strings.ContainsAny(got, "\x07") {
		t.Errorf("a control character got through: %q", got)
	}
	for rows := 1; rows < 12; rows++ { // however small the panel, it keeps its size
		if n := len(m.live(tk, 100, rows)); n != rows {
			t.Errorf("%d rows: %d lines", rows, n)
		}
	}
}
