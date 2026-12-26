package service

import (
	"context"
	"testing"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/serverlist"
)

// The connection test is recorded, and the app shows the connection as
// connected, before the public IP is found; the public IP then joins the
// same record.
func TestPublicIPFollowsTheRecordedTest(t *testing.T) {
	d := newTestDaemon(t)
	engine := &proxyEngine{}
	at := time.Now()
	passed := proxy.ConnectionTestResult{At: at, OK: true, TotalMS: 120}
	d.mu.Lock()
	d.engine, d.lastTest = engine, &passed
	d.mu.Unlock()

	oldTimeout, oldVerify := exitCheckTimeout, verifyExit
	release := make(chan struct{})
	exitCheckTimeout = time.Second
	verifyExit = func(*proxy.Controller, time.Duration) (proxy.ExitProbeResult, error) {
		<-release
		return proxy.ExitProbeResult{IPv4: "203.0.113.8", CountryCode: "NL"}, nil
	}
	t.Cleanup(func() { exitCheckTimeout, verifyExit = oldTimeout, oldVerify })

	done := make(chan proxy.ConnectionTestResult, 1)
	go func() { done <- d.findExit(engine, nil, passed) }()
	time.Sleep(50 * time.Millisecond)
	d.mu.Lock()
	recorded := d.lastTest
	d.mu.Unlock()
	if recorded == nil || !recorded.OK {
		t.Fatal("the passed test must stand while the public IP is looked up")
	}
	close(release)
	got := <-done
	if got.ExitIPv4 != "203.0.113.8" || got.ExitCountry != "NL" {
		t.Fatalf("result %+v", got)
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.lastTest.ExitIPv4 != "203.0.113.8" || d.lastTest.ExitCountry != "NL" || !d.lastTest.OK || d.lastTest.TotalMS != 120 {
		t.Fatalf("recorded %+v", d.lastTest)
	}
	if d.exit == nil || d.exit.CountryCode != "NL" {
		t.Fatalf("exit %+v", d.exit)
	}
}

// A newer test recorded meanwhile keeps its own result.
func TestPublicIPDoesNotOverwriteANewerTest(t *testing.T) {
	d := newTestDaemon(t)
	engine := &proxyEngine{}
	older := proxy.ConnectionTestResult{At: time.Now().Add(-time.Minute), OK: true}
	newer := proxy.ConnectionTestResult{At: time.Now(), OK: false, Error: "newer"}
	d.mu.Lock()
	d.engine, d.lastTest = engine, &newer
	d.mu.Unlock()
	oldTimeout, oldVerify := exitCheckTimeout, verifyExit
	exitCheckTimeout = time.Second
	verifyExit = func(*proxy.Controller, time.Duration) (proxy.ExitProbeResult, error) {
		return proxy.ExitProbeResult{IPv4: "203.0.113.8", CountryCode: "NL"}, nil
	}
	t.Cleanup(func() { exitCheckTimeout, verifyExit = oldTimeout, oldVerify })
	d.findExit(engine, nil, older)
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.lastTest.Error != "newer" || d.lastTest.ExitIPv4 != "" {
		t.Fatalf("recorded %+v", d.lastTest)
	}
}

// "Fastest" with only an old measurement connects to its fastest location
// at once and measures again in the background, rather than measuring
// every location before connecting.
func TestFastestUsesTheLastMeasurementAndMeasuresLater(t *testing.T) {
	d := newTestDaemon(t)
	old := fastestMeasureDelay
	fastestMeasureDelay = time.Hour // the background measurement does not run here
	t.Cleanup(func() { fastestMeasureDelay = old })
	d.mu.Lock()
	d.pings = []proxy.LocationPing{{Code: "NL", PingMS: 40}, {Code: "DE", PingMS: 90}} // sorted, as kept
	d.pingedAt = time.Now().Add(-2 * pingReuseAge)
	d.mu.Unlock()
	started := time.Now()
	if got := d.resolveFastestCountry(context.Background(), "token"); got != "NL" {
		t.Fatalf("fastest %q, want NL from the last measurement", got)
	}
	if time.Since(started) > time.Second {
		t.Fatal("it measured before connecting")
	}
	if !d.measuringLater.Load() {
		t.Fatal("a new measurement must follow in the background")
	}
}

// With no measurement since the program started, the location it last
// connected to is used while the locations are measured.
func TestFastestUsesTheLastConnectedLocation(t *testing.T) {
	d := newTestDaemon(t)
	old := fastestMeasureDelay
	fastestMeasureDelay = time.Hour
	t.Cleanup(func() { fastestMeasureDelay = old })
	d.mu.Lock()
	d.countries = []serverlist.Country{{Name: "Sweden", Code: "se", Cities: []serverlist.City{{Name: "Stockholm", Code: "sto", Servers: []serverlist.Server{{Hostname: "se.example.invalid", Port: 443}}}}}}
	d.mu.Unlock()
	if err := proxy.SaveSelection(d.paths.Selection, proxy.Candidate{Addr: "se.example.invalid:443", CountryCode: "se", CountryName: "Sweden"}); err != nil {
		t.Fatal(err)
	}
	if got, ok := d.lastFastest(nil); !ok || got != "SE" {
		t.Fatalf("last fastest %q %v, want SE", got, ok)
	}
	// A location the list no longer has is not used.
	d.mu.Lock()
	d.countries = nil
	d.mu.Unlock()
	if got, ok := d.lastFastest(nil); ok {
		t.Fatalf("last fastest %q from a location not listed", got)
	}
}
