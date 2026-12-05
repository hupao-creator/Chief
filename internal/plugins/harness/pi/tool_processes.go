package pi

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

// Pi starts shell tools in separate process groups. Observe ancestry while
// the RPC owner still exists. These numeric IDs are evidence for waiting only:
// reparenting and PID reuse make them unsafe targets for a signal.
type toolProcesses struct {
	pids   map[int]bool
	groups map[int]bool
}

type processRow struct {
	pid, parent, group int
	zombie             bool
}

func piProcessTable(ctx context.Context) ([]processRow, error) {
	cmd := exec.CommandContext(ctx, "/bin/ps", "-axo", "pid=,ppid=,pgid=,stat=")
	cmd.WaitDelay = 100 * time.Millisecond
	output := cappedBuffer{limit: 8 << 20}
	cmd.Stdout = &output
	if err := cmd.Run(); err != nil || output.exceeded {
		return nil, errors.New("could not inspect Pi tool processes")
	}
	var rows []processRow
	for line := range strings.Lines(output.String()) {
		fields := strings.Fields(line)
		if len(fields) != 4 {
			return nil, errors.New("invalid process table")
		}
		pid, errPID := strconv.Atoi(fields[0])
		parent, errParent := strconv.Atoi(fields[1])
		group, errGroup := strconv.Atoi(fields[2])
		if errPID != nil || errParent != nil || errGroup != nil || pid < 0 || parent < 0 || group < 0 {
			return nil, errors.New("invalid process identity")
		}
		rows = append(rows, processRow{pid, parent, group, strings.HasPrefix(fields[3], "Z")})
	}
	if len(rows) == 0 {
		return nil, errors.New("empty process table")
	}
	return rows, nil
}

func (p *toolProcesses) observeOwner(pid int) error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	rows, err := piProcessTable(ctx)
	if err != nil {
		return err
	}
	for _, row := range rows {
		if row.pid == pid && row.group == pid && !row.zombie {
			p.observe(rows)
			return nil
		}
	}
	return errors.New("Pi exited before tool ancestry could be observed")
}

func (p *toolProcesses) observe(rows []processRow) bool {
	// Discover the entire tree regardless of process-table order. Track only
	// groups led by a known member, never a group a tool merely joined.
	for {
		added := false
		for _, row := range rows {
			if !p.pids[row.pid] && (p.pids[row.parent] || p.groups[row.group]) {
				p.pids[row.pid] = true
				added = true
			}
			if p.pids[row.pid] && row.group == row.pid && !p.groups[row.group] {
				p.groups[row.group] = true
				added = true
			}
		}
		if !added {
			break
		}
	}
	for _, row := range rows {
		if p.pids[row.pid] && !row.zombie {
			return true
		}
	}
	return false
}

func (p *toolProcesses) wait() error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	for {
		rows, err := piProcessTable(ctx)
		if err != nil {
			return fmt.Errorf("confirm Pi tool exit: %w", err)
		}
		if !p.observe(rows) {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("Pi tool processes still present: %w", ctx.Err())
		case <-time.After(50 * time.Millisecond):
		}
	}
}
