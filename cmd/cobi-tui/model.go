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
	tabSenior
)

// seniorLinger is how long the panel stays on a finished senior review it showed by itself.
const seniorLinger = 5 * time.Second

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
	dlgFreeze
	dlgUnfreeze
	dlgSenior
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

	screen       string // peek of screenKey
	screenKey    string
	screenSenior bool // screen is the senior's log, not the agent's screen
	screenErr    string
	peeking      peek // the peek on its way

	use     map[string]usage // task key → what its container uses, from the last good read
	useAt   time.Time        // when that was
	cpu     map[string][]float64
	topping bool // a `cobi top --json` is on its way

	autoSenior bool      // the panel went to the senior tab by itself, and you changed nothing since
	returnAt   time.Time // when it goes back to live; zero: not yet

	dlg    dialog
	alerts []event // high audit events waiting for their popup
	input  textarea.Model

	busy      map[string]string // task key → the action running on it
	seniors   map[string]bool   // task key → a senior review this program started, and waits for: not an action, the keys stay free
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
		senior      bool
		err         error
	}
	// peek is one read: of which task, and whether of its senior's log.
	peek struct {
		key    string
		senior bool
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
		busy: map[string]string{}, seniors: map[string]bool{}, drafts: map[string]string{},
	}
	m.since = m.now().Unix() - 60
	m.setSnapshot(first)
	return m
}

func (m *model) Init() tea.Cmd {
	return tea.Batch(tick(), m.waitEvent(), m.peekCmd(), m.topCmd())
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

// peekCmd reads what the live or the senior tab shows of the selected task, if no such read is on the way.
func (m *model) peekCmd() tea.Cmd {
	t, ok := m.selected()
	want := peek{t.key(), m.tab == tabSenior}
	if !ok || m.tab == tabActivity || m.peeking == want {
		return nil
	}
	m.peeking = want
	var flags []string
	if want.senior {
		flags = []string{"--senior"}
	}
	return func() tea.Msg {
		screen, err := m.be.peek(m.ctx, t, flags...)
		return peekMsg{want.key, screen, want.senior, err}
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

// seniorRunning says that a senior review of the selected task runs.
func (m *model) seniorRunning() bool {
	t, ok := m.selected()
	return ok && t.SeniorRunning
}

// stay keeps the panel where it is: you chose a tab or a task, so it does not go back to live by itself.
func (m *model) stay() { m.autoSenior, m.returnAt = false, time.Time{} }

// selectTask moves the selection and forgets the other task's screen.
func (m *model) selectTask(i int) {
	before := m.selKey
	defer func() {
		if m.selKey != before {
			m.stay()
		}
	}()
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
		if !m.returnAt.IsZero() && !m.now().Before(m.returnAt) {
			m.tab = tabLive
			m.stay()
		}
		var list, read, top tea.Cmd
		if m.ticks%2 == 0 {
			list = m.listCmd()
		}
		if m.ticks%topEvery == 0 {
			top = m.topCmd()
		}
		if m.tab != tabSenior || m.ticks%2 == 0 { // the senior's log every 2 s
			read = m.peekCmd()
		}
		cmd = tea.Batch(tick(), list, read, top)
	case listMsg:
		cmd = m.listed(msg)
	case topMsg:
		m.gotTop(msg)
	case peekMsg:
		if m.peeking == (peek{msg.key, msg.senior}) {
			m.peeking = peek{}
		}
		if msg.key == m.selKey && msg.senior == (m.tab == tabSenior) {
			m.screenKey, m.screenSenior, m.screen, m.screenErr = msg.key, msg.senior, msg.screen, ""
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
	before, ran := m.selKey, m.seniorRunning()
	m.setSnapshot(msg.snap)
	if m.selKey != before {
		return m.peekCmd()
	}
	switch runs := m.seniorRunning(); {
	case runs && !ran: // a review of the selected task started: show it
		if m.tab != tabSenior {
			m.tab, m.autoSenior = tabSenior, true
		}
		m.returnAt = time.Time{}
		return m.peekCmd()
	case ran && !runs && m.autoSenior:
		m.returnAt = m.now().Add(seniorLinger)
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
