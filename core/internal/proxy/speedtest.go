package proxy

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptrace"
	"slices"
	"sync"
	"sync/atomic"
	"time"
)

// The speed test measures the way through Mozilla's tunnel to Cloudflare's
// speed test service: the delay (the lowest of a few small requests on one
// connection, and how much they vary), then how fast data comes down and
// goes up, each for a few seconds over a few connections at once.

// SpeedTestResult is a speed test's outcome; the speeds are in bits per
// second.
type SpeedTestResult struct {
	At        time.Time `json:"at"`
	OK        bool      `json:"ok"`
	Error     string    `json:"error,omitempty"`
	ErrorCode string    `json:"error_code,omitempty"`
	// LatencyMS is the lowest time a small request took through the tunnel
	// (Mozilla's server, then the test service); JitterMS how much the
	// times varied (the mean difference of one to the next).
	LatencyMS int64 `json:"latency_ms"`
	JitterMS  int64 `json:"jitter_ms"`
	// DownloadBPS and UploadBPS are 0 when that part failed.
	DownloadBPS   int64 `json:"download_bps"`
	UploadBPS     int64 `json:"upload_bps"`
	DownloadBytes int64 `json:"download_bytes"`
	UploadBytes   int64 `json:"upload_bytes"`
	// DurationMS is how long the whole test took.
	DurationMS int64 `json:"duration_ms"`
	// Transport and Server are what carried it (set by the caller).
	Transport string `json:"transport,omitempty"`
	Server    string `json:"server,omitempty"`
}

// SpeedTestOptions shape a speed test; the zero value is the app's test.
type SpeedTestOptions struct {
	// DownloadURL takes the number of bytes (%d); UploadURL takes a POST.
	DownloadURL string
	UploadURL   string
	// Pings is how many small requests measure the delay.
	Pings int
	// Streams is how many connections move data at once.
	Streams int
	// DownloadFor and UploadFor bound each direction; DownloadBytes and
	// UploadBytes bound what one connection moves.
	DownloadFor, UploadFor     time.Duration
	DownloadBytes, UploadBytes int64
	// SkipUpload leaves the upload out (the transport probe).
	SkipUpload bool
	// TLS is the TLS configuration for the test service (tests).
	TLS *tls.Config
}

// The test service and the app's test's bounds.
const (
	SpeedTestDownloadURL = "https://speed.cloudflare.com/__down?bytes=%d"
	SpeedTestUploadURL   = "https://speed.cloudflare.com/__up"
	speedTestTimeout     = 45 * time.Second
)

func (o SpeedTestOptions) withDefaults() SpeedTestOptions {
	if o.DownloadURL == "" {
		o.DownloadURL = SpeedTestDownloadURL
	}
	if o.UploadURL == "" {
		o.UploadURL = SpeedTestUploadURL
	}
	if o.Pings <= 0 {
		o.Pings = 6
	}
	if o.Streams <= 0 {
		o.Streams = 3
	}
	if o.DownloadFor <= 0 {
		o.DownloadFor = 8 * time.Second
	}
	if o.UploadFor <= 0 {
		o.UploadFor = 6 * time.Second
	}
	if o.DownloadBytes <= 0 {
		o.DownloadBytes = 25 << 20
	}
	if o.UploadBytes <= 0 {
		o.UploadBytes = 10 << 20
	}
	return o
}

// RunSpeedTest measures delay, download, and upload through opener.
func RunSpeedTest(ctx context.Context, opener tunnelOpener, o SpeedTestOptions) (result SpeedTestResult) {
	o = o.withDefaults()
	result.At = time.Now()
	started := time.Now()
	defer func() { result.DurationMS = time.Since(started).Milliseconds() }()
	ctx, cancel := context.WithTimeout(ctx, speedTestTimeout)
	defer cancel()

	client, closeIdle := speedTestClient(opener, o.TLS)
	defer closeIdle()

	latency, jitter, err := speedTestPing(ctx, client, o)
	if err != nil {
		result.Error, result.ErrorCode = err.Error(), FailureCode(err)
		return result
	}
	result.LatencyMS, result.JitterMS = latency, jitter

	down, bps, err := speedTestDownload(ctx, client, o)
	result.DownloadBytes, result.DownloadBPS = down, bps
	if err != nil && down == 0 {
		result.Error, result.ErrorCode = "download: "+err.Error(), FailureCode(err)
		return result
	}
	if !o.SkipUpload {
		up, bps, err := speedTestUpload(ctx, client, o)
		result.UploadBytes, result.UploadBPS = up, bps
		if err != nil && up == 0 {
			result.Error, result.ErrorCode = "upload: "+err.Error(), FailureCode(err)
			return result
		}
	}
	result.OK = true
	return result
}

// speedTestClient is an HTTP client whose connections are tunnels of
// opener, kept open between requests.
func speedTestClient(opener tunnelOpener, config *tls.Config) (*http.Client, func()) {
	if config == nil {
		config = &tls.Config{MinVersion: tls.VersionTLS12}
	}
	transport := &http.Transport{
		Proxy:               nil,
		TLSHandshakeTimeout: 15 * time.Second,
		TLSClientConfig:     config,
		MaxIdleConnsPerHost: 8,
		// The test's data must not be compressed away.
		DisableCompression: true,
		ForceAttemptHTTP2:  false,
		DialContext: func(ctx context.Context, _, authority string) (net.Conn, error) {
			return openTunnelContext(ctx, opener, authority)
		},
	}
	return &http.Client{Transport: transport}, transport.CloseIdleConnections
}

