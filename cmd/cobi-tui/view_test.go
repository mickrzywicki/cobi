package main

import (
	"fmt"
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
	for _, tb := range []tab{tabLive, tabActivity} {
		m.tab, m.dlg = tb, dialog{}
		f(fmt.Sprint("tab ", tb))
	}
	m.tab = tabLive
	task, _ := m.selected()
	for _, k := range []dialogKind{dlgHelp, dlgStart, dlgKill, dlgSync, dlgRemove, dlgForce, dlgMessage, dlgAlert} {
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
		"ticketing_app/export-csv ── live │ activity ─", "review 3 · senior 1 ─╮", "esc to interrupt",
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
		{120, "─ review 3 · senior 1 ─╮"},
		{64, "─ r3 s1 ─╮"},
		{50, "live │ activity ──╮"},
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
}

func TestScreenFitsTheTerminal(t *testing.T) {
	m, _ := testModel(t)
	m.Update(m.peekCmd()())
	m.screen = strings.Repeat(strings.Repeat("wide 漢字 ", 40)+"\n", 100)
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
