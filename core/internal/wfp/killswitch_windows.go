package wfp

import (
	"net/netip"
	"runtime"
	"unsafe"

	"golang.org/x/sys/windows"
)

// KillSwitchRules is what StartKillSwitch enforces: while the TUN runs,
// nothing leaves the computer outside its adapter but Programs (the TUN
// service and the core, which carry the VPN itself), loopback, DHCP, and
// the local network (printers, file sharing; DNS to the router stays
// blocked by Start's filters).
type KillSwitchRules struct {
	Interface uint32
	Programs  []string
}

// The kill switch's filters, in a sublayer below Start's: a block here does
// not override the TUN's own permits there, and Start's DNS block still
// holds for the local network.
const (
	killSwitchSublayer = 0xfffe
	weightKSPrograms   = 15
	weightKSLoopback   = 14
	weightKSInterface  = 13
	weightKSDHCP       = 12
	weightKSLocal      = 11
	weightKSBlockAll   = 1
)

// localNetworks are the local network's addresses the kill switch lets
// through.
var localNetworks = []netip.Prefix{
	netip.MustParsePrefix("10.0.0.0/8"),
	netip.MustParsePrefix("172.16.0.0/12"),
	netip.MustParsePrefix("192.168.0.0/16"),
	netip.MustParsePrefix("169.254.0.0/16"),
	netip.MustParsePrefix("224.0.0.0/4"),
	netip.MustParsePrefix("255.255.255.255/32"),
	netip.MustParsePrefix("fe80::/10"),
	netip.MustParsePrefix("fc00::/7"),
	netip.MustParsePrefix("ff00::/8"),
}

// StartKillSwitch adds the kill switch's filters in a session of their own,
// so a failure leaves the TUN's DNS filters in place. Windows removes them
// when the session closes, also when the service exits or crashes.
func StartKillSwitch(r KillSwitchRules) (*Session, error) {
	return start(func(engine windows.Handle) error { return addKillSwitchFilters(engine, r) })
}

func addKillSwitchFilters(engine windows.Handle, r KillSwitchRules) error {
	l, err := addSublayer(engine, "Nothing outside the TUN adapter (kill switch)", killSwitchSublayer)
	if err != nil {
		return err
	}
	if err := l.permitPrograms(r.Programs, weightKSPrograms); err != nil {
		return err
	}
	if err := l.permitLoopbackAndAdapter(r.Interface, weightKSLoopback, weightKSInterface); err != nil {
		return err
	}
	for _, dhcp := range []struct {
		layer windows.GUID
		port  uintptr
		what  string
	}{{fwpmLayerALEAuthConnectV4, 67, "permit DHCP"}, {fwpmLayerALEAuthConnectV6, 547, "permit DHCPv6"}} {
		if err := l.addTo([]windows.GUID{dhcp.layer}, dhcp.what, weightKSDHCP, fwpActionPermit, 0, []fwpmFilterCondition0{{
			fieldKey:       fwpmConditionIPRemotePort,
			matchType:      fwpMatchEqual,
			conditionValue: fwpValue0{typ: fwpUint16, value: dhcp.port},
		}}); err != nil {
			return err
		}
	}
	for _, p := range localNetworks {
		if err := l.permitRemote(p, weightKSLocal); err != nil {
			return err
		}
	}
	return l.addTo(bothConnectLayers, "block everything outside the TUN adapter (kill switch)", weightKSBlockAll, fwpActionBlock, 0, nil)
}

// permitRemote permits connections to the addresses of p.
func (l *sublayer) permitRemote(p netip.Prefix, weight uint8) error {
	what := "permit the local network " + p.String()
	if p.Addr().Is4() {
		v := v4AddrAndMask(p)
		err := l.addTo([]windows.GUID{fwpmLayerALEAuthConnectV4}, what, weight, fwpActionPermit, 0, []fwpmFilterCondition0{{
			fieldKey:       fwpmConditionIPRemoteAddress,
			matchType:      fwpMatchEqual,
			conditionValue: fwpValue0{typ: fwpV4AddrMask, value: uintptr(unsafe.Pointer(v))},
		}})
		runtime.KeepAlive(v)
		return err
	}
	v := &fwpV6AddrAndMask{addr: p.Addr().As16(), prefixLength: uint8(p.Bits())}
	err := l.addTo([]windows.GUID{fwpmLayerALEAuthConnectV6}, what, weight, fwpActionPermit, 0, []fwpmFilterCondition0{{
		fieldKey:       fwpmConditionIPRemoteAddress,
		matchType:      fwpMatchEqual,
		conditionValue: fwpValue0{typ: fwpV6AddrMask, value: uintptr(unsafe.Pointer(v))},
	}})
	runtime.KeepAlive(v)
	return err
}

// v4AddrAndMask is p as the engine takes an IPv4 network.
func v4AddrAndMask(p netip.Prefix) *fwpV4AddrAndMask {
	a := p.Addr().As4()
	v := &fwpV4AddrAndMask{addr: uint32(a[0])<<24 | uint32(a[1])<<16 | uint32(a[2])<<8 | uint32(a[3])}
	if p.Bits() > 0 {
		v.mask = ^uint32(0) << (32 - p.Bits())
	}
	return v
}

// FWP_V4_ADDR_AND_MASK and FWP_V6_ADDR_AND_MASK (fwptypes.h); the IPv4
// address and mask in host byte order.
type fwpV4AddrAndMask struct {
	addr, mask uint32
}

type fwpV6AddrAndMask struct {
	addr         [16]byte
	prefixLength uint8
}

const (
	fwpV4AddrMask = 0x100
	fwpV6AddrMask = 0x101
)

// FWPM_CONDITION_IP_REMOTE_ADDRESS.
var fwpmConditionIPRemoteAddress = windows.GUID{Data1: 0xb235ae9a, Data2: 0x1d64, Data3: 0x49b8, Data4: [8]byte{0xa4, 0x4c, 0x5f, 0xf3, 0xd9, 0x09, 0x50, 0x45}}
