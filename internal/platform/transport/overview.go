package transport

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"reflect"
	"slices"
	"sync"

	"github.com/hupao-creator/Chief/internal/core/model"
)

// Overview presentation facts belong to connected clients, never the persisted
// business state. Revisions are scoped to one renderer context.
type OverviewThread struct {
	ThreadID string `json:"threadId"`
	TypeID   string `json:"typeId"`
}

type OverviewFilter struct {
	Tag     string           `json:"tag"`
	Scope   string           `json:"scope,omitempty"`
	Kind    string           `json:"kind"`
	Aliases []string         `json:"aliases"`
	Count   float64          `json:"count"`
	Threads []OverviewThread `json:"threads"`
}

type OverviewAction struct {
	Kind   string          `json:"kind"`
	At     float64         `json:"at"`
	Tag    json.RawMessage `json:"tag,omitempty"` // absent, null, and a string are distinct
	View   *string         `json:"view,omitempty"`
	Thread *OverviewThread `json:"thread,omitempty"`
	Text   *string         `json:"text,omitempty"`
}

type OverviewContext struct {
	ContextID       string           `json:"contextId"`
	Revision        int64            `json:"revision"`
	OverviewVisible bool             `json:"overviewVisible"`
	Focused         bool             `json:"focused"`
	DocumentVisible bool             `json:"documentVisible"`
	MokuOpen        bool             `json:"mokuOpen"`
	SettingsOpen    bool             `json:"settingsOpen"`
	SelectedThread  *OverviewThread  `json:"selectedThread"`
	FollowUpThread  *OverviewThread  `json:"followUpThread"`
	View            string           `json:"view"`
	SelectedTag     *string          `json:"selectedTag"`
	SelectedScope   *string          `json:"selectedScope,omitempty"`
	Filters         []OverviewFilter `json:"filters"`
	RecentActions   []OverviewAction `json:"recentActions"`
}

// JSON numbers such as 1.0 and 1e0 are valid integer revisions in the wire
// protocol. Decode through float64, matching the original JSON number model.
func (c *OverviewContext) UnmarshalJSON(raw []byte) error {
	type plainContext OverviewContext
	decoded := struct {
		*plainContext
		Revision float64 `json:"revision"`
	}{plainContext: (*plainContext)(c)}
	if err := json.Unmarshal(raw, &decoded); err != nil {
		return err
	}
	if math.Trunc(decoded.Revision) != decoded.Revision || decoded.Revision < 0 || decoded.Revision > 9007199254740991 {
		return fmt.Errorf("invalid overview revision")
	}
	c.Revision = int64(decoded.Revision)
	return nil
}

type overviewAcknowledgement struct {
	RequestID string          `json:"requestId"`
	Status    string          `json:"status"`
	Context   OverviewContext `json:"context"`
}

type overviewClient struct {
	retired map[string]struct{}
	context *OverviewContext
}

type overviewBroker struct {
	mu      sync.Mutex
	clients map[string]*overviewClient
}

func newOverviewBroker() *overviewBroker {
	return &overviewBroker{clients: make(map[string]*overviewClient)}
}

func (b *overviewBroker) Connect() (string, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	id, err := overviewUUID()
	if err != nil {
		return "", err
	}
	b.clients[id] = &overviewClient{retired: make(map[string]struct{})}
	return id, nil
}

func (b *overviewBroker) Disconnect(clientID string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	delete(b.clients, clientID)
}

func (b *overviewBroker) Close() {
	b.mu.Lock()
	defer b.mu.Unlock()
	clear(b.clients)
}

// Execute keeps transient presentation commands outside the business command
// registry and its durable receipts.
func (b *overviewBroker) Execute(path string, raw json.RawMessage) (any, error) {
	switch path {
	case "/overview/context":
		value, ok := overviewObject(raw, []string{"clientId", "context"}, nil)
		if !ok || !overviewString(value["clientId"], 1, 256) || !overviewNullableContext(value["context"]) {
			return nil, model.NewError("INVALID_REQUEST", "Invalid overview context update")
		}
		var update struct {
			ClientID string           `json:"clientId"`
			Context  *OverviewContext `json:"context"`
		}
		if err := json.Unmarshal(raw, &update); err != nil {
			return nil, model.NewError("INVALID_REQUEST", "Invalid overview context update")
		}
		overviewNormalizeContext(update.Context)
		b.mu.Lock()
		defer b.mu.Unlock()
		client, err := b.requireClientLocked(update.ClientID)
		if err != nil {
			return nil, err
		}
		return nil, client.acceptContext(update.Context)
	case "/overview/claim":
		value, ok := overviewObject(raw, []string{"clientId", "requestId"}, nil)
		if !ok || !overviewString(value["clientId"], 1, 256) || !overviewString(value["requestId"], 1, 256) {
			return nil, model.NewError("INVALID_REQUEST", "Invalid overview filter claim")
		}
		// Protocol 11 answers an unmatched claim with false. The runtime
		// tracks published context and does not issue selection requests.
		return false, nil
	case "/overview/ack":
		value, ok := overviewObject(raw, []string{"clientId", "acknowledgement"}, nil)
		if !ok || !overviewString(value["clientId"], 1, 256) || !overviewValidAcknowledgement(value["acknowledgement"]) {
			return nil, model.NewError("INVALID_REQUEST", "Invalid overview acknowledgement update")
		}
		var update struct {
			ClientID        string                  `json:"clientId"`
			Acknowledgement overviewAcknowledgement `json:"acknowledgement"`
		}
		if err := json.Unmarshal(raw, &update); err != nil {
			return nil, model.NewError("INVALID_REQUEST", "Invalid overview acknowledgement update")
		}
		b.mu.Lock()
		defer b.mu.Unlock()
		_, err := b.requireClientLocked(update.ClientID)
		return nil, err
	default:
		return nil, model.NewError("UNKNOWN_COMMAND", "Unknown overview command")
	}
}

