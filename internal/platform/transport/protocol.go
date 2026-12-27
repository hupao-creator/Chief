// Package transport implements the authenticated local HTTP/NDJSON protocol.
// Business state remains owned by Host; transport owns only client presentation
// leases, bounded delivery queues and durable command receipts.
package transport

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"time"
	"unicode/utf8"

	"github.com/hupao-creator/Chief/internal/core/model"
)

const (
	ProtocolVersion      = 11
	MaxRequestBytes      = 144 * 1024 * 1024
	MaxOverviewBytes     = 2 * 1024 * 1024
	MaxResponseBytes     = 32 * 1024 * 1024
	MaxEventBytes        = MaxResponseBytes
	maxClients           = 32
	maxActiveRequests    = 16
	maxSessionRequests   = 16
	maxInFlightBodyBytes = 192 * 1024 * 1024
	contentWriteLimit    = MaxEventBytes - 256*1024
)

type Failure struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}
type Result struct {
	OK    bool            `json:"ok"`
	Value json.RawMessage `json:"value,omitempty"`
	Error *Failure        `json:"error,omitempty"`
}
type ContentScope struct {
	Kind string `json:"kind"`
	Key  string `json:"key,omitempty"`
}
type ContentSnapshot struct {
	Revision int64
	Value    json.RawMessage
}

// Callbacks must supply immutable, complete JSON values. The transport copies
// them before delivery. SubscribeMutations returns an idempotent unsubscribe.
// ReadThreadContent may return nil when knownRevision is already current.
type Host interface {
	Invoke(context.Context, string, []json.RawMessage) (any, error)
	HasChannel(string) bool
	SubscribeMutations(func(json.RawMessage)) func()
	ReadThreadContent(context.Context, string, ContentScope, *int64) (*ContentSnapshot, error)
}

func resultSuccess(value any) Result {
	raw, err := json.Marshal(value)
	if err != nil {
		return resultFailure(model.NewError("INVALID_RESPONSE", "Runtime result could not be serialized"))
	}
	return Result{OK: true, Value: raw}
}
func resultFailure(err error) Result {
	code := "COMMAND_FAILED"
	message := "Runtime command failed"
	var failure *model.Error
	if errors.As(err, &failure) {
		code = failure.Code
	}
	if err != nil {
		message = err.Error()
	}
	return Result{Error: &Failure{
		Code:    errorPrefix(code, 128),
		Message: errorPrefix(message, 8192),
	}}
}

// Keep the byte cap without splitting a UTF-8 sequence that JSON would
// otherwise replace with one or more replacement characters.
func errorPrefix(s string, limit int) string {
	if len(s) <= limit {
		return s
	}
	for limit > 0 && !utf8.RuneStart(s[limit]) {
		limit--
	}
	return s[:limit]
}

func randomToken() (string, error) {
	data := make([]byte, 32)
	if _, err := rand.Read(data); err != nil {
		return "", err
	}
	return hex.EncodeToString(data), nil
}
func CreateCommandID() (string, error) {
	token, err := randomToken()
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%d_%s", time.Now().UnixMilli(), token), nil
}
