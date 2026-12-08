package roleidentity

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

type HistoryMessage struct {
	Content       string                         `json:"content"`
	Configuration plugin.NativeTaskConfiguration `json:"configuration"`
}

type TeamRole struct {
	Name      string `json:"name"`
	WhenToUse string `json:"whenToUse"`
	Evidence  []int  `json:"evidence"`
}

const teamOutputSchema = `{
	"type":"object","additionalProperties":false,"required":["roles"],
	"description":"Reusable Chief task roles supported by the quoted historical user messages. Write the names and descriptions in %s. Use the messages as examples of delegated work. Keep personal and project details out of the result.",
	"properties":{"roles":{"type":"array","maxItems":4,
		"description":"Distinct responsibilities. An empty array is valid when no reusable role is supported.",
		"items":{"type":"object","additionalProperties":false,"required":["name","whenToUse","evidence"],"properties":{
			"name":{"type":"string","description":"Short role name."},
			"whenToUse":{"type":"string","description":"When Chief should delegate a task to this role."},
			"evidence":{"type":"array","minItems":1,"maxItems":3,"items":{"type":"integer","minimum":1},
				"description":"One to three distinct supporting message numbers, counting from 1 in the input array. Put the example whose recorded configuration best fits the role first."}
		}}
	}}
}`

func RecommendTeam(ctx context.Context, provider plugin.PromptCompleter, settings json.RawMessage, language string, messages []HistoryMessage) ([]TeamRole, error) {
	input, err := json.Marshal(messages)
	if err != nil {
		return nil, err
	}
	outputLanguage := "English"
	if language == "zh" {
		outputLanguage = "Simplified Chinese"
	}
	result, err := provider.Complete(ctx, plugin.PromptRequest{
		Settings:     settings,
		Messages:     []plugin.PromptMessage{{Role: "user", Content: string(input)}},
		OutputFormat: plugin.PromptOutputFormat{Type: "json_schema", Schema: json.RawMessage(fmt.Sprintf(teamOutputSchema, outputLanguage))},
	})
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		// Provider failures can include echoes of the request.
		return nil, errors.New("The selected Chief model could not generate a team")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	var response struct {
		Roles []TeamRole `json:"roles"`
	}
	invalid := errors.New("Chief returned an invalid team recommendation")
	if result.FinishReason != "stop" || result.Output.Type != "json" || len(result.Output.Value) > 8192 ||
		model.Unmarshal(result.Output.Value, &response) != nil || response.Roles == nil || len(response.Roles) > 4 {
		return nil, invalid
	}
	names, purposes := map[string]bool{}, map[string]bool{}
	for i := range response.Roles {
		role := &response.Roles[i]
		role.Name, role.WhenToUse = strings.TrimSpace(role.Name), strings.TrimSpace(role.WhenToUse)
		name, purpose := strings.ToLower(role.Name), strings.ToLower(role.WhenToUse)
		if name == "" || model.UTF16Length(name) > 64 || strings.ContainsAny(name, "\x00\r\n") ||
			purpose == "" || model.UTF16Length(purpose) > 500 || strings.ContainsRune(purpose, 0) ||
			names[name] || purposes[purpose] || len(role.Evidence) < 1 || len(role.Evidence) > 3 {
			return nil, invalid
		}
		names[name], purposes[purpose] = true, true
		seen := map[int]bool{}
		for _, number := range role.Evidence {
			if number < 1 || number > len(messages) || seen[number] {
				return nil, invalid
			}
			seen[number] = true
		}
	}
	return response.Roles, nil
}
