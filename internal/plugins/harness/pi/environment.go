package pi

import (
	"context"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"os"
	"strings"
)

func inheritedEnvironment(ctx context.Context, host plugin.HostContext) (map[string]string, error) {
	env := map[string]string{}
	if host.Environment != nil {
		source, err := host.Environment(ctx)
		if err != nil {
			return nil, err
		}
		for k, v := range source {
			env[k] = v
		}
	} else {
		for _, pair := range os.Environ() {
			k, v, _ := strings.Cut(pair, "=")
			env[k] = v
		}
	}
	return env, nil
}
