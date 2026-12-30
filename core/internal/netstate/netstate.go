// Package netstate tells whether the computer is connected to a network:
// an adapter that is up and has a default gateway (Windows) or a default
// route (Linux). It sends nothing; a network without internet access, or
// behind a captive portal, counts as connected.
package netstate

import (
	"net"
	"slices"
	"strings"
	"sync/atomic"
)

// reported is the state the host reported (Report): 0 none, 1 connected,
// 2 not connected.
var reported atomic.Int32

// label names the network by what is known of it beyond this device, its
// operator (SetLabel), which a mobile network keeps while its local
// addresses change, and which Android does not let apps read otherwise.
var label atomic.Pointer[string]

// SetLabel names the network until it changes ("" forgets the name).
func SetLabel(name string) { label.Store(&name) }

// Label is the network's name set by SetLabel; "" for none.
func Label() string {
	if p := label.Load(); p != nil {
		return *p
	}
	return ""
}

// Report sets the network state from the host, which knows it better: on
// Android apps may not read the route table, so the app reports what
// Android's connectivity service says. It forgets the network's Label: a
// report is a change.
func Report(connected bool) {
	SetLabel("")
	if connected {
		reported.Store(1)
	} else {
		reported.Store(2)
	}
}

// ReportedDown reports whether the host said no network is connected (the
// phone: no Wi-Fi and no mobile data). Only a report counts: the system
// is not asked.
func ReportedDown() bool { return reported.Load() == 2 }

// Connected reports whether a network is connected: as reported, else
// read from the system. When the state cannot be read, and on other
// platforms, it reports true, so a failed check never holds the program
// back.
func Connected() bool {
	switch reported.Load() {
	case 1:
		return true
	case 2:
		return false
	}
	return connected()
}

// Current names the networks this computer is connected to (their
// interfaces, addresses, and gateways), "" for none, so a change can be
// noticed by comparing two readings; ok is false where it cannot be read
// (Android; macOS names them by their addresses alone). It sends nothing.
func Current() (name string, ok bool) { return current() }

// host is the network as the host describes it (SetIdentity).
var host atomic.Pointer[string]

// SetIdentity names the network as the host knows it, where the program
// cannot read it itself: the phone app gives what Android says of its
// network (the operator of mobile data, the gateway and DNS servers of a
// Wi-Fi), so what is remembered per network (the transport, the WARP
// check, the Guardian route) is found again on the next connection to it.
// "" forgets it.
func SetIdentity(id string) { host.Store(&id) }

// Identity is the name SetIdentity gave; "" for none.
func Identity() string {
	if p := host.Load(); p != nil {
		return *p
	}
	return ""
}

// RouteIdentity names the network: as the host described it (SetIdentity),
// else by its default routes when they can be read, else by the local
// addresses. Tunnel and link-local addresses do not identify the
// underlying network. An empty result gives the caller no basis for
// reusing a route.
func RouteIdentity() string {
	if ReportedDown() {
		return ""
	}
	if id := Identity(); id != "" {
		return id
	}
	if name, ok := Current(); ok && name != "" {
		return name
	}
	return addressIdentity()
}

// addressIdentity names the networks by the global addresses of the
// interfaces that are up, leaving out loopback and tunnels (point to
// point: a VPN's, this program's TUN on macOS); "" when there are none or
// they cannot be read.
func addressIdentity() string {
	interfaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	var parts []string
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		addresses, _ := iface.Addrs()
		for _, address := range addresses {
			ip, _, _ := net.ParseCIDR(address.String())
			if ip.IsGlobalUnicast() {
				parts = append(parts, iface.Name+"="+ip.String())
			}
		}
	}
	slices.Sort(parts)
	return strings.Join(parts, ";")
}
