package service

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/guardian"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
)

// fakePanel answers like panel/worker.js; answer decides /api/client/pass.
type fakePanel struct {
	mu      sync.Mutex
	server  *httptest.Server
	answer  func(body map[string]any) (int, map[string]any)
	usage   []map[string]any
	links   []map[string]any
	checked []map[string]any
	// unlinked makes /api/client/info answer linked false; infos counts
	// its requests.
	unlinked bool
	infos    int
}

func testPassToken() string {
	now := time.Now()
	claims := fmt.Sprintf(`{"iat":%d,"nbf":%d,"exp":%d}`, now.Unix(), now.Unix(), now.Add(time.Hour).Unix())
	return "e30." + base64.RawURLEncoding.EncodeToString([]byte(claims)) + ".sig"
}

func newFakePanel(t *testing.T) *fakePanel {
	t.Helper()
	p := &fakePanel{answer: func(map[string]any) (int, map[string]any) {
		return 200, map[string]any{"ok": true, "mode": "open", "token": testPassToken(), "expires_at": time.Now().Add(time.Hour).UnixMilli(),
			"quota": map[string]any{"unlimited": false, "limit_bytes": 50 * testGiB, "remaining_bytes": 40 * testGiB, "reset_at": time.Now().Add(240 * time.Hour).UnixMilli(), "checked_at": time.Now().UnixMilli()}}
	}}
	p.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		var body map[string]any
		_ = json.Unmarshal(raw, &body)
		p.mu.Lock()
		defer p.mu.Unlock()
		status, out := 404, map[string]any{"error": "not found"}
		switch r.URL.Path {
		case "/api/client/pass":
			status, out = p.answer(body)
		case "/api/client/info":
			p.infos++
			status, out = 200, map[string]any{"ok": true, "service": "lolo-vpn-panel", "mode": "open", "linked": !p.unlinked, "quota": nil}
		case "/api/client/usage":
			p.usage = append(p.usage, body)
			status, out = 200, map[string]any{"ok": true, "mode": "open", "device": map[string]any{"day_bytes": body["bytes"]}}
		case "/api/client/check":
			p.checked = append(p.checked, body)
			if body["code"] == "GOOD-CODE" {
				status, out = 200, map[string]any{"ok": true, "name": "friend"}
			} else {
				status, out = 200, map[string]any{"ok": false, "reason": "code_invalid", "message": "Invalid access code"}
			}
		case "/api/admin/link":
			p.links = append(p.links, body)
			if body["password"] != "owner-password" {
				status, out = 401, map[string]any{"ok": false, "reason": "unauthorized", "error": "wrong admin password"}
			} else {
				status, out = 200, map[string]any{"ok": true, "email": body["email"]}
			}
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_ = json.NewEncoder(w).Encode(out)
	}))
	t.Cleanup(p.server.Close)
	previous := sharedRoundTrip
	sharedRoundTrip = func(_ *sharedKeeper, req *http.Request) (*http.Response, error) { return http.DefaultClient.Do(req) }
	t.Cleanup(func() { sharedRoundTrip = previous })
	return p
}

func newSharedTestDaemon(t *testing.T) (*Daemon, *fakePanel) {
	t.Helper()
	p := newFakePanel(t)
	d := newTestDaemon(t)
	d.SharedServer = p.server.URL
	return d, p
}

func TestSharedKeeperKeepsDeviceAndMode(t *testing.T) {
	dir := t.TempDir()
	k := newSharedKeeper(dir)
	if !validSharedDevice(k.snapshot().Device) || k.snapshot().Mode != SharedModeAuto {
		t.Fatalf("unexpected new state %+v", k.snapshot())
	}
	if err := k.setMode("bogus"); err == nil {
		t.Fatal("expected an unknown mode to be refused")
	}
	if err := k.setMode(SharedModeShared); err != nil {
		t.Fatal(err)
	}
	k.setCode("  abc-123 ")
	again := newSharedKeeper(dir)
	if again.snapshot().Device != k.snapshot().Device || again.snapshot().Mode != SharedModeShared || again.snapshot().Code != "ABC-123" {
		t.Fatalf("state not kept: %+v", again.snapshot())
	}
	info, err := os.Stat(filepath.Join(dir, sharedFileName))
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() == 0 {
		t.Fatal("empty shared.json")
	}
}

