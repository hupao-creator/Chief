package background

import (
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

type executionFailure struct {
	status         string
	nativeErrorSet bool
	retryAt        int64
}

func (e *executionFailure) Error() string { return "Background execution " + e.status }

// Keep the ordinary first retry's ten-second minimum for a very short quota
// hint. The native finish time anchors it even after an offline restart.
func quotaDeadline(session *plugin.PrivateSessionSnapshot, executionID string) int64 {
	if session == nil || session.RetryAt == 0 {
		return 0
	}
	execution := session.Record.Observation.LatestExecution
	if execution == nil || execution.ExecutionID != executionID || execution.Status != "failed" {
		return 0
	}
	finished := *execution.FinishedAt
	return max(session.RetryAt, min(model.MaximumSafeInteger, finished+(10*time.Second).Milliseconds()))
}
