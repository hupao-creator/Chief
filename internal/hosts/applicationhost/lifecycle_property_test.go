package applicationhost

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type startupParticipant struct {
	lifetime context.Context
	startErr error
	release  chan struct{}
	stops    int
}

func (p *startupParticipant) Start(ctx context.Context, _ plugin.RuntimeStartContext) error {
	p.lifetime = ctx
	return p.startErr
}

func (p *startupParticipant) Stop(context.Context) error {
	if p.release != nil {
		<-p.release
	}
	p.stops++
	return nil
}

func TestFailedStartGenerationProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		ctx := context.Background()
		h := &Host{instances: map[string]plugin.BackgroundAgentRef{}}
		var participant *startupParticipant
		var owner <-chan struct{}
		h.agents = map[string]ownedAgent{
			"example.agent": {owner: "example", definition: plugin.BackgroundAgentDefinition{
				InstancePolicy: plugin.GlobalInstance,
				Create: func(plugin.BackgroundAgentContext) (plugin.RuntimeParticipant, error) {
					owner = h.startDone
					return participant, nil
				},
			}},
		}

		failed := errors.New("participant failed to start")
		var retired []<-chan struct{}
		for range rapid.IntRange(1, 5).Draw(rt, "failed-starts") {
			participant = &startupParticipant{startErr: failed}
			if err := h.Start(ctx, plugin.RuntimeStartContext{}); !errors.Is(err, failed) {
				rt.Fatalf("failed start returned %v", err)
			}
			if participant.lifetime.Err() != context.Canceled || participant.stops != 1 {
				rt.Fatal("failed start did not drain its own participant")
			}
			retired = append(retired, owner)
		}

		participant = &startupParticipant{}
		if err := h.Start(ctx, plugin.RuntimeStartContext{}); err != nil {
			rt.Fatal(err)
		}
		for _, old := range rapid.SliceOfN(rapid.SampledFrom(retired), 1, 8).Draw(rt, "late-cleanups") {
			if err := h.stop(ctx, old); err != nil {
				rt.Fatal(err)
			}
		}
		if participant.lifetime.Err() != nil || participant.stops != 0 || len(h.BackgroundInstances()) != 1 {
			rt.Fatal("retired owner changed the running generation")
		}
		var waitedForParticipant, waitedForOperation bool
		var stopErr error
		synctest.Test(t, func(*testing.T) {
			if err := h.begin(); err != nil {
				stopErr = err
				return
			}
			participant.release = make(chan struct{})
			done := make(chan error, 1)
			go func() { done <- h.Stop(ctx) }()
			synctest.Wait()
			waitedForParticipant = participant.lifetime.Err() == context.Canceled && len(done) == 0
			close(participant.release)
			synctest.Wait()
			waitedForOperation = participant.stops == 1 && len(done) == 0
			h.operations.Done()
			stopErr = <-done
		})
		if stopErr != nil || !waitedForParticipant || !waitedForOperation || len(h.BackgroundInstances()) != 0 {
			rt.Fatalf("stop returned %v, waited for participant %t, operation %t", stopErr, waitedForParticipant, waitedForOperation)
		}
	})
}
