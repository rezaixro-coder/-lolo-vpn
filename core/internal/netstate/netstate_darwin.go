package netstate

// On macOS the route table is not read; the networks are named by the
// global addresses of the interfaces that are up (addressIdentity), which
// change from one Wi-Fi to another, to Ethernet, or to a phone's hotspot,
// so the program notices the change and reconnects at once.

// connected reports whether an interface has a global address; true when
// the interfaces cannot be read.
func connected() bool {
	name, ok := current()
	return !ok || name != ""
}

func current() (string, bool) { return addressIdentity(), true }