func (client *overviewClient) acceptContext(next *OverviewContext) error {
	previous := client.context
	if next != nil {
		if _, retired := client.retired[next.ContextID]; retired {
			return model.NewError("STALE_CONTEXT", "Overview renderer context has been revoked")
		}
	}
	if next != nil && previous != nil && next.ContextID == previous.ContextID {
		if next.Revision < previous.Revision || (next.Revision == previous.Revision && !reflect.DeepEqual(next, previous)) {
			return model.NewError("STALE_CONTEXT", "Overview revision must increase when context changes")
		}
	} else if previous != nil {
		if len(client.retired) >= 128 {
			return model.NewError("CAPACITY_EXHAUSTED", "Reconnect the overview client before creating more contexts")
		}
		client.retired[previous.ContextID] = struct{}{}
	}
	client.context = next
	return nil
}

func (b *overviewBroker) requireClientLocked(clientID string) (*overviewClient, error) {
	client := b.clients[clientID]
	if client == nil {
		return nil, model.NewError("OVERVIEW_UNAVAILABLE", "Overview stream is no longer connected")
	}
	return client, nil
}

func overviewUUID() (string, error) {
	var value [16]byte
	if _, err := rand.Read(value[:]); err != nil {
		return "", err
	}
	value[6] = value[6]&0x0f | 0x40
	value[8] = value[8]&0x3f | 0x80
	var encoded [36]byte
	hex.Encode(encoded[0:8], value[0:4])
	encoded[8] = '-'
	hex.Encode(encoded[9:13], value[4:6])
	encoded[13] = '-'
	hex.Encode(encoded[14:18], value[6:8])
	encoded[18] = '-'
	hex.Encode(encoded[19:23], value[8:10])
	encoded[23] = '-'
	hex.Encode(encoded[24:36], value[10:16])
	return string(encoded[:]), nil
}

func overviewObject(raw json.RawMessage, required, optional []string) (map[string]json.RawMessage, bool) {
	var object map[string]json.RawMessage
	if json.Unmarshal(raw, &object) != nil || object == nil {
		return nil, false
	}
	for _, key := range required {
		if _, exists := object[key]; !exists {
			return nil, false
		}
	}
	for key := range object {
		if !slices.Contains(required, key) && !slices.Contains(optional, key) {
			return nil, false
		}
	}
	return object, true
}

func overviewNull(raw json.RawMessage) bool {
	return bytes.Equal(bytes.TrimSpace(raw), []byte("null"))
}

func overviewString(raw json.RawMessage, min, max int) bool {
	var value string
	return !overviewNull(raw) && json.Unmarshal(raw, &value) == nil && overviewValidString(value, min, max)
}

func overviewValidString(value string, min, max int) bool {
	length := 0
	for _, character := range value {
		length++
		if character > 0xffff {
			length++
		}
	}
	return length >= min && length <= max
}

func overviewEnum(raw json.RawMessage, options ...string) bool {
	var value string
	return !overviewNull(raw) && json.Unmarshal(raw, &value) == nil && slices.Contains(options, value)
}

func overviewNumber(raw json.RawMessage, integer bool, max float64) bool {
	var value float64
	if overviewNull(raw) || json.Unmarshal(raw, &value) != nil || math.IsInf(value, 0) || math.IsNaN(value) || value < 0 || value > max {
		return false
	}
	return !integer || math.Trunc(value) == value
}

func overviewBoolean(raw json.RawMessage) bool {
	var value bool
	return !overviewNull(raw) && json.Unmarshal(raw, &value) == nil
}

