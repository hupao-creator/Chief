package agy

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/platform/sqlite"
)

// Only a cold startup with exclusive access reads or changes observedBusy.
// A prompt on a warm peer can register its session while other prompts run.
type nativePrompt struct {
	session      string
	observedBusy bool
}

func (a *Adapter) reserveStartup(ctx context.Context) error {
	wait := ctx
	waitingForIdle := false
	for {
		if err := a.peers.Acquire(wait, coldStartWeight); err != nil {
			return context.Cause(wait)
		}
		busy, err := a.pendingNativeWork()
		if !busy && err == nil {
			return nil // the caller keeps exclusive access through startup
		}
		a.peers.Release(coldStartWeight)
		if err != nil {
			return err
		}
		if !waitingForIdle {
			waitingForIdle = true
			var cancel context.CancelFunc
			wait, cancel = context.WithTimeoutCause(ctx, 30*time.Second,
				errors.New("Antigravity still reports unfinished work in another session; try again when it is idle"))
			defer cancel()
		}
		// Leave warm peers usable while the native process flushes its recovery
		// state. Check again under exclusive access before spawning.
		select {
		case <-wait.Done():
			return context.Cause(wait)
		case <-time.After(200 * time.Millisecond):
		}
	}
}

func (a *Adapter) retirePeer(c *client) error {
	err := c.close()
	if err == nil {
		a.promptOwners.Delete(c)
	}
	return err
}

func (a *Adapter) pendingNativeWork() (busy bool, err error) {
	a.promptOwners.Range(func(key, value any) bool {
		c, prompt := key.(*client), value.(*nativePrompt)
		select {
		case <-c.done:
			// Reader EOF can precede process-group cleanup, including when the
			// owner is concurrently closing. Only a drained owner can be forgotten
			// unconditionally. A failed cleanup still needs the native status check.
			if a.retirePeer(c) == nil {
				return true
			}
		default:
		}
		known, running, readErr := c.recoveryStatus(prompt.session)
		if readErr != nil {
			err = readErr
			return false
		}
		if known {
			prompt.observedBusy = running
		}
		if prompt.observedBusy {
			busy = true
			return false
		}
		a.promptOwners.Delete(c)
		return true
	})
	return busy, err
}

func (c *client) recoveryStatus(session string) (known, busy bool, err error) {
	if !filepath.IsAbs(c.geminiDir) {
		return false, false, nil
	}
	path := filepath.Join(c.geminiDir, "antigravity-cli", "conversation_summaries.db")
	if _, err = inspectNativeDatabase(path); errors.Is(err, os.ErrNotExist) {
		return false, false, nil
	} else if err != nil {
		return false, false, err
	}
	db, err := sqlite.Open(path, true)
	if err != nil {
		return false, false, err
	}
	defer db.Close()
	rows, err := db.Query("SELECT status, not_fully_idle FROM conversation_summaries WHERE conversation_id = ? LIMIT 1", session)
	if err != nil {
		// Older native stores do not publish these recovery fields.
		var native *sqlite.Error
		if errors.As(err, &native) && native.Operation == "prepare" &&
			(strings.HasPrefix(native.Message, "no such column:") || strings.HasPrefix(native.Message, "no such table:")) {
			return false, false, nil
		}
		return false, false, err
	}
	if len(rows) == 0 {
		return false, false, nil
	}
	return true, rows[0]["status"] == "CASCADE_RUN_STATUS_RUNNING" || rows[0]["not_fully_idle"] == int64(1), nil
}
