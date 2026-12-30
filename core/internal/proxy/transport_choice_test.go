package proxy

import (
	"context"
	"errors"
	"net/url"
	"path/filepath"
	"testing"
	"time"
)

func TestChooseTransport(t *testing.T) {
	for _, tc := range []struct {
		name, previous string
		scores         map[string]int64
		want           string
	}{
		{"h3 clearly faster", TransportH2, map[string]int64{"h2": 1000, "h3": 700}, TransportH3},
		{"h3 a little faster stays h2", TransportH2, map[string]int64{"h2": 1000, "h3": 900}, TransportH2},
		{"h3 failed", TransportH2, map[string]int64{"h2": 1000, "h3": -1}, TransportH2},
		{"h2 failed", TransportH3, map[string]int64{"h2": -1, "h3": 1500}, TransportH3},
		{"previous failed, other works", TransportH3, map[string]int64{"h2": 2000, "h3": -1}, TransportH2},
		{"all failed keeps previous", TransportH3, map[string]int64{"h2": -1, "h3": -1}, TransportH3},
		{"h2 clearly faster than h3", TransportH3, map[string]int64{"h2": 500, "h3": 1000}, TransportH2},
	} {
		if got := chooseTransport(tc.previous, tc.scores); got != tc.want {
			t.Errorf("%s: %s, want %s", tc.name, got, tc.want)
		}
	}
}

// The choice is kept per network, survives a restart (a new memory on the
// same file), is measured again after a day, and a transport that did not
// connect gives way at once.
func TestTransportMemory(t *testing.T) {
	path := filepath.Join(t.TempDir(), "transports.json")
	now := time.Date(2026, 12, 31, 12, 0, 0, 0, time.UTC)
	m := NewTransportMemory(path)
	m.now = func() time.Time { return now }
	if got := m.Best("wifi-a"); got != TransportH2 {
		t.Fatalf("unknown network starts on %s", got)
	}
	if !m.NeedsProbe("wifi-a") {
		t.Fatal("an unknown network needs a measurement")
	}
	if got := m.NoteProbe("wifi-a", map[string]int64{"h2": 900, "h3": 400}); got != TransportH3 {
		t.Fatalf("chose %s", got)
	}
	again := NewTransportMemory(path)
	again.now = m.now
	if got := again.Best("wifi-a"); got != TransportH3 {
		t.Fatalf("after a restart: %s", got)
	}
	if got := again.Best("mobile-b"); got != TransportH2 {
		t.Fatalf("another network: %s", got)
	}
	if again.NeedsProbe("wifi-a") {
		t.Fatal("measured just now")
	}
	now = now.Add(transportProbeEvery)
	if !again.NeedsProbe("wifi-a") {
		t.Fatal("a day later it is measured again")
	}
	again.NoteFailed("wifi-a", TransportH3, TransportH2)
	if got := again.Best("wifi-a"); got != TransportH2 {
		t.Fatalf("after HTTP/3 failed: %s", got)
	}
	if got := TransportOrder(again.Best("wifi-a")); len(got) == 0 || got[0] != TransportH2 {
		t.Fatalf("order %v", got)
	}
	if NewTransportMemory("").Best("") != TransportH2 {
		t.Fatal("no network: HTTP/2")
	}
}

// ProbeTransports measures each transport with a session of its own and
// the controller's pass, and closes it.
func TestProbeTransports(t *testing.T) {
	sessions := map[string]*fakeProxySession{}
	var tokens []string
	previousSession, previousDownload := probeSession, probeDownload
	t.Cleanup(func() { probeSession, probeDownload = previousSession, previousDownload })
	probeSession = func(transport string, _ *url.URL, token string, _ time.Duration) (proxySession, error) {
		tokens = append(tokens, token)
		if transport == TransportH3 {
			return nil, errors.New("QUIC blocked")
		}
		s := &fakeProxySession{}
		sessions[transport] = s
		return s, nil
	}
	probeDownload = func(ctx context.Context, opener tunnelOpener) (int64, int64, error) {
		return 250, 8_000_000, nil
	}
	target, _ := url.Parse("https://proxy.example:443")
	c := &Controller{proxyURL: target, current: &managedSession{rawToken: "pass"}, done: make(chan struct{})}
	probes := c.ProbeTransports(context.Background(), []string{TransportH2, TransportH3})
	if len(probes) != 2 {
		t.Fatalf("probes %+v", probes)
	}
	scores := Scores(probes)
	if scores[TransportH2] < 250 || scores[TransportH3] != -1 {
		t.Fatalf("scores %v", scores)
	}
	if sessions[TransportH2].closeCount.Load() != 1 {
		t.Fatal("the probe's session must be closed")
	}
	for _, tok := range tokens {
		if tok != "pass" {
			t.Fatalf("probe used token %q", tok)
		}
	}
}

// UseTransports starts the next session on the new order's first.
func TestControllerUseTransports(t *testing.T) {
	c := &Controller{transports: newTransportState(TransportOrder(TransportH2))}
	c.transports.advance(errProxyHTTP2Unavailable)
	c.UseTransports(TransportOrder(TransportH3))
	if got := c.Transport(); got != TransportH3 {
		t.Fatalf("transport %s", got)
	}
}