func overviewArray(raw json.RawMessage, max int, validate func(json.RawMessage) bool) bool {
	var items []json.RawMessage
	if overviewNull(raw) || json.Unmarshal(raw, &items) != nil || items == nil || len(items) > max {
		return false
	}
	for _, item := range items {
		if !validate(item) {
			return false
		}
	}
	return true
}

func overviewValidThread(raw json.RawMessage) bool {
	value, ok := overviewObject(raw, []string{"threadId", "typeId"}, nil)
	return ok && overviewString(value["threadId"], 1, 256) && overviewString(value["typeId"], 1, 256)
}

func overviewValidAction(raw json.RawMessage) bool {
	value, ok := overviewObject(raw, []string{"kind", "at"}, []string{"tag", "view", "thread", "text"})
	if !ok || !overviewEnum(value["kind"], "filter", "view", "open-thread", "moku-input", "thread-input") || !overviewNumber(value["at"], false, math.MaxFloat64) {
		return false
	}
	if tag, exists := value["tag"]; exists && !overviewNull(tag) && !overviewString(tag, 1, 4096) {
		return false
	}
	if view, exists := value["view"]; exists && !overviewEnum(view, "default", "archived") {
		return false
	}
	if thread, exists := value["thread"]; exists && !overviewValidThread(thread) {
		return false
	}
	if text, exists := value["text"]; exists && !overviewString(text, 0, 16000) {
		return false
	}
	return true
}

func overviewValidContext(raw json.RawMessage) bool {
	value, ok := overviewObject(raw, []string{
		"contextId", "revision", "overviewVisible", "focused", "documentVisible", "mokuOpen", "settingsOpen",
		"selectedThread", "followUpThread", "view", "selectedTag", "filters", "recentActions",
	}, []string{"selectedScope"})
	if !ok || !overviewString(value["contextId"], 1, 256) || !overviewNumber(value["revision"], true, 9007199254740991) ||
		!overviewEnum(value["view"], "default", "archived") {
		return false
	}
	for _, key := range []string{"overviewVisible", "focused", "documentVisible", "mokuOpen", "settingsOpen"} {
		if !overviewBoolean(value[key]) {
			return false
		}
	}
	for _, key := range []string{"selectedThread", "followUpThread"} {
		if !overviewNull(value[key]) && !overviewValidThread(value[key]) {
			return false
		}
	}
	if !overviewNull(value["selectedTag"]) && !overviewString(value["selectedTag"], 1, 4096) {
		return false
	}
	if !overviewNull(value["selectedScope"]) && value["selectedScope"] != nil && !overviewString(value["selectedScope"], 1, 4096) {
		return false
	}
	seen := make(map[[3]string]struct{})
	if !overviewArray(value["filters"], 2048, func(raw json.RawMessage) bool {
		filter, valid := overviewObject(raw, []string{"tag", "kind", "aliases", "count", "threads"}, []string{"scope"})
		if !valid || !overviewString(filter["tag"], 1, 4096) || !overviewEnum(filter["kind"], "directory", "semantic") ||
			(!overviewNull(filter["scope"]) && filter["scope"] != nil && !overviewString(filter["scope"], 1, 4096)) ||
			!overviewNumber(filter["count"], true, 9007199254740991) ||
			!overviewArray(filter["aliases"], 2048, func(raw json.RawMessage) bool { return overviewString(raw, 1, 4096) }) ||
			!overviewArray(filter["threads"], 20000, overviewValidThread) {
			return false
		}
		var tag, scope, kind string
		_ = json.Unmarshal(filter["tag"], &tag)
		_ = json.Unmarshal(filter["scope"], &scope)
		_ = json.Unmarshal(filter["kind"], &kind)
		key := [3]string{scope, kind, tag}
		if _, duplicate := seen[key]; duplicate {
			return false
		}
		seen[key] = struct{}{}
		return true
	}) {
		return false
	}
	return overviewArray(value["recentActions"], 32, overviewValidAction)
}

func overviewNullableContext(raw json.RawMessage) bool {
	return overviewNull(raw) || overviewValidContext(raw)
}

func overviewValidAcknowledgement(raw json.RawMessage) bool {
	value, ok := overviewObject(raw, []string{"requestId", "status", "context"}, nil)
	return ok && overviewString(value["requestId"], 1, 256) &&
		overviewEnum(value["status"], "applied", "unchanged", "stale", "unavailable") && overviewValidContext(value["context"])
}

func overviewNormalizeContext(context *OverviewContext) {
	if context == nil {
		return
	}
	for i := range context.RecentActions {
		action := &context.RecentActions[i]
		if action.Tag == nil {
			continue
		}
		var value *string
		_ = json.Unmarshal(action.Tag, &value)
		action.Tag, _ = json.Marshal(value)
	}
}
