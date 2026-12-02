package opencode

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"strings"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestNativeFormEmailProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		local := strings.Join(rapid.SliceOfN(rapid.SampledFrom([]string{"a", "用户", "+", "e\u0301", "\u0085"}), 1, 5).Draw(t, "local-parts"), "")
		domain := rapid.SampledFrom([]string{"example.com", "é.中", "example..com"}).Draw(t, "domain")
		space := rapid.SampledFrom([]string{" ", "\t", "\u00a0", "\u1680", "\u2028", "\u2029", "\ufeff"}).Draw(t, "whitespace")

		verify := func(native *Interaction, address *string, want map[string]string) {
			t.Helper()
			projected := publicInteraction(native)
			question := projected.Questions[0].ID
			// The native reader replay submits these published IDs for the same form.
			if projected.ID != "opencode-interaction-7187a7015f116e2a5693635457c1bc57aa0b63cde19074c3fdac3f5000857322" ||
				question != "opencode-question-c46c7f5efce155ce2bb29ea02ee9ab89dad3e0ce3394abcf2fcf542861f4c0e6" {
				t.Fatalf("unexpected projection for native email: %s, %s", projected.ID, question)
			}
			req := model.RespondRequest{InteractionID: projected.ID, ExecutionID: native.ExecutionID, ActionID: "submit"}
			if address != nil {
				raw, err := json.Marshal(*address)
				if err != nil {
					t.Fatal(err)
				}
				req.Answers = map[string]json.RawMessage{question: raw}
			}
			checked := model.ValidatePublicInteractionAnswers(projected, req.Answers)
			if checked.Valid != (want != nil) {
				t.Fatalf("unexpected preflight for %s: %+v", req.Answers[question], checked)
			}
			if checked.Valid {
				req.Answers = checked.Answers
				req.ValidatedFormValues = checked.ValidatedFormValues
			}
			wire, err := captureEmailReply(t, test.Context(), native, req)
			if (err == nil) != checked.Valid || (wire == nil) != (want == nil) || !maps.Equal(wire, want) {
				t.Fatalf("answer %s produced HTTP body %+v, error %v; expected %+v", req.Answers[question], wire, err, want)
			}
		}

		samples := []struct {
			value string
			valid bool
		}{
			{"a@localhost", false}, {"用户@example.com", true}, {"a@example.com", true},
			{local + "@" + domain, true}, {local + "@@" + domain, false},
			{local + space + "@" + domain, false}, {"", false},
		}
		parse := func(required bool, fallback *string) (*Interaction, error) {
			field := Object{"key": "email", "type": "string", "format": "email", "required": required}
			if fallback != nil {
				field["default"] = *fallback
			}
			record := Object{"id": "native", "sessionID": "audit", "title": "Email", "fields": []any{field}}
			return parseForm(record, "exec")
		}
		for _, required := range []bool{false, true} {
			blank, err := parse(required, nil)
			if err != nil {
				t.Fatal(err)
			}
			if required {
				verify(blank, nil, nil)
			} else {
				verify(blank, nil, map[string]string{})
			}
			for _, sample := range samples {
				var want map[string]string
				if sample.valid {
					want = map[string]string{"email": sample.value}
				}
				verify(blank, &sample.value, want)
				preset, err := parse(required, &sample.value)
				if (err == nil) != sample.valid {
					t.Fatalf("default %q: %v", sample.value, err)
				}
				if sample.valid {
					verify(preset, nil, want)
					replacement := "另一个+e\u0301@Example.com"
					verify(preset, &replacement, map[string]string{"email": replacement})
					cleared := ""
					verify(preset, &cleared, nil)
				}
			}
		}
	})
}

// Capture the adapter's serialized native request in memory. An invalid answer
// must leave the pending interaction available without reaching the transport.
func captureEmailReply(t *rapid.T, ctx context.Context, form *Interaction, req model.RespondRequest) (map[string]string, error) {
	t.Helper()
	var wire map[string]string
	calls := 0
	transport := quotaTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.Method != "POST" || r.URL.Path != "/api/session/audit/form/native/reply" {
			return nil, fmt.Errorf("unexpected reply %s %s", r.Method, r.URL.Path)
		}
		var payload struct{ Answer map[string]string }
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			return nil, err
		}
		wire = payload.Answer
		return &http.Response{StatusCode: http.StatusNoContent, Body: http.NoBody}, nil
	})
	native := &Runtime{ctx: ctx, URL: "http://native", client: &http.Client{Transport: transport},
		bridge: &Bridge{current: map[string]*registration{form.SessionID: {}}}}
	state, err := DecodeState(nil)
	if err != nil {
		t.Fatal(err)
	}
	state.NativeSessionID = form.SessionID
	if err := state.Begin(form.ExecutionID, 1); err != nil {
		t.Fatal(err)
	}
	interaction := *form
	state.Interactions = []*Interaction{&interaction}
	state.RefreshInteractions(form.ExecutionID)
	thread := &Thread{state: state, native: native, life: ctx, open: plugin.OpenContext{SessionState: &reviewSessionStore{}}}
	err = thread.Respond(ctx, req)
	if err == nil {
		if calls != 1 || interaction.Status != "answered" {
			t.Fatalf("accepted reply produced %d native requests and status %q", calls, interaction.Status)
		}
	} else {
		var rejected *plugin.InteractionResponseNotSentError
		if !errors.As(err, &rejected) || calls != 0 || interaction.Status != "pending" {
			t.Fatalf("failed reply produced %d native requests and status %q: %v", calls, interaction.Status, err)
		}
	}
	return wire, err
}
