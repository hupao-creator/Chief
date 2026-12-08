package claude

import (
	"context"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/hupao-creator/Chief/internal/core/model"
)

func readAccountSettings(path string, maxBytes int64) (model.Object, error) {
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if errors.Is(err, os.ErrNotExist) {
		return model.Object{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("cannot read native Claude account settings: %s", path)
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || (maxBytes > 0 && info.Size() > maxBytes) {
		return nil, fmt.Errorf("cannot inspect native Claude account settings: %s", path)
	}
	var reader io.Reader = file
	if maxBytes > 0 {
		reader = io.LimitReader(file, maxBytes+1)
	}
	contents, err := io.ReadAll(reader)
	if err != nil || (maxBytes > 0 && int64(len(contents)) > maxBytes) {
		return nil, fmt.Errorf("cannot read native Claude account settings: %s", path)
	}
	parsed, err := model.DecodeObject(contents)
	if err != nil {
		return nil, fmt.Errorf("invalid native Claude account settings: %s", path)
	}
	return parsed, nil
}

func globalAccountPath(env map[string]string) string {
	if root := env["CLAUDE_CONFIG_DIR"]; root != "" {
		return filepath.Join(root, ".claude.json")
	}
	return filepath.Join(env["HOME"], ".claude.json")
}

func nativeSettingsPaths(root, cwd string) []string {
	return []string{filepath.Join(root, "settings.json"), filepath.Join(cwd, ".claude", "settings.json"), filepath.Join(cwd, ".claude", "settings.local.json")}
}

func accountEnvironment(ctx context.Context, launch map[string]string, paths []string, maxBytes int64) (map[string]string, error) {
	env := map[string]string{}
	for _, path := range paths {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		settings, err := readAccountSettings(path, maxBytes)
		if err != nil {
			return nil, err
		}
		for key, value := range obj(settings["env"]) {
			if text, ok := value.(string); ok {
				env[key] = text
			}
		}
	}
	maps.Copy(env, launch)
	return env, ctx.Err()
}

func usesNativeAccount(ctx context.Context, cwd string, environment map[string]string) (bool, error) {
	home, _ := os.UserHomeDir()
	root := nonempty(environment["CLAUDE_CONFIG_DIR"], filepath.Join(nonempty(environment["HOME"], home), ".claude"))
	env, err := accountEnvironment(ctx, environment, nativeSettingsPaths(root, cwd), 0)
	if err != nil {
		return false, ctx.Err()
	}
	external := (env["ANTHROPIC_BASE_URL"] != "" && !nativeAnthropicBase(env["ANTHROPIC_BASE_URL"])) || env["ANTHROPIC_API_KEY"] != "" || env["ANTHROPIC_AUTH_TOKEN"] != "" || env["CLAUDE_CODE_USE_BEDROCK"] == "1" || env["CLAUDE_CODE_USE_VERTEX"] == "1" || env["CLAUDE_CODE_USE_FOUNDRY"] == "1"
	return !external, nil
}

func nativeAnthropicBase(value string) bool {
	parsed, err := url.Parse(value)
	if err != nil || parsed.Scheme != "https" || !strings.EqualFold(parsed.Hostname(), "api.anthropic.com") || (parsed.Port() != "" && parsed.Port() != "443") || parsed.User != nil || parsed.RawQuery != "" || parsed.ForceQuery || parsed.Fragment != "" {
		return false
	}
	return parsed.Path == "" || parsed.Path == "/" || parsed.Path == "/v1" || parsed.Path == "/v1/"
}
