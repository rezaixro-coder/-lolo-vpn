package proxy

import (
	"context"
	"encoding/json"
	"os"
	"sync"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/logx"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/resolver"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/securefile"
)

// The automatic transport (proxy.transport "auto"): HTTP/2 or HTTP/3 by how
// each did on the network, remembered per network. A network seen for the
// first time starts on HTTP/2, which a network that blocks much still lets
// through; once connected, both are measured in the background (a new
// session each, then a small download through it), and the faster one is
// used from the next connection on that network. HTTP/3 is taken only when
// it is clearly faster (transportSwitchMargin), and a remembered transport
// that does not connect gives way at once to the others (TransportOrder)
// and is remembered as failed. Measured again after transportProbeEvery.

// TransportAuto is proxy.transport's automatic choice.
const TransportAuto = "auto"

const (
	// transportProbeEvery is how long a network's measurement holds.
	transportProbeEvery = 24 * time.Hour
	// transportForget drops a network not measured for this long.
	transportForget = 30 * 24 * time.Hour
	// transportSwitchMargin is how much faster (percent) another transport
	// must be to replace the one remembered: a measurement's noise must
	// not swap them back and forth.
	transportSwitchMargin = 15
	// transportProbeBytes is the download each transport is measured with.
	transportProbeBytes = 1 << 20
	// transportProbeFor bounds each transport's measurement.
	transportProbeFor = 15 * time.Second
)

// TransportMemory keeps, per network, which transport did best.
type TransportMemory struct {
	path string
	mu   sync.Mutex
	now  func() time.Time
}

// transportRecord is what is kept of a network.
type transportRecord struct {
	Best string    `json:"best"`
	At   time.Time `json:"at"`
	// ScoresMS are the last measurement's times (-1: failed).
	ScoresMS map[string]int64 `json:"scores_ms,omitempty"`
}

// NewTransportMemory keeps the memory in path (a JSON file).
func NewTransportMemory(path string) *TransportMemory {
	return &TransportMemory{path: path, now: time.Now}
}

func (m *TransportMemory) read() map[string]transportRecord {
	var saved struct {
		Networks map[string]transportRecord `json:"networks"`
	}
	if raw, err := os.ReadFile(m.path); err == nil {
		_ = json.Unmarshal(raw, &saved)
	}
	if saved.Networks == nil {
		saved.Networks = map[string]transportRecord{}
	}
	return saved.Networks
}

func (m *TransportMemory) write(nets map[string]transportRecord) {
	now := m.now()
	for k, r := range nets {
		if now.Sub(r.At) > transportForget {
			delete(nets, k)
		}
	}
	raw, err := json.MarshalIndent(struct {
		Networks map[string]transportRecord `json:"networks"`
	}{nets}, "", "  ")
	if err == nil {
		err = securefile.WritePrivate(m.path, raw)
	}
	if err != nil {
		logx.Debug("saving the transport choice failed: %s", logx.Err(err))
	}
}

