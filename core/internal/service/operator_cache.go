package service

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/logx"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/netstate"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/securefile"
)

// The operators found per local network (operators.json in the WARP
// folder), so the first connection on a network seen before does not wait
// for the operator lookup (up to operatorLookup) before it knows whether
// Mozilla needed WARP there. The lookup still runs, in the background, and
// corrects what was kept for the next connection.

const (
	operatorsFile = "operators.json"
	// operatorRemember is how long a network's operator is taken without
	// asking first; operatorForget drops a network not seen for this long.
	operatorRemember = 7 * 24 * time.Hour
	operatorForget   = 30 * 24 * time.Hour
)

type keptOperator struct {
	Key     string    `json:"key"`
	Name    string    `json:"name,omitempty"`
	Country string    `json:"country,omitempty"`
	At      time.Time `json:"at"`
}

// operatorsMu guards operators.json.
var operatorsMu sync.Mutex

// operatorClock is time.Now; tests replace it.
var operatorClock = time.Now

func readOperators() map[string]keptOperator {
	var saved struct {
		Networks map[string]keptOperator `json:"networks"`
	}
	if warpDir != "" {
		if raw, err := os.ReadFile(filepath.Join(warpDir, operatorsFile)); err == nil {
			_ = json.Unmarshal(raw, &saved)
		}
	}
	if saved.Networks == nil {
		saved.Networks = map[string]keptOperator{}
	}
	return saved.Networks
}

// savedOperator is the operator kept for the local network, when it was
// found within operatorRemember.
func savedOperator(local string) (netOperator, bool) {
	if local == "" || warpDir == "" {
		return netOperator{}, false
	}
	operatorsMu.Lock()
	defer operatorsMu.Unlock()
	k, ok := readOperators()[local]
	if !ok || k.Key == "" || operatorClock().Sub(k.At) >= operatorRemember {
		return netOperator{}, false
	}
	return netOperator{key: k.Key, name: k.Name, country: k.Country}, true
}

// saveOperator keeps op for the local network.
func saveOperator(local string, op netOperator) {
	if local == "" || warpDir == "" || op.key == "" {
		return
	}
	operatorsMu.Lock()
	defer operatorsMu.Unlock()
	nets := readOperators()
	now := operatorClock()
	nets[local] = keptOperator{Key: op.key, Name: op.name, Country: op.country, At: now}
	for k, v := range nets {
		if now.Sub(v.At) > operatorForget {
			delete(nets, k)
		}
	}
	raw, err := json.MarshalIndent(struct {
		Networks map[string]keptOperator `json:"networks"`
	}{nets}, "", "  ")
	if err == nil {
		err = securefile.WritePrivate(filepath.Join(warpDir, operatorsFile), raw)
	}
	if err != nil {
		logx.Debug("saving the network's operator failed: %s", logx.Err(err))
	}
}

// refreshingOperator is set while a background lookup runs.
var refreshingOperator atomic.Bool

// refreshOperator asks for the local network's operator in the background
// and keeps the answer: for this network while it is still the one, and on
// disk for the next connection.
func (d *Daemon) refreshOperator(local string) {
	if !refreshingOperator.CompareAndSwap(false, true) {
		return
	}
	go func() {
		defer refreshingOperator.Store(false)
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		go func() {
			select {
			case <-d.stop:
				cancel()
			case <-ctx.Done():
			}
		}()
		op := d.lookupOperator(ctx)
		if op.key == "" {
			return
		}
		saveOperator(local, op)
		if netstate.RouteIdentity() != local {
			return
		}
		d.operatorCache.mu.Lock()
		changed := d.operatorCache.local == local && d.operatorCache.op.key != op.key
		if d.operatorCache.local == local {
			d.operatorCache.op = op
		}
		d.operatorCache.mu.Unlock()
		if changed {
			netstate.SetLabel(op.key)
			logx.Info("WARP: this network's operator is another than the one kept for it network=%q", op.key)
		}
	}()
}
