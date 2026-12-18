package service

import (
	"bufio"
	"encoding/csv"
	"encoding/json"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/proxy"
)

// The site history: every connection the proxy closes is kept on this
// device, one JSON line per connection in history/<day>.jsonl inside the
// data folder, for historyKeepDays days. Nothing leaves the device. It is
// on unless the file history/off exists; the app turns it off and on and
// clears it through /api/history.

const (
	historyFolder   = "history"
	historyKeepDays = 30
	historyMaxDays  = historyKeepDays
)

type historyEntry struct {
	Time    int64  `json:"t"`
	Host    string `json:"h"`
	Port    string `json:"p,omitempty"`
	Route   string `json:"r,omitempty"`
	Inbound string `json:"i,omitempty"`
	Network string `json:"n,omitempty"`
	Up      int64  `json:"u,omitempty"`
	Down    int64  `json:"d,omitempty"`
	Seconds int64  `json:"s,omitempty"`
}

type siteHistory struct {
	dir string

	mu      sync.Mutex
	enabled bool
	queue   chan historyEntry
}

func newSiteHistory(dataDir string) *siteHistory {
	h := &siteHistory{
		dir:   filepath.Join(dataDir, historyFolder),
		queue: make(chan historyEntry, 4096),
	}
	_ = os.MkdirAll(h.dir, 0o700)
	_, err := os.Stat(filepath.Join(h.dir, "off"))
	h.enabled = os.IsNotExist(err)
	go h.run()
	return h
}

// record queues a closed connection; it never blocks the proxy.
func (h *siteHistory) record(c proxy.Connection) {
	if h == nil {
		return
	}
	h.mu.Lock()
	on := h.enabled
	h.mu.Unlock()
	if !on || c.Target == "" {
		return
	}
	host, port, err := net.SplitHostPort(c.Target)
	if err != nil {
		host = c.Target
	}
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	if host == "" {
		return
	}
	end := c.End
	if end.IsZero() {
		end = time.Now()
	}
	e := historyEntry{
		Time: c.Start.UnixMilli(), Host: host, Port: port, Route: c.Route,
		Inbound: c.Inbound, Network: c.Network, Up: c.Up, Down: c.Down,
		Seconds: int64(end.Sub(c.Start).Seconds()),
	}
	select {
	case h.queue <- e:
	default: // a full queue drops the entry rather than slow the proxy
	}
}

func (h *siteHistory) run() {
	prune := time.NewTicker(6 * time.Hour)
	defer prune.Stop()
	h.prune()
	for {
		select {
		case e := <-h.queue:
			// Take what else is waiting, then write it in one go; the file
			// is closed again at once, so nothing holds it open.
			batch := []historyEntry{e}
			for more := true; more && len(batch) < 512; {
				select {
				case e := <-h.queue:
					batch = append(batch, e)
				default:
					more = false
				}
			}
			h.write(batch)
		case <-prune.C:
			h.prune()
		}
	}
}

func historyDay(t time.Time) string { return t.Local().Format("2006-01-02") }

func (h *siteHistory) write(batch []historyEntry) {
	h.mu.Lock()
	defer h.mu.Unlock()
	byDay := map[string][]byte{}
	var days []string
	for _, e := range batch {
		day := historyDay(time.UnixMilli(e.Time))
		if _, ok := byDay[day]; !ok {
			days = append(days, day)
		}
		data, _ := json.Marshal(e)
		byDay[day] = append(append(byDay[day], data...), '\n')
	}
	_ = os.MkdirAll(h.dir, 0o700)
	for _, day := range days {
		f, err := os.OpenFile(filepath.Join(h.dir, day+".jsonl"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			continue
		}
		_, _ = f.Write(byDay[day])
		_ = f.Close()
	}
}

func (h *siteHistory) prune() {
	entries, err := os.ReadDir(h.dir)
	if err != nil {
		return
	}
	oldest := historyDay(time.Now().AddDate(0, 0, -historyKeepDays))
	for _, e := range entries {
		name := e.Name()
		if strings.HasSuffix(name, ".jsonl") && strings.TrimSuffix(name, ".jsonl") < oldest {
			_ = os.Remove(filepath.Join(h.dir, name))
		}
	}
}

func (h *siteHistory) setEnabled(on bool) {
	if h == nil {
		return
	}
	h.mu.Lock()
	h.enabled = on
	h.mu.Unlock()
	off := filepath.Join(h.dir, "off")
	if on {
		_ = os.Remove(off)
	} else {
		_ = os.MkdirAll(h.dir, 0o700)
		_ = os.WriteFile(off, nil, 0o600)
	}
}

func (h *siteHistory) isEnabled() bool {
	if h == nil {
		return false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.enabled
}

func (h *siteHistory) clear() {
	if h == nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	entries, _ := os.ReadDir(h.dir)
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".jsonl") {
			_ = os.Remove(filepath.Join(h.dir, e.Name()))
		}
	}
}

