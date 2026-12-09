package opencode

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"

	"github.com/hupao-creator/Chief/internal/platform/discovery"
)

func (h *Harness) RoleSessionIdentity(ctx context.Context, cwd string, raw json.RawMessage) (string, error) {
	thread, err := NormalizeSettings(raw)
	if err != nil {
		return "", err
	}
	var captured catalogSource
	source := func(ctx context.Context) (string, error) {
		value, err := h.settings.resolveCatalogSource(ctx, thread, cwd, discovery.ObservedIdentity, true)
		if err != nil {
			return "", err
		}
		captured = value
		return value.key + "\x00" + discovery.RolePath(nativeDatabasePath(value.environment)) + "\x00" + discovery.RolePath(nativeDataDirectory(value.environment)) + "\x00" + thread.Provider + "\x00" + thread.Model + "\x00" + thread.Variant, nil
	}
	return discovery.ReadRole(ctx, "opencode.role", &h.roleOwners, source, func(ctx context.Context) (_ string, err error) {
		options := Options{CWD: cwd, ConfigurationCWD: thread.ConfigurationCWD, Environment: captured.environment,
			ExecutablePath: captured.settings.ExecutablePath, IsolateConfig: true, observationOnly: true}
		native, err := NewRuntime(ctx, options)
		if native != nil {
			defer func() { err = errors.Join(err, discovery.Cleanup(native.Close())) }()
		}
		if err != nil {
			return "", err
		}
		var result struct{ RoleIdentity string }
		if err := native.RPC(ctx, "credential", Object{"providerID": thread.Provider, "modelID": thread.Model,
			"variant": thread.Variant, "roleOwner": true}, &result); err != nil {
			return "", err
		}
		if _, err := hex.DecodeString(result.RoleIdentity); err != nil || len(result.RoleIdentity) != 64 {
			return "", errors.New("OpenCode did not identify the selected provider connection")
		}
		return discovery.RoleNamespace(nativeDatabasePath(options.Environment), options.ExecutablePath,
			[]string{discovery.RolePath(nativeDataDirectory(options.Environment)), result.RoleIdentity})
	})
}
