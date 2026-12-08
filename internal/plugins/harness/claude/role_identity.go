package claude

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"

	"github.com/hupao-creator/Chief/internal/platform/discovery"
	"github.com/hupao-creator/Chief/internal/platform/processgroup"
)

func (h *Harness) RoleSessionIdentity(ctx context.Context, cwd string, raw json.RawMessage) (string, error) {
	thread, err := parseSettings(raw)
	if err != nil {
		return "", err
	}
	exe, launch, err := h.resolve(ctx, cwd, thread.ExecutablePath)
	if err != nil {
		return "", err
	}
	home := launch["HOME"]
	root := nonempty(launch["CLAUDE_CONFIG_DIR"], filepath.Join(home, ".claude"))
	global := filepath.Join(home, ".claude.json")
	if launch["CLAUDE_CONFIG_DIR"] != "" {
		global = filepath.Join(root, ".claude.json")
	}
	paths := nativeSettingsPaths(root, cwd)
	keychain := filepath.Join(home, "Library", "Keychains", "login.keychain-db")
	inputs := []string{exe, global, filepath.Join(root, ".credentials.json"), keychain, keychain + "-wal"}
	bare := bareAuthentication(launch)
	if bare {
		paths = nil
	}
	inputs = append(inputs, paths...)
	source := func(ctx context.Context) (string, error) {
		env, err := accountEnvironment(ctx, launch, paths, 0)
		if err != nil {
			return "", err
		}
		var files []string
		for _, paths := range claudeCredentialFiles(env) {
			files = append(files, paths...)
		}
		slices.Sort(files)
		return cwd + "\x00" + discovery.RolePath(root) + "\x00" + discovery.Identity(env, append(inputs, slices.Compact(files)...)...), ctx.Err()
	}
	return discovery.ReadRole(ctx, "claude.role", &h.roleOwners, source, func(ctx context.Context) (string, error) {
		args := []string{"auth", "status", "--json"}
		if bare {
			args = append([]string{"--bare"}, args...)
		}
		result, err := processgroup.Run(ctx, exe, args, cwd, environmentList(launch), 128*1024)
		if err != nil {
			return "", err
		}
		var status struct {
			LoggedIn                              bool
			AuthMethod, APIProvider, APIKeySource string
			Email, OrgID, OrganizationSignInOrgID string
			ConfigDirectory, ProjectsDirectory    string
		}
		if result.ExitCode != 0 || json.Unmarshal([]byte(result.Stdout), &status) != nil || !status.LoggedIn || status.APIProvider == "" {
			return "", errors.New("Claude could not identify its active native login")
		}
		env, err := accountEnvironment(ctx, launch, paths, 0)
		if err != nil {
			return "", err
		}
		binding := claudeRoleRoute(env, status.APIProvider)
		if binding == nil {
			return "", errors.New("Claude did not identify a supported native account route")
		}
		files := claudeCredentialFiles(env)[status.APIProvider]
		for _, path := range files {
			if path == "" {
				continue
			}
			digest, err := credentialFileDigest(path)
			if err != nil {
				return "", err
			}
			binding["file:"+discovery.RolePath(path)] = digest
		}
		binding["provider"] = status.APIProvider
		binding["method"] = status.AuthMethod
		binding["org"] = []string{status.OrgID, status.OrganizationSignInOrgID}
		binding["storage"] = []string{discovery.RolePath(status.ConfigDirectory), discovery.RolePath(status.ProjectsDirectory)}
		if status.APIProvider == "firstParty" {
			user := status.Email
			if status.AuthMethod == "claude.ai" {
				login, err := readAccountSettings(global, 0)
				if err != nil {
					return "", err
				}
				if id, ok := obj(login["oauthAccount"])["accountUuid"].(string); ok && id != "" {
					user = id
				}
			}
			switch {
			case user != "":
				binding["user"] = user
			case status.APIKeySource == "ANTHROPIC_API_KEY" && env["ANTHROPIC_API_KEY"] != "":
				binding["key"] = env["ANTHROPIC_API_KEY"]
			case status.AuthMethod == "oauth_token" && (env["ANTHROPIC_AUTH_TOKEN"] != "" || env["CLAUDE_CODE_OAUTH_TOKEN"] != ""):
				binding["token"] = []string{env["ANTHROPIC_AUTH_TOKEN"], env["CLAUDE_CODE_OAUTH_TOKEN"]}
			case env["ANTHROPIC_IDENTITY_TOKEN"] != "":
				binding["token"] = env["ANTHROPIC_IDENTITY_TOKEN"]
			case len(files) == 0:
				return "", errors.New("Claude could not identify the owner of its native credential")
			}
		}
		return discovery.RoleNamespace(root, exe, binding)
	})
}

