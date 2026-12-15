// What the event stream said, as the screen shows it: a timeline per task, the audit list and
// the activity per minute.
package main

import "slices"

const (
	maxTimeline = 500
	maxAudit    = 200
	maxSeen     = 4000
	sparkMin    = 15
)

type entry struct {
	event
	open bool // a tool call with no result yet
}

type history struct {
	timeline map[string][]entry
	perMin   map[string]map[int64]int
	audit    []event // newest first

	state map[string]string // the latest state of each task

	// A restarted `cobi events` sends old lines again, and two calls in one second print the same
	// line. So a line is old while this run has sent it no more often than it is stored.
	stored, sent map[string]int
	order        []string
}

func newHistory() *history {
	return &history{
		timeline: map[string][]entry{},
		perMin:   map[string]map[int64]int{},
		state:    map[string]string{},
		stored:   map[string]int{},
		sent:     map[string]int{},
	}
}

// restarted is called when `cobi events` ended and will be started again.
func (h *history) restarted() { clear(h.sent) }

// over says that nothing runs in a task with this state.
func over(state string) bool {
	switch state {
	case "idle", "exited", "gone", "stopped":
		return true
	}
	return false
}

// add stores an event and reports whether it is new.
func (h *history) add(e event) bool {
	if e.Kind == "state" {
		if h.state[e.Task] == e.State { // sent again after a restart, with a new time
			return false
		}
		h.state[e.Task] = e.State
	}
	if h.sent[e.raw]++; h.sent[e.raw] <= h.stored[e.raw] {
		return false
	}
	h.stored[e.raw]++
	h.order = append(h.order, e.raw)
	if len(h.order) > maxSeen {
		old := h.order[0]
		h.order = h.order[1:]
		if h.stored[old]--; h.stored[old] == 0 {
			delete(h.stored, old)
			delete(h.sent, old)
		}
	}

	line := h.timeline[e.Task]
	switch e.Kind {
	case "activity":
		if h.perMin[e.Task] == nil {
			h.perMin[e.Task] = map[int64]int{}
		}
		h.perMin[e.Task][e.TS/60]++
		if e.Phase == "post" {
			if i := openCall(line, e); i >= 0 {
				line[i].Phase, line[i].OK, line[i].open = "post", e.OK, false
				return true
			}
			line = insert(line, entry{event: e})
		} else {
			// cobi sends a task's state before its old calls: one without a result may be over already.
			line = insert(line, entry{event: e, open: !over(h.state[e.Task])})
		}
	case "state":
		if over(e.State) { // whatever we missed
			for i := range line {
				line[i].open = false
			}
		}
		line = insert(line, entry{event: e})
	case "audit":
		line = insert(line, entry{event: e})
		at, _ := slices.BinarySearchFunc(h.audit, e.TS, func(a event, ts int64) int {
			if a.TS > ts {
				return -1
			}
			return 1
		})
		h.audit = slices.Insert(h.audit, at, e)
		h.audit = h.audit[:min(len(h.audit), maxAudit)]
	}
	h.timeline[e.Task] = line[max(0, len(line)-maxTimeline):]
	return true
}

// insert keeps a timeline in the order of the times: cobi sends a task's state, stamped now,
// before its older calls.
func insert(line []entry, e entry) []entry {
	i := len(line)
	for i > 0 && line[i-1].TS > e.TS {
		i--
	}
	return slices.Insert(line, i, e)
}

// openCall finds the call a result belongs to: the latest one without a result that has the same
// tool and summary, running or not, else the latest running one of the same tool.
func openCall(line []entry, post event) int {
	sameTool := -1
	for i := len(line) - 1; i >= 0; i-- {
		if line[i].Phase != "pre" || line[i].Tool != post.Tool {
			continue
		}
		if line[i].Summary == post.Summary {
			return i
		}
		if sameTool < 0 && line[i].open {
			sameTool = i
		}
	}
	return sameTool
}

// running is the latest tool call of a task that has no result yet.
func (h *history) running(key string) (event, bool) {
	line := h.timeline[key]
	for i := len(line) - 1; i >= 0; i-- {
		if line[i].open {
			return line[i].event, true
		}
	}
	return event{}, false
}

// spark draws the activity events per minute of the last 15 minutes; "" when there was none.
func (h *history) spark(key string, now int64) string {
	minutes := h.perMin[key]
	var counts [sparkMin]int
	most := 0
	for i := range counts {
		counts[i] = minutes[now/60-int64(sparkMin-1-i)]
		most = max(most, counts[i])
	}
	for m := range minutes {
		if m <= now/60-sparkMin {
			delete(minutes, m)
		}
	}
	if most == 0 {
		return ""
	}
	bars := []rune("▁▂▃▄▅▆▇█")
	out := make([]rune, sparkMin)
	for i, n := range counts {
		out[i] = bars[(n*(len(bars)-1)+most-1)/most]
	}
	return string(out)
}
