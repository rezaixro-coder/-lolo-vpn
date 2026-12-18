package service

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
)

func waitHistory(t *testing.T, h *siteHistory, n int) []historyEntry {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for {
		got := h.read(1)
		if len(got) >= n || time.Now().After(deadline) {
			return got
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestSiteHistoryKeepsClosedConnections(t *testing.T) {
	h := newSiteHistory(t.TempDir())
	now := time.Now()
	h.record(proxy.Connection{Start: now, End: now.Add(2 * time.Second), Target: "Example.COM.:443", Route: proxy.RouteVPN, Up: 10, Down: 20})
	h.record(proxy.Connection{Start: now, Target: "1.2.3.4:53", Route: proxy.RouteDirect})
	got := waitHistory(t, h, 2)
	if len(got) != 2 || got[0].Host != "example.com" || got[0].Port != "443" || got[0].Seconds != 2 || got[1].Host != "1.2.3.4" {
		t.Fatalf("history: %+v", got)
	}

	h.setEnabled(false)
	h.record(proxy.Connection{Start: now, Target: "off.example:443"})
	time.Sleep(100 * time.Millisecond)
	if got := h.read(1); len(got) != 2 {
		t.Fatalf("recorded while off: %+v", got)
	}
	if again := newSiteHistory(filepath.Dir(h.dir)); again.isEnabled() {
		t.Fatal("off was not kept")
	}

	h.setEnabled(true)
	h.clear()
	if got := h.read(1); len(got) != 0 {
		t.Fatalf("not cleared: %+v", got)
	}
}

func TestSiteHistoryNilIsSafe(t *testing.T) {
	var h *siteHistory
	h.record(proxy.Connection{Target: "a:1"})
	h.clear()
	h.setEnabled(true)
	if h.isEnabled() || h.read(1) != nil {
		t.Fatal("nil history")
	}
}
