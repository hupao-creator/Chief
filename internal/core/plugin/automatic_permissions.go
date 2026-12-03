package plugin

import "github.com/hupao-creator/Chief/internal/core/model"

// AutomaticPermissionSettings is implemented by Harness settings with an
// automatic approval mode. Other Harnesses retain native permission behavior.
type AutomaticPermissionSettings interface {
	ApplyAutomaticPermissions(thread model.Object)
}
