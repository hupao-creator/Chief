package runtime

import (
	"sync"

	"github.com/hupao-creator/Chief/internal/core/model"
)

// Keep the admission reserved through its durable projection so a concurrent
// Chief harness change cannot mistake already accepted work for an idle host.
func (r *Runtime) beginServiceAdmission() (func(), error) {
	r.serviceMu.Lock()
	if r.mokuHarnessChanging {
		r.serviceMu.Unlock()
		return nil, model.NewError("MOKU_HARNESS_CHANGING", "Chief's harness is changing; retry after the switch completes")
	}
	r.serviceAdmissions++
	r.serviceMu.Unlock()
	var once sync.Once
	release := func() {
		once.Do(func() {
			r.serviceMu.Lock()
			r.serviceAdmissions--
			r.serviceMu.Unlock()
		})
	}
	return release, nil
}

const mokuHarnessBusyMessage = "Finish active Agent Threads and Chief work before changing Chief's harness"

// Reserve the existing native admission boundary without holding its mutex
// across native cleanup. A queued Moku input may trigger the idle replacement;
// it will be sent to the new owner only after the replacement commits.
func (r *Runtime) beginMokuHarnessChange(allowMokuInput bool, message string) (func(), error) {
	r.serviceMu.Lock()
	defer r.serviceMu.Unlock()
	busy := model.NewError("MOKU_HARNESS_BUSY", message)
	if r.mokuHarnessChanging || r.serviceAdmissions != 0 {
		return nil, busy
	}
	snapshot := r.config.Store.Snapshot()
	for _, key := range snapshot.Keys("thread:") {
		var thread model.ThreadRecord
		if _, err := snapshot.Get(key, &thread); err != nil {
			return nil, err
		}
		if thread.MokuHistory {
			continue
		}
		if execution := thread.Observation.LatestExecution; execution != nil && !execution.Terminal() {
			return nil, busy
		}
		if thread.Observation.BackgroundWork != nil || thread.PendingInput && (!thread.Moku || !allowMokuInput) {
			return nil, busy
		}
	}
	r.mokuHarnessChanging = true
	return func() {
		r.serviceMu.Lock()
		r.mokuHarnessChanging = false
		r.serviceMu.Unlock()
	}, nil
}
