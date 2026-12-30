package service

import (
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
)

// The speed test wakes a sleeping proxy, runs through Mozilla's tunnel
// (here the fixture, which reaches no speed test service, so it reports a
// failure, not an error of the API), and GET answers the last result.
func TestSpeedTestWakesProxyAndKeepsTheResult(t *testing.T) {
	previous := speedTestOptions
	speedTestOptions = proxy.SpeedTestOptions{Pings: 1, Streams: 1, DownloadFor: time.Second, UploadFor: time.Second}
	t.Cleanup(func() { speedTestOptions = previous })
	d, f := runLazyDaemon(t)
	client := newDashboardClient(t, d)
	rec := client.do(http.MethodPost, "/api/speedtest", nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("speed test: %d %s", rec.Code, rec.Body)
	}
	var result proxy.SpeedTestResult
	if err := json.Unmarshal(rec.Body.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	if result.OK || result.Error == "" || result.Transport == "" {
		t.Fatalf("result %+v; the fixture reaches no speed test service", result)
	}
	if f.passes.Load() != 1 || f.connects.Load() == 0 {
		t.Fatalf("the test must wake the proxy and go through it: passes %d, CONNECTs %d", f.passes.Load(), f.connects.Load())
	}
	rec = client.do(http.MethodGet, "/api/speedtest", nil)
	var last struct {
		Running bool                   `json:"running"`
		Last    *proxy.SpeedTestResult `json:"last"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &last); err != nil || last.Last == nil || last.Running {
		t.Fatalf("last: %s %v", rec.Body, err)
	}
}

// Without a running proxy the API says so.
func TestSpeedTestNeedsTheProxy(t *testing.T) {
	d := &Daemon{}
	if _, err := d.SpeedTest(t.Context()); err != errProxyNotRunning {
		t.Fatalf("err %v", err)
	}
}
