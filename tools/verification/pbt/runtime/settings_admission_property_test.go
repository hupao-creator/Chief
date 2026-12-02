package runtime_test

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type validationKey struct{}

type saveValidation struct {
	entered chan struct{}
	resume  chan struct{}
	err     error
	rewrite *string
	calls   atomic.Int32
}

type admissionApplications struct{ roleSettingsApplications }

func (admissionApplications) SettingsValidationUsesRuntime(model.Settings) bool { return false }

func (a admissionApplications) ValidateSettings(ctx context.Context, input model.Settings) (model.Settings, error) {
	settings, err := a.roleSettingsApplications.ValidateSettings(ctx, input)
	v, ok := ctx.Value(validationKey{}).(*saveValidation)
	if err != nil || !ok {
		return settings, err
	}
	if v.calls.Add(1) == 1 {
		close(v.entered)
	}
	if v.resume != nil {
		select {
		case <-v.resume:
		case <-ctx.Done():
			return settings, ctx.Err()
		}
	}
	if v.rewrite != nil {
		settings.Moku.RoutingGuidance = v.rewrite
	}
	return settings, v.err
}

func TestRepeatedSettingsAdmissionProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		root := test.TempDir()
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		if err != nil {
			t.Fatal(err)
		}
		defer db.Close()
		r, err := core.New(ctx, core.Config{Store: db, DataDir: root, DefaultCwd: root, Applications: admissionApplications{}})
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close(context.Background())
		initial, revision, err := r.Settings()
		if err != nil {
			t.Fatal(err)
		}
		// Use a normalized saved choice as the repeated public form input.
		seed := fmt.Sprintf("before-%d", rapid.IntRange(0, 10000).Draw(t, "initial"))
		initial.Moku.RoutingGuidance = &seed
		prepared, err := r.UpdateSettings(ctx, revision, initial)
		if err != nil || prepared.Status != "saved" {
			t.Fatalf("initialize: %+v %v", prepared, err)
		}
		next := fmt.Sprintf("after-%d", rapid.IntRange(0, 10000).Draw(t, "next"))
		type response struct {
			save core.SettingsResult
			err  error
		}
		request := func(v *saveValidation, rev int64, value model.Settings) <-chan response {
			ch := make(chan response, 1)
			go func() {
				got, err := r.UpdateSettings(context.WithValue(ctx, validationKey{}, v), rev, value)
				ch <- response{got, err}
			}()
			return ch
		}
		wait := func(entered <-chan struct{}) error {
			select {
			case <-entered:
				return nil
			case <-ctx.Done():
				return ctx.Err()
			}
		}
		deny := &saveValidation{entered: make(chan struct{}), resume: make(chan struct{}), err: errors.New("rejected")}
		var rejected <-chan response
		err = r.WithConfigurationAdmission(ctx, func(owner context.Context) error {
			rejected = request(deny, prepared.SettingsRevision, prepared.Settings)
			if err := wait(deny.entered); err != nil {
				return err
			}
			winner := prepared.Settings
			winner.Moku.RoutingGuidance = &next
			saved, err := r.UpdateSettings(owner, prepared.SettingsRevision, winner)
			close(deny.resume)
			if err != nil || saved.Status != "saved" {
				return fmt.Errorf("concurrent commit: %+v %v", saved, err)
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
		conflict := <-rejected
		if conflict.err != nil || conflict.save.Status != "conflict" || conflict.save.SettingsRevision != prepared.SettingsRevision+1 ||
			conflict.save.Settings.Moku.RoutingGuidance == nil || *conflict.save.Settings.Moku.RoutingGuidance != next || deny.calls.Load() != 1 {
			t.Fatalf("late rejection obscured newer settings: %+v", conflict)
		}
		final := fmt.Sprintf("rewritten-%d", rapid.IntRange(0, 10000).Draw(t, "rewrite"))
		transform := &saveValidation{entered: make(chan struct{}), rewrite: &final}
		var transformed <-chan response
		err = r.WithConfigurationAdmission(ctx, func(context.Context) error {
			// An input-only validator may transform a repeated draft into a real edit.
			transformed = request(transform, conflict.save.SettingsRevision, conflict.save.Settings)
			if err := wait(transform.entered); err != nil {
				return err
			}
			before, rev, err := r.Settings()
			if err != nil || rev != conflict.save.SettingsRevision || before.Moku.RoutingGuidance == nil || *before.Moku.RoutingGuidance != next {
				return fmt.Errorf("rewrite escaped admission: %d %v", rev, err)
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
		got := <-transformed
		if got.err != nil || got.save.Status != "saved" || got.save.SettingsRevision != conflict.save.SettingsRevision+1 ||
			got.save.Settings.Moku.RoutingGuidance == nil || *got.save.Settings.Moku.RoutingGuidance != final || transform.calls.Load() != 1 {
			t.Fatalf("rewrite result %+v after %d validations", got, transform.calls.Load())
		}
	})
}