func TestSharedActiveFollowsModeAndAccounts(t *testing.T) {
	d, _ := newSharedTestDaemon(t)
	if !d.sharedActive() {
		t.Fatal("auto with no account must use the shared account")
	}
	addTestAccount(t, d, "own")
	if d.sharedActive() {
		t.Fatal("auto with an own account must not use the shared account")
	}
	_ = d.shared().setMode(SharedModeShared)
	if !d.sharedActive() {
		t.Fatal("shared mode must use the shared account")
	}
	_ = d.shared().setMode(SharedModeOwn)
	if d.sharedActive() {
		t.Fatal("own mode must not use the shared account")
	}
	d.SharedServer = ""
	if d.shared() != nil || d.sharedActive() {
		t.Fatal("no panel, no shared account")
	}
}

func TestSharedPassFromPanel(t *testing.T) {
	d, p := newSharedTestDaemon(t)
	d.shared().setCode("good-code")
	pass, err := d.sharedPass(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if pass.RawToken == "" || pass.Usage == nil || pass.Usage.Remaining != 40*testGiB {
		t.Fatalf("unexpected pass %+v", pass)
	}
	if time.Until(pass.ExpiresAt()) < 50*time.Minute {
		t.Fatalf("unexpected expiry %s", pass.ExpiresAt())
	}
	if last := d.shared().snapshot().Last; last == nil || !last.OK || last.Quota == nil {
		t.Fatalf("answer not kept: %+v", last)
	}
	raw, _ := os.ReadFile(filepath.Join(d.paths.Dir, sharedFileName))
	if !json.Valid(raw) {
		t.Fatal("bad shared.json")
	}
	var saved map[string]any
	_ = json.Unmarshal(raw, &saved)
	if fmt.Sprint(saved["last"]) == "" || containsToken(raw) {
		t.Fatal("the pass must not be saved")
	}
	_ = p
}

func containsToken(raw []byte) bool { return strings.Contains(string(raw), `"token"`) }

func contains(s, sub string) bool { return strings.Contains(s, sub) }

func TestSharedRefusalsStopOrRetry(t *testing.T) {
	cases := []struct {
		reason  string
		stops   bool
		quota   bool
		refused bool
	}{
		{"not_linked", true, false, true},
		{"code_required", true, false, true},
		{"code_expired", true, false, true},
		{"device_blocked", true, false, true},
		{"device_cap_daily", true, false, true},
		{"device_cap_monthly", true, false, true},
		{"relink_required", true, false, true},
		{"panel_full", true, false, true},
		{"quota", true, true, false},
		{"rate_limited", false, false, true},
		{"error", false, false, false},
	}
	for _, tc := range cases {
		t.Run(tc.reason, func(t *testing.T) {
			d, p := newSharedTestDaemon(t)
			// Mode shared: the panel's words, never a fallback (auto
			// mode's fallback is TestSharedFallsBack...).
			_ = d.shared().setMode(SharedModeShared)
			p.answer = func(map[string]any) (int, map[string]any) {
				status := 200
				if tc.reason == "rate_limited" {
					status = 429
				}
				if tc.reason == "error" {
					status = 503
				}
				return status, map[string]any{"ok": false, "reason": tc.reason, "message": "panel says " + tc.reason, "retry_after": 60}
			}
			d.mu.Lock()
			d.off = false
			d.mu.Unlock()
			_, err := d.sharedPass(context.Background())
			if err == nil {
				t.Fatal("expected an error")
			}
			var refused *proxy.PassRefusedError
			if got := errors.As(err, &refused); got != tc.refused {
				t.Fatalf("PassRefusedError=%t want %t (%v)", got, tc.refused, err)
			}
			if got := errors.Is(err, guardian.ErrQuotaExceeded); got != tc.quota {
				t.Fatalf("quota=%t want %t (%v)", got, tc.quota, err)
			}
			if tc.stops {
				waitForCondition(t, 2*time.Second, func() bool {
					d.mu.Lock()
					defer d.mu.Unlock()
					return d.off && contains(d.connectFailure, tc.reason)
				})
				if v := d.SharedStatus(); !v.Stopped || v.StopReason != tc.reason {
					t.Fatalf("status does not say why: %+v", v)
				}
			} else {
				time.Sleep(50 * time.Millisecond)
				d.mu.Lock()
				off := d.off
				d.mu.Unlock()
				if off {
					t.Fatal("a passing refusal must not turn the proxy off")
				}
			}
		})
	}
}

func TestSharedUsageReport(t *testing.T) {
	dir := t.TempDir()
	p := newFakePanel(t)
	k := newSharedKeeper(dir)
	// Not asked for a pass yet: nothing to report.
	if a, err := k.report(context.Background(), p.server.URL, 100, true); a != nil || err != nil {
		t.Fatalf("unexpected report %v %v", a, err)
	}
	if _, err := k.pass(context.Background(), p.server.URL); err != nil {
		t.Fatal(err)
	}
	if a, err := k.report(context.Background(), p.server.URL, 1000, true); err != nil || a == nil || !a.OK {
		t.Fatalf("report failed %v %v", a, err)
	}
	// Nothing new within the refresh interval: no request.
	if a, _ := k.report(context.Background(), p.server.URL, 1000, true); a != nil {
		t.Fatal("expected no report without new traffic")
	}
	k.report(context.Background(), p.server.URL, 1500, true)
	// An own account's traffic moves the mark only.
	k.report(context.Background(), p.server.URL, 9000, false)
	k.report(context.Background(), p.server.URL, 9100, true)
	p.mu.Lock()
	defer p.mu.Unlock()
	var sent []float64
	for _, u := range p.usage {
		sent = append(sent, u["bytes"].(float64))
	}
	if fmt.Sprint(sent) != "[1000 500 100]" {
		t.Fatalf("unexpected reports %v", sent)
	}
}

func TestSharedDashboardAPI(t *testing.T) {
	d, p := newSharedTestDaemon(t)
	c := newDashboardClient(t, d)

	view := decodeBody[SharedView](t, c.do(http.MethodGet, "/api/shared", nil))
	if !view.Available || view.Mode != SharedModeAuto || !view.Active {
		t.Fatalf("unexpected view %+v", view)
	}
	if rec := c.do(http.MethodPost, "/api/shared/mode", map[string]string{"mode": "nope"}); rec.Code != http.StatusBadRequest {
		t.Fatalf("expected a bad mode refused, got %d", rec.Code)
	}
	view = decodeBody[SharedView](t, c.do(http.MethodPost, "/api/shared/mode", map[string]string{"mode": "own"}))
	if view.Mode != SharedModeOwn || view.Active {
		t.Fatalf("unexpected view %+v", view)
	}
	if rec := c.do(http.MethodPost, "/api/shared/code", map[string]string{"code": "bad"}); rec.Code != http.StatusBadRequest || !contains(rec.Body.String(), "code_invalid") {
		t.Fatalf("expected a bad code refused, got %d %s", rec.Code, rec.Body)
	}
	view = decodeBody[SharedView](t, c.do(http.MethodPost, "/api/shared/code", map[string]string{"code": "good-code"}))
	if !view.HasCode || view.Code == "GOOD-CODE" {
		t.Fatalf("code not kept or not masked: %+v", view)
	}

	// Linking needs an own account and the panel's password.
	if rec := c.do(http.MethodPost, "/api/shared/link", map[string]string{"password": "owner-password"}); rec.Code != http.StatusBadRequest {
		t.Fatalf("expected no account to be refused, got %d %s", rec.Code, rec.Body)
	}
	addTestAccount(t, d, "owner")
	if rec := c.do(http.MethodPost, "/api/shared/link", map[string]string{"password": "wrong"}); rec.Code != http.StatusBadRequest || !contains(rec.Body.String(), "unauthorized") {
		t.Fatalf("expected a wrong password refused, got %d %s", rec.Code, rec.Body)
	}
	if rec := c.do(http.MethodPost, "/api/shared/link", map[string]string{"password": "owner-password"}); rec.Code != http.StatusOK {
		t.Fatalf("link failed %d %s", rec.Code, rec.Body)
	}
	p.mu.Lock()
	last := p.links[len(p.links)-1]
	p.mu.Unlock()
	if last["refresh_token"] != "refresh-owner" || last["email"] != "owner@example.com" || last["source"] != "app" {
		t.Fatalf("unexpected link %v", last)
	}

	status := decodeBody[StatusView](t, c.do(http.MethodGet, "/api/status", nil))
	if status.Shared == nil || !status.Shared.Available {
		t.Fatalf("status has no shared block: %+v", status.Shared)
	}
}

func TestSharedEngineStartsWithoutAccounts(t *testing.T) {
	d, _ := newSharedTestDaemon(t)
	engine, err := d.startEngine()
	if err != nil {
		t.Fatalf("expected the shared account to start the engine without accounts: %v", err)
	}
	defer engine.stop()
	if engine.upstream.PassSource == nil || engine.upstream.Accounts != nil {
		t.Fatal("expected the shared pass source")
	}
	if engine.accountName() != proxy.SharedAccountName {
		t.Fatalf("unexpected account %q", engine.accountName())
	}
	_ = d.shared().setMode(SharedModeOwn)
	if _, err := d.startEngine(); !errors.Is(err, errNoAccounts) {
		t.Fatalf("own mode without accounts: %v", err)
	}
}

func (p *fakePanel) infoCount() int {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.infos
}

func notLinkedAnswer(map[string]any) (int, map[string]any) {
	return 200, map[string]any{"ok": false, "reason": "not_linked", "message": "The panel owner has not linked a Firefox Account yet", "mode": "open", "quota": nil}
}

// A fresh install in auto mode whose panel has no linked account goes to
// the normal Firefox Account sign-in (no accounts: the app's sign-in), not
// a dead end, and back to the shared account once the owner links.
func TestSharedFallsBackWhenNotLinked(t *testing.T) {
	d, p := newSharedTestDaemon(t)
	p.answer = notLinkedAnswer
	p.mu.Lock()
	p.unlinked = true
	p.mu.Unlock()
	d.mu.Lock()
	d.off = false
	d.mu.Unlock()
	if !d.sharedActive() {
		t.Fatal("a fresh install must try the shared account first")
	}
	_, err := d.sharedPass(context.Background())
	var refused *proxy.PassRefusedError
	if !errors.As(err, &refused) || refused.Reason != "not_linked" {
		t.Fatalf("expected the not_linked refusal, got %v", err)
	}
	time.Sleep(50 * time.Millisecond)
	d.mu.Lock()
	off, failure := d.off, d.connectFailure
	d.mu.Unlock()
	if off || failure != "" {
		t.Fatalf("not_linked must not stop the proxy in auto mode: off=%t failure=%q", off, failure)
	}
	if d.sharedActive() {
		t.Fatal("auto mode must fall back while the panel has no linked account")
	}
	if v := d.SharedStatus(); v.Fallback != "not_linked" || v.Active {
		t.Fatalf("status must say it fell back: %+v", v)
	}
	if _, err := d.startEngine(); !errors.Is(err, errNoAccounts) {
		t.Fatalf("expected the no-accounts state (the app's sign-in), got %v", err)
	}
	// Kept across restarts.
	if again := newSharedKeeper(d.paths.Dir); again.fallback() != "not_linked" {
		t.Fatalf("fallback not kept: %q", again.fallback())
	}
	// Not asked again before it is due; still unlinked keeps it.
	d.probeSharedFallback(context.Background(), false)
	if p.infoCount() != 0 {
		t.Fatalf("asked the panel again too soon: %d", p.infoCount())
	}
	d.probeSharedFallback(context.Background(), true)
	if p.infoCount() != 1 || d.sharedActive() || d.SharedStatus().Fallback != "not_linked" {
		t.Fatalf("an unlinked panel must keep the fallback: infos=%d %+v", p.infoCount(), d.SharedStatus())
	}
	// The owner links: due again, the shared account comes back.
	d.shared().mu.Lock()
	d.shared().probed = time.Now().Add(-sharedProbeNotLinked - time.Second)
	d.shared().mu.Unlock()
	p.mu.Lock()
	p.unlinked = false
	p.mu.Unlock()
	d.probeSharedFallback(context.Background(), false)
	if !d.sharedActive() || d.SharedStatus().Fallback != "" {
		t.Fatalf("expected the shared account back once linked: %+v", d.SharedStatus())
	}
	engine, err := d.startEngine()
	if err != nil {
		t.Fatalf("the shared account must start the engine again: %v", err)
	}
	engine.stop()
}

// A panel that cannot be reached (blocked, offline) on a fresh install
// also falls back to the sign-in, and is asked again sooner.
func TestSharedFallsBackWhenUnreachable(t *testing.T) {
	d, p := newSharedTestDaemon(t)
	dead := httptest.NewServer(http.NotFoundHandler())
	deadURL := dead.URL
	dead.Close()
	d.SharedServer = deadURL
	d.mu.Lock()
	d.off = false
	d.mu.Unlock()
	_, err := d.sharedPass(context.Background())
	var unreachable *sharedUnreachableError
	if !errors.As(err, &unreachable) {
		t.Fatalf("expected an unreachable panel, got %v", err)
	}
	if d.sharedActive() || d.SharedStatus().Fallback != SharedFallbackUnreachable {
		t.Fatalf("expected the unreachable fallback: %+v", d.SharedStatus())
	}
	if _, err := d.startEngine(); !errors.Is(err, errNoAccounts) {
		t.Fatalf("expected the no-accounts state, got %v", err)
	}
	k := d.shared()
	if k.probeDue(time.Now()) || !k.probeDue(time.Now().Add(sharedProbeUnreachable+time.Second)) {
		t.Fatal("an unreachable panel is asked again after sharedProbeUnreachable")
	}
	// A failed probe keeps the fallback.
	d.probeSharedFallback(context.Background(), true)
	if d.sharedActive() {
		t.Fatal("still unreachable, still the fallback")
	}
	// Reachable and linked: back to the shared account.
	d.SharedServer = p.server.URL
	d.probeSharedFallback(context.Background(), true)
	if !d.sharedActive() || d.SharedStatus().Fallback != "" {
		t.Fatalf("expected the shared account back: %+v", d.SharedStatus())
	}
}

// A device the shared account has served keeps retrying it when the panel
// cannot be reached for a while, rather than dropping to the sign-in.
func TestSharedUnreachableAfterPassKeepsShared(t *testing.T) {
	d, _ := newSharedTestDaemon(t)
	if _, err := d.sharedPass(context.Background()); err != nil {
		t.Fatal(err)
	}
	dead := httptest.NewServer(http.NotFoundHandler())
	d.SharedServer = dead.URL
	dead.Close()
	if _, err := d.sharedPass(context.Background()); err == nil {
		t.Fatal("expected an error")
	}
	if !d.sharedActive() || d.SharedStatus().Fallback != "" {
		t.Fatalf("a device the panel served must keep the shared account: %+v", d.SharedStatus())
	}
}

// Own accounts and mode own or shared never show a fallback; choosing a
// mode asks the panel again.
func TestSharedFallbackOnlyInAutoWithoutAccounts(t *testing.T) {
	d, p := newSharedTestDaemon(t)
	p.answer = notLinkedAnswer
	p.mu.Lock()
	p.unlinked = true
	p.mu.Unlock()
	_, _ = d.sharedPass(context.Background())
	if d.SharedStatus().Fallback != "not_linked" {
		t.Fatal("expected the fallback")
	}
	c := newDashboardClient(t, d)
	p.mu.Lock()
	p.unlinked = false
	p.mu.Unlock()
	if rec := c.do(http.MethodPost, "/api/shared/mode", map[string]string{"mode": "auto"}); rec.Code != http.StatusOK {
		t.Fatalf("mode failed %d %s", rec.Code, rec.Body)
	}
	if p.infoCount() == 0 || !d.sharedActive() {
		t.Fatalf("choosing a mode must ask the panel again: infos=%d %+v", p.infoCount(), d.SharedStatus())
	}
	p.answer = notLinkedAnswer
	_, _ = d.sharedPass(context.Background())
	addTestAccount(t, d, "own")
	if v := d.SharedStatus(); v.Fallback != "" {
		t.Fatalf("an own account needs no fallback: %+v", v)
	}
}
