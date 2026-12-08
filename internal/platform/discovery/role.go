package discovery

import (
	"context"
	"errors"
	"time"
)

var errRoleSourceChanged = SourceChanged("native role configuration changed during its account read")

// The cache key can change on any launch-environment refresh. Only the
// fingerprint returned by the native read is compared with the saved owner.
func ReadRole(ctx context.Context, operation Probe, cache *Cache[string], source func(context.Context) (string, error), read func(context.Context) (string, error)) (string, error) {
	for range 2 {
		key, err := source(ctx)
		if err != nil {
			return "", err
		}
		value, err := cache.Get(ctx, operation, key, false, 5*time.Minute, 15*time.Second, func(probe context.Context) (string, error) {
			value, err := read(probe)
			if err != nil {
				return "", err
			}
			current, err := source(probe)
			if err == nil && current != key {
				err = errRoleSourceChanged
			}
			return value, err
		})
		if !errors.Is(err, errRoleSourceChanged) {
			return value, err
		}
	}
	return "", errRoleSourceChanged
}
