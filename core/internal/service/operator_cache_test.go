package service

import (
	"context"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/netstate"
)

// On a network seen before, the operator kept for it is taken at once
// (no wait for the lookup), the lookup still runs in the background and
// corrects it, and a kept operator older than operatorRemember is asked
// for first again.
func TestOperatorIsKeptPerNetwork(t *testing.T) {
	previousDir, previousAsk, previousClock := warpDir, askOperator, operatorClock
	t.Cleanup(func() {
		warpDir, askOperator, operatorClock = previousDir, previousAsk, previousClock
		netstate.SetIdentity("")
		netstate.SetLabel("")
	})
	warpDir = t.TempDir()
	now := time.Date(2026, 12, 31, 10, 0, 0, 0, time.UTC)
	operatorClock = func() time.Time { return now }
	var answer atomic.Pointer[string]
	var asked atomic.Int32
	const lookup = 400 * time.Millisecond
	askOperator = func(ctx context.Context) (string, string, string) {
		asked.Add(1)
		select {
		case <-time.After(lookup):
		case <-ctx.Done():
			return "", "", ""
		}
		return *answer.Load(), "Operator", "IR"
	}
	first := "AS1"
	answer.Store(&first)
	netstate.SetIdentity("wifi gw=10.0.0.1")
	d := &Daemon{stop: make(chan struct{})}
	t.Cleanup(func() { close(d.stop) })

	start := time.Now()
	if op := d.operator(context.Background()); op.key != "AS1" {
		t.Fatalf("first lookup: %+v", op)
	}
	if took := time.Since(start); took < lookup {
		t.Fatalf("an unknown network must wait for the lookup; took %s", took)
	}

	// The network changes and comes back (or the program restarts): the
	// kept operator answers at once.
	d.forgetOperator()
	second := "AS2"
	answer.Store(&second)
	start = time.Now()
	if op := d.operator(context.Background()); op.key != "AS1" {
		t.Fatalf("kept operator: %+v", op)
	}
	if took := time.Since(start); took >= lookup/2 {
		t.Fatalf("a known network waited %s for the operator", took)
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if op, ok := savedOperator("wifi gw=10.0.0.1"); ok && op.key == "AS2" && d.currentOperator().key == "AS2" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if op, _ := savedOperator("wifi gw=10.0.0.1"); op.key != "AS2" {
		t.Fatalf("the background lookup must correct the kept operator: %+v", op)
	}
	if got := d.currentOperator().key; got != "AS2" {
		t.Fatalf("current operator %q after the background lookup", got)
	}

	// Too old: asked first again.
	d.forgetOperator()
	for refreshingOperator.Load() {
		time.Sleep(10 * time.Millisecond)
	}
	now = now.Add(operatorRemember)
	before := asked.Load()
	start = time.Now()
	d.operator(context.Background())
	if asked.Load() != before+1 || time.Since(start) < lookup {
		t.Fatal("an operator kept longer than operatorRemember must be asked for first")
	}

	// Another network is not taken for this one.
	if _, ok := savedOperator("mobile 43211"); ok {
		t.Fatal("another network has no kept operator")
	}
}
