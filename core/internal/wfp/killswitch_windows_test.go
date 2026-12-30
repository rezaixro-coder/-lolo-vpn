//go:build amd64 || arm64

package wfp

import (
	"net/netip"
	"testing"
	"unsafe"

	"golang.org/x/sys/windows"
)

// The address structures are laid out as in fwptypes.h.
func TestAddressStructuresAreLaidOutAsInC(t *testing.T) {
	if got := unsafe.Sizeof(fwpV4AddrAndMask{}); got != 8 {
		t.Errorf("FWP_V4_ADDR_AND_MASK: %d, want 8", got)
	}
	if got := unsafe.Sizeof(fwpV6AddrAndMask{}); got != 17 {
		t.Errorf("FWP_V6_ADDR_AND_MASK: %d, want 17", got)
	}
}

// IPv4 networks go to the engine in host byte order.
func TestV4AddrAndMask(t *testing.T) {
	for _, c := range []struct {
		prefix     string
		addr, mask uint32
	}{
		{"192.168.0.0/16", 0xc0a80000, 0xffff0000},
		{"172.16.0.0/12", 0xac100000, 0xfff00000},
		{"255.255.255.255/32", 0xffffffff, 0xffffffff},
		{"0.0.0.0/0", 0, 0},
	} {
		v := v4AddrAndMask(netip.MustParsePrefix(c.prefix))
		if v.addr != c.addr || v.mask != c.mask {
			t.Errorf("%s: %08x/%08x, want %08x/%08x", c.prefix, v.addr, v.mask, c.addr, c.mask)
		}
	}
}

// Without administrator rights the engine refuses the kill switch too.
func TestKillSwitchNeedsAdministratorRights(t *testing.T) {
	if windows.GetCurrentProcessToken().IsElevated() {
		t.Skip("running as an administrator")
	}
	s, err := StartKillSwitch(KillSwitchRules{Interface: 1})
	if err == nil {
		s.Close()
		t.Fatal("the kill switch was added without administrator rights")
	}
}
