package discovery

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
)

// Identity binds in-memory facts to the native environment and file generation.
// No environment values, credentials or file contents are stored in the key or
// logged. Callers list their own native configuration files; discovery does not
// interpret another engine's account format. TTL/manual refresh still covers
// changes not observable through files, such as keychain and remote accounts.
func Identity(environment map[string]string, paths ...string) string {
	hash := sha256.New()
	encoder := json.NewEncoder(hash)
	_ = encoder.Encode(environment)
	for _, path := range paths {
		_ = encoder.Encode(path)
		if canonical, err := filepath.EvalSymlinks(path); err == nil {
			_ = encoder.Encode(canonical)
		}
		if info, err := os.Stat(path); err == nil {
			_ = encoder.Encode(fileGeneration(info))
		} else {
			_ = encoder.Encode("unavailable")
		}
	}
	return hex.EncodeToString(hash.Sum(nil))
}

// RoleRoute names an adapter's resolved account route and launcher. Models on
// the same provider can share a native session.
type RoleRoute struct{ Account, Provider, Executable string }

// RoleNamespace hashes the native storage location and observable account
// selectors. Directory mtimes change whenever native sessions are written.
// Only the adapter's account/configuration files participate by generation.
// The model, effort and other per-execution selections do not enter this key.
func RoleNamespace(env map[string]string, root string, route RoleRoute, files ...string) string {
	if path, err := filepath.Abs(root); err == nil {
		root = path
	}
	if path, err := filepath.EvalSymlinks(root); err == nil {
		root = path
	}
	selectors := map[string]string{"storage": root, "account": route.Account, "home": env["HOME"], "provider": route.Provider, "executable": route.Executable}
	if filepath.IsAbs(route.Executable) {
		if target, err := filepath.EvalSymlinks(route.Executable); err == nil {
			selectors["executableTarget"] = target
		}
	}
	// Native providers and wrappers can select credentials by an arbitrary
	// environment name (for example Codex's env_key). Keep the resolved launch
	// values private to this digest. Shell bookkeeping, Chief's ephemeral tool
	// transport, and known model-only choices do not identify the account.
	for key, value := range env {
		switch key {
		case "_", "PWD", "OLDPWD", "SHLVL", "TMPDIR", "TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "ITERM_SESSION_ID", "SSH_TTY", "XPC_SERVICE_NAME", "XPC_FLAGS",
			"CHIEF_LAUNCH_FD", "CHIEF_HEADLESS", "CHIEF_TOOL_BRIDGE_TOKEN", "CHIEF_TOOL_BRIDGE_URL", "CHIEF_TOOL_SERVER_NAME", "CHIEF_PI_BRIDGE_CONFIG",
			"OPENAI_MODEL", "CODEX_MODEL", "CODEX_MODEL_REASONING_EFFORT", "PI_MODEL", "OPENCODE_MODEL", "ANTHROPIC_MODEL", "ANTHROPIC_SMALL_FAST_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL", "CLAUDE_CODE_EFFORT_LEVEL", "CLAUDE_CODE_DISABLE_THINKING", "MAX_THINKING_TOKENS":
			continue
		}
		selectors["env."+key] = value
	}
	return Identity(selectors, files...)
}

// Include file replacement/change identity without atime: executing a binary or
// reading a configuration must not invalidate its own cache. Field selection
// keeps the fingerprint portable across native stat representations.
func fileGeneration(info os.FileInfo) []any {
	generation := []any{info.Size(), info.ModTime().UnixNano(), info.Mode()}
	value := reflect.ValueOf(info.Sys())
	if value.IsValid() && value.Kind() == reflect.Pointer && !value.IsNil() {
		value = value.Elem()
	}
	if value.IsValid() && value.Kind() == reflect.Struct {
		for _, name := range []string{"Dev", "Ino", "Ctimespec", "Ctim", "Ctime", "CtimeNsec", "CreationTime"} {
			field := value.FieldByName(name)
			if field.IsValid() && field.CanInterface() {
				generation = append(generation, name, field.Interface())
			}
		}
	}
	return generation
}
