// Talking to cobi: the data commands (ls --json, events, peek) and the commands behind the keys.
// cobi's contract version 1; nothing here reads cobi's files.
package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"

	tea "charm.land/bubbletea/v2"
)

const (
	contract   = 1
	maxList    = 4 << 20  // bytes of `ls --json`
	maxScreen  = 64 << 10 // bytes of `peek`, the end of it
	maxLine    = 64 << 10 // bytes of one event; longer lines are skipped
	maxMessage = 4 << 10  // bytes kept of a command's output, to say why it failed
)

var (
	idRE      = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,30}$`)
	projectRE = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)
)

type task struct {
	Project         string   `json:"project"`
	ID              string   `json:"id"`
	Branch          string   `json:"branch"`
	State           string   `json:"state"`
	BeatMin         *int     `json:"beat_min"`
	Container       string   `json:"container"`
	ContainerStatus string   `json:"container_status"`
	Window          *int     `json:"window"`
	Verdict         *verdict `json:"verdict"`
	Reviews         int      `json:"reviews"`     // reviewer runs in all
	SeniorRuns      int      `json:"senior_runs"` // senior reviews in all
	TesterRuns      int      `json:"tester_runs"` // test runs in all
	SeniorRunning   bool     `json:"senior_running"`
	SeniorVerdict   string   `json:"senior_verdict"` // what the senior last said: lgtm or changes, "" for nothing yet
	SeniorSHA       string   `json:"senior_sha"`     // the commit that is about
	FrozenByUser    bool     `json:"frozen_by_user"` // cobi freeze did it, not coi's monitoring
	Test            string   `json:"test"`           // the tester: pass, fail, timeout, running or none
	TestSHA         string   `json:"test_sha"`       // the commit that result is about, "" for none
	DocsMerge       bool     `json:"docs_merge"`     // the agent merges a commit with only Markdown conflicts: no review
	NotAgreed       bool     `json:"not_agreed"`     // idle on a reviewer verdict that is no Ship: no tests, no senior review ran
	Conflicts       *clash   `json:"conflicts"`      // would-be conflicts with main and other tasks; nil: not computed yet
}

// clash is the early warning of cobi watch: the files of the task that would conflict with origin/main, and with each
// other task of its project. Every name comes from an agent.
type clash struct {
	Main  []string `json:"main"`
	Tasks []struct {
		ID    string   `json:"id"`
		Files []string `json:"files"`
	} `json:"tasks"`
}

type verdict struct {
	Ship bool   `json:"ship"`
	SHA  string `json:"sha"`
}

func (t task) key() string { return t.Project + "/" + t.ID }

// check refuses names that could turn into a path or an option of a command.
func (t task) check() error {
	if !projectRE.MatchString(t.Project) || !idRE.MatchString(t.ID) {
		return fmt.Errorf("refusing: bad task name %q", clean(t.key(), 80))
	}
	return nil
}

type limits struct {
	H  float64 `json:"h"`
	HR *int64  `json:"hr"`
	D  float64 `json:"d"`
	TS int64   `json:"ts"`
}

type snapshot struct {
	Now    int64   `json:"now"`
	Tasks  []task  `json:"tasks"`
	Limits *limits `json:"limits"`
}

type event struct {
	TS          int64    `json:"ts"`
	Task        string   `json:"task"`
	Kind        string   `json:"kind"`
	State       string   `json:"state"`
	Phase       string   `json:"phase"`
	Tool        string   `json:"tool"`
	Summary     string   `json:"summary"`
	OK          *bool    `json:"ok"`
	Level       string   `json:"level"`
	Title       string   `json:"title"`
	Description string   `json:"description"`
	Suspects    []string `json:"suspects"`
	Repeats     int      `json:"repeats"`

	raw string // the line, to drop what a restarted stream sends again
}

type versionError struct{ got string }

func (e versionError) Error() string {
	return fmt.Sprintf("cobi speaks contract version %q, this cobi-tui only %d: update cobi, or rebuild cobi-tui",
		clean(e.got, 20), contract)
}

// versionOf returns the "v" of a JSON object as written; "" when there is none.
func versionOf(data []byte) (string, error) {
	var head struct {
		V json.RawMessage `json:"v"`
	}
	err := json.Unmarshal(data, &head)
	return string(head.V), err
}

func parseSnapshot(data []byte) (snapshot, error) {
	var s snapshot
	v, err := versionOf(data)
	if err != nil {
		return s, errors.New("cobi ls --json did not print JSON: this cobi has no contract version 1")
	}
	if v != fmt.Sprint(contract) {
		return s, versionError{v}
	}
	if err := json.Unmarshal(data, &s); err != nil {
		return s, fmt.Errorf("cobi ls --json: %w", err)
	}
	return s, nil
}

// parseEvent reads one line of `cobi events`. ok is false for a line to skip: broken, or of an
// unknown kind. The only error is another contract version.
func parseEvent(line []byte) (e event, ok bool, err error) {
	v, jerr := versionOf(line)
	if jerr != nil || v == "" {
		return e, false, nil
	}
	if v != fmt.Sprint(contract) {
		return e, false, versionError{v}
	}
	if json.Unmarshal(line, &e) != nil || e.TS <= 0 {
		return e, false, nil
	}
	project, id, found := strings.Cut(e.Task, "/")
	if !found || (task{Project: project, ID: id}).check() != nil {
		return e, false, nil
	}
	switch e.Kind {
	case "state", "activity", "audit":
		e.raw = string(line)
		return e, true, nil
	}
	return e, false, nil
}

type client struct {
	cobi     string // absolute path
	projects string // absolute path of $COBI_PROJECTS
}

func newClient() (*client, error) {
	name := os.Getenv("COBI_BIN")
	if name == "" {
		name = "cobi"
	}
	bin, err := exec.LookPath(name)
	if err == nil {
		bin, err = filepath.Abs(bin)
	}
	if err != nil {
		return nil, fmt.Errorf("cannot find cobi (set COBI_BIN, or put cobi on PATH): %w", err)
	}
	projects := os.Getenv("COBI_PROJECTS")
	if projects == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return nil, err
		}
		projects = filepath.Join(home, "workspace")
	} else if projects, err = filepath.Abs(projects); err != nil {
		return nil, err
	} else if err = os.Setenv("COBI_PROJECTS", projects); err != nil { // cobi runs in other directories
		return nil, err
	}
	return &client{cobi: bin, projects: projects}, nil
}

// tail keeps the last max bytes written to it.
type tail struct {
	max int
	b   []byte
}

func (t *tail) Write(p []byte) (int, error) {
	t.b = append(t.b, p...)
	if n := len(t.b) - t.max; n > 0 {
		t.b = t.b[:copy(t.b, t.b[n:])]
	}
	return len(p), nil
}

// lastLine is the reason a command gave for failing.
func lastLine(out string) string {
	out = strings.TrimSpace(out)
	return out[strings.LastIndexByte(out, '\n')+1:]
}

// poller builds a command that runs in its own process group, so that cancelling it also ends what
// it started (cobi is a shell script).
func poller(ctx context.Context, name string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM) }
	cmd.WaitDelay = 2 * time.Second
	return cmd
}

// read runs a data command and returns the end of its output, at most max bytes.
func read(cmd *exec.Cmd, what string, max int) ([]byte, error) {
	out, msg := &tail{max: max}, &tail{max: maxMessage}
	cmd.Stdout, cmd.Stderr = out, msg
	if err := cmd.Run(); err != nil {
		if line := lastLine(string(msg.b)); line != "" {
			return nil, fmt.Errorf("%s: %s", what, line)
		}
		return nil, fmt.Errorf("%s: %w", what, err)
	}
	return out.b, nil
}

func (c *client) list(ctx context.Context) (snapshot, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	out, err := read(poller(ctx, c.cobi, "ls", "--json"), "cobi ls --json", maxList)
	if err != nil {
		return snapshot{}, err
	}
	return parseSnapshot(out)
}

// dir is the project directory of a task, where cobi commands that take its id must run.
func (c *client) dir(t task) (string, error) {
	if err := t.check(); err != nil {
		return "", err
	}
	return filepath.Join(c.projects, t.Project), nil
}

// peek reads the agent's screen, or with "--senior" the log of the last senior review.
func (c *client) peek(ctx context.Context, t task, flags ...string) (string, error) {
	dir, err := c.dir(t)
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := poller(ctx, c.cobi, append([]string{"peek", t.ID}, flags...)...)
	cmd.Dir = dir
	out, err := read(cmd, "cobi peek", maxScreen)
	return string(out), err
}

// command builds `cobi <verb> <id> [args]` for a task. It has no time limit: killing cobi in the
// middle of an rm or a start would leave the task half done.
func (c *client) command(t task, verb string, args ...string) (*exec.Cmd, error) {
	dir, err := c.dir(t)
	if err != nil {
		return nil, err
	}
	cmd := exec.Command(c.cobi, append([]string{verb, t.ID}, args...)...)
	cmd.Dir = dir
	return cmd, nil
}

// output runs an action command and returns what it printed (the end of it).
func output(cmd *exec.Cmd) (string, error) {
	out := &tail{max: maxMessage}
	cmd.Stdout, cmd.Stderr = out, out
	cmd.WaitDelay = 5 * time.Second // a background child may hold the pipe open
	// No terminal: git and ssh (cobi sync fetches origin) would ask for a password on /dev/tty, in the middle of
	// the screen. Without one they fail, and the message shows.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	err := cmd.Run()
	if errors.Is(err, exec.ErrWaitDelay) {
		err = nil
	}
	return string(out.b), err
}

// detached runs cmd until it ends, as a run that outlives this program: no terminal, no pipe to us (its next write would
// end it with SIGPIPE once we have quit). Its output goes nowhere, so cobi must say what went wrong itself.
func detached(cmd *exec.Cmd) error {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	return cmd.Run()
}

func tmux(args ...string) *exec.Cmd {
	return exec.Command("tmux", append([]string{"-L", "cobi"}, args...)...)
}

func selectWindow(index int) (string, error) {
	return output(tmux("select-window", "-t", fmt.Sprintf("agents:%d", index)))
}

// openWindow does what `o` does: go to the task's window, or make one that attaches
// to its running agent. The window runs `cobi attach`, which gives coi the config that cobi wants.
func (c *client) openWindow(t task) (string, error) {
	dir, err := c.dir(t)
	if err != nil {
		return "", err
	}
	list, _ := output(tmux("list-windows", "-t", "agents", "-F", "#I #W")) // no server: new-window says so
	for _, line := range strings.Split(list, "\n") {
		if index, name, _ := strings.Cut(line, " "); name == t.key() {
			return output(tmux("select-window", "-t", "agents:"+index))
		}
	}
	if t.State == "stopped" || t.State == "gone" {
		return "", fmt.Errorf("no agent runs in %s: press s to start it", t.key())
	}
	// The window gets the tmux server's environment, which may differ from ours in what cobi reads.
	args := []string{"new-window", "-t", "agents", "-n", t.key(), "-c", dir, "-e", "COBI_PROJECTS=" + c.projects}
	for _, name := range []string{"COBI_STATE", "COI_CONTAINER_PREFIX"} {
		if value, ok := os.LookupEnv(name); ok {
			args = append(args, "-e", name+"="+value)
		}
	}
	return output(tmux(append(args, c.cobi, "attach", t.ID)...))
}

// streamMsg says that `cobi events` died; it is restarted.
type streamMsg struct{ err error }

// fatalMsg ends the program.
type fatalMsg struct{ err error }

type eventMsg struct{ event event }

// streamEvents keeps `cobi events` running until ctx ends and sends what it says.
func (c *client) streamEvents(ctx context.Context, ch chan<- tea.Msg) {
	send := func(m tea.Msg) {
		select {
		case ch <- m:
		case <-ctx.Done():
		}
	}
	delay := time.Second
	for ctx.Err() == nil {
		started := time.Now()
		err := c.readEvents(ctx, send)
		var version versionError
		if errors.As(err, &version) {
			send(fatalMsg{err})
			return
		}
		if ctx.Err() != nil {
			return
		}
		if time.Since(started) > 30*time.Second {
			delay = time.Second
		}
		send(streamMsg{err})
		select {
		case <-ctx.Done():
		case <-time.After(delay):
		}
		delay = min(2*delay, 30*time.Second)
	}
}

// readEvents runs `cobi events` once and returns when it ends, saying why.
func (c *client) readEvents(ctx context.Context, send func(tea.Msg)) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := poller(ctx, c.cobi, "events")
	pr, pw := io.Pipe()
	msg := &tail{max: maxMessage}
	cmd.Stdout, cmd.Stderr = pw, msg
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("cobi events: %w", err)
	}
	ended := make(chan struct{})
	go func() {
		defer close(ended)
		err := cmd.Wait()
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) // whatever it left behind
		if line := lastLine(string(msg.b)); line != "" {
			err = errors.New(line)
		} else if err == nil {
			err = errors.New("it ended")
		}
		pw.CloseWithError(fmt.Errorf("cobi events: %w", err))
	}()
	err := readLines(pr, func(line []byte) error {
		e, ok, err := parseEvent(line)
		if ok {
			send(eventMsg{e})
		}
		return err
	})
	pr.Close()
	cancel()
	<-ended
	return err
}

// readLines calls f for each line of at most maxLine bytes until the reader or f fails.
func readLines(r io.Reader, f func([]byte) error) error {
	br := bufio.NewReaderSize(r, maxLine)
	long := false
	for {
		line, err := br.ReadSlice('\n')
		if errors.Is(err, bufio.ErrBufferFull) {
			long = true
			continue
		}
		if line = bytes.TrimSpace(line); !long && len(line) > 0 {
			if ferr := f(line); ferr != nil {
				return ferr
			}
		}
		long = false
		if err != nil {
			return err
		}
	}
}

// foreground gives the terminal to a command, and waits for Enter when it failed so that its
// message can be read.
type foreground struct{ *exec.Cmd }

func (f foreground) SetStdin(r io.Reader)  { f.Stdin = r }
func (f foreground) SetStdout(w io.Writer) { f.Stdout = w }
func (f foreground) SetStderr(w io.Writer) { f.Stderr = w }

func (f foreground) Run() error {
	err := f.Cmd.Run()
	if err != nil {
		fmt.Fprint(f.Stdout, "\npress Enter to go back ")
		_, _ = bufio.NewReader(f.Stdin).ReadString('\n')
	}
	return err
}

// pager shows the output of src in `less -R` (or in delta, see diffPager), without a shell in between.
type pager struct{ src, less *exec.Cmd }

func newPager(src *exec.Cmd) pager {
	less := exec.Command("less", "-R")
	less.Env = append(os.Environ(), "LESS=") // a -F there would close a short diff at once
	return pager{src, less}
}

func (p pager) SetStdin(io.Reader)    {} // less reads the diff here, and keys from the terminal
func (p pager) SetStdout(w io.Writer) { p.less.Stdout = w }
func (p pager) SetStderr(w io.Writer) { p.less.Stderr = w }

func (p pager) Run() error {
	r, w, err := os.Pipe()
	if err != nil {
		return err
	}
	p.src.Stdout, p.src.Stderr = w, w // why it failed shows in the pager too
	p.less.Stdin = r
	err = p.src.Start()
	w.Close()
	if err != nil {
		r.Close()
		return err
	}
	err = p.less.Start()
	r.Close() // only less reads now: when it quits, src gets SIGPIPE
	if err != nil {
		_ = p.src.Wait()
		return err
	}
	lessErr, srcErr := p.less.Wait(), p.src.Wait()
	if lessErr != nil {
		return lessErr
	}
	if brokenPipe(srcErr) {
		return nil
	}
	return srcErr
}

// brokenPipe tells a command that ended because the pager was closed early.
func brokenPipe(err error) bool {
	var exit *exec.ExitError
	if !errors.As(err, &exit) {
		return false
	}
	status, ok := exit.Sys().(syscall.WaitStatus)
	return exit.ExitCode() == 128+int(syscall.SIGPIPE) ||
		ok && status.Signaled() && status.Signal() == syscall.SIGPIPE
}
