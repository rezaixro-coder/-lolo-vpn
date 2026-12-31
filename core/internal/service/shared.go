package service

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/accounts"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/controlplane"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/guardian"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/logx"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/securefile"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/version"
)

// DefaultSharedServer is the LOLO VPN panel (panel/worker.js) that gives
// the shared account's passes: everyone without an account of their own
// connects through the Firefox Account its owner linked there. The
// programs that ship set Daemon.SharedServer to it; network.shared_panel
// in config.json replaces it. A Daemon without one (tests, other builds)
// has no shared account.
const DefaultSharedServer = "https://lolo-vpn-panel.rpalang268.workers.dev"

// The shared account's modes (shared.json): auto uses it while this device
// has no account of its own, shared always, own never.
const (
	SharedModeAuto   = "auto"
	SharedModeShared = "shared"
	SharedModeOwn    = "own"
)

const (
	sharedFileName    = "shared.json"
	sharedReportEvery = time.Minute
	// sharedRefreshEvery is how often the usage report goes out with no
	// new traffic, so the status shows the data left.
	sharedRefreshEvery = 10 * time.Minute
	sharedTimeout      = 20 * time.Second
	// sharedMaxReport is the most one report carries (the panel's cap).
	sharedMaxReport = 5 << 30
)

// SharedQuota is the shared account's monthly data as the panel last read
// it; times are Unix milliseconds.
type SharedQuota struct {
	Unlimited      bool  `json:"unlimited"`
	LimitBytes     int64 `json:"limit_bytes"`
	RemainingBytes int64 `json:"remaining_bytes"`
	ResetAt        int64 `json:"reset_at"`
	CheckedAt      int64 `json:"checked_at"`
}

// SharedDevice is this device's use as the panel counts it.
type SharedDevice struct {
	DayBytes        int64 `json:"day_bytes"`
	MonthBytes      int64 `json:"month_bytes"`
	TotalBytes      int64 `json:"total_bytes"`
	CapDailyBytes   int64 `json:"cap_daily_bytes"`
	CapMonthlyBytes int64 `json:"cap_monthly_bytes"`
	Blocked         bool  `json:"blocked"`
}

// SharedCodeStatus is the access code's state in code mode.
type SharedCodeStatus struct {
	OK             bool   `json:"ok"`
	Reason         string `json:"reason,omitempty"`
	Message        string `json:"message,omitempty"`
	Name           string `json:"name,omitempty"`
	QuotaBytes     int64  `json:"quota_bytes"`
	UsedBytes      int64  `json:"used_bytes"`
	RemainingBytes int64  `json:"remaining_bytes"`
	ExpiresAt      int64  `json:"expires_at"`
}

// SharedAnswer is the panel's last answer to this device (never the pass).
type SharedAnswer struct {
	OK      bool   `json:"ok"`
	Reason  string `json:"reason,omitempty"`
	Message string `json:"message,omitempty"`
	// PanelMode is the panel's: "open" or "code".
	PanelMode  string            `json:"mode,omitempty"`
	Linked     *bool             `json:"linked,omitempty"`
	Quota      *SharedQuota      `json:"quota,omitempty"`
	Device     *SharedDevice     `json:"device,omitempty"`
	CodeStatus *SharedCodeStatus `json:"code_status,omitempty"`
	RetryAfter int               `json:"retry_after,omitempty"`
	At         time.Time         `json:"at,omitzero"`
}

type sharedState struct {
	Device string        `json:"device"`
	Mode   string        `json:"mode"`
	Code   string        `json:"code,omitempty"`
	Last   *SharedAnswer `json:"last,omitempty"`
	// Counted is the VPN traffic (usage.json) already reported or not to
	// be reported (traffic of an own account).
	Counted int64 `json:"counted"`
	// Reported is when usage was last reported.
	Reported time.Time `json:"reported,omitzero"`
}

// sharedKeeper keeps shared.json and talks to the panel.
type sharedKeeper struct {
	path string
	// direct is the last route: a plain HTTPS client.
	direct *http.Client

	mu    sync.Mutex
	state sharedState
}

