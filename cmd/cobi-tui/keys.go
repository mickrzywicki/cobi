// Keys, dialogs and the actions they start. Every action runs as a tea.Cmd, so the screen stays live.
package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"

	tea "charm.land/bubbletea/v2"
)

func (m *model) key(k tea.KeyPressMsg) tea.Cmd {
	key := k.String()
	switch m.dlg.kind {
	case dlgNone:
		return m.mainKey(key)
	case dlgMessage:
		switch key {
		case "ctrl+s":
			return m.send()
		case "esc", "ctrl+c":
			m.drafts[m.dlg.task.key()] = m.input.Value()
			m.dlg = dialog{}
			return nil
		}
		var cmd tea.Cmd
		m.input, cmd = m.input.Update(k)
		return cmd
	case dlgAlert:
		return m.alertKey(key)
	}

	d := m.dlg
	m.dlg = dialog{}
	yes := key == "y" || key == "Y"
	switch {
	case d.kind == dlgStart && (yes || key == "enter"):
		return m.start(d.task, "--resume")
	case d.kind == dlgStart && (key == "n" || key == "N"):
		return m.start(d.task)
	case d.kind == dlgKill && yes:
		return m.cobi(d.task, "kill", "killed "+d.task.Container+" ("+d.task.key()+")", "kill")
	case d.kind == dlgFreeze && yes:
		return m.cobi(d.task, "freeze", "froze "+d.task.Container+" ("+d.task.key()+")", "freeze")
	case d.kind == dlgUnfreeze && yes:
		return m.cobi(d.task, "unfreeze", "resumed "+d.task.Container+" ("+d.task.key()+")", "unfreeze")
	case d.kind == dlgSenior && yes:
		return m.runSenior(d.task)
	case d.kind == dlgSync && yes:
		return m.cobi(d.task, "sync", "told "+d.task.key()+" to merge the newest main", "sync")
	case d.kind == dlgRemove && yes:
		return m.cobi(d.task, "rm", "removed "+d.task.key(), "rm")
	case d.kind == dlgForce && yes:
		return m.cobi(d.task, "rm --force", "removed "+d.task.key(), "rm", "--force")
	case key == "ctrl+c":
		return tea.Quit
	}
	return nil
}

func (m *model) mainKey(key string) tea.Cmd {
	armed := m.quitArmed
	m.quitArmed = false
	switch key {
	case "ctrl+c":
		return tea.Quit
	case "q":
		if len(m.busy) > 0 && !armed {
			m.quitArmed = true
			var running []string
			for task, verb := range m.busy {
				running = append(running, verb+" "+task)
			}
			m.say("still running: "+strings.Join(running, ", ")+". q again quits anyway", true)
			return nil
		}
		return tea.Quit
	case "up", "down":
		step := 1
		if key == "up" {
			step = -1
		}
		before := m.selKey
		m.selectTask(m.sel + step)
		if m.selKey != before {
			return m.peekCmd()
		}
		return nil
	case "tab":
		m.tab = (m.tab + 1) % (tabSenior + 1)
		m.stay()
		return m.peekCmd()
	case "?":
		m.dlg = dialog{kind: dlgHelp}
		return nil
	}

	t, ok := m.selected()
	if !ok {
		return nil
	}
	switch key {
	case "enter", "o", "s", "m", "d", "t", "x", "v", "p", "k", "r", "u":
	default:
		return nil
	}
	if err := t.check(); err != nil {
		m.say(err.Error(), true)
		return nil
	}

	switch key {
	case "enter":
		return m.goTo(t)
	case "o":
		return m.act(t, "open", "window of "+t.key()+" selected in cobi tmux", func() (string, error) { return m.be.openWindow(t) })
	case "s":
		m.dlg = dialog{kind: dlgStart, task: t}
	case "m":
		return m.compose(t)
	case "d":
		return m.diff(t)
	case "t":
		return m.top(t)
	case "x":
		return m.test(t)
	case "v":
		return m.seniorDialog(t)
	case "p":
		return m.freezeDialog(t)
	case "k":
		m.dlg = dialog{kind: dlgKill, task: t}
	case "r":
		m.dlg = dialog{kind: dlgRemove, task: t}
	case "u":
		m.dlg = dialog{kind: dlgSync, task: t}
	}
	return nil
}

