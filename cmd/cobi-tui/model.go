// The state of the screen and what changes it besides keys (those are in keys.go).
package main

import (
	"context"
	"slices"
	"strings"
	"time"

	"charm.land/bubbles/v2/textarea"
	tea "charm.land/bubbletea/v2"
)

type tab int

const (
	tabLive tab = iota
	tabActivity
	tabReview
)

type dialogKind int

const (
	dlgNone dialogKind = iota
	dlgHelp
	dlgStart
	dlgKill
	dlgSync
	dlgRemove
	dlgForce
	dlgMessage
	dlgAlert
)

type dialog struct {
	kind  dialogKind
	task  task   // the target, as it was when the dialog opened
	why   string // dlgForce: what cobi rm said
	alert event  // dlgAlert
}

type model struct {
	ctx    context.Context
	be     *client
	events <-chan tea.Msg
	now    func() time.Time
	since  int64 // alerts older than this do not pop up

	width, height int

	tasks   []task
	limits  *limits
	sel     int
	selKey  string
	tab     tab
	hist    *history
	ticks   int
	listing bool

	screen    string // peek of screenKey
	screenKey string
	screenErr string
	peeking   string // the task a peek is running for

	dlg    dialog
	alerts []event // high audit events waiting for their popup
	input  textarea.Model

	busy      map[string]string // task key → the action running on it
	drafts    map[string]string // task key → a message not sent yet
	quitArmed bool              // q was pressed while an action ran

	status      string
	statusErr   bool
	statusUntil time.Time
	listFailed  bool // the status line shows why `ls` failed

	fatal error
}

type (
	tickMsg time.Time
	listMsg struct {
		snap snapshot
		err  error
	}
	peekMsg struct {
		key, screen string
		err         error
	}
	// doneMsg is the end of an action.
	doneMsg struct {
		task task
		verb string // start, say, rm, kill, ...
		ok   string // what to say when it worked
		out  string
		err  error
	}
)

func newModel(ctx context.Context, be *client, events <-chan tea.Msg, first snapshot) *model {
	input := textarea.New()
	input.ShowLineNumbers = false
	input.Prompt = ""
	input.CharLimit, input.MaxHeight = 0, 0 // a pasted review must not be cut
	m := &model{
		ctx: ctx, be: be, events: events, now: time.Now,
		hist: newHistory(), input: input,
		busy: map[string]string{}, drafts: map[string]string{},
	}
	m.since = m.now().Unix() - 60
	m.setSnapshot(first)
	return m
}

func (m *model) Init() tea.Cmd {
	return tea.Batch(tick(), m.waitEvent(), m.peekCmd())
}

func tick() tea.Cmd {
	return tea.Tick(time.Second, func(t time.Time) tea.Msg { return tickMsg(t) })
}

func (m *model) waitEvent() tea.Cmd {
	return func() tea.Msg {
		select {
		case msg := <-m.events:
			return msg
		case <-m.ctx.Done():
			return nil
		}
	}
}

func (m *model) listCmd() tea.Cmd {
	if m.listing {
		return nil
	}
	m.listing = true
	return func() tea.Msg {
		s, err := m.be.list(m.ctx)
		return listMsg{s, err}
	}
}

// peekCmd reads the selected task's screen, if the live tab shows it and no read is on the way.
func (m *model) peekCmd() tea.Cmd {
	t, ok := m.selected()
	if !ok || m.tab != tabLive || m.peeking == t.key() {
		return nil
	}
	m.peeking = t.key()
	return func() tea.Msg {
		screen, err := m.be.peek(m.ctx, t)
		return peekMsg{t.key(), screen, err}
	}
}

func (m *model) selected() (task, bool) {
	if m.sel < 0 || m.sel >= len(m.tasks) {
		return task{}, false
	}
	return m.tasks[m.sel], true
}

