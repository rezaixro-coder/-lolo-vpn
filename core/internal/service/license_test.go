package service

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
)

func TestLicenseKeeperActivatesReportsAndBlocks(t *testing.T) {
	var used atomic.Int64
	quota := int64(1000)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			Code   string `json:"code"`
			Device string `json:"device"`
			Bytes  int64  `json:"bytes"`
		}
		_ = json.NewDecoder(r.Body).Decode(&in)
		if in.Code != "LOLO-GOOD" || in.Device == "" {
			_ = json.NewEncoder(w).Encode(LicenseStatus{OK: false, Reason: "invalid", Message: "bad"})
			return
		}
		if r.URL.Path == "/api/client/usage" {
			used.Add(in.Bytes)
		}
		st := LicenseStatus{OK: used.Load() < quota, QuotaBytes: quota, UsedBytes: used.Load(), ExpiresAt: time.Now().Add(time.Hour).UnixMilli()}
		if !st.OK {
			st.Reason, st.Message = "quota", "out of data"
		}
		_ = json.NewEncoder(w).Encode(st)
	}))
	defer srv.Close()

	dir := t.TempDir()
	k := newLicenseKeeper(srv.URL, dir)
	if k.Block() == "" {
		t.Fatal("no code, not blocked")
	}
	ctx := context.Background()
	if st, err := k.Activate(ctx, "lolo-bad"); err != nil || st.OK {
		t.Fatalf("bad code: %+v %v", st, err)
	}
	if st, err := k.Activate(ctx, " lolo-good "); err != nil || !st.OK {
		t.Fatalf("good code: %+v %v", st, err)
	}
	if why := k.Block(); why != "" {
		t.Fatalf("blocked with a good code: %s", why)
	}
	k.report(ctx, 400)
	if used.Load() != 400 || k.Block() != "" {
		t.Fatalf("used %d, block %q", used.Load(), k.Block())
	}
	k.report(ctx, 1200)
	if used.Load() != 1200 || k.Block() == "" {
		t.Fatalf("used %d, not blocked", used.Load())
	}
	// Kept across a restart.
	again := newLicenseKeeper(srv.URL, dir)
	if again.state.Code != "LOLO-GOOD" || again.state.Counted != 1200 || again.state.Device != k.state.Device {
		t.Fatalf("not kept: %+v", again.state)
	}
	again.Forget()
	if again.Block() == "" {
		t.Fatal("forgotten code still lets it connect")
	}
}