func (m *model) alertKey(key string) tea.Cmd {
	switch key {
	case "ctrl+c":
		return tea.Quit
	case "esc":
		m.dlg = dialog{}
	case "k", "m":
		i, ok := m.find(m.dlg.alert.Task)
		if !ok {
			m.say("no task "+m.dlg.alert.Task+" in the list", true)
			m.dlg = dialog{}
			return nil
		}
		m.selectTask(i)
		m.dlg = dialog{}
		return tea.Batch(m.mainKey(key), m.peekCmd())
	}
	return nil
}

// act starts an action on a task, one at a time per task.
func (m *model) act(t task, verb, ok string, run func() (string, error)) tea.Cmd {
	if !m.claim(t, verb) {
		return nil
	}
	m.say(verb+" "+t.key()+"…", false)
	return func() tea.Msg {
		out, err := run()
		return doneMsg{t, verb, ok, out, err}
	}
}

// claim marks t as busy with verb. False, and the status line says why, while another action runs on it.
func (m *model) claim(t task, verb string) bool {
	if running, busy := m.busy[t.key()]; busy {
		m.say(t.key()+": "+running+" is still running", true)
		return false
	}
	m.busy[t.key()] = verb
	return true
}

// cobi runs `cobi <args[0]> <id> [args[1:]]` in the task's project.
func (m *model) cobi(t task, verb, ok string, args ...string) tea.Cmd {
	cmd, err := m.be.command(t, args[0], args[1:]...)
	if err != nil {
		m.say(err.Error(), true)
		return nil
	}
	return m.act(t, verb, ok, func() (string, error) { return output(cmd) })
}

func (m *model) start(t task, args ...string) tea.Cmd {
	ok := "started " + t.key()
	// In tmux, cobi opens the agent's window itself.
	if os.Getenv("TMUX") != "" {
		return m.cobi(t, "start", ok, append([]string{"start"}, args...)...)
	}
	// Outside, it runs the agent's session in this terminal.
	cmd, err := m.be.command(t, "start", args...)
	if err != nil {
		m.say(err.Error(), true)
		return nil
	}
	if !m.claim(t, "start") {
		return nil
	}
	return tea.Exec(foreground{cmd}, func(err error) tea.Msg { return doneMsg{t, "start", ok, "", err} })
}

func (m *model) goTo(t task) tea.Cmd {
	if t.Window == nil {
		m.say(t.key()+" has no window: o opens one", true)
		return nil
	}
	index := *t.Window
	return func() tea.Msg {
		out, err := selectWindow(index)
		return doneMsg{t, "go to", fmt.Sprintf("window %d selected in cobi tmux", index), out, err}
	}
}

func (m *model) diff(t task) tea.Cmd {
	p, err := m.diffPager(t)
	if err != nil {
		m.say(err.Error(), true)
		return nil
	}
	return tea.Exec(p, func(err error) tea.Msg { return doneMsg{t, "diff", "", "", err} })
}

// top shows the processes in the task's container in the pager. cobi strips what the agent put in their command lines.
func (m *model) top(t task) tea.Cmd {
	if t.ContainerStatus != "RUNNING" && t.ContainerStatus != "FROZEN" {
		m.say(t.key()+" has no container to look into: s starts it", true)
		return nil
	}
	cmd, err := m.be.command(t, "top")
	if err != nil {
		m.say(err.Error(), true)
		return nil
	}
	return tea.Exec(newPager(cmd), func(err error) tea.Msg { return doneMsg{t, "top", "", "", err} })
}

// test runs `cobi test <id>` in the pager: the project's tests on the agent's committed work, in a fresh container (at
// most 10 minutes). It ends with the result and the end of the log, cleaned by cobi. The result also shows in the list.
func (m *model) test(t task) tea.Cmd {
	cmd, err := m.be.command(t, "test")
	if err != nil {
		m.say(err.Error(), true)
		return nil
	}
	return tea.Exec(newPager(cmd), func(err error) tea.Msg { return testDone(t, err) })
}

// testDone ends the pager of `cobi test`. It exits 1 when the tests do not pass, which the pager already showed.
func testDone(t task, err error) tea.Msg {
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		err = nil
	}
	return doneMsg{t, "test", "", "", err}
}

// seniorRefusal says why a senior review of t cannot start now, "" when it can: one runs already, or the tests do (the
// senior waits for them).
func (m *model) seniorRefusal(t task) string {
	switch {
	case t.SeniorRunning || m.seniors[t.key()]:
		return "a senior review of " + t.key() + " is already running"
	case t.Test == "running":
		return "tests of " + t.key() + " are running: ask for the senior review when they end"
	}
	return ""
}

