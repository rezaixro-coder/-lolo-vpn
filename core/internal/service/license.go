package service

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/logx"
)

// DefaultLicenseServer is the LOLO VPN panel (panel/worker.js) the apps
// ask before they connect: an access code from it, with a data limit and an
// expiry, is what lets this device connect. The programs that ship set
// Daemon.LicenseServer to it; a Daemon without one (tests, other builds)
// connects without a code.
const DefaultLicenseServer = "https://lolo-vpn-panel.rpalang268.workers.dev"

const (
	licenseFile        = "license.json"
	licenseReportEvery = time.Minute
	// licenseOfflineGrace is how long a code the panel accepted keeps
	// working while the panel cannot be reached.
	licenseOfflineGrace = 3 * 24 * time.Hour
)

// LicenseStatus is what the panel says about this device's code.
type LicenseStatus struct {
	OK             bool   `json:"ok"`
	Reason         string `json:"reason,omitempty"`
	Message        string `json:"message,omitempty"`
	Name           string `json:"name,omitempty"`
	QuotaBytes     int64  `json:"quota_bytes"`
	UsedBytes      int64  `json:"used_bytes"`
	RemainingBytes int64  `json:"remaining_bytes"`
	ExpiresAt      int64  `json:"expires_at"`
}

type licenseState struct {
	Code      string        `json:"code"`
	Device    string        `json:"device"`
	Status    LicenseStatus `json:"status"`
	CheckedAt int64         `json:"checked_at"`
	// Counted is the device's total traffic already reported.
	Counted int64 `json:"counted"`
}

type licenseKeeper struct {
	server string
	path   string
	client *http.Client

	mu    sync.Mutex
	state licenseState
}

func newLicenseKeeper(server, dataDir string) *licenseKeeper {
	k := &licenseKeeper{
		server: strings.TrimRight(server, "/"),
		path:   filepath.Join(dataDir, licenseFile),
		client: &http.Client{Timeout: 15 * time.Second},
	}
	if data, err := os.ReadFile(k.path); err == nil {
		_ = json.Unmarshal(data, &k.state)
	}
	if k.state.Device == "" {
		b := make([]byte, 16)
		_, _ = rand.Read(b)
		k.state.Device = hex.EncodeToString(b)
		k.saveLocked()
	}
	return k
}

func (k *licenseKeeper) saveLocked() {
	data, _ := json.MarshalIndent(k.state, "", "  ")
	tmp := k.path + ".tmp"
	if os.WriteFile(tmp, data, 0o600) == nil {
		_ = os.Rename(tmp, k.path)
	}
}

func (k *licenseKeeper) ask(ctx context.Context, path string, body map[string]any) (LicenseStatus, error) {
	var out LicenseStatus
	data, _ := json.Marshal(body)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, k.server+path, bytes.NewReader(data))
	if err != nil {
		return out, err
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := k.client.Do(req)
	if err != nil {
		return out, err
	}
	defer res.Body.Close()
	if res.StatusCode >= 500 {
		return out, errors.New(res.Status)
	}
	if err := json.NewDecoder(res.Body).Decode(&out); err != nil {
		return out, err
	}
	return out, nil
}

// Activate asks the panel about code; a code it accepts is kept.
func (k *licenseKeeper) Activate(ctx context.Context, code string) (LicenseStatus, error) {
	code = strings.ToUpper(strings.TrimSpace(code))
	k.mu.Lock()
	device := k.state.Device
	k.mu.Unlock()
	st, err := k.ask(ctx, "/api/client/check", map[string]any{"code": code, "device": device})
	if err != nil {
		return st, err
	}
	if st.OK {
		k.mu.Lock()
		k.state.Code, k.state.Status, k.state.CheckedAt = code, st, time.Now().UnixMilli()
		k.saveLocked()
		k.mu.Unlock()
		logx.Info("license: code accepted")
	}
	return st, nil
}

// Forget removes the code from this device.
func (k *licenseKeeper) Forget() {
	k.mu.Lock()
	k.state.Code, k.state.Status, k.state.CheckedAt = "", LicenseStatus{}, 0
	k.saveLocked()
	k.mu.Unlock()
}

// View is the code (partly hidden) and its last status.
func (k *licenseKeeper) View() map[string]any {
	k.mu.Lock()
	defer k.mu.Unlock()
	code := k.state.Code
	if len(code) > 9 {
		code = code[:9] + strings.Repeat("•", len(code)-9)
	}
	return map[string]any{
		"required":   true,
		"code":       code,
		"has_code":   k.state.Code != "",
		"status":     k.state.Status,
		"checked_at": k.state.CheckedAt,
	}
}

