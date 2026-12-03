package report

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"sort"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

// Statusbar describes classification membership only. It grants no authority to
// report on a Thread without completed-execution evidence in the agent's context.
type Statusbar struct {
	Scope             string                        `json:"scope"`
	Revision          string                        `json:"revision"`
	UnassignedThreads []plugin.OrdinaryTaskIdentity `json:"unassignedThreads"`
}

func registerStatusbarQuery(registry plugin.Registry) error {
	if err := registerHandoffReferences(registry); err != nil {
		return err
	}
	return registry.Query(plugin.QueryDefinition{
		Operation: operation("report.statusbar", typedContract[struct{}]("report.statusbar.input", nil, nil), typedContract[Statusbar]("report.statusbar.output", []string{"scope", "revision", "unassignedThreads"}, nil)),
		Audience:  plugin.QueryAudience{Background: true},
		Requires:  []plugin.CapabilityKey{plugin.OrdinaryTaskInventorySnapshotCapabilityKey},
		Read: func(_ json.RawMessage, context plugin.ReadContext) (json.RawMessage, error) {
			scope, err := reportScope(context.Owner)
			if err != nil {
				return nil, err
			}
			inventory, err := plugin.Require[plugin.OrdinaryTaskInventorySnapshotCapability](context.Capabilities, plugin.OrdinaryTaskInventorySnapshotCapabilityKey)
			if err != nil {
				return nil, err
			}
			threads, err := inventory.List(scope)
			if err != nil {
				return nil, err
			}
			status := Statusbar{Scope: scope, UnassignedThreads: []plugin.OrdinaryTaskIdentity{}}
			for _, thread := range threads {
				// Ownership includes archived reports and historical bindings in
				// other scopes. Exclude bound Threads without disclosing those owners.
				owners, err := context.Records.LookupIDs(CollectionID, bindingIndex, thread.ID)
				if err != nil {
					return nil, err
				}
				if len(owners) == 0 {
					status.UnassignedThreads = append(status.UnassignedThreads, thread)
				}
			}
			sort.Slice(status.UnassignedThreads, func(i, j int) bool { return status.UnassignedThreads[i].ID < status.UnassignedThreads[j].ID })
			// The host supplies inventory and bindings from one immutable snapshot.
			// Streaming changes and edits to unrelated reports cannot stale this
			// content identity. Writes still use report revisions and binding checks.
			encoded, err := json.Marshal(status)
			if err != nil {
				return nil, err
			}
			hash := sha256.Sum256(encoded)
			status.Revision = hex.EncodeToString(hash[:])
			return json.Marshal(status)
		},
	})
}

// Resolve saved document references through the binding index of this exact
// snapshot. The Thread index finds candidates; only a matching execution in
// both the actual report and this slot's delivered events proves a reference.
type handoffReferenceInput struct {
	Executions []model.ExecutionRef `json:"executions"`
}

func registerHandoffReferences(registry plugin.Registry) error {
	input := typedContract[handoffReferenceInput]("report.handoff-references.input", []string{"executions"}, func(v *handoffReferenceInput) error {
		if len(v.Executions) > 2*plugin.RoleHistoryLimit {
			return errors.New("too many Report history references")
		}
		return nil
	})
	return registry.Query(plugin.QueryDefinition{Operation: operation("report.handoff-references", input, typedContract[[]plugin.RoleDocumentRef]("report.handoff-references.output", nil, nil)), Audience: plugin.QueryAudience{Background: true}, Read: func(raw json.RawMessage, ctx plugin.ReadContext) (json.RawMessage, error) {
		scope, err := reportScope(ctx.Owner)
		if err != nil {
			return nil, err
		}
		var input handoffReferenceInput
		if err := model.Unmarshal(raw, &input); err != nil {
			return nil, err
		}
		refs := []plugin.RoleDocumentRef{}
		seen := map[string]bool{}
		delivered := map[model.ExecutionRef]bool{}
		for _, source := range input.Executions {
			delivered[source] = true
		}
		for i := len(input.Executions) - 1; i >= 0 && len(refs) < 8; i-- {
			ids, err := ctx.Records.LookupIDs(CollectionID, bindingIndex, input.Executions[i].Thread.ThreadID)
			if err != nil {
				return nil, err
			}
			for _, id := range ids {
				if seen[id] {
					continue
				}
				seen[id] = true
				record, value, err := requireRecord(id, ctx.Records)
				if err != nil {
					return nil, err
				}
				if value.Scope != scope {
					continue
				}
				for _, source := range value.RelatedExecutions {
					if delivered[source] {
						refs = append(refs, plugin.RoleDocumentRef{ID: id, Revision: record.Revision, ThreadID: source.Thread.ThreadID, ExecutionID: source.ExecutionID})
						break
					}
				}
				if len(refs) == 8 {
					break
				}
			}
		}
		return json.Marshal(refs)
	}})
}
