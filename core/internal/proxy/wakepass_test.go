package proxy

import (
	"context"
	"fmt"
	"net/http"
	"sync/atomic"
	"testing"
)

// A wake uses the pass the account got last while it is valid for a while
// yet (no Guardian request before the connection); a renewal, a refused
// pass, and a restart get a new one.
func TestWakePassUsesTheAccountsPassAgain(t *testing.T) {
	pool, _ := newTestAccountPool(t, "a")
	var requests atomic.Int32
	setCoreControlPlane(t, func(r *http.Request) (*http.Response, error) {
		if accountFromBearer(r) != "a" {
			return nil, fmt.Errorf("unexpected request %s", r.URL)
		}
		requests.Add(1)
		return coreResponse(r, http.StatusOK, `{"token":"`+accountJWT(fmt.Sprintf("a%d", requests.Load()))+`"}`, quotaHeader(3)), nil
	})
	const endpoint = "https://guardian.invalid"
	ctx := context.Background()

	_, first, err := pool.WakePass(ctx, endpoint)
	if err != nil {
		t.Fatal(err)
	}
	_, again, err := pool.WakePass(ctx, endpoint)
	if err != nil {
		t.Fatal(err)
	}
	if requests.Load() != 1 || again.RawToken != first.RawToken {
		t.Fatalf("Guardian requests = %d, same pass %v; want the pass used again", requests.Load(), again.RawToken == first.RawToken)
	}
	// Another Guardian endpoint does not take it.
	if _, _, err := pool.WakePass(ctx, "https://other.invalid"); err != nil || requests.Load() != 2 {
		t.Fatalf("requests = %d err = %v, want a new pass for another endpoint", requests.Load(), err)
	}
	// A renewal always asks Guardian, and its pass is the one kept.
	_, renewed, err := pool.AcquirePass(ctx, endpoint)
	if err != nil || requests.Load() != 3 {
		t.Fatalf("requests = %d err = %v, want a renewal to ask Guardian", requests.Load(), err)
	}
	if _, next, _ := pool.WakePass(ctx, endpoint); next.RawToken != renewed.RawToken || requests.Load() != 3 {
		t.Fatalf("want the renewed pass kept for the next wake")
	}
	// Mozilla refused it: the next wake asks Guardian.
	pool.ForgetPass(renewed.RawToken)
	if _, next, _ := pool.WakePass(ctx, endpoint); next.RawToken == renewed.RawToken || requests.Load() != 4 {
		t.Fatalf("requests = %d, want a new pass after a refusal", requests.Load())
	}
	// A restart forgets every pass.
	pool.ForgetPass("")
	if _, _, err := pool.WakePass(ctx, endpoint); err != nil || requests.Load() != 5 {
		t.Fatalf("requests = %d err = %v, want a new pass after a restart", requests.Load(), err)
	}
}

// A pass about to expire is not used again.
func TestWakePassSkipsAPassAboutToExpire(t *testing.T) {
	pool, accs := newTestAccountPool(t, "a")
	var requests atomic.Int32
	setCoreControlPlane(t, func(r *http.Request) (*http.Response, error) {
		requests.Add(1)
		return coreResponse(r, http.StatusOK, `{"token":"`+accountJWT("a")+`"}`, quotaHeader(3)), nil
	})
	_, pass, err := pool.WakePass(context.Background(), "https://guardian.invalid")
	if err != nil {
		t.Fatal(err)
	}
	short := *pass
	short.Claims.Exp = short.NotBefore().Add(wakePassMinLeft).Unix() - 1
	pool.keepPass(accs["a"].ID, "https://guardian.invalid", &short)
	if _, _, err := pool.WakePass(context.Background(), "https://guardian.invalid"); err != nil || requests.Load() != 2 {
		t.Fatalf("requests = %d err = %v, want a new pass", requests.Load(), err)
	}
}
