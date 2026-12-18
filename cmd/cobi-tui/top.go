// Resource use of the agents' containers: `cobi top --json` every few seconds, the CPU history behind
// the sparkline, and the one-line bar and list field that show it.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"math"
	"slices"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

const (
	topEvery   = 5                // seconds between two reads; one at a time, and coi samples for a second
	topTimeout = 20 * time.Second // a read that takes longer is dropped
	topFresh   = 20 * time.Second // numbers older than this are not shown: the reads fail or stalled
	maxTop     = 1 << 20          // bytes of `top --json`
	cpuSamples = 20               // CPU readings per task behind the sparkline
)

// usage is one line of `cobi top --json`: what a task's container uses. MB, and MB/s for the rates.
type usage struct {
	Project    string  `json:"project"`
	ID         string  `json:"id"`
	CPU        float64 `json:"cpu"` // percent of one core
	MemMB      float64 `json:"mem_mb"`
	MemLimitMB float64 `json:"mem_limit_mb"`
	DiskR      float64 `json:"disk_r"`
	DiskW      float64 `json:"disk_w"`
	NetRx      float64 `json:"net_rx"`
	NetTx      float64 `json:"net_tx"`
}

func (u usage) valid() bool {
	for _, v := range []float64{u.CPU, u.MemMB, u.MemLimitMB, u.DiskR, u.DiskW, u.NetRx, u.NetTx} {
		if v < 0 || v >= 1e12 {
			return false
		}
	}
	return (task{Project: u.Project, ID: u.ID}).check() == nil
}

// parseTop reads the lines of `cobi top --json`, by task key. A line that is broken, of another version or
// not plain numbers is skipped: the bar shows less, and says nothing.
func parseTop(data []byte) map[string]usage {
	out := map[string]usage{}
	_ = readLines(bytes.NewReader(data), func(line []byte) error {
		var u usage
		if v, err := versionOf(line); err != nil || v != fmt.Sprint(contract) || json.Unmarshal(line, &u) != nil || !u.valid() {
			return nil
		}
		out[(task{Project: u.Project, ID: u.ID}).key()] = u
		return nil
	})
	return out
}

// top reads the use of all running containers.
func (c *client) top(ctx context.Context) (map[string]usage, error) {
	ctx, cancel := context.WithTimeout(ctx, topTimeout)
	defer cancel()
	out, err := read(poller(ctx, c.cobi, "top", "--json"), "cobi top --json", maxTop)
	if err != nil {
		return nil, err
	}
	return parseTop(out), nil
}

// topMsg is the end of a read.
type topMsg struct {
	use map[string]usage
	err error
}

// topCmd starts a read, unless one is on the way: a slow coi never makes them pile up.
func (m *model) topCmd() tea.Cmd {
	if m.topping {
		return nil
	}
	m.topping = true
	return func() tea.Msg {
		use, err := m.be.top(m.ctx)
		return topMsg{use, err}
	}
}

// gotTop takes a read. A failed one says nothing: the numbers on screen go stale and disappear by themselves.
func (m *model) gotTop(msg topMsg) {
	m.topping = false
	if msg.err != nil {
		return
	}
	m.use, m.useAt = msg.use, m.now()
	history := make(map[string][]float64, len(msg.use)) // only tasks that run: the others start again
	for key, u := range msg.use {
		samples := append(slices.Clone(m.cpu[key]), u.CPU)
		history[key] = samples[max(0, len(samples)-cpuSamples):]
	}
	m.cpu = history
}

// usageOf is what the task's container uses, while the numbers are fresh.
func (m *model) usageOf(key string) (usage, bool) {
	u, ok := m.use[key]
	return u, ok && m.now().Sub(m.useAt) <= topFresh
}

// sparkline draws samples, tallest at 100% of a core or at the largest sample if that is more.
func sparkline(samples []float64) string {
	most := 100.0
	for _, v := range samples {
		most = max(most, v)
	}
	bars := []rune("▁▂▃▄▅▆▇█")
	out := make([]rune, len(samples))
	for i, v := range samples {
		out[i] = bars[int(math.Round(v/most*float64(len(bars)-1)))]
	}
	return string(out)
}

// number is a rate or a size with at most one decimal: "0", "3", "0.1", "40".
func number(v float64) string {
	if v < 0.05 {
		return "0"
	}
	s := fmt.Sprintf("%.1f", v)
	if v >= 9.95 {
		s = fmt.Sprintf("%.0f", v)
	}
	return strings.TrimSuffix(s, ".0")
}

// size is MB as "512M" or "2.1G".
func size(mb float64) string {
	if mb >= 1024 {
		return number(mb/1024) + "G"
	}
	return fmt.Sprintf("%.0fM", mb)
}

func memText(u usage) string {
	if u.MemLimitMB > 0 {
		return size(u.MemMB) + "/" + size(u.MemLimitMB)
	}
	return size(u.MemMB)
}

// resourceBar is one line of at most w columns: cpu with its sparkline, memory, disk, network. What does not
// fit is left out from the right.
func (m *model) resourceBar(key string, w int) string {
	u, ok := m.usageOf(key)
	if !ok {
		return ""
	}
	value := func(label, v string) string { return faint.Render(label+" ") + muted.Render(v) }
	cpu := value("cpu", fmt.Sprintf("%.0f%%", u.CPU))
	if len(m.cpu[key]) > 1 {
		cpu += " " + accent.Render(sparkline(m.cpu[key]))
	}
	parts := []string{
		cpu,
		value("mem", memText(u)),
		value("disk", "r "+number(u.DiskR)+" w "+number(u.DiskW)+" MB/s"),
		value("net", number(u.NetRx+u.NetTx)+" MB/s"),
	}
	bar := parts[0]
	for _, p := range parts[1:] {
		if lipgloss.Width(bar)+2+lipgloss.Width(p) > w {
			break
		}
		bar += "  " + p
	}
	return cut(bar, w)
}

// usageField is the short form in the task list: "cpu 12% 2.1G"; "" without fresh numbers.
func (m *model) usageField(key string) string {
	u, ok := m.usageOf(key)
	if !ok {
		return ""
	}
	return fmt.Sprintf("cpu %.0f%% %s", u.CPU, size(u.MemMB))
}