// speedTestPing sends o.Pings small requests on one connection, after one
// that opens it, and returns the lowest time and the jitter.
func speedTestPing(ctx context.Context, client *http.Client, o SpeedTestOptions) (latency, jitter int64, err error) {
	url := fmt.Sprintf(o.DownloadURL, 0)
	var times []int64
	for i := 0; i <= o.Pings; i++ {
		var sent, first time.Time
		trace := &httptrace.ClientTrace{
			WroteRequest:         func(httptrace.WroteRequestInfo) { sent = time.Now() },
			GotFirstResponseByte: func() { first = time.Now() },
		}
		req, err := http.NewRequestWithContext(httptrace.WithClientTrace(ctx, trace), http.MethodGet, url, nil)
		if err != nil {
			return 0, 0, err
		}
		req.Header.Set("User-Agent", "lolo-vpn-speed-test/1")
		resp, err := client.Do(req)
		if err != nil {
			if len(times) > 0 {
				break // what was measured stands
			}
			return 0, 0, err
		}
		_, _ = io.Copy(io.Discard, resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode >= 400 {
			return 0, 0, fmt.Errorf("the speed test service answered HTTP %d", resp.StatusCode)
		}
		if i == 0 {
			continue // opened the tunnel and TLS: not the delay
		}
		if !sent.IsZero() && !first.IsZero() && !first.Before(sent) {
			times = append(times, first.Sub(sent).Milliseconds())
		}
	}
	if len(times) == 0 {
		return 0, 0, errors.New("no delay measured")
	}
	for i := 1; i < len(times); i++ {
		d := times[i] - times[i-1]
		if d < 0 {
			d = -d
		}
		jitter += d
	}
	if len(times) > 1 {
		jitter /= int64(len(times) - 1)
	}
	return slices.Min(times), jitter, nil
}

// speedTestDownload reads from o.Streams connections at once for
// o.DownloadFor and returns the bytes and bits per second.
func speedTestDownload(ctx context.Context, client *http.Client, o SpeedTestOptions) (int64, int64, error) {
	ctx, cancel := context.WithTimeout(ctx, o.DownloadFor)
	defer cancel()
	var total atomic.Int64
	start := time.Now()
	err := speedTestStreams(o.Streams, func() error {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf(o.DownloadURL, o.DownloadBytes), nil)
		if err != nil {
			return err
		}
		req.Header.Set("User-Agent", "lolo-vpn-speed-test/1")
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		if resp.StatusCode >= 400 {
			return fmt.Errorf("the speed test service answered HTTP %d", resp.StatusCode)
		}
		buf := make([]byte, 64*1024)
		for {
			n, err := resp.Body.Read(buf)
			total.Add(int64(n))
			if err != nil {
				if errors.Is(err, io.EOF) {
					return nil
				}
				return err
			}
		}
	})
	return total.Load(), bitsPerSecond(total.Load(), time.Since(start)), timedOut(ctx, err)
}

// speedTestUpload sends from o.Streams connections at once for
// o.UploadFor and returns the bytes and bits per second.
func speedTestUpload(ctx context.Context, client *http.Client, o SpeedTestOptions) (int64, int64, error) {
	deadline := time.Now().Add(o.UploadFor)
	// The requests end by themselves at the deadline; the context is a
	// safety bound for an answer that does not come.
	ctx, cancel := context.WithTimeout(ctx, o.UploadFor+10*time.Second)
	defer cancel()
	var total atomic.Int64
	start := time.Now()
	err := speedTestStreams(o.Streams, func() error {
		body := &uploadBody{left: o.UploadBytes, until: deadline, sent: &total}
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, o.UploadURL, body)
		if err != nil {
			return err
		}
		req.Header.Set("User-Agent", "lolo-vpn-speed-test/1")
		req.Header.Set("Content-Type", "application/octet-stream")
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		_, _ = io.Copy(io.Discard, resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode >= 400 {
			return fmt.Errorf("the speed test service answered HTTP %d", resp.StatusCode)
		}
		return nil
	})
	return total.Load(), bitsPerSecond(total.Load(), time.Since(start)), timedOut(ctx, err)
}

// speedTestStreams runs n copies of stream at once; the error is the first
// one's.
func speedTestStreams(n int, stream func() error) error {
	var wg sync.WaitGroup
	errs := make([]error, n)
	for i := range n {
		wg.Add(1)
		go func() {
			defer wg.Done()
			errs[i] = stream()
		}()
	}
	wg.Wait()
	return errors.Join(errs...)
}

// timedOut drops the error of a measurement its time limit ended.
func timedOut(ctx context.Context, err error) error {
	if err != nil && errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return nil
	}
	return err
}

func bitsPerSecond(bytes int64, took time.Duration) int64 {
	if took <= 0 {
		return 0
	}
	return int64(float64(bytes*8) / took.Seconds())
}

// uploadBody is an upload of zeros that ends at until or after left bytes.
type uploadBody struct {
	left  int64
	until time.Time
	sent  *atomic.Int64
}

var zeros = make([]byte, 32*1024)

func (b *uploadBody) Read(p []byte) (int, error) {
	if b.left <= 0 || time.Now().After(b.until) {
		return 0, io.EOF
	}
	n := copy(p, zeros)
	if int64(n) > b.left {
		n = int(b.left)
	}
	b.left -= int64(n)
	b.sent.Add(int64(n))
	return n, nil
}
