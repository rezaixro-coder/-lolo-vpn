package proxy

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync/atomic"
	"testing"
	"time"
)

// directOpener opens a "tunnel" by dialing the server itself, wherever the
// authority points: a stand-in for Mozilla's CONNECT.
type directOpener struct {
	addr   string
	opened atomic.Int32
}

func (o *directOpener) OpenTunnel(string) (net.Conn, error) {
	o.opened.Add(1)
	return net.Dial("tcp", o.addr)
}

// speedServer is a stand-in for the speed test service: /__down sends the
// bytes asked, /__up reads what comes.
func speedServer(t *testing.T) (*httptest.Server, *atomic.Int64, SpeedTestOptions) {
	t.Helper()
	var uploaded atomic.Int64
	mux := http.NewServeMux()
	mux.HandleFunc("/__down", func(w http.ResponseWriter, r *http.Request) {
		n, _ := strconv.Atoi(r.URL.Query().Get("bytes"))
		w.Header().Set("Content-Length", strconv.Itoa(n))
		chunk := make([]byte, 32*1024)
		for n > 0 {
			k := min(n, len(chunk))
			if _, err := w.Write(chunk[:k]); err != nil {
				return
			}
			n -= k
		}
	})
	mux.HandleFunc("/__up", func(w http.ResponseWriter, r *http.Request) {
		n, _ := io.Copy(io.Discard, r.Body)
		uploaded.Add(n)
		w.WriteHeader(http.StatusOK)
	})
	server := httptest.NewTLSServer(mux)
	t.Cleanup(server.Close)
	pool := x509.NewCertPool()
	pool.AddCert(server.Certificate())
	base := "https://speed.test"
	return server, &uploaded, SpeedTestOptions{
		DownloadURL:   base + "/__down?bytes=%d",
		UploadURL:     base + "/__up",
		Pings:         3,
		Streams:       2,
		DownloadFor:   2 * time.Second,
		UploadFor:     time.Second,
		DownloadBytes: 2 << 20,
		UploadBytes:   1 << 20,
		TLS:           &tls.Config{RootCAs: pool, ServerName: "example.com"},
	}
}

// The test reports a delay, and both directions' bytes and speeds, through
// the opener's tunnels alone.
func TestRunSpeedTest(t *testing.T) {
	server, uploaded, o := speedServer(t)
	opener := &directOpener{addr: server.Listener.Addr().String()}
	r := RunSpeedTest(context.Background(), opener, o)
	if !r.OK {
		t.Fatalf("speed test failed: %s", r.Error)
	}
	if r.DownloadBytes != 2*(2<<20) {
		t.Fatalf("downloaded %d bytes, want %d", r.DownloadBytes, 2*(2<<20))
	}
	if r.DownloadBPS <= 0 || r.UploadBPS <= 0 {
		t.Fatalf("speeds: down %d up %d", r.DownloadBPS, r.UploadBPS)
	}
	if r.UploadBytes == 0 || uploaded.Load() == 0 {
		t.Fatalf("uploaded %d (server read %d)", r.UploadBytes, uploaded.Load())
	}
	if r.LatencyMS < 0 || r.JitterMS < 0 || r.DurationMS <= 0 {
		t.Fatalf("latency %d jitter %d duration %d", r.LatencyMS, r.JitterMS, r.DurationMS)
	}
	if opener.opened.Load() == 0 {
		t.Fatal("nothing went through the opener")
	}
}

// A tunnel that does not open fails the test with the reason, measuring
// nothing.
func TestRunSpeedTestFailsWithoutTunnel(t *testing.T) {
	_, _, o := speedServer(t)
	failing := tunnelOpenerFunc(func(string) (net.Conn, error) { return nil, errors.New("no session") })
	r := RunSpeedTest(context.Background(), failing, o)
	if r.OK || r.Error == "" || r.DownloadBytes != 0 {
		t.Fatalf("result %+v, want a failure", r)
	}
}

// A download that runs out of time keeps what it measured.
func TestSpeedTestDownloadStopsAtItsTime(t *testing.T) {
	server, _, o := speedServer(t)
	o.DownloadBytes = 1 << 40 // more than any time allows
	o.DownloadFor = 300 * time.Millisecond
	o.SkipUpload = true
	opener := &directOpener{addr: server.Listener.Addr().String()}
	start := time.Now()
	r := RunSpeedTest(context.Background(), opener, o)
	if !r.OK || r.DownloadBytes == 0 {
		t.Fatalf("result %+v", r)
	}
	if took := time.Since(start); took > 5*time.Second {
		t.Fatalf("took %s; the download must stop at its time", took)
	}
	if r.UploadBytes != 0 {
		t.Fatal("upload skipped, yet measured")
	}
}

type tunnelOpenerFunc func(string) (net.Conn, error)

func (f tunnelOpenerFunc) OpenTunnel(a string) (net.Conn, error) { return f(a) }

