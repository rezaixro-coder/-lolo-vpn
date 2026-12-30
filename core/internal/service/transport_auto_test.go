package service

import (
	"path/filepath"
	"testing"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/config"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/netstate"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
)

// With proxy.transport "auto", each connection starts on the transport
// remembered for the network it is on, HTTP/2 on one never measured, and
// HTTP/2 while WARP carries the connections (QUIC cannot go through it).
func TestAutoTransportFollowsTheNetwork(t *testing.T) {
	previous := transportMemory.Load()
	t.Cleanup(func() {
		transportMemory.Store(previous)
		netstate.SetIdentity("")
		warpActive.Store(false)
	})
	memory := proxy.NewTransportMemory(filepath.Join(t.TempDir(), "transports.json"))
	transportMemory.Store(memory)
	memory.NoteProbe("wifi fast-quic", map[string]int64{"h2": 1200, "h3": 500})

	cfg := config.Default()
	if cfg.Proxy.Transport != proxy.TransportAuto {
		t.Fatalf("default transport %q", cfg.Proxy.Transport)
	}
	e := &proxyEngine{cfg: cfg, auto: true}

	netstate.SetIdentity("wifi fast-quic")
	if got := e.wakeTransports(); got[0] != proxy.TransportH3 {
		t.Fatalf("on the network that measured HTTP/3 faster: %v", got)
	}
	if got := e.currentTransport(); got != proxy.TransportH3 {
		t.Fatalf("shown transport %q", got)
	}

	netstate.SetIdentity("mobile 43211")
	if got := e.wakeTransports(); got[0] != proxy.TransportH2 {
		t.Fatalf("on a network never measured: %v", got)
	}

	netstate.SetIdentity("wifi fast-quic")
	warpActive.Store(true)
	if got := e.wakeTransports(); got[0] != proxy.TransportH2 {
		t.Fatalf("through WARP: %v", got)
	}
	warpActive.Store(false)

	// A transport set by hand is kept whatever the memory says.
	cfg.Proxy.Transport = proxy.TransportH2
	fixed := &proxyEngine{cfg: cfg, transport: engineTransport(cfg)}
	if got := fixed.wakeTransports(); got[0] != proxy.TransportH2 {
		t.Fatalf("set to HTTP/2: %v", got)
	}
	// No controller yet: a network change has nothing to reset.
	e.resetTransport()
}
