// Replay the Pi transport with an external child that exits during a prompt.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/plugins/harness/pi"
)

func main() {
	if len(os.Args) == 3 && os.Args[1] == "--native" {
		nativeReplay(os.Args[2])
		return
	}
	if len(os.Args) > 1 {
		if os.Args[1] == "--version" {
			fmt.Println("1.0.0")
			return
		}
		peer()
		return
	}
	executable, err := os.Executable()
	if err != nil {
		panic(err)
	}
	for _, mode := range []string{"exit", "disconnect"} {
		if err := replay(executable, mode); err != nil {
			panic(err)
		}
	}
}

func peer() {
	input := bufio.NewScanner(os.Stdin)
	encoder := json.NewEncoder(os.Stdout)
	for input.Scan() {
		var command struct{ ID, Type string }
		if err := json.Unmarshal(input.Bytes(), &command); err != nil {
			panic(err)
		}
		data := map[string]string{}
		if command.Type == "prompt" {
			data["disposition"] = "started"
		}
		if err := encoder.Encode(map[string]any{"id": command.ID, "type": "response", "success": true, "data": data}); err != nil {
			panic(err)
		}
		if command.Type == "prompt" {
			fmt.Fprintln(os.Stderr, "Error: fixture stopped before settlement")
			if os.Args[3] == "exit" {
				os.Exit(23)
			}
			os.Stdout.Close()
			// Keep the process up until the host retires the broken connection.
		}
	}
}

func replay(executable, mode string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	session, err := pi.StartSession(ctx, pi.ProcessOptions{ExecutablePath: executable, Args: []string{mode}})
	if err != nil {
		return err
	}
	_, err = session.Complete(ctx, pi.PromptInput{Message: "Reply once"}, pi.CompletionPolicy{})
	closeErr := session.Close()
	if closeErr != nil {
		return closeErr
	}
	want := "exit status 23"
	if mode == "disconnect" {
		want = "output disconnected"
	}
	if err == nil || !strings.Contains(err.Error(), want) || !strings.Contains(err.Error(), "fixture stopped before settlement") {
		return fmt.Errorf("%s: expected %q and stderr in completion error, got %v", mode, want, err)
	}
	fmt.Printf("PASS %s: %v\n", mode, err)
	return nil
}