func newSharedKeeper(dir string) *sharedKeeper {
	k := &sharedKeeper{
		path:   filepath.Join(dir, sharedFileName),
		direct: &http.Client{Timeout: sharedTimeout},
	}
	if data, err := os.ReadFile(k.path); err == nil {
		if err := json.Unmarshal(data, &k.state); err != nil {
			logx.Warn("shared account: reading %s failed err=%s", k.path, logx.Err(err))
		}
	}
	changed := false
	if !validSharedDevice(k.state.Device) {
		b := make([]byte, 16)
		_, _ = rand.Read(b)
		k.state.Device = hex.EncodeToString(b)
		changed = true
	}
	switch k.state.Mode {
	case SharedModeAuto, SharedModeShared, SharedModeOwn:
	default:
		k.state.Mode = SharedModeAuto
		changed = true
	}
	if changed {
		k.saveLocked()
	}
	return k
}

// validSharedDevice matches the panel's device ids.
func validSharedDevice(id string) bool {
	if len(id) < 16 || len(id) > 64 {
		return false
	}
	for _, c := range id {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func (k *sharedKeeper) saveLocked() {
	data, err := json.MarshalIndent(k.state, "", "  ")
	if err == nil {
		err = securefile.WritePrivate(k.path, data)
	}
	if err != nil {
		logx.Warn("shared account: saving %s failed err=%s", k.path, logx.Err(err))
	}
}

func (k *sharedKeeper) snapshot() sharedState {
	k.mu.Lock()
	defer k.mu.Unlock()
	s := k.state
	if s.Last != nil {
		last := *s.Last
		s.Last = &last
	}
	return s
}

func (k *sharedKeeper) setMode(mode string) error {
	switch mode {
	case SharedModeAuto, SharedModeShared, SharedModeOwn:
	default:
		return fmt.Errorf("unknown mode %q: auto, shared, or own", mode)
	}
	k.mu.Lock()
	defer k.mu.Unlock()
	k.state.Mode = mode
	k.saveLocked()
	return nil
}

func (k *sharedKeeper) setCode(code string) {
	k.mu.Lock()
	defer k.mu.Unlock()
	k.state.Code = normalizeSharedCode(code)
	k.saveLocked()
}

func (k *sharedKeeper) noteAnswer(a SharedAnswer) {
	a.At = time.Now()
	k.mu.Lock()
	defer k.mu.Unlock()
	k.state.Last = &a
	k.saveLocked()
}

func normalizeSharedCode(code string) string {
	return strings.ToUpper(strings.TrimSpace(code))
}

// sharedAnswerBody is the panel's answer with the pass.
type sharedAnswerBody struct {
	SharedAnswer
	Token     string `json:"token"`
	ExpiresAt int64  `json:"expires_at"`
	Error     string `json:"error"`
	Email     string `json:"email"`
	Warning   string `json:"warning"`
}

// sharedRoundTrip sends one request to the panel: through the current
// tunnel when ctx carries one (a renewal), else the control-plane route
// (the API relay when set), else a plain HTTPS connection.
var sharedRoundTrip = func(k *sharedKeeper, req *http.Request) (*http.Response, error) {
	if resp, err, handled := controlplane.TryRenewalTunnel(req); handled {
		return resp, err
	}
	resp, err := controlplane.Do(req)
	if err == nil {
		return resp, nil
	}
	if req.Context().Err() != nil {
		return nil, err
	}
	logx.Debug("shared account: control-plane route failed, trying directly err=%s", logx.Err(err))
	retry := req.Clone(req.Context())
	if req.GetBody != nil {
		if retry.Body, err = req.GetBody(); err != nil {
			return nil, err
		}
	}
	return k.direct.Do(retry)
}

// post sends body to the panel's path and decodes its answer; status is
// the HTTP status. An answer without a reason at 5xx, or none, is an error.
func (k *sharedKeeper) post(ctx context.Context, server, path string, body any) (sharedAnswerBody, int, error) {
	var out sharedAnswerBody
	if server == "" {
		return out, 0, errors.New("no LOLO VPN panel is set")
	}
	data, err := json.Marshal(body)
	if err != nil {
		return out, 0, err
	}
	ctx, cancel := context.WithTimeout(ctx, sharedTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, strings.TrimRight(server, "/")+path, bytes.NewReader(data))
	if err != nil {
		return out, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", "LOLO-VPN/"+version.Current)
	resp, err := sharedRoundTrip(k, req)
	if err != nil {
		return out, 0, fmt.Errorf("the LOLO VPN panel could not be reached: %w", err)
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if err != nil {
		return out, resp.StatusCode, fmt.Errorf("reading the LOLO VPN panel's answer: %w", err)
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return out, resp.StatusCode, fmt.Errorf("the LOLO VPN panel answered HTTP %d without JSON", resp.StatusCode)
	}
	if out.Reason == "" && !out.OK && resp.StatusCode >= 400 {
		msg := out.Error
		if msg == "" {
			msg = http.StatusText(resp.StatusCode)
		}
		return out, resp.StatusCode, fmt.Errorf("the LOLO VPN panel answered HTTP %d: %s", resp.StatusCode, msg)
	}
	return out, resp.StatusCode, nil
}

func (k *sharedKeeper) clientBody(extra map[string]any) map[string]any {
	k.mu.Lock()
	body := map[string]any{
		"device":   k.state.Device,
		"platform": runtime.GOOS + "/" + runtime.GOARCH,
		"version":  version.Current,
	}
	if k.state.Code != "" {
		body["code"] = k.state.Code
	}
	k.mu.Unlock()
	for key, v := range extra {
		body[key] = v
	}
	return body
}

// sharedStopReasons are the refusals that end the connection: retrying
// does not help until someone changes something (the owner, the code, the
// next day or month).
var sharedStopReasons = map[string]bool{
	"not_linked":         true,
	"relink_required":    true,
	"code_required":      true,
	"code_invalid":       true,
	"code_disabled":      true,
	"code_expired":       true,
	"code_quota":         true,
	"code_in_use":        true,
	"device_blocked":     true,
	"device_cap_daily":   true,
	"device_cap_monthly": true,
	"quota":              true,
	"panel_full":         true,
}

// sharedStops reports whether reason ends the connection.
func sharedStops(reason string) bool {
	return sharedStopReasons[reason] || strings.HasPrefix(reason, "code_")
}

// usageOf is the quota as Guardian's usage, nil when not known.
func (q *SharedQuota) usage() *guardian.ProxyUsage {
	if q == nil || (q.CheckedAt == 0 && !q.Unlimited && q.LimitBytes == 0) {
		return nil
	}
	u := &guardian.ProxyUsage{Unlimited: q.Unlimited, Limit: q.LimitBytes, Remaining: q.RemainingBytes}
	if q.ResetAt > 0 {
		u.Reset = time.UnixMilli(q.ResetAt)
	}
	return u
}

// refusal is the error for an answer that gave no pass.
func (a SharedAnswer) refusal() error {
	if a.Reason == "quota" {
		return proxy.NewQuotaError(a.Quota.usage())
	}
	return &proxy.PassRefusedError{Reason: a.Reason, Message: a.Message, RetryAfter: time.Duration(a.RetryAfter) * time.Second}
}

// pass asks the panel for a pass from the shared account.
func (k *sharedKeeper) pass(ctx context.Context, server string) (*guardian.ProxyPassInfo, error) {
	out, status, err := k.post(ctx, server, "/api/client/pass", k.clientBody(nil))
	if err != nil {
		return nil, err
	}
	k.noteAnswer(out.SharedAnswer)
	if !out.OK {
		if out.Reason == "" {
			out.Reason = "error"
		}
		if !sharedStops(out.Reason) && out.Reason != "rate_limited" {
			// The panel could not mint one now (Mozilla, a timeout).
			msg := out.Message
			if msg == "" {
				msg = out.Error
			}
			return nil, fmt.Errorf("the LOLO VPN panel gave no pass (HTTP %d, %s): %s", status, out.Reason, msg)
		}
		return nil, out.refusal()
	}
	if out.Token == "" {
		return nil, errors.New("the LOLO VPN panel answered without a pass")
	}
	pass, err := guardian.NewProxyPassInfo(out.Token, out.Quota.usage(), time.Now())
	if err != nil {
		return nil, fmt.Errorf("the LOLO VPN panel's pass: %w", err)
	}
	return pass, nil
}

// report sends the VPN traffic since the last report (total is all of
// it, usage.json) when counting, else only moves the mark. It returns the
// answer when one came.
func (k *sharedKeeper) report(ctx context.Context, server string, total int64, counting bool) (*SharedAnswer, error) {
	k.mu.Lock()
	if total < k.state.Counted { // days left usage.json: count from here
		k.state.Counted = total
	}
	delta := total - k.state.Counted
	asked := k.state.Last != nil
	due := delta > 0 || time.Since(k.state.Reported) >= sharedRefreshEvery
	if !counting || !asked || !due {
		if !counting && delta > 0 {
			k.state.Counted = total
			k.saveLocked()
		}
		k.mu.Unlock()
		return nil, nil
	}
	k.mu.Unlock()
	delta = min(delta, sharedMaxReport)
	out, _, err := k.post(ctx, server, "/api/client/usage", k.clientBody(map[string]any{"bytes": delta}))
	if err != nil {
		return nil, err
	}
	if out.Reason == "device_unknown" || out.Reason == "rate_limited" || out.Reason == "bad_request" {
		return nil, nil
	}
	k.mu.Lock()
	k.state.Counted += delta
	k.state.Reported = time.Now()
	k.mu.Unlock()
	k.noteAnswer(out.SharedAnswer)
	return &out.SharedAnswer, nil
}

// --- the daemon's side

// sharedServer is the panel in use: network.shared_panel, else
// SharedServer; empty, no shared account.
func (d *Daemon) sharedServer() string {
	if s := strings.TrimSpace(d.config().Network.SharedPanel); s != "" {
		return strings.TrimRight(s, "/")
	}
	return strings.TrimRight(strings.TrimSpace(d.SharedServer), "/")
}

// shared is the keeper of shared.json, nil without a panel.
func (d *Daemon) shared() *sharedKeeper {
	if d.sharedServer() == "" {
		return nil
	}
	d.sharedOnce.Do(func() { d.sharedK = newSharedKeeper(d.paths.Dir) })
	return d.sharedK
}

// sharedActive reports whether the passes come from the shared account:
// mode shared, or auto with no account of this device's own.
func (d *Daemon) sharedActive() bool {
	k := d.shared()
	if k == nil {
		return false
	}
	switch k.snapshot().Mode {
	case SharedModeShared:
		return true
	case SharedModeAuto:
		return d.mgr.Len() == 0
	}
	return false
}

// sharedPassSource is the engine's pass source in shared mode, nil else.
func (d *Daemon) sharedPassSource() proxy.PassSource {
	if !d.sharedActive() {
		return nil
	}
	return d.sharedPass
}

// sharedPass asks the panel for a pass; a refusal that retrying cannot
// cure turns the proxy off with the panel's words.
func (d *Daemon) sharedPass(ctx context.Context) (*guardian.ProxyPassInfo, error) {
	k := d.shared()
	if k == nil {
		return nil, errors.New("no LOLO VPN panel is set")
	}
	pass, err := k.pass(ctx, d.sharedServer())
	var refused *proxy.PassRefusedError
	switch {
	case errors.As(err, &refused) && sharedStops(refused.Reason):
		go d.sharedStop(refused.Reason, refused.Message)
	case errors.Is(err, guardian.ErrQuotaExceeded):
		go d.sharedStop("quota", "The shared account has used its monthly data")
	}
	if err == nil {
		logx.Info("shared account: pass received expires=%s", pass.ExpiresAt().Format(time.RFC3339))
	}
	return pass, err
}

// sharedFailurePrefix starts the connect failure a refusal leaves
// ("shared:" and the panel's reason, which the apps word), so a change of
// mode or code can clear it.
const sharedFailurePrefix = "shared:"

// sharedStop turns the proxy off because the panel refused this device.
func (d *Daemon) sharedStop(reason, message string) {
	if message == "" {
		message = reason
	}
	logx.Warn("shared account: the panel refused this device; turning off reason=%s message=%q", reason, message)
	d.mu.Lock()
	wasOff := d.off
	d.mu.Unlock()
	if !wasOff {
		d.endAutoConnect()
		d.endConnect()
		d.setOn(false)
	}
	d.mu.Lock()
	d.connectFailure = sharedFailurePrefix + reason
	d.mu.Unlock()
}

// clearSharedFailure removes a refusal's connect failure.
func (d *Daemon) clearSharedFailure() {
	d.mu.Lock()
	if strings.HasPrefix(d.connectFailure, sharedFailurePrefix) {
		d.connectFailure = ""
	}
	d.mu.Unlock()
}

// vpnUsageTotal is the traffic through Mozilla in usage.json.
func (d *Daemon) vpnUsageTotal() int64 {
	if d.usage == nil {
		return 0
	}
	d.noteUsage()
	var total int64
	for _, day := range d.usage.snapshot().Days {
		total += day.VPN.Up + day.VPN.Down
	}
	return total
}

// runSharedUsage reports the shared account's traffic every minute and
// turns the proxy off when the panel says this device may not go on.
func (d *Daemon) runSharedUsage() {
	ticker := time.NewTicker(sharedReportEvery)
	defer ticker.Stop()
	for {
		select {
		case <-d.stop:
			return
		case <-ticker.C:
			d.reportSharedUsage(context.Background())
		}
	}
}

func (d *Daemon) reportSharedUsage(ctx context.Context) {
	k := d.shared()
	if k == nil {
		return
	}
	active := d.sharedActive()
	answer, err := k.report(ctx, d.sharedServer(), d.vpnUsageTotal(), active)
	if err != nil {
		logx.Debug("shared account: usage report failed err=%s", logx.Err(err))
		return
	}
	if answer == nil || answer.OK || !active || !sharedStops(answer.Reason) {
		return
	}
	d.mu.Lock()
	on := !d.off
	d.mu.Unlock()
	if on {
		d.sharedStop(answer.Reason, answer.Message)
	}
}

// SharedView is the shared account's state for the apps.
type SharedView struct {
	// Available: this copy has a panel.
	Available bool   `json:"available"`
	Server    string `json:"server,omitempty"`
	// Mode is auto, shared, or own; Active whether passes come from it now.
	Mode        string        `json:"mode"`
	Active      bool          `json:"active"`
	OwnAccounts int           `json:"own_accounts"`
	HasCode     bool          `json:"has_code"`
	Code        string        `json:"code,omitempty"`
	DeviceID    string        `json:"device_id,omitempty"`
	Last        *SharedAnswer `json:"last,omitempty"`
	Stopped     bool          `json:"stopped,omitempty"`
	StopReason  string        `json:"stop_reason,omitempty"`
	StopMessage string        `json:"stop_message,omitempty"`
}

func maskCode(code string) string {
	if len(code) <= 4 {
		return code
	}
	return code[:4] + strings.Repeat("•", len(code)-4)
}

// SharedStatus is the shared account's view.
func (d *Daemon) SharedStatus() SharedView {
	k := d.shared()
	view := SharedView{Mode: SharedModeOwn, OwnAccounts: d.mgr.Len()}
	if k == nil {
		return view
	}
	s := k.snapshot()
	view.Available, view.Server = true, d.sharedServer()
	view.Mode, view.Active = s.Mode, d.sharedActive()
	view.HasCode, view.Code = s.Code != "", maskCode(s.Code)
	view.DeviceID = s.Device[:8]
	view.Last = s.Last
	if s.Last != nil && !s.Last.OK && sharedStops(s.Last.Reason) {
		view.Stopped, view.StopReason, view.StopMessage = true, s.Last.Reason, s.Last.Message
	}
	return view
}

// --- the dashboard API

func (s *dashboardServer) handleShared(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, s.d.SharedStatus())
}

func (s *dashboardServer) handleSharedMode(w http.ResponseWriter, r *http.Request) {
	k := s.d.shared()
	if k == nil {
		writeError(w, http.StatusNotFound, "this copy has no LOLO VPN panel")
		return
	}
	var in struct {
		Mode string `json:"mode"`
	}
	if !readJSON(w, r, &in) {
		return
	}
	before := s.d.sharedActive()
	if err := k.setMode(strings.ToLower(strings.TrimSpace(in.Mode))); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	logx.Info("shared account: mode=%s", in.Mode)
	s.d.clearSharedFailure()
	if s.d.sharedActive() != before {
		s.d.RequestRestart()
	}
	writeJSON(w, http.StatusOK, s.d.SharedStatus())
}

func (s *dashboardServer) handleSharedCode(w http.ResponseWriter, r *http.Request) {
	k := s.d.shared()
	if k == nil {
		writeError(w, http.StatusNotFound, "this copy has no LOLO VPN panel")
		return
	}
	var in struct {
		Code string `json:"code"`
	}
	if !readJSON(w, r, &in) {
		return
	}
	code := normalizeSharedCode(in.Code)
	if len(code) > 64 {
		writeError(w, http.StatusBadRequest, "that access code is too long")
		return
	}
	if code != "" {
		out, _, err := k.post(r.Context(), s.d.sharedServer(), "/api/client/check", map[string]any{"code": code, "device": k.snapshot().Device})
		switch {
		case err != nil:
			// Kept: the panel may be reachable only once connected.
			logx.Warn("shared account: the access code could not be checked err=%s", logx.Err(err))
		case !out.OK:
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": firstNonEmpty(out.Message, "invalid access code"), "reason": firstNonEmpty(out.Reason, "code_invalid")})
			return
		}
	}
	k.setCode(code)
	s.d.clearSharedFailure()
	writeJSON(w, http.StatusOK, s.d.SharedStatus())
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if v != "" {
			return v
		}
	}
	return ""
}

// handleSharedLink is the owner's "share my account": it sends one of this
// device's accounts' refresh token, with the panel's admin password, to
// the panel's /api/admin/link. The token goes only to that panel.
func (s *dashboardServer) handleSharedLink(w http.ResponseWriter, r *http.Request) {
	k := s.d.shared()
	if k == nil {
		writeError(w, http.StatusNotFound, "this copy has no LOLO VPN panel")
		return
	}
	var in struct {
		Password string `json:"password"`
		Account  string `json:"account"`
	}
	if !readJSON(w, r, &in) {
		return
	}
	if in.Password == "" {
		writeError(w, http.StatusBadRequest, "enter the panel's admin password")
		return
	}
	acc, err := s.d.sharedLinkAccount(in.Account)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	creds, err := s.d.store.Credentials(acc.ID)
	if err != nil || creds.RefreshToken == "" {
		writeError(w, http.StatusBadRequest, "this account has no saved sign-in; sign in to it again first")
		return
	}
	out, status, err := k.post(r.Context(), s.d.sharedServer(), "/api/admin/link", map[string]any{
		"password":      in.Password,
		"refresh_token": creds.RefreshToken,
		"email":         acc.Email,
		"source":        "app",
	})
	if err != nil && status == 0 {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	if !out.OK {
		code := http.StatusBadRequest
		if status >= 500 {
			code = http.StatusBadGateway
		}
		reason := out.Reason
		if reason == "" && status == http.StatusUnauthorized {
			reason = "unauthorized"
		}
		if reason == "" && status == http.StatusTooManyRequests {
			reason = "rate_limited"
		}
		writeJSON(w, code, map[string]any{"error": firstNonEmpty(out.Error, out.Message, "the panel did not take the account"), "reason": reason})
		return
	}
	logx.Info("shared account: linked an account to the panel account=%s", logx.Email(acc.Email))
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "email": out.Email, "quota": out.Quota, "warning": out.Warning})
}

// sharedLinkAccount is the account to share: id, else the active one, else
// the first.
func (d *Daemon) sharedLinkAccount(id string) (accounts.Account, error) {
	if id != "" {
		return d.store.Get(id)
	}
	if acc, ok := d.mgr.Active(); ok {
		return acc, nil
	}
	list := d.mgr.Accounts()
	if len(list) == 0 {
		return accounts.Account{}, errors.New("add your Firefox Account on this device first")
	}
	return list[0], nil
}
