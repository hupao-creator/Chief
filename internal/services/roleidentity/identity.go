// Package roleidentity generates the display identity of one Chief task role.
package roleidentity

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

//go:embed skills/chief-kitchen-portrait/SKILL.md
var instructions string

//go:embed skills/chief-kitchen-portrait/example.json
var example string

type Identity struct {
	Name   string               `json:"name"`
	Avatar model.TaskRoleAvatar `json:"avatar"`
}

//go:embed skills/chief-kitchen-portrait/response-schema.json
var outputSchema json.RawMessage

func Generate(ctx context.Context, provider plugin.PromptCompleter, settings json.RawMessage, purpose, language string) (Identity, error) {
	input, _ := json.Marshal(map[string]string{"whenToUse": purpose, "language": language})
	request := plugin.PromptRequest{Settings: settings, Messages: []plugin.PromptMessage{
		{Role: "system", Content: instructions + "\nWorked example, for format and pixel scale:\n" + example},
		{Role: "user", Content: string(input)},
	}, OutputFormat: plugin.PromptOutputFormat{Type: "json_schema", Schema: outputSchema}}
	result, err := provider.Complete(ctx, request)
	if err != nil {
		return Identity{}, err
	}
	if err = ctx.Err(); err != nil {
		return Identity{}, err
	}
	if result.FinishReason != "stop" || result.Output.Type != "json" || len(result.Output.Value) > 8192 {
		return Identity{}, errors.New("Chief did not finish the role identity")
	}
	var identity Identity
	if err := model.Unmarshal(result.Output.Value, &identity); err != nil {
		return Identity{}, fmt.Errorf("invalid role identity: %w", err)
	}
	identity.Name = strings.TrimSpace(identity.Name)
	if identity.Name == "" || model.UTF16Length(identity.Name) > 64 || strings.ContainsAny(identity.Name, "\x00\r\n") {
		return Identity{}, errors.New("invalid generated role name")
	}
	if err := identity.Avatar.Validate(); err != nil {
		return Identity{}, err
	}
	return identity, nil
}