// Block says why this device may not connect now, or "".
func (k *licenseKeeper) Block() string {
	k.mu.Lock()
	defer k.mu.Unlock()
	s := k.state
	if s.Code == "" {
		return "Enter your LOLO VPN access code first (Settings → Access code). / اول کد دسترسی LOLO VPN را وارد کن."
	}
	if !s.Status.OK {
		if s.Status.Message != "" {
			return s.Status.Message
		}
		return "This access code can't be used. / این کد قابل استفاده نیست."
	}
	now := time.Now().UnixMilli()
	if s.Status.ExpiresAt > 0 && now >= s.Status.ExpiresAt {
		return "اشتراک منقضی شده / This code has expired"
	}
	if s.Status.QuotaBytes > 0 && s.Status.UsedBytes >= s.Status.QuotaBytes {
		return "حجم تمام شده / Out of data"
	}
	if now-s.CheckedAt > licenseOfflineGrace.Milliseconds() {
		return "The access code couldn't be checked for 3 days; connect to the internet once without the VPN. / کد سه روز است بررسی نشده."
	}
	return ""
}

// report sends the traffic counted since the last report and keeps what
// the panel answers; total is this device's total traffic so far.
func (k *licenseKeeper) report(ctx context.Context, total int64) {
	k.mu.Lock()
	code, device := k.state.Code, k.state.Device
	delta := total - k.state.Counted
	if delta < 0 { // the usage was reset: count from here
		k.state.Counted, delta = total, 0
	}
	k.mu.Unlock()
	if code == "" {
		return
	}
	st, err := k.ask(ctx, "/api/client/usage", map[string]any{"code": code, "device": device, "bytes": delta})
	if err != nil {
		return // offline: the last status stands (licenseOfflineGrace)
	}
	k.mu.Lock()
	k.state.Status, k.state.CheckedAt = st, time.Now().UnixMilli()
	k.state.Counted += delta
	k.saveLocked()
	k.mu.Unlock()
}

// lic is this daemon's license keeper, nil without a LicenseServer.
func (d *Daemon) lic() *licenseKeeper {
	d.licenseOnce.Do(func() {
		if d.LicenseServer != "" {
			d.licenseK = newLicenseKeeper(d.LicenseServer, d.paths.Dir)
		}
	})
	return d.licenseK
}

// usageTotal is all the traffic this device sent and received.
func (d *Daemon) usageTotal() int64 {
	if d.usage == nil {
		return 0
	}
	d.noteUsage()
	var total int64
	for _, day := range d.usage.snapshot().Days {
		total += day.VPN.Up + day.VPN.Down + day.Direct.Up + day.Direct.Down
	}
	return total
}

// licenseBlocked turns the proxy off with why when the code does not let
// this device connect; true when it did.
func (d *Daemon) licenseBlocked() bool {
	if d.lic() == nil {
		return false
	}
	why := d.lic().Block()
	if why == "" {
		return false
	}
	d.mu.Lock()
	wasOn := !d.off
	d.connectFailure, d.off = why, true
	d.mu.Unlock()
	logx.Warn("license: not connecting: %s", why)
	if wasOn {
		d.wentOff()
		d.RequestRestart()
	}
	return true
}

// runLicense reports the traffic every minute and stops the connection
// once the code runs out.
func (d *Daemon) runLicense() {
	if d.lic() == nil {
		return
	}
	ticker := time.NewTicker(licenseReportEvery)
	defer ticker.Stop()
	for {
		select {
		case <-d.stop:
			return
		case <-ticker.C:
			ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
			d.lic().report(ctx, d.usageTotal())
			cancel()
			d.mu.Lock()
			on := !d.off
			d.mu.Unlock()
			if on {
				d.licenseBlocked()
			}
		}
	}
}

func (s *dashboardServer) handleLicense(w http.ResponseWriter, _ *http.Request) {
	if s.d.lic() == nil {
		writeJSON(w, http.StatusOK, map[string]any{"required": false})
		return
	}
	writeJSON(w, http.StatusOK, s.d.lic().View())
}

func (s *dashboardServer) handleLicenseSet(w http.ResponseWriter, r *http.Request) {
	if s.d.lic() == nil {
		writeJSON(w, http.StatusOK, map[string]any{"required": false})
		return
	}
	var in struct {
		Code string `json:"code"`
	}
	if !readJSON(w, r, &in) {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
	defer cancel()
	st, err := s.d.lic().Activate(ctx, in.Code)
	if err != nil {
		writeError(w, http.StatusBadGateway, "the panel could not be reached: "+err.Error())
		return
	}
	if !st.OK {
		msg := st.Message
		if msg == "" {
			msg = "invalid code"
		}
		writeError(w, http.StatusBadRequest, msg)
		return
	}
	s.d.mu.Lock()
	if strings.Contains(s.d.connectFailure, "code") || strings.Contains(s.d.connectFailure, "کد") {
		s.d.connectFailure = ""
	}
	s.d.mu.Unlock()
	writeJSON(w, http.StatusOK, s.d.lic().View())
}

func (s *dashboardServer) handleLicenseForget(w http.ResponseWriter, _ *http.Request) {
	if s.d.lic() != nil {
		s.d.lic().Forget()
		s.d.SetOn(false)
	}
	s.handleLicense(w, nil)
}