func (m *model) find(key string) (int, bool) {
	i := slices.IndexFunc(m.tasks, func(t task) bool { return t.key() == key })
	return i, i >= 0
}

// selectTask moves the selection and forgets the other task's screen.
func (m *model) selectTask(i int) {
	m.sel = max(0, min(i, len(m.tasks)-1))
	m.selKey = ""
	if t, ok := m.selected(); ok {
		m.selKey = t.key()
	}
}

func (m *model) setSnapshot(s snapshot) {
	m.tasks, m.limits = s.Tasks, s.Limits
	if i, ok := m.find(m.selKey); ok {
		m.sel = i // the same task, wherever it is now
		return
	}
	m.selectTask(m.sel)
}

func (m *model) say(text string, isErr bool) {
	m.status, m.statusErr, m.listFailed = text, isErr, false
	d := 5 * time.Second
	if isErr {
		d = 20 * time.Second
	}
	m.statusUntil = m.now().Add(d)
}

func (m *model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	var cmd tea.Cmd
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width, m.height = msg.Width, msg.Height
		m.sizeInput()
	case tickMsg:
		m.ticks++
		if m.now().After(m.statusUntil) {
			m.status = ""
		}
		var list tea.Cmd
		if m.ticks%2 == 0 {
			list = m.listCmd()
		}
		cmd = tea.Batch(tick(), list, m.peekCmd())
	case listMsg:
		cmd = m.listed(msg)
	case peekMsg:
		if m.peeking == msg.key {
			m.peeking = ""
		}
		if msg.key == m.selKey {
			m.screenKey, m.screen, m.screenErr = msg.key, msg.screen, ""
			if msg.err != nil {
				m.screenErr = msg.err.Error()
			}
		}
	case eventMsg:
		m.addEvent(msg.event)
		cmd = m.waitEvent()
	case streamMsg:
		m.hist.restarted()
		m.say(msg.err.Error()+" (restarting)", true)
		cmd = m.waitEvent()
	case fatalMsg:
		m.fatal = msg.err
		return m, tea.Quit
	case doneMsg:
		cmd = m.done(msg)
	case tea.KeyPressMsg:
		cmd = m.key(msg)
	default: // the message input: pasted text, cursor blink
		if m.dlg.kind == dlgMessage {
			m.input, cmd = m.input.Update(msg)
		}
	}
	m.nextAlert()
	return m, cmd
}

func (m *model) listed(msg listMsg) tea.Cmd {
	m.listing = false
	if msg.err != nil {
		if _, ok := msg.err.(versionError); ok {
			m.fatal = msg.err
			return tea.Quit
		}
		m.say(msg.err.Error(), true)
		m.listFailed = true
		return nil
	}
	if m.listFailed {
		m.status, m.listFailed = "", false
	}
	before := m.selKey
	m.setSnapshot(msg.snap)
	if m.selKey != before {
		return m.peekCmd()
	}
	return nil
}

func (m *model) addEvent(e event) {
	if !m.hist.add(e) || e.Kind != "audit" || e.TS < m.since {
		return
	}
	switch strings.ToLower(e.Level) {
	case "high", "critical":
	default:
		return
	}
	// One popup per task and title: a repeat replaces the one still waiting or showing.
	same := func(a event) bool { return a.Task == e.Task && a.Title == e.Title }
	if m.dlg.kind == dlgAlert && same(m.dlg.alert) {
		m.dlg.alert = e
	} else if i := slices.IndexFunc(m.alerts, same); i >= 0 {
		m.alerts[i] = e
	} else if len(m.alerts) < 20 {
		m.alerts = append(m.alerts, e)
	}
}

// nextAlert opens the popup of a waiting alert, never over another dialog or a message being typed.
func (m *model) nextAlert() {
	if m.dlg.kind != dlgNone || len(m.alerts) == 0 {
		return
	}
	m.dlg = dialog{kind: dlgAlert, alert: m.alerts[0]}
	m.alerts = m.alerts[1:]
}
