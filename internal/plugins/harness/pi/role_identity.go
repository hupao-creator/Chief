package pi

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"os"
	"path/filepath"

	"github.com/hupao-creator/Chief/internal/platform/discovery"
)

func (a *Adapter) RoleSessionIdentity(ctx context.Context, cwd string, raw json.RawMessage) (string, error) {
	thread, err := normalizeThread(raw)
	if err != nil {
		return "", err
	}
	env, err := inheritedEnvironment(ctx, a.host)
	if err != nil {
		return "", err
	}
	home := env["PI_CODING_AGENT_DIR"]
	if home == "" {
		home = filepath.Join(env["HOME"], ".pi", "agent")
	}
	executable, err := resolveExecutable(ctx, a.host, cwd, thread.ExecutablePath)
	if err != nil {
		return "", err
	}
	source := func(ctx context.Context) (string, error) {
		return cwd + "\x00" + thread.Provider + "\x00" + thread.Model + "\x00" + discovery.RolePath(home) + "\x00" + discovery.RolePath(a.host.HarnessDataRoot) + "\x00" + discovery.Identity(env, executable,
			filepath.Join(home, "auth.json"), filepath.Join(home, "models.json"), filepath.Join(home, "settings.json")), ctx.Err()
	}
	return discovery.ReadRole(ctx, "pi.role", &a.roleOwners, source, func(ctx context.Context) (_ string, err error) {
		dir, err := os.MkdirTemp("", "chief-pi-role-")
		if err != nil {
			return "", err
		}
		defer func() { err = errors.Join(err, os.RemoveAll(dir)) }()
		extension := filepath.Join(dir, "extension.mjs")
		config := filepath.Join(dir, "config.json")
		if err := os.WriteFile(extension, hostExtension, 0600); err != nil {
			return "", err
		}
		data, err := json.Marshal(map[string]any{"readRoleIdentity": true, "provider": thread.Provider, "model": thread.Model})
		if err != nil {
			return "", err
		}
		if err = os.WriteFile(config, data, 0600); err != nil {
			return "", err
		}
		launch := maps.Clone(env)
		launch["CHIEF_PI_BRIDGE_CONFIG"] = config
		args := append([]string{"--no-session", "--no-extensions", "--no-tools", "--no-skills", "--no-prompt-templates", "--no-context-files", "-e", extension}, modelArguments(thread)...)
		session, err := StartSession(ctx, ProcessOptions{ExecutablePath: executable, Cwd: cwd, Env: launch, Args: args, Bridge: &BridgeOptions{ReadRoleIdentity: true}})
		if err != nil {
			return "", err
		}
		defer func() { err = errors.Join(err, discovery.Cleanup(session.Close())) }()
		bridge := session.rpc.bridge
		bridge.mu.Lock()
		identity := bridge.roleIdentity
		bridge.mu.Unlock()
		return discovery.RoleNamespace(home, executable, []string{discovery.RolePath(a.host.HarnessDataRoot), identity})
	})
}
