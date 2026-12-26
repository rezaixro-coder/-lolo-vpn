package proxy

import (
	"context"
	"errors"
	"net"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/logx"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/resolver"
)

// Prewarming: a connection's first HTTP/2 session needs a pass and a TLS
// connection to the server, and the TLS connection does not need the pass
// (it goes in each CONNECT). So while the pass is fetched, the connection
// to the server is opened beside it (PrewarmUpstream), the same way a
// session opens it (dialUpstreamTLS: Firefox's hello, the spare edges, the
// split hello), and the session takes it once the pass is there
// (takePrewarmed). The two waits then overlap instead of adding up.

// prewarmFresh is how long an opened connection waits for its session: a
// server closes a TLS connection that sends nothing for long, and a session
// on a closed one would fail its first tunnel. An older one is closed and
// the session dials as before.
var prewarmFresh = 10 * time.Second

// prewarmed is one connection opened ahead, or being opened.
type prewarmed struct {
	done   chan struct{}
	cancel context.CancelFunc
	// Set before done closes.
	conn  net.Conn
	raw   *watchedConn
	err   error
	ready time.Time
}

var (
	prewarmMu sync.Mutex
	prewarms  = map[string]*prewarmed{}
)

// prewarmKey names a connection by the server, the protocol, and the
// proxy the connections to Mozilla go through (WARP, the user's), so one
// opened another way is not used.
func prewarmKey(proxyHost, proto string) string {
	return strings.ToLower(proxyHost) + "|" + proto + "|" + resolver.UpstreamProxy()
}

func proxyHostOf(proxyURL *url.URL) string {
	if proxyURL.Port() == "" {
		return proxyURL.Hostname() + ":443"
	}
	return proxyURL.Host
}

// PrewarmUpstream starts opening the TLS connection the first session of a
// controller for server will use, when its first transport is HTTP/2, and
// returns a function that closes it unless a session took it; call that
// once the controller is built or given up. timeout is the session's
// (ControllerConfig.Timeout).
func PrewarmUpstream(proxyURL *url.URL, server Candidate, transports []string, timeout time.Duration) (release func()) {
	nothing := func() {}
	if proxyURL == nil || proxyURL.Hostname() == "" {
		return nothing
	}
	if len(transports) > 0 && transports[0] != TransportH2 {
		return nothing
	}
	noteRecommended(proxyURL, server.IsRecommended())
	proxyHost := proxyHostOf(proxyURL)
	key := prewarmKey(proxyHost, alpnH2)
	ctx, cancel := context.WithCancel(context.Background())
	if timeout > 0 {
		ctx, cancel = context.WithTimeout(context.Background(), timeout)
	}
	p := &prewarmed{done: make(chan struct{}), cancel: cancel}
	prewarmMu.Lock()
	if old := prewarms[key]; old != nil {
		old.discard()
	}
	prewarms[key] = p
	prewarmMu.Unlock()
	started := time.Now()
	go func() {
		defer cancel()
		conn, raw, err := dialUpstreamTLSFor(ctx, proxyURL, proxyHost, alpnH2)
		p.conn, p.raw, p.err, p.ready = conn, raw, err, time.Now()
		close(p.done)
		if err == nil {
			logx.Debug("connection to Mozilla's server opened ahead of its session proxy=%s took=%s", proxyHost, time.Since(started).Round(time.Millisecond))
		}
	}()
	return func() {
		prewarmMu.Lock()
		if prewarms[key] == p {
			delete(prewarms, key)
		}
		prewarmMu.Unlock()
		p.discard()
	}
}

// discard cancels p and closes what it opened, unless a session took it
// (takePrewarmed clears conn).
func (p *prewarmed) discard() {
	p.cancel()
	go func() {
		<-p.done
		prewarmMu.Lock()
		conn := p.conn
		p.conn = nil
		prewarmMu.Unlock()
		if conn != nil {
			_ = conn.Close()
		}
	}()
}

// takePrewarmed returns the connection opened ahead for proxyHost and proto,
// waiting for one still being opened (it started before this dial would);
// ok is false when there is none, or it is too old, or its opening was
// cancelled, and the caller dials itself. A failed opening is returned as
// the dial's failure: a new dial would only wait for the same answer.
func takePrewarmed(ctx context.Context, proxyHost, proto string) (net.Conn, *watchedConn, error, bool) {
	key := prewarmKey(proxyHost, proto)
	prewarmMu.Lock()
	p := prewarms[key]
	if p != nil {
		delete(prewarms, key)
	}
	prewarmMu.Unlock()
	if p == nil {
		return nil, nil, nil, false
	}
	select {
	case <-p.done:
	case <-ctx.Done():
		p.discard()
		return nil, nil, nil, false
	}
	if p.err != nil {
		if errors.Is(p.err, context.Canceled) {
			return nil, nil, nil, false
		}
		return nil, nil, p.err, true
	}
	prewarmMu.Lock()
	conn, raw := p.conn, p.raw
	p.conn = nil
	prewarmMu.Unlock()
	if conn == nil {
		return nil, nil, nil, false
	}
	if time.Since(p.ready) > prewarmFresh {
		_ = conn.Close()
		return nil, nil, nil, false
	}
	return conn, raw, nil, true
}
