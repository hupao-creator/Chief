package codex

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"

	"github.com/hupao-creator/Chief/internal/platform/discovery"
)

func (a *Adapter) RoleSessionIdentity(ctx context.Context, cwd string, settings json.RawMessage) (string, error) {
	values, err := a.environment(ctx)
	if err != nil {
		return "", err
	}
	target, err := ResolveExecutableTarget(ctx, cwd, str(rawMap(settings)["executablePath"]), values)
	if err != nil {
		return "", err
	}
	env := ceEnvironment(values)
	home := ceCodexHome(env)
	sqliteHome := first(env["CODEX_SQLITE_HOME"], home)
	keychain := filepath.Join(env["HOME"], "Library", "Keychains", "login.keychain-db")
	paths := []string{target.Executable, filepath.Join(home, "auth.json"), filepath.Join(home, "config.toml"),
		keychain, keychain + "-wal", "/etc/codex/config.toml", "/etc/codex/managed_config.toml", "/etc/codex/requirements.toml"}
	for dir := cwd; dir != ""; dir = filepath.Dir(dir) {
		paths = append(paths, filepath.Join(dir, ".codex", "config.toml"))
		if filepath.Dir(dir) == dir {
			break
		}
	}
	source := func(ctx context.Context) (string, error) {
		return cwd + "\x00" + discovery.RolePath(home) + "\x00" + discovery.RolePath(sqliteHome) + "\x00" + discovery.Identity(env, paths...), ctx.Err()
	}
	return discovery.ReadRole(ctx, "codex.role", &a.roleOwners, source, func(ctx context.Context) (_ string, err error) {
		server, err := StartAppServer(ctx, LaunchOptions{Executable: target.Executable, Cwd: cwd, Environment: values})
		if err != nil {
			return "", err
		}
		defer func() { err = errors.Join(err, discovery.Cleanup(server.Close())) }()
		config, err := ReadThreadConfiguration(ctx, server, cwd)
		if err != nil {
			return "", err
		}
		result, err := server.Call(ctx, "getAuthStatus", Map{"includeToken": true, "refreshToken": false})
		if err != nil {
			return "", err
		}
		credentials, err := decodeNativeAccessCredentials(result)
		if err != nil {
			return "", err
		}
		id := first(str(config["model_provider"]), "openai")
		provider := obj(obj(config["model_providers"])[id])
		headers := Map{}
		for k, v := range obj(provider["http_headers"]) {
			headers[k] = v
		}
		for k, name := range obj(provider["env_http_headers"]) {
			if value := env[str(name)]; value != "" {
				headers[k] = value
			}
		}
		// The native login supplies the ChatGPT user and workspace across token
		// refreshes. An opaque API key has no separate account identifier.
		account := []string{credentials.method, credentials.account, credentials.user}
		if credentials.method == "apikey" {
			account = append(account, credentials.token)
		}
		binding := Map{"provider": id, "endpoint": first(str(provider["base_url"]), env["OPENAI_BASE_URL"]),
			"account": account,
			"key":     env[str(provider["env_key"])], "bearer": provider["experimental_bearer_token"], "headers": headers,
			"query": provider["query_params"], "auth": provider["auth"], "sqliteHome": discovery.RolePath(sqliteHome)}
		if credentials.method == "chatgpt" {
			binding["workspace"] = config["forced_chatgpt_workspace_id"]
			binding["chatgptEndpoint"] = config["chatgpt_base_url"]
		}
		return discovery.RoleNamespace(home, target.Executable, binding)
	})
}
