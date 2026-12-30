package service

import (
	"context"
	"errors"
	"net/http"
	"sync"
	"sync/atomic"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/logx"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
)

// The app's speed test (POST /api/speedtest): the delay, download, and
// upload through Mozilla's tunnel (proxy.RunSpeedTest), waking a sleeping
// proxy as the connection test does. One at a time; GET /api/speedtest
// answers the last result.

// errSpeedTestRunning answers a test asked while one runs.
var errSpeedTestRunning = errors.New("a speed test is already running")

// speedTestOptions are the test's; tests replace them.
var speedTestOptions = proxy.SpeedTestOptions{}

// speedTests holds the last result and whether one runs.
type speedTests struct {
	running atomic.Bool
	mu      sync.Mutex
	last    *proxy.SpeedTestResult
}

var lastSpeedTests speedTests

// SpeedTest runs the speed test through the running engine.
func (d *Daemon) SpeedTest(ctx context.Context) (proxy.SpeedTestResult, error) {
	engine := d.currentEngine()
	if engine == nil {
		return proxy.SpeedTestResult{}, errProxyNotRunning
	}
	if !lastSpeedTests.running.CompareAndSwap(false, true) {
		return proxy.SpeedTestResult{}, errSpeedTestRunning
	}
	defer lastSpeedTests.running.Store(false)
	controller, release, err := d.useController(engine, wakeForTest)
	if err != nil {
		return proxy.SpeedTestResult{}, err
	}
	defer release()
	result := proxy.RunSpeedTest(ctx, controller, speedTestOptions)
	result.Transport = controller.Transport()
	if selected, _ := engine.selection(); selected.Addr != "" {
		result.Server = selected.CountryCodeOrUnknown()
	}
	if result.OK {
		logx.Info("speed test: down %d kbit/s, up %d kbit/s, delay %d ms (jitter %d ms) transport=%s", result.DownloadBPS/1000, result.UploadBPS/1000, result.LatencyMS, result.JitterMS, result.Transport)
	} else {
		logx.Warn("speed test failed err=%s", result.Error)
	}
	lastSpeedTests.mu.Lock()
	lastSpeedTests.last = &result
	lastSpeedTests.mu.Unlock()
	return result, nil
}

// handleSpeedTest runs a speed test (POST) or answers the last one (GET:
// {"running": bool, "last": result or null}).
func (s *dashboardServer) handleSpeedTest(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		lastSpeedTests.mu.Lock()
		last := lastSpeedTests.last
		lastSpeedTests.mu.Unlock()
		writeJSON(w, http.StatusOK, map[string]any{"running": lastSpeedTests.running.Load(), "last": last})
		return
	}
	result, err := s.d.SpeedTest(r.Context())
	if err != nil {
		writeError(w, http.StatusConflict, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, result)
}
