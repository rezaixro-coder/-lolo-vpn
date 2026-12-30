package tunservice

import (
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/tunapi"
	"github.com/rezaixro-coder/-lolo-vpn/core/internal/tunstack"
)

// killSwitchHarness is a harness whose kill switch is a fake: started holds
// each one started, failing makes it fail, and opened the device configs.
func killSwitchHarness(t *testing.T, failing bool) (*harness, chan *fakeFilters, chan tunstack.Config) {
	t.Helper()
	h := newHarness(t, Config{})
	started := make(chan *fakeFilters, 4)
	h.s.startKillSwitch = func(index uint32, programs []string) (io.Closer, error) {
		if failing {
			return nil, errors.New("no filtering engine")
		}
		f := &fakeFilters{index: index, programs: programs}
		started <- f
		return f, nil
	}
	opened := make(chan tunstack.Config, 4)
	open := h.s.openDevice
	h.s.openDevice = func(c tunstack.Config) (device, error) {
		opened <- c
		return open(c)
	}
	return h, started, opened
}

// Asked for (tun.kill_switch), the kill switch starts with the routes, for
// the adapter and the service's and the core's programs, the device gets
// it (Linux's strict route), and it goes last when the TUN closes.
func TestKillSwitchHoldsWhileTheTUNRuns(t *testing.T) {
	h, started, opened := killSwitchHarness(t, false)
	c := h.dial(t)
	hello(t, c)
	open := openMessage
	open.KillSwitch = true
	if reply := roundTrip(t, c, open); reply.Type != tunapi.TypeOpened {
		t.Fatalf("open: %+v", reply)
	}
	if cfg := <-opened; !cfg.KillSwitch {
		t.Fatal("the device was not told of the kill switch")
	}
	if reply := roundTrip(t, c, tunapi.Message{Type: tunapi.TypeRoute}); reply.Type != tunapi.TypeRouted {
		t.Fatalf("route: %+v", reply)
	}
	filters := <-h.filters
	ks := <-started
	if ks.index != 42 || len(ks.programs) != 2 || !strings.HasSuffix(ks.programs[1], "lolo-vpn-core.exe") {
		t.Fatalf("kill switch %+v", ks)
	}
	roundTrip(t, c, tunapi.Message{Type: tunapi.TypeClose})
	if !filters.closed || !ks.closed {
		t.Fatal("closing left the filters or the kill switch")
	}
}

// Not asked for, there is none.
func TestNoKillSwitchUnlessAsked(t *testing.T) {
	h, started, opened := killSwitchHarness(t, false)
	c := h.dial(t)
	hello(t, c)
	roundTrip(t, c, openMessage)
	if cfg := <-opened; cfg.KillSwitch {
		t.Fatal("the device got a kill switch nobody asked for")
	}
	roundTrip(t, c, tunapi.Message{Type: tunapi.TypeRoute})
	<-h.filters
	select {
	case <-started:
		t.Fatal("a kill switch started without the setting")
	default:
	}
}

// A kill switch that cannot be set leaves the TUN running.
func TestAFailedKillSwitchLeavesTheTUNRunning(t *testing.T) {
	h, _, _ := killSwitchHarness(t, true)
	c := h.dial(t)
	hello(t, c)
	open := openMessage
	open.KillSwitch = true
	roundTrip(t, c, open)
	if reply := roundTrip(t, c, tunapi.Message{Type: tunapi.TypeRoute}); reply.Type != tunapi.TypeRouted {
		t.Fatalf("route: %+v", reply)
	}
}
