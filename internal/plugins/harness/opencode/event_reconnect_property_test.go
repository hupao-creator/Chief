package opencode

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"slices"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestOpenCodeEventReconnectProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		failures := rapid.SliceOfN(rapid.SampledFrom([]string{"silent headers", "silent body", "503"}), 1, 4).Draw(t, "failed reconnects")
		silence := time.Duration(rapid.IntRange(4, 30).Draw(t, "connected silence seconds")) * time.Second
		var err error
		synctest.Test(test, func(*testing.T) { err = observeReconnect(failures, silence) })
		if err != nil {
			t.Fatal(err)
		}
	})
}

func observeReconnect(failures []string, silence time.Duration) error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute*2)
	defer cancel()
	attempts := 0
	drop := make(chan struct{})
	modes := append([]string{"initial"}, failures...)
	modes = append(modes, "recovered")
	transport := quotaTransport(func(req *http.Request) (*http.Response, error) {
		attempts++
		if attempts > len(modes) || req.URL.Path != "/api/event" {
			return nil, fmt.Errorf("unexpected request %d %s", attempts, req.URL.Path)
		}
		mode := modes[attempts-1]
		switch mode {
		case "silent headers":
			<-req.Context().Done()
			return nil, req.Context().Err()
		case "503":
			return quotaReply(503, Object{})
		}
		reader, writer := io.Pipe()
		go func() {
			defer writer.Close()
			if mode == "silent body" {
				<-req.Context().Done()
				return
			}
			if _, err := io.WriteString(writer, "data: {\"type\":\"server.connected\"}\n\n"); err != nil {
				return
			}
			if mode == "initial" {
				select {
				case <-drop:
				case <-req.Context().Done():
				}
				return
			}
			select {
			case <-req.Context().Done():
				return
			case <-time.After(silence):
				_, _ = io.WriteString(writer, "data: {\"type\":\"server.heartbeat\"}\n\n")
			}
			<-req.Context().Done()
		}()
		return &http.Response{StatusCode: 200, Body: reader}, nil
	})
	r := &Runtime{URL: "http://peer", ctx: ctx, ready: make(chan struct{}), streamDone: make(chan struct{}), listeners: map[uint64]listener{}, client: &http.Client{Transport: transport}}
	var events []string
	firstGap := make(chan struct{}, 1)
	gaps := 0
	off := r.Subscribe(func(e Event) error { events = append(events, e.Type); return nil }, func(error) {
		gaps++
		select {
		case firstGap <- struct{}{}:
		default:
		}
	})
	defer func() { cancel(); <-r.streamDone; off() }()
	if err := r.EventsReady(ctx); err != nil {
		return fmt.Errorf("initial stream: %w", err)
	}
	close(drop)
	select {
	case <-firstGap:
	case <-ctx.Done():
		return fmt.Errorf("lost stream had no gap: %w", ctx.Err())
	}
	short, stop := context.WithTimeout(ctx, time.Millisecond)
	defer stop()
	if err := r.EventsReady(short); err != context.DeadlineExceeded {
		return fmt.Errorf("readiness between streams: %v", err)
	}
	if err := r.EventsReady(ctx); err != nil {
		return fmt.Errorf("no successful reconnect: %w", err)
	}
	time.Sleep(silence + time.Second)
	synctest.Wait()
	if attempts != len(modes) || gaps != len(modes)-1 || !slices.Equal(events, []string{"server.connected", "server.connected", "server.heartbeat"}) {
		return fmt.Errorf("attempts=%d gaps=%d events=%v for %v", attempts, gaps, events, modes)
	}
	return nil
}