// seniorDialog asks before a senior review: it uses your Claude limits, and its notes go to the agent.
func (m *model) seniorDialog(t task) tea.Cmd {
	if why := m.seniorRefusal(t); why != "" {
		m.say(why, true)
		return nil
	}
	m.dlg = dialog{kind: dlgSenior, task: t}
	return nil
}

// runSenior starts `cobi senior <id> --detached`. The review takes minutes and is no action of the task: the other
// keys stay free, and quitting does not end it (cobi tells you when it dies, whoever started it). It is asked again
// against the newest list: the dialog may have been open while a run or the tests started.
func (m *model) runSenior(t task) tea.Cmd {
	if i, ok := m.find(t.key()); ok {
		t = m.tasks[i]
	}
	if why := m.seniorRefusal(t); why != "" {
		m.say(why, true)
		return nil
	}
	cmd, err := m.be.command(t, "senior", "--detached")
	if err != nil {
		m.say(err.Error(), true)
		return nil
	}
	m.seniors[t.key()] = true
	m.say("senior review of "+t.key()+" started: it takes minutes, the senior tab shows it", false)
	return func() tea.Msg {
		err := detached(cmd)
		if err != nil {
			err = fmt.Errorf("%w (see the notification, or run it by hand: cobi senior %s)", err, t.ID)
		}
		return doneMsg{t, "senior", "senior review of " + t.key() + " ended", "", err}
	}
}

// freezeDialog asks to freeze a running container, or to resume a frozen one.
func (m *model) freezeDialog(t task) tea.Cmd {
	switch {
	case t.ContainerStatus == "FROZEN":
		m.dlg = dialog{kind: dlgUnfreeze, task: t}
	case t.ContainerStatus == "RUNNING":
		m.dlg = dialog{kind: dlgFreeze, task: t}
	default:
		m.say(t.key()+" has no running container to freeze", true)
	}
	return nil
}

// deltaName is the side-by-side diff viewer used when it is on PATH; tests change it.
var deltaName = "delta"

func (m *model) diffPager(t task) (pager, error) {
	if _, err := exec.LookPath(deltaName); err == nil {
		cmd, err := m.be.command(t, "diff") // delta colors it, and drops the escape sequences it finds in the agent's text
		d := exec.Command(deltaName, "--paging=always")
		d.Env = append(os.Environ(), "DELTA_PAGER=less -R", "LESS=") // less -R even for a short diff
		return pager{cmd, d}, err
	}
	cmd, err := m.be.command(t, "diff", "--color") // git writes into a pipe: it has to be asked
	return newPager(cmd), err
}

func (m *model) compose(t task) tea.Cmd {
	m.dlg = dialog{kind: dlgMessage, task: t}
	m.input.Reset()
	m.input.SetValue(m.drafts[t.key()])
	m.sizeInput()
	return m.input.Focus()
}

func (m *model) sizeInput() {
	m.input.SetWidth(max(20, m.popupWidth()-4)) // the inside of its popup
	m.input.SetHeight(max(3, min(10, m.height-10)))
}

func (m *model) send() tea.Cmd {
	t, text := m.dlg.task, m.input.Value()
	if strings.TrimSpace(text) == "" {
		return nil
	}
	cmd, err := m.be.command(t, "say")
	if err != nil {
		m.say(err.Error(), true)
		return nil
	}
	cmd.Stdin = strings.NewReader(text)
	run := m.act(t, "say", "sent to "+t.key(), func() (string, error) { return output(cmd) })
	if run != nil { // refused: the message stays in the input
		m.drafts[t.key()] = text // until it arrives
		m.dlg = dialog{}
	}
	return run
}

// done reports the end of an action and reads the task list again.
func (m *model) done(msg doneMsg) tea.Cmd {
	key := msg.task.key()
	if m.busy[key] == msg.verb {
		delete(m.busy, key)
	}
	if msg.verb == "senior" {
		delete(m.seniors, key)
	}
	if msg.err != nil {
		reason := lastLine(msg.out)
		if reason == "" {
			reason = msg.err.Error()
		}
		m.say(msg.verb+" "+key+" failed: "+reason, true)
		// Like watch: offer --force only after rm refused.
		if msg.verb == "rm" && m.dlg.kind == dlgNone {
			m.dlg = dialog{kind: dlgForce, task: msg.task, why: msg.out}
		}
		return m.listCmd()
	}
	if msg.verb == "say" {
		delete(m.drafts, key)
	}
	if msg.ok != "" {
		m.say(msg.ok, false)
	}
	return m.listCmd()
}