// Best is the transport to start with on network: the one remembered, else
// HTTP/2.
func (m *TransportMemory) Best(network string) string {
	if m == nil || network == "" {
		return TransportH2
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if r, ok := m.read()[network]; ok && validTransport(r.Best) {
		return r.Best
	}
	return TransportH2
}

// NeedsProbe reports whether network has no fresh measurement.
func (m *TransportMemory) NeedsProbe(network string) bool {
	if m == nil || network == "" {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	r, ok := m.read()[network]
	return !ok || m.now().Sub(r.At) >= transportProbeEvery
}

// NoteFailed records that tried did not connect on network and worked
// did: worked is used from then on, until the next measurement.
func (m *TransportMemory) NoteFailed(network, tried, worked string) {
	if m == nil || network == "" || tried == worked || !validTransport(worked) {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	nets := m.read()
	r := nets[network]
	if r.ScoresMS == nil {
		r.ScoresMS = map[string]int64{}
	}
	r.ScoresMS[tried] = -1
	r.Best = worked
	if r.At.IsZero() {
		// Not measured: the next connection measures.
		r.At = m.now().Add(-transportProbeEvery)
	}
	nets[network] = r
	m.write(nets)
	logx.Info("automatic protocol: %s did not connect on this network; using %s from now on", TransportName(tried), TransportName(worked))
}

// NoteProbe records a measurement (times in ms, -1 for a failure) and
// returns the transport chosen for network.
func (m *TransportMemory) NoteProbe(network string, scores map[string]int64) string {
	if m == nil || network == "" {
		return TransportH2
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	nets := m.read()
	r := nets[network]
	previous := r.Best
	if !validTransport(previous) {
		previous = TransportH2
	}
	r.Best = chooseTransport(previous, scores)
	r.ScoresMS, r.At = scores, m.now()
	nets[network] = r
	m.write(nets)
	return r.Best
}

// chooseTransport is the transport with the lowest time; another than
// previous only when it is transportSwitchMargin percent faster, or
// previous failed.
func chooseTransport(previous string, scores map[string]int64) string {
	best, bestMS := "", int64(-1)
	for _, t := range []string{TransportH2, TransportH3} {
		ms, ok := scores[t]
		if !ok || ms < 0 {
			continue
		}
		if bestMS < 0 || ms < bestMS {
			best, bestMS = t, ms
		}
	}
	if best == "" {
		return previous
	}
	if prevMS, ok := scores[previous]; ok && prevMS >= 0 && best != previous {
		if bestMS*100 > prevMS*(100-transportSwitchMargin) {
			return previous
		}
	}
	return best
}

func validTransport(t string) bool {
	return t == TransportH2 || t == TransportH3 || t == TransportH1
}

// TransportProbe is one transport's measurement: a new session to the
// controller's server, then a download through it.
type TransportProbe struct {
	Transport string `json:"transport"`
	// MS is the session's opening and the download together; -1 failed.
	MS        int64  `json:"ms"`
	SessionMS int64  `json:"session_ms"`
	BPS       int64  `json:"bps"`
	Error     string `json:"error,omitempty"`
}

// probeDownload measures a session's download; tests replace it.
var probeDownload = func(ctx context.Context, opener tunnelOpener) (int64, int64, error) {
	o := SpeedTestOptions{Streams: 1, DownloadBytes: transportProbeBytes, DownloadFor: transportProbeFor}.withDefaults()
	client, closeIdle := speedTestClient(opener, o.TLS)
	defer closeIdle()
	start := time.Now()
	n, bps, err := speedTestDownload(ctx, client, o)
	if err == nil && n < transportProbeBytes {
		err = context.DeadlineExceeded
	}
	return time.Since(start).Milliseconds(), bps, err
}

// probeSession opens a session over a transport; tests replace it.
var probeSession = newTransportSession

// ProbeTransports measures each of transports, one after the other, on
// the controller's server with its pass. HTTP/3 is left out while the
// connections go through a proxy (WARP's, or the user's).
func (c *Controller) ProbeTransports(ctx context.Context, transports []string) []TransportProbe {
	c.mu.Lock()
	target, token, closed := c.proxyURL, "", c.closed
	if c.current != nil {
		token = c.current.rawToken
	}
	c.mu.Unlock()
	if closed || c.warpOnly || target == nil || token == "" {
		return nil
	}
	var out []TransportProbe
	for _, t := range transports {
		if ctx.Err() != nil {
			break
		}
		if t == TransportH3 && resolver.UpstreamProxy() != "" {
			continue
		}
		p := TransportProbe{Transport: t, MS: -1}
		start := time.Now()
		session, err := probeSession(t, target, token, c.timeout)
		if err != nil {
			p.Error = err.Error()
			out = append(out, p)
			continue
		}
		p.SessionMS = time.Since(start).Milliseconds()
		probeCtx, cancel := context.WithTimeout(ctx, transportProbeFor)
		ms, bps, err := probeDownload(probeCtx, session)
		cancel()
		_ = session.Close()
		if err != nil {
			p.Error = err.Error()
		} else {
			p.MS, p.BPS = p.SessionMS+ms, bps
		}
		out = append(out, p)
	}
	return out
}

// Scores is probes as NoteProbe takes them.
func Scores(probes []TransportProbe) map[string]int64 {
	scores := map[string]int64{}
	for _, p := range probes {
		scores[p.Transport] = p.MS
	}
	return scores
}

// UseTransports makes order the transports to try from the next session
// on (the automatic choice on another network).
func (c *Controller) UseTransports(order []string) {
	if len(order) == 0 || c.transports == nil {
		return
	}
	c.transports.mu.Lock()
	c.transports.order = append([]string(nil), order...)
	c.transports.at, c.transports.strikes = 0, 0
	c.transports.mu.Unlock()
}