func credentialFileDigest(path string) (string, error) {
	info, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() {
		return "", errors.New("Claude credential source is not a regular file")
	}
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	digest := sha256.New()
	if _, err := io.Copy(digest, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(digest.Sum(nil)), nil
}

// Cloud credentials are scoped to the selected backend. In particular, an
// unused Anthropic or cloud account in the login environment owns no session.
func claudeRoleRoute(env map[string]string, provider string) map[string]any {
	binding := map[string]any{}
	selectEnv := func(names ...string) {
		for _, name := range names {
			if value := env[name]; value != "" {
				binding[name] = value
			}
		}
	}
	selectEnv("ANTHROPIC_CUSTOM_HEADERS")
	switch provider {
	case "gateway":
		selectEnv("ANTHROPIC_BASE_URL", "CLAUDE_CODE_GATEWAY_TOKEN", "CLAUDE_CODE_GATEWAY_HINT_HEADERS")
	case "anthropicAws", "bedrock", "mantle":
		selectEnv("AWS_ENDPOINT_URL", "AWS_REGION", "AWS_DEFAULT_REGION", "AWS_PROFILE", "AWS_DEFAULT_PROFILE", "AWS_ACCOUNT_ID",
			"AWS_ROLE_ARN", "AWS_ACCESS_KEY_ID", "AWS_CONTAINER_CREDENTIALS_FULL_URI", "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI")
		switch provider {
		case "anthropicAws":
			selectEnv("ANTHROPIC_AWS_BASE_URL", "ANTHROPIC_AWS_AUTH", "ANTHROPIC_AWS_API_KEY", "ANTHROPIC_AWS_WORKSPACE_ID")
		case "mantle":
			selectEnv("ANTHROPIC_BEDROCK_MANTLE_BASE_URL", "AWS_BEARER_TOKEN_BEDROCK")
		case "bedrock":
			selectEnv("ANTHROPIC_BEDROCK_BASE_URL", "AWS_ENDPOINT_URL_BEDROCK", "AWS_ENDPOINT_URL_BEDROCK_RUNTIME", "AWS_BEARER_TOKEN_BEDROCK")
		}
	case "anthropicGoogleCloud", "vertex":
		selectEnv("GOOGLE_CLOUD_PROJECT", "GOOGLE_CLOUD_QUOTA_PROJECT", "GOOGLE_OAUTH_ACCESS_TOKEN")
		if provider == "vertex" {
			selectEnv("ANTHROPIC_VERTEX_BASE_URL", "ANTHROPIC_VERTEX_PROJECT_ID", "CLOUD_ML_REGION")
		} else {
			selectEnv("ANTHROPIC_GOOGLE_CLOUD_BASE_URL", "ANTHROPIC_GOOGLE_CLOUD_AUTH", "ANTHROPIC_GOOGLE_CLOUD_PROJECT", "ANTHROPIC_GOOGLE_CLOUD_LOCATION", "ANTHROPIC_GOOGLE_CLOUD_WORKSPACE_ID")
		}
	case "foundry":
		selectEnv("ANTHROPIC_FOUNDRY_RESOURCE", "ANTHROPIC_FOUNDRY_BASE_URL", "ANTHROPIC_FOUNDRY_API_KEY", "ANTHROPIC_FOUNDRY_AUTH_TOKEN",
			"AZURE_CLIENT_ID", "AZURE_TENANT_ID", "AZURE_AUTHORITY_HOST", "AZURE_CONFIG_DIR")
	case "firstParty":
		selectEnv("ANTHROPIC_BASE_URL", "ANTHROPIC_SERVICE_ACCOUNT_ID", "ANTHROPIC_PROFILE")
	default:
		return nil
	}
	return binding
}

func claudeCredentialFiles(env map[string]string) map[string][]string {
	home := env["HOME"]
	aws := []string{nonempty(env["AWS_CONFIG_FILE"], filepath.Join(home, ".aws", "config")), nonempty(env["AWS_SHARED_CREDENTIALS_FILE"], filepath.Join(home, ".aws", "credentials")), env["AWS_WEB_IDENTITY_TOKEN_FILE"], env["AWS_CONTAINER_AUTHORIZATION_TOKEN_FILE"]}
	google := []string{nonempty(env["GOOGLE_APPLICATION_CREDENTIALS"], filepath.Join(nonempty(env["CLOUDSDK_CONFIG"], filepath.Join(home, ".config", "gcloud")), "application_default_credentials.json"))}
	files := map[string][]string{"anthropicAws": aws, "bedrock": aws, "mantle": aws, "vertex": google, "anthropicGoogleCloud": google,
		"foundry": {env["AZURE_FEDERATED_TOKEN_FILE"], env["AZURE_CLIENT_CERTIFICATE_PATH"], filepath.Join(nonempty(env["AZURE_CONFIG_DIR"], filepath.Join(home, ".azure")), "azureProfile.json")}}
	if path := env["ANTHROPIC_IDENTITY_TOKEN_FILE"]; path != "" {
		files["firstParty"] = []string{path}
	}
	return files
}
