// Drawing the screen. Every string that came from the backend goes through clean() here.
package main

import (
	"fmt"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

// The colors of `cobi watch` (lib/core.sh), borders as in tmux/tmux.conf.
var (
	accent = lipgloss.NewStyle().Foreground(lipgloss.Color("#F08C6A"))
	bright = lipgloss.NewStyle().Foreground(lipgloss.Color("#FFFFFF"))
	muted  = lipgloss.NewStyle().Foreground(lipgloss.Color("#D6D3CD"))
	faint  = lipgloss.NewStyle().Foreground(lipgloss.Color("#B8B5AE"))
	red    = lipgloss.NewStyle().Foreground(lipgloss.Color("#FF7A66"))
	green  = lipgloss.NewStyle().Foreground(lipgloss.Color("#8FD18C"))
	line   = lipgloss.NewStyle().Foreground(lipgloss.Color("#5C5A56"))
)

const (
	minWidth, minHeight = 40, 12
	sideBySide          = 72 // narrower: the panes are stacked
)

// cut shortens a line to w columns.
func cut(s string, w int) string {
	switch {
	case w <= 0:
		return ""
	case lipgloss.Width(s) <= w:
		return s
	case w == 1:
		return "…"
	}
	return lipgloss.NewStyle().MaxWidth(w-1).Render(s) + "…"
}

// fit makes a line exactly w columns wide.
func fit(s string, w int) string {
	s = cut(s, w)
	return s + strings.Repeat(" ", max(0, w-lipgloss.Width(s)))
}

// wrapTo breaks a line into lines of at most w columns.
func wrapTo(s string, w int) []string { return strings.Split(lipgloss.Wrap(s, w, ""), "\n") }

// box draws a bordered pane of exactly w by h, with its title in the top border.
func box(title string, lines []string, w, h int, border lipgloss.Style) []string {
	title = cut(title, w-6)
	out := []string{border.Render("╭─ ") + title +
		border.Render(" "+strings.Repeat("─", max(0, w-5-lipgloss.Width(title)))+"╮")}
	for i := range h - 2 {
		s := ""
		if i < len(lines) {
			s = lines[i]
		}
		out = append(out, border.Render("│ ")+fit(s, w-4)+border.Render(" │"))
	}
	return append(out, border.Render("╰"+strings.Repeat("─", max(0, w-2))+"╯"))
}

func (m *model) View() tea.View {
	v := tea.NewView(m.render())
	v.AltScreen = true
	v.WindowTitle = "cobi"
	return v
}

func (m *model) render() string {
	w, h := m.width, m.height
	if w == 0 {
		return ""
	}
	if w < minWidth || h < minHeight {
		return cut("terminal too small", w)
	}
	auditH := 0
	if h >= 18 {
		auditH = max(3, min(8, h/5))
	}
	bodyH := h - 3 - auditH

	out := []string{m.header(w)}
	if w >= sideBySide {
		left := max(30, min(46, w*2/5))
		tasks, panel := m.tasksPane(left, bodyH), m.panel(w-left, bodyH)
		for i := range tasks {
			out = append(out, tasks[i]+panel[i])
		}
	} else {
		top := max(4, bodyH/2)
		out = append(out, m.tasksPane(w, top)...)
		out = append(out, m.panel(w, bodyH-top)...)
	}
	if auditH > 0 {
		out = append(out, m.auditPane(w, auditH)...)
	}
	out = append(out, m.statusLine(w), m.keysLine(w))
	screen := strings.Join(out, "\n")

	if m.dlg.kind == dlgNone {
		return screen
	}
	popup := m.popup(h - 2)
	x := max(0, (w-lipgloss.Width(popup))/2)
	y := max(0, (h-lipgloss.Height(popup))/2)
	return lipgloss.NewCompositor(lipgloss.NewLayer(screen), lipgloss.NewLayer(popup).X(x).Y(y).Z(1)).Render()
}

func (m *model) header(w int) string {
	now := m.now()
	left := " " + accent.Bold(true).Render("✻ cobi") + "  " + faint.Render(now.Format("15:04:05"))
	right := m.limitsText(now.Unix(), true)
	if lipgloss.Width(left)+lipgloss.Width(right)+3 > w {
		right = m.limitsText(now.Unix(), false)
	}
	gap := w - lipgloss.Width(left) - lipgloss.Width(right) - 1
	return fit(left+strings.Repeat(" ", max(2, gap))+right, w)
}

// limitsText is the Claude usage, as in the tmux status bar (`cobi limits`).
func (m *model) limitsText(now int64, bars bool) string {
	l := m.limits
	if l == nil {
		return ""
	}
	percent := func(label string, v float64) string {
		n := max(0, min(100, int(v)))
		style := bright
		if n >= 90 {
			style = red
		} else if n >= 70 {
			style = accent
		}
		s := faint.Render(label) + " "
		if bars {
			s += style.Render(strings.Repeat("▓", n/10)) + line.Render(strings.Repeat("░", 10-n/10)) + " "
		}
		return s + style.Render(fmt.Sprintf("%d%%", n))
	}
	var five string
	switch {
	case l.HR != nil && *l.HR <= now: // the window rolled over since the last report
		five = faint.Render("5h reset")
	case l.HR != nil:
		left := *l.HR - now
		five = percent("5h", l.H) + faint.Render(fmt.Sprintf(" ↻%dh%02dm", left/3600, left%3600/60))
	default:
		five = percent("5h", l.H)
	}
	s := five + "   " + percent("7d", l.D)
	if now-l.TS > 600 {
		s += faint.Render(fmt.Sprintf(" (%dm ago)", (now-l.TS)/60))
	}
	return s
}

// look is the symbol, label and color of a task state, as in lib/watch.sh.
func look(state string) (string, string, lipgloss.Style) {
	switch state {
	case "working":
		return "●", "working", accent
	case "needs_input":
		return "⚑", "needs you", accent.Bold(true)
	case "idle":
		return "✓", "your turn", bright
	case "senior":
		return "◆", "senior", accent
	case "stale":
		return "!", "no activity", red
	case "frozen":
		return "■", "frozen", red.Bold(true)
	case "exited":
		return "○", "exited", muted
	case "gone":
		return "○", "agent gone", red
	case "stopped":
		return "○", "stopped", faint
	}
	return "·", "starting", muted
}

func age(minutes *int) string {
	switch {
	case minutes == nil:
		return ""
	case *minutes <= 0:
		return "just now"
	case *minutes < 60:
		return fmt.Sprintf("%dm", *minutes)
	}
	return fmt.Sprintf("%dh", *minutes/60)
}

// tasksPane lists the tasks, each with as many lines as it needs. A list taller than the pane scrolls by
// whole tasks: as many above the selected one as leave that one whole on screen.
func (m *model) tasksPane(w, h int) []string {
	inner, rows := w-4, h-2
	var lines []string
	if len(m.tasks) == 0 {
		lines = []string{muted.Render("no tasks yet. In a project:"), bright.Render("cobi new <id>")}
	} else {
		now := m.now().Unix()
		blocks := make([][]string, len(m.tasks))
		for i, t := range m.tasks {
			blocks[i] = m.taskLines(t, i == m.sel, now, inner)
		}
		first, used := m.sel, len(blocks[m.sel])
		for first > 0 && used+1+len(blocks[first-1]) <= rows {
			first--
			used += 1 + len(blocks[first])
		}
		for i, b := range blocks[first:] {
			if i > 0 {
				lines = append(lines, "")
			}
			lines = append(lines, b...)
		}
	}
	return box(accent.Render("tasks"), lines, w, h, line)
}

// taskLines is everything the list says about one task, wrapped to w columns: nothing is cut.
func (m *model) taskLines(t task, selected bool, now int64, w int) []string {
	const indent = "    "
	var lines []string
	add := func(lead, value string) { // lead: as wide as the indent
		for _, s := range wrapTo(value, w-len(indent)) {
			lines = append(lines, lead+s)
			lead = indent
		}
	}

	symbol, label, style := look(t.State)
	switch { // the state "senior" also means a review is due
	case t.State == "senior" && t.SeniorRunning:
		label, style = "senior running", accent.Bold(true)
	case t.State == "senior" && t.Test == "running": // the state senior covers the tests before it
		label, style = "tests running", accent.Bold(true)
	case t.State == "senior":
		symbol, label = "◇", "senior due"
	case t.State == "frozen" && t.FrozenByUser:
		label = "frozen by you"
	}
	mark, name := "  ", bright
	if selected {
		mark, name = accent.Render("▸ "), bright.Bold(true)
	}
	add(mark+style.Render(symbol)+" ", name.Render(clean(t.ID, 500)))
	add(indent, faint.Render(clean(t.Project, 500)))

	parts := []string{style.Render(label)}
	part := func(s string) {
		if s != "" {
			parts = append(parts, faint.Render(s))
		}
	}
	if t.SeniorRunning && t.State != "senior" {
		parts = append(parts, accent.Bold(true).Render("◆ senior running"))
	}
	part(age(t.BeatMin))
	if t.DocsMerge {
		part("docs-only merge, no review")
	}
	part(m.hist.spark(t.key(), now))
	if t.Window != nil {
		part(fmt.Sprintf("w%d", *t.Window))
	}
	part(m.usageField(t.key()))
	switch t.State {
	case "gone", "exited", "stopped":
		part("s = start")
	}
	if style, ok := testStyle(t); ok && label != "tests running" { // the label already says it
		parts = append(parts, style.Render(testMark(t)))
	}
	add(indent, strings.Join(parts, faint.Render(" · ")))
	if s := notAgreedText(t); s != "" {
		add(indent, s)
	}
	if mark := conflictMark(t); mark != "" {
		add(indent, red.Render(mark))
	}
	add(indent, faint.Render(clean(t.Branch, 500)))
	add(indent, faint.Render("reviewer: ")+muted.Render(reviewer(t.Verdict))+
		faint.Render(" · "+counter(t, counterLong)))
	if s := seniorText(t); s != "" {
		add(indent, s)
	}
	return lines
}

// conflictEntry is one who the task would conflict with: "main", or another task's id, and the files.
type conflictEntry struct {
	who   string
	files []string
}

// conflictEntries lists main (when it has files) and then every task with files, ids cleaned.
func conflictEntries(c *clash) []conflictEntry {
	if c == nil {
		return nil
	}
	var all []conflictEntry
	if len(c.Main) > 0 {
		all = append(all, conflictEntry{"main", c.Main})
	}
	for _, o := range c.Tasks {
		if len(o.Files) > 0 {
			all = append(all, conflictEntry{clean(o.ID, 40), o.Files})
		}
	}
	return all
}

// conflictMark is the short form of the early warning for the list: "⚠ main 3 · x-task 1", the first three, then "+N".
// Empty when nothing was computed yet or nothing conflicts.
func conflictMark(t task) string {
	all := conflictEntries(t.Conflicts)
	if len(all) == 0 {
		return ""
	}
	var parts []string
	for _, e := range all {
		parts = append(parts, fmt.Sprintf("%s %d", e.who, len(e.files)))
	}
	if len(parts) > 3 {
		parts = append(parts[:3], fmt.Sprintf("+%d", len(parts)-3))
	}
	return "⚠ " + strings.Join(parts, " · ")
}

// conflictLines are the file names behind the mark, for the panel: a line for main and one for each task. More than
// three: the first two, and a line saying how many are left.
func conflictLines(t task) []string {
	all := conflictEntries(t.Conflicts)
	var lines []string
	for i, e := range all {
		if i == 2 && len(all) > 3 {
			lines = append(lines, faint.Render(fmt.Sprintf("⚠ and %d more conflict", len(all)-2)))
			break
		}
		names := make([]string, len(e.files))
		for k, f := range e.files {
			names[k] = clean(f, 120)
		}
		lines = append(lines, red.Render("⚠ ")+faint.Render("conflicts with "+e.who+": ")+muted.Render(strings.Join(names, ", ")))
	}
	return lines
}

// testStyle is the color of the tester's result: pass green, fail and timeout red, running in the accent color.
// ok is false for none, and for a result this cobi-tui does not know.
func testStyle(t task) (style lipgloss.Style, ok bool) {
	switch t.Test {
	case "pass":
		return green, true
	case "fail", "timeout":
		return red, true
	case "running":
		return accent.Bold(true), true
	}
	return style, false
}

// testMark is the short form for the list, which wraps: "tests ✓", "tests ✗" (also for a timeout) or "testing".
func testMark(t task) string {
	switch t.Test {
	case "pass":
		return "tests ✓"
	case "running":
		return "testing"
	}
	return "tests ✗"
}

// testText is the result with the commit it is about, for the panel: "tests: pass @ a1b2c3d".
func testText(t task) string {
	style, ok := testStyle(t)
	if !ok {
		return ""
	}
	s := faint.Render("tests: ") + style.Render(t.Test)
	if t.TestSHA != "" {
		s += faint.Render(" @ " + clean(t.TestSHA, 7))
	}
	return s
}

// notAgreedText warns of an idle task whose reviewer's last verdict is no Ship: nobody ran the tests or the senior, and
// whether to is yours to decide (v). cobi decides when it is so (not_agreed); a task that is not idle has nothing to decide.
func notAgreedText(t task) string {
	if !t.NotAgreed || t.State != "idle" {
		return ""
	}
	return red.Bold(true).Render("⚠ reviewer did not agree") + faint.Render(" · ") +
		accent.Bold(true).Render("v") + faint.Render(" runs the senior")
}

// seniorText is what the senior last said, with the commit: "senior: LGTM @ a1b2c3d" or "senior: has notes @ ...".
// The number of its runs alone reads like approvals.
func seniorText(t task) string {
	var s string
	switch t.SeniorVerdict {
	case "lgtm":
		s = green.Render("LGTM")
	case "changes":
		s = red.Render("has notes")
	default:
		return ""
	}
	return faint.Render("senior: ") + s + faint.Render(" @ "+clean(t.SeniorSHA, 7))
}

// panel is the right pane: the selected task's screen, timeline or senior review.
func (m *model) panel(w, h int) []string {
	inner, rows := w-4, h-2
	names := []string{"live", "activity", "senior"}
	for i, n := range names {
		if tab(i) == m.tab {
			names[i] = accent.Bold(true).Render(n)
		} else {
			names[i] = faint.Render(n)
		}
	}
	tabs := strings.Join(names, line.Render(" │ "))
	t, ok := m.selected()
	if !ok {
		return box(tabs, nil, w, h, line)
	}
	name := cut(clean(t.Project, 60)+"/"+clean(t.ID, 40), max(6, w-6-lipgloss.Width(tabs)-4))
	title := withCounter(bright.Render(name)+line.Render(" ── ")+tabs, t, w-6)

	var lines []string
	switch m.tab {
	case tabLive:
		lines = m.live(t, inner, rows)
	case tabActivity:
		lines = m.activity(t, rows)
	case tabSenior:
		lines = m.senior(t, inner, rows)
	}
	return box(title, lines, w, h, line)
}

// senior is the log of the last senior review, wrapped, with its end on screen.
func (m *model) senior(t task, inner, rows int) []string {
	switch {
	case m.screenKey != t.key() || !m.screenSenior:
		return []string{faint.Render("reading…")}
	case m.screenErr != "":
		return []string{faint.Render(clean(m.screenErr, 300))}
	case strings.TrimSpace(m.screen) == "":
		return []string{faint.Render("nothing in the senior's log yet")}
	}
	log := strings.Split(strings.TrimRight(m.screen, "\n"), "\n")
	var lines []string
	for i := len(log) - 1; i >= 0 && len(lines) < rows; i-- {
		lines = append(wrapTo(clean(log[i], maxScreen), inner), lines...)
	}
	return lines[max(0, len(lines)-rows):]
}

// withCounter puts the task's review totals at the right end of a pane title of w columns: shortened,
// or left out, when the title leaves no room.
func withCounter(title string, t task, w int) string {
	for _, format := range []string{counterLong, counterShort} {
		c := counter(t, format)
		if gap := w - lipgloss.Width(title) - lipgloss.Width(c) - 2; gap > 0 {
			return title + " " + line.Render(strings.Repeat("─", gap)) + " " + faint.Render(c)
		}
	}
	return title
}

// The run totals of a task (reviewer, senior, tester), in the list and in the panel title.
const (
	counterLong  = "review %d · senior %d · tester %d"
	counterShort = "r%d s%d t%d"
)

func counter(t task, format string) string {
	return fmt.Sprintf(format, t.Reviews, t.SeniorRuns, t.TesterRuns)
}

func reviewer(v *verdict) string {
	if v == nil {
		return "no verdict yet"
	}
	say := "not Ship"
	if v.Ship {
		say = "Ship"
	}
	return say + " @ " + clean(v.SHA, 7)
}

func (m *model) live(t task, inner, rows int) []string {
	var info []string
	if rows >= 6 {
		now := faint.Render("—")
		if !over(t.State) {
			if e, ok := m.hist.running(t.key()); ok {
				now = bright.Render(toolIcon(e.Tool) + " " + clean(e.Summary, 200))
			}
		}
		info = []string{
			line.Render(strings.Repeat("─", inner)),
			faint.Render("branch "+clean(t.Branch, 60)+" · reviewer: ") + muted.Render(reviewer(t.Verdict)),
			faint.Render("now running: ") + now,
		}
		if s := notAgreedText(t); s != "" {
			info = append(info, s)
		}
		var results []string
		for _, s := range []string{testText(t), seniorText(t)} {
			if s != "" {
				results = append(results, s)
			}
		}
		if len(results) > 0 && rows >= 8 {
			info = append(info, strings.Join(results, faint.Render(" · ")))
		}
		for _, l := range conflictLines(t) {
			if rows-len(info) > 4 { // the screen keeps at least four rows
				info = append(info, l)
			}
		}
	}
	if bar := m.resourceBar(t.key(), inner); bar != "" && rows-len(info) >= 2 {
		info = append(info, bar)
	}
	height := rows - len(info)

	var screen []string
	switch {
	case m.screenKey != t.key() || m.screenSenior:
		screen = []string{faint.Render("reading…")}
	case m.screenErr != "":
		screen = []string{faint.Render(clean(m.screenErr, 300))}
	default:
		for _, s := range strings.Split(strings.TrimRight(m.screen, " \n"), "\n") {
			s = strings.TrimRight(clean(s, 1000), " ")
			if strings.Trim(s, "─") == "" { // a rule as wide as the agent's window: one row is enough
				s = strings.Repeat("─", min(lipgloss.Width(s), inner))
			}
			screen = append(screen, wrapTo(s, inner)...) // the agent's window is often wider than the panel
		}
	}
	screen = screen[max(0, len(screen)-height):] // the bottom is where the agent is
	for len(screen) < height {
		screen = append(screen, "")
	}
	return append(screen, info...)
}

func toolIcon(tool string) string {
	switch tool {
	case "Edit":
		return "✎"
	case "Write":
		return "✚"
	case "Read":
		return "◎"
	case "Bash":
		return "▶"
	case "Task", "Agent":
		return "◆"
	}
	return "•"
}

func clock(ts int64) string { return time.Unix(ts, 0).Format("15:04:05") }

func (m *model) activity(t task, rows int) []string {
	entries := m.hist.timeline[t.key()]
	if len(entries) == 0 {
		return []string{faint.Render("nothing from this task yet")}
	}
	var lines []string
	for _, e := range entries[max(0, len(entries)-rows):] {
		s := faint.Render(clock(e.TS)) + " "
		switch e.Kind {
		case "activity":
			mark := " "
			switch {
			case e.open:
				mark = accent.Render("…")
			case e.OK != nil && *e.OK:
				mark = muted.Render("✓")
			case e.OK != nil:
				mark = red.Render("✗")
			}
			text := clean(e.Summary, 200)
			if toolIcon(e.Tool) == "•" {
				text = clean(e.Tool, 40) + " " + text
			}
			s += accent.Render(toolIcon(e.Tool)) + " " + mark + " " + muted.Render(text)
		case "state":
			_, label, style := look(e.State)
			s += faint.Render("—   ") + style.Render(label)
		case "audit":
			s += levelStyle(e.Level).Render("⚠   " + clean(e.Level, 12) + "  " + clean(e.Title, 120))
		}
		lines = append(lines, s)
	}
	return lines
}

func levelStyle(level string) lipgloss.Style {
	switch strings.ToLower(level) {
	case "critical":
		return red.Bold(true)
	case "high":
		return red
	case "info":
		return faint
	}
	return accent
}

func (m *model) auditPane(w, h int) []string {
	var lines []string
	if len(m.hist.audit) == 0 {
		lines = []string{faint.Render("no security events")}
	}
	for _, e := range m.hist.audit[:min(len(m.hist.audit), h-2)] {
		_, id, _ := strings.Cut(clean(e.Task, 100), "/")
		s := faint.Render(clock(e.TS)) + "  " + bright.Render(fit(id, 16)) + "  " +
			levelStyle(e.Level).Render(clean(e.Level, 12)) + "  " + muted.Render(clean(e.Title, 120))
		if len(e.Suspects) > 0 {
			s += faint.Render("  ↳ " + clean(e.Suspects[0], 80))
		}
		if e.Repeats > 0 {
			s += faint.Render(fmt.Sprintf("   (+%d more)", e.Repeats))
		}
		lines = append(lines, s)
	}
	return box(accent.Render("audit"), lines, w, h, line)
}

func (m *model) statusLine(w int) string {
	style := muted
	if m.statusErr {
		style = red
	}
	return fit(" "+style.Render(clean(m.status, 500)), w)
}

var keys = [][2]string{
	{"↑↓", "task"}, {"enter", "go to window"}, {"m", "message"}, {"s", "start"}, {"o", "open"},
	{"d", "diff"}, {"t", "top"}, {"x", "test"}, {"v", "senior"}, {"p", "freeze"}, {"u", "sync"}, {"k", "kill"}, {"r", "rm"}, {"tab", "panel"}, {"?", "help"}, {"q", "quit"},
}

func (m *model) keysLine(w int) string {
	var parts []string
	for _, k := range keys {
		parts = append(parts, accent.Bold(true).Render(k[0])+" "+muted.Render(k[1]))
	}
	return fit(" "+strings.Join(parts, "  "), w)
}

func (m *model) popupWidth() int { return min(80, m.width-4) }

// popup draws the open dialog, at most maxH lines; the last one, with the keys, always shows.
func (m *model) popup(maxH int) string {
	w := m.popupWidth()
	inner := w - 4
	wrap := func(style lipgloss.Style, s string) []string {
		return strings.Split(style.Render(lipgloss.Wrap(s, inner, "")), "\n")
	}
	d, border := m.dlg, accent
	var title, footer string
	var body []string
	switch d.kind {
	case dlgHelp:
		title, footer = "keys", "any key closes"
		for _, k := range [][2]string{
			{"↑ ↓", "choose a task"},
			{"enter", "go to its window in cobi tmux"},
			{"m", "write it a message (ctrl+s sends)"},
			{"s", "start its agent again"},
			{"o", "open a window for a running agent"},
			{"d", "diff of the commits you have not applied"},
			{"t", "processes in its container, busiest first"},
			{"x", "run the project's tests on its commits (the result shows in the list)"},
			{"v", "senior review of its commits now (uses your limits, sends notes to the agent; asks first)"},
			{"p", "freeze its container, or resume it"},
			{"u", "give the agent the newest main to merge"},
			{"k", "kill its container (the clone stays)"},
			{"r", "remove the task: container and clone"},
			{"tab", "live screen, activity, senior"},
			{"q", "quit"},
		} {
			body = append(body, accent.Render(fit(k[0], 7))+muted.Render(k[1]))
		}
	case dlgStart:
		title, footer = "start", "[Y/n]   esc cancels"
		body = wrap(bright, "start "+clean(d.task.key(), 100)+": continue the last conversation? (n = fresh start, same clone)")
	case dlgKill:
		title, footer = "kill", "[y/N]"
		body = wrap(bright, "kill "+clean(d.task.Container, 70)+" ("+clean(d.task.key(), 100)+")? The clone stays, restart it with s.")
	case dlgFreeze:
		title, footer = "freeze", "[y/N]"
		body = wrap(bright, "freeze "+clean(d.task.Container, 70)+" ("+clean(d.task.key(), 100)+")? Its processes stop at once and keep their memory. p resumes them.")
	case dlgUnfreeze:
		title, footer = "resume", "[y/N]"
		if d.task.FrozenByUser {
			body = wrap(bright, "resume "+clean(d.task.Container, 70)+" ("+clean(d.task.key(), 100)+")?")
		} else {
			border = red
			body = wrap(bright, clean(d.task.key(), 100)+" was not frozen by you: coi's security monitoring may have done it. Look at the audit pane (or cobi audit) first. Resume it anyway?")
		}
	case dlgSenior:
		title, footer = "senior review", "[y/N]"
		body = wrap(bright, "run the senior review of "+clean(d.task.key(), 100)+" now? It takes minutes, uses your Claude limits and sends its notes to the agent. This program may be closed meanwhile.")
	case dlgSync:
		title, footer = "sync", "[y/N]"
		body = wrap(bright, "sync "+clean(d.task.key(), 100)+": put the newest origin main into its clone and tell the agent to merge it?")
	case dlgRemove:
		title, footer = "remove", "[y/N]"
		body = wrap(bright, "remove "+clean(d.task.key(), 100)+": stop "+clean(d.task.Container, 70)+" and delete its clone?")
	case dlgForce:
		title, footer, border = "rm failed", "[y/N]", red
		said := strings.Split(strings.TrimSpace(d.why), "\n")
		for _, s := range said[max(0, len(said)-6):] {
			body = append(body, wrap(muted, clean(s, 300))...)
		}
		body = append(body, "")
		body = append(body, wrap(bright, "Drop "+clean(d.task.key(), 100)+" for good with --force? Agent work you have not applied is lost.")...)
	case dlgMessage:
		title, footer = "message to "+clean(d.task.key(), 100), "ctrl+s send   esc close"
		body = strings.Split(m.input.View(), "\n")
	case dlgAlert:
		e := d.alert
		title, footer, border = "⚠ "+clean(e.Level, 12)+" alert", "k kill   m message   esc close", red
		body = wrap(bright.Bold(true), clean(e.Title, 120))
		body = append(body, faint.Render(clean(e.Task, 100)+" · "+clock(e.TS)), "")
		body = append(body, wrap(muted, clean(e.Description, 500))...)
		if len(e.Suspects) > 0 {
			body = append(body, "", faint.Render("running then:"))
			for _, s := range e.Suspects[:min(len(e.Suspects), 5)] {
				body = append(body, wrap(muted, "↳ "+clean(s, 200))...)
			}
		}
	}
	body = body[:max(0, min(len(body), maxH-4))]
	body = append(body, "", faint.Render(footer))
	return strings.Join(box(bright.Render(title), body, w, len(body)+2, border), "\n")
}
