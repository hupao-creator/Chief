// Exercise the Pi transport with external children whose process lifetimes are controlled.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/hupao-creator/Chief/internal/plugins/harness/pi"
)

func main() {
	if len(os.Args) == 3 && os.Args[1] == "--native" {
		nativeReplay(os.Args[2])
		return
	}
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "--version":
			fmt.Println("1.0.0")
		case "--tool-worker":
			_, err := io.Copy(io.Discard, os.Stdin)
			check(err)
		default:
			peer(os.Args[3], os.Args[4])
		}
		return
	}
	executable, err := os.Executable()
	check(err)
	dir, err := os.MkdirTemp("", "chief-pi-rpc-")
	check(err)
	defer os.RemoveAll(dir)
	for _, mode := range []string{"exit", "disconnect", "tool-shutdown"} {
		check(replay(executable, mode, filepath.Join(dir, mode)))
	}
}

func peer(mode, receipt string) {
	input := bufio.NewScanner(os.Stdin)
	encoder := json.NewEncoder(os.Stdout)
	for input.Scan() {
		var command struct{ ID, Type string }
		check(json.Unmarshal(input.Bytes(), &command))
		data := map[string]string{}
		if command.Type == "prompt" {
			pids := []int{os.Getpid()}
			if mode == "tool-shutdown" {
				tool := exec.Command(os.Args[0], "--tool-worker")
				tool.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
				stdin, err := tool.StdinPipe()
				check(err)
				check(tool.Start())
				defer func() { check(stdin.Close()); check(tool.Wait()) }()
				pids = append(pids, tool.Process.Pid)
			}
			check(os.WriteFile(receipt, encode(pids), 0600))
			data["disposition"] = "started"
		}
		check(encoder.Encode(map[string]any{"id": command.ID, "type": "response", "success": true, "data": data}))
		if command.Type == "prompt" && mode == "tool-shutdown" {
			check(encoder.Encode(map[string]string{"type": "agent_settled"}))
		}
		if command.Type == "prompt" && mode != "tool-shutdown" {
			fmt.Fprintln(os.Stderr, "Error: fixture stopped before settlement")
			if mode == "exit" {
				os.Exit(23)
			}
			check(os.Stdout.Close())
			// Keep the process up until the host retires the broken connection.
		}
	}
}

func processIDs(receipt string) []int {
	data, err := os.ReadFile(receipt)
	check(err)
	var ids []int
	check(json.Unmarshal(data, &ids))
	for _, pid := range ids {
		if pid <= 1 {
			panic(fmt.Sprintf("invalid fixture PID %d", pid))
		}
	}
	return ids
}

func replay(executable, mode, receipt string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	session, err := pi.StartSession(ctx, pi.ProcessOptions{ExecutablePath: executable, Args: []string{mode, receipt}})
	if err != nil {
		return err
	}
	defer session.Close()
	input := pi.PromptInput{Message: "Reply once"}
	if mode == "tool-shutdown" {
		if _, err := session.Complete(ctx, input, pi.CompletionPolicy{}); err != nil {
			return err
		}
		ids := processIDs(receipt)
		if len(ids) != 2 {
			return fmt.Errorf("tool receipt must identify both owner and worker")
		}
		group, err := syscall.Getpgid(ids[1])
		if err != nil || group != ids[1] || group == ids[0] {
			return fmt.Errorf("tool is not live in its own group: group=%d err=%v", group, err)
		}
	} else {
		_, err := session.Complete(ctx, input, pi.CompletionPolicy{})
		if err == nil || !strings.Contains(err.Error(), "fixture stopped before settlement") {
			return fmt.Errorf("%s: missing native stderr: %v", mode, err)
		}
		var exit *exec.ExitError
		if mode == "exit" && (!errors.As(err, &exit) || exit.ExitCode() != 23) {
			return fmt.Errorf("missing child exit status: %w", err)
		}
		if mode == "disconnect" && !strings.Contains(err.Error(), "output disconnected") {
			return fmt.Errorf("missing stdout disconnect: %w", err)
		}
		fmt.Printf("%s: %v\n", mode, err)
	}
	cleanup := session.Close()
	if mode == "exit" {
		if !errors.Is(cleanup, pi.ErrCleanupIncomplete) || cleanup.Error() != pi.ErrCleanupIncomplete.Error()+": Pi exited before tool ancestry could be observed" {
			return fmt.Errorf("unobserved exit: unexpected cleanup result: %v", cleanup)
		}
	} else if cleanup != nil {
		return cleanup
	}
	ids := processIDs(receipt)
	if len(ids) == 0 {
		return fmt.Errorf("missing owner PID")
	}
	for _, pid := range ids {
		if err := syscall.Kill(pid, 0); !errors.Is(err, syscall.ESRCH) {
			return fmt.Errorf("%s: fixture PID %d was not reaped: %v", mode, pid, err)
		}
	}
	fmt.Printf("PASS %s: reaped %d fixture processes, cleanup=%v\n", mode, len(ids), cleanup)
	return nil
}
