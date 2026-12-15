// cobi-tui is a terminal screen for cobi. It only shows what cobi's commands say (docs/tui-contract.md)
// and runs cobi's commands, plus tmux: states, rules and security checks stay in cobi.
package main

import (
	"context"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	tea "charm.land/bubbletea/v2"
)

func main() {
	if len(os.Args) > 1 {
		fmt.Fprintln(os.Stderr, "usage: cobi-tui   (COBI_BIN: the cobi to use, COBI_PROJECTS: default ~/workspace)")
		os.Exit(2)
	}
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "cobi-tui: "+clean(err.Error(), 500))
		os.Exit(1)
	}
}

func run() error {
	be, err := newClient()
	if err != nil {
		return err
	}
	// SIGHUP (the terminal closed) must end `cobi events` too; SIGTERM and Ctrl-C bubbletea handles.
	ctx, hangup := signal.NotifyContext(context.Background(), syscall.SIGHUP)
	defer hangup()

	first, err := be.list(ctx) // a wrong cobi says so before the screen is taken over
	if err != nil {
		return err
	}

	streamCtx, stopStream := context.WithCancel(ctx)
	events := make(chan tea.Msg, 256)
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		be.streamEvents(streamCtx, events)
	}()
	defer func() {
		stopStream()
		<-stopped
	}()

	m := newModel(streamCtx, be, events, first)
	_, err = tea.NewProgram(m, tea.WithContext(ctx)).Run()
	switch {
	case m.fatal != nil:
		return m.fatal
	case ctx.Err() != nil:
		return nil
	}
	return err
}
