//go:build chief_codex_resume_replay

// Resume a saved thread through the same native session used for ordinary tasks.
package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/hupao-creator/Chief/internal/plugins/harness/codex"
)

func replay() (err error) {
	if len(os.Args) != 4 {
		return errors.New("usage: replay CODEX WORKSPACE THREAD_ID")
	}
	executable, workspace, threadID := os.Args[1], os.Args[2], os.Args[3]
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	server, err := codex.StartAppServer(ctx, codex.LaunchOptions{Executable: executable, Cwd: workspace})
	if err != nil {
		return err
	}
	session := codex.NewNativeSession(server)
	defer func() { err = errors.Join(err, session.Close()) }()
	id, err := session.Prepare(ctx, codex.NativeOptions{Cwd: workspace, SessionID: threadID, Settings: codex.Map{}})
	if err != nil {
		return err
	}
	if id != threadID {
		return fmt.Errorf("resumed %q, expected original thread %q", id, threadID)
	}
	fmt.Println("Resumed original thread", id)
	return nil
}

func main() {
	if err := replay(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