// read returns the entries of the last days days (today is day 1), oldest
// first.
func (h *siteHistory) read(days int) []historyEntry {
	if h == nil {
		return nil
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	var out []historyEntry
	now := time.Now()
	for i := days - 1; i >= 0; i-- {
		f, err := os.Open(filepath.Join(h.dir, historyDay(now.AddDate(0, 0, -i))+".jsonl"))
		if err != nil {
			continue
		}
		sc := bufio.NewScanner(f)
		sc.Buffer(make([]byte, 64*1024), 1024*1024)
		for sc.Scan() {
			var e historyEntry
			if json.Unmarshal(sc.Bytes(), &e) == nil && e.Host != "" {
				out = append(out, e)
			}
		}
		f.Close()
	}
	return out
}

type historySite struct {
	Host   string `json:"host"`
	Visits int    `json:"visits"`
	Up     int64  `json:"up"`
	Down   int64  `json:"down"`
	First  int64  `json:"first"`
	Last   int64  `json:"last"`
	Route  string `json:"route"`
}

func historyDays(r *http.Request) int {
	days, _ := strconv.Atoi(r.URL.Query().Get("days"))
	if days < 1 {
		days = 1
	}
	if days > historyMaxDays {
		days = historyMaxDays
	}
	return days
}

// handleHistory lists the sites of the last days, most recent first, with
// the visits, data and route of each; ?q= filters by host.
func (s *dashboardServer) handleHistory(w http.ResponseWriter, r *http.Request) {
	h := s.d.history
	days := historyDays(r)
	q := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("q")))
	sites := map[string]*historySite{}
	total := 0
	for _, e := range h.read(days) {
		if q != "" && !strings.Contains(e.Host, q) {
			continue
		}
		total++
		site := sites[e.Host]
		if site == nil {
			site = &historySite{Host: e.Host, First: e.Time}
			sites[e.Host] = site
		}
		site.Visits++
		site.Up += e.Up
		site.Down += e.Down
		if e.Time >= site.Last {
			site.Last = e.Time
			site.Route = e.Route
		}
	}
	list := make([]historySite, 0, len(sites))
	for _, site := range sites {
		list = append(list, *site)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Last > list[j].Last })
	if len(list) > 2000 {
		list = list[:2000]
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"enabled": h.isEnabled(), "days": days, "keep_days": historyKeepDays,
		"connections": total, "sites": list,
	})
}

// handleHistoryExport sends the last days as CSV, one row per connection.
func (s *dashboardServer) handleHistoryExport(w http.ResponseWriter, r *http.Request) {
	entries := s.d.history.read(historyDays(r))
	w.Header().Set("Content-Type", "text/csv; charset=utf-8")
	w.Header().Set("Content-Disposition", `attachment; filename="lolo-vpn-history.csv"`)
	cw := csv.NewWriter(w)
	_ = cw.Write([]string{"time", "host", "port", "route", "network", "inbound", "seconds", "up_bytes", "down_bytes"})
	for _, e := range entries {
		_ = cw.Write([]string{
			time.UnixMilli(e.Time).Local().Format(time.RFC3339), e.Host, e.Port, e.Route, e.Network, e.Inbound,
			strconv.FormatInt(e.Seconds, 10), strconv.FormatInt(e.Up, 10), strconv.FormatInt(e.Down, 10),
		})
	}
	cw.Flush()
}

func (s *dashboardServer) handleHistoryClear(w http.ResponseWriter, r *http.Request) {
	s.d.history.clear()
	s.handleHistory(w, r)
}

func (s *dashboardServer) handleHistoryEnabled(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Enabled bool `json:"enabled"`
	}
	if !readJSON(w, r, &body) {
		return
	}
	s.d.history.setEnabled(body.Enabled)
	s.handleHistory(w, r)
}
