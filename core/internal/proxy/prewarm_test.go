package proxy

import (
	"net/url"
	"testing"
	"time"
)

// The connection opened ahead while the pass comes carries the first HTTP/2
// session: no second handshake.
func TestPrewarmedConnectionCarriesTheFirstSession(t *testing.T) {
	_, host, count := upstreamTLSServer(t, nil)
	proxyURL := &url.URL{Scheme: "https", Host: host}
	release := PrewarmUpstream(proxyURL, Candidate{Addr: host}, []string{TransportH2, TransportH1}, 10*time.Second)
	defer release()
	waitForCondition(t, 5*time.Second, func() bool { return count.Load() == 1 })

	session, err := newH2ProxySession(proxyURL, "token", 10*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	if got := count.Load(); got != 1 {
		t.Fatalf("connections to the server = %d, want the one opened ahead", got)
	}
	// It is taken once: the next session dials its own.
	again, err := newH2ProxySession(proxyURL, "token", 10*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer again.Close()
	if got := count.Load(); got != 2 {
		t.Fatalf("connections to the server = %d, want 2", got)
	}
}

// A connection opened too long before its session is not used: the server
// may have closed it.
func TestPrewarmedConnectionTooOldIsNotUsed(t *testing.T) {
	_, host, count := upstreamTLSServer(t, nil)
	old := prewarmFresh
	prewarmFresh = 20 * time.Millisecond
	t.Cleanup(func() { prewarmFresh = old })
	proxyURL := &url.URL{Scheme: "https", Host: host}
	release := PrewarmUpstream(proxyURL, Candidate{Addr: host}, nil, 10*time.Second)
	defer release()
	waitForCondition(t, 5*time.Second, func() bool { return count.Load() == 1 })
	time.Sleep(100 * time.Millisecond)
	session, err := newH2ProxySession(proxyURL, "token", 10*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	if got := count.Load(); got != 2 {
		t.Fatalf("connections to the server = %d, want a new one", got)
	}
}

// Nothing is opened ahead for HTTP/3 (QUIC), and a released connection is
// not used.
func TestPrewarmOnlyForHTTP2AndReleased(t *testing.T) {
	_, host, count := upstreamTLSServer(t, nil)
	proxyURL := &url.URL{Scheme: "https", Host: host}
	PrewarmUpstream(proxyURL, Candidate{Addr: host}, []string{TransportH3, TransportH2}, 10*time.Second)()
	time.Sleep(50 * time.Millisecond)
	if got := count.Load(); got != 0 {
		t.Fatalf("connections to the server = %d, want none for HTTP/3", got)
	}
	release := PrewarmUpstream(proxyURL, Candidate{Addr: host}, []string{TransportH2}, 10*time.Second)
	waitForCondition(t, 5*time.Second, func() bool { return count.Load() == 1 })
	release()
	session, err := newH2ProxySession(proxyURL, "token", 10*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	if got := count.Load(); got != 2 {
		t.Fatalf("connections to the server = %d, want the released one left alone", got)
	}
}

// The first session's wait is the longer of the pass and the connection,
// not their sum.
func TestPrewarmOverlapsThePassWait(t *testing.T) {
	const handshake = 300 * time.Millisecond
	_, host, _ := upstreamTLSServer(t, func(int32) bool { time.Sleep(handshake); return false })
	proxyURL := &url.URL{Scheme: "https", Host: host}
	started := time.Now()
	release := PrewarmUpstream(proxyURL, Candidate{Addr: host}, nil, 10*time.Second)
	defer release()
	time.Sleep(handshake) // the pass request
	session, err := newH2ProxySession(proxyURL, "token", 10*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	took := time.Since(started)
	if took >= 2*handshake {
		t.Fatalf("pass and session took %s, want them to overlap", took)
	}
	t.Logf("pass (%s) and connection (%s) took %s together (was %s one after the other)", handshake, handshake, took.Round(time.Millisecond), 2*handshake)
}
