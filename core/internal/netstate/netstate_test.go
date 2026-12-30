package netstate

import "testing"

// The host's description of the network names it first (the phone), and
// a "no network" report names none.
func TestRouteIdentityPrefersTheHostsIdentity(t *testing.T) {
	t.Cleanup(func() { SetIdentity(""); reported.Store(0) })
	SetIdentity("wifi gw=192.168.1.1 dns=192.168.1.1")
	if got := RouteIdentity(); got != "wifi gw=192.168.1.1 dns=192.168.1.1" {
		t.Fatalf("identity %q", got)
	}
	Report(false)
	if got := RouteIdentity(); got != "" {
		t.Fatalf("no network, yet identity %q", got)
	}
	Report(true)
	SetIdentity("")
	if got, want := RouteIdentity(), func() string {
		if name, ok := Current(); ok && name != "" {
			return name
		}
		return addressIdentity()
	}(); got != want {
		t.Fatalf("without the host's identity: %q, want %q", got, want)
	}
}

// The address identity leaves out loopback: a computer with loopback alone
// is on no network.
func TestAddressIdentityLeavesOutLoopback(t *testing.T) {
	for _, part := range splitParts(addressIdentity()) {
		if part == "" {
			continue
		}
		if len(part) >= 3 && part[:3] == "lo=" {
			t.Fatalf("loopback in the identity: %q", part)
		}
	}
}

func splitParts(s string) []string {
	var out []string
	start := 0
	for i := 0; i <= len(s); i++ {
		if i == len(s) || s[i] == ';' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return out
}
