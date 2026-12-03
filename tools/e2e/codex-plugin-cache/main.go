//go:build chief_codex_cache_replay

// Drive the production isolated launch and its real native app-server without
// opening a model turn. The parent provisions a disposable native environment.
package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/plugins/harness/codex"
)

func run() (err error) {
	if len(os.Args) != 5 {
		return errors.New("usage: replay WRAPPER ROOT MODE (ordinary, fresh or reopen) OWNER")
	}
	executable, root, mode := os.Args[1], os.Args[2], os.Args[3]
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	launch := codex.LaunchOptions{Executable: executable, Environment: os.Environ(), Cwd: root}
	if mode != "ordinary" {
		prepared, err := codex.PrepareIsolatedLaunch(ctx, executable, launch.Environment, filepath.Join(root, "harness"), os.Args[4], root)
		if err != nil {
			return err
		}
		launch.Environment, launch.ConfigOverrides = prepared.Environment, prepared.ConfigOverrides
		launch.Dispose, launch.AuthSource = prepared.Dispose, prepared.AuthSource
	}
	server, err := codex.StartAppServer(ctx, launch)
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, server.Close()) }()
	result, err := server.Call(ctx, "config/read", codex.Map{"cwd": root, "includeLayers": false})
	if err != nil {
		return err
	}
	config, _ := result["config"].(map[string]any)
	features, _ := config["features"].(map[string]any)
	disabled := features["plugins"] == false
	home := ""
	for _, setting := range launch.Environment {
		if value, ok := strings.CutPrefix(setting, "CODEX_HOME="); ok {
			home = value
			break
		}
	}
	if home == "" {
		return errors.New("native launch is missing its replay CODEX_HOME")
	}
	marker := filepath.Join(home, ".tmp", "plugins", "fixture-catalog")
	deadline := time.Now().Add(8 * time.Second)
	var found bool
	for {
		data, readErr := os.ReadFile(marker)
		found = string(data) == "local curated marketplace fixture\n"
		if readErr != nil && !os.IsNotExist(readErr) {
			return readErr
		}
		if (found && mode != "reopen") || time.Now().After(deadline) {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	fmt.Printf("mode=%s owner=%s pluginsDisabled=%t fixtureCheckout=%t\n", mode, os.Args[4], disabled, found)
	if mode == "ordinary" && (!found || disabled) {
		return errors.New("ordinary launch did not fetch the control marketplace")
	}
	if mode != "ordinary" && (!disabled || found != (mode == "reopen")) {
		return errors.New("isolated launch did not suppress new marketplace synchronization or lost a retained checkout")
	}
	return nil
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
