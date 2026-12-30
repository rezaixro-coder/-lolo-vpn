package service

import (
	"context"
	"path/filepath"
	"sync/atomic"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/logx"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/netstate"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/resolver"
)

// The automatic transport (proxy.transport "auto", proxy/transport_choice.go):
// the engine starts each connection on the transport remembered for the
// network, notes when it did not connect, and measures both in the
// background once a network has no fresh measurement.

// transportMemory is the choice per network (transports.json), loaded with
// the config.
var transportMemory atomic.Pointer[proxy.TransportMemory]

// loadTransportMemory opens the memory in the data folder.
func loadTransportMemory(dir string) {
	transportMemory.Store(proxy.NewTransportMemory(filepath.Join(dir, "transports.json")))
}

// transportNetwork names the network the choice is kept for: as the
// network describes itself (its default routes or addresses, or on the
// phone what Android says of it), else by its operator.
func transportNetwork() string {
	if n := netstate.RouteIdentity(); n != "" {
		return n
	}
	return netstate.Label()
}

// autoTransport is the transport remembered for this network.
func autoTransport() string { return transportMemory.Load().Best(transportNetwork()) }

// plan works out the transport the next connection starts on, for "auto".
func (e *proxyEngine) plan() string {
	t := engineTransport(e.cfg)
	e.planned.Store(&t)
	return t
}

// transportProbeDelay is how long after connecting the transports are
// measured: the connection test, the IP lookup, and the apps' first rush
// go first. Tests shorten it.
var transportProbeDelay = 10 * time.Second

// probing is set while a measurement runs: one at a time.
var probing atomic.Bool

// afterAutoConnect runs when a connection came up with "auto": a planned
// transport that did not connect is remembered as failed for the network,
// and a network without a fresh measurement is measured in the background.
func (d *Daemon) afterAutoConnect(engine *proxyEngine, controller *proxy.Controller) {
	network := transportNetwork()
	if p := engine.planned.Load(); p != nil && *p != controller.Transport() {
		transportMemory.Load().NoteFailed(network, *p, controller.Transport())
	}
	if warpActive.Load() || resolver.UpstreamProxy() != "" || !transportMemory.Load().NeedsProbe(network) {
		return
	}
	if !probing.CompareAndSwap(false, true) {
		return
	}
	go func() {
		defer probing.Store(false)
		select {
		case <-d.stop:
			return
		case <-time.After(transportProbeDelay):
		}
		if d.currentEngine() != engine || engine.currentController() != controller || transportNetwork() != network {
			return
		}
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		go func() {
			select {
			case <-d.stop:
				cancel()
			case <-ctx.Done():
			}
		}()
		probes := controller.ProbeTransports(ctx, []string{proxy.TransportH2, proxy.TransportH3})
		if len(probes) == 0 || ctx.Err() != nil {
			return
		}
		best := transportMemory.Load().NoteProbe(network, proxy.Scores(probes))
		for _, p := range probes {
			if p.MS < 0 {
				logx.Info("automatic protocol: %s failed on this network err=%s", proxy.TransportName(p.Transport), p.Error)
			} else {
				logx.Info("automatic protocol: %s took %d ms (session %d ms, %d kbit/s)", proxy.TransportName(p.Transport), p.MS, p.SessionMS, p.BPS/1000)
			}
		}
		if best != controller.Transport() {
			logx.Info("automatic protocol: %s is faster on this network; the next connection uses it", proxy.TransportName(best))
		}
	}()
}
