package tunservice

import (
	"io"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/wfp"
)

// startFilters keeps DNS (and, for an adapter without IPv6, IPv6) inside
// the adapter, for every program but these.
func startFilters(index uint32, programs []string, blockIPv6 bool) (io.Closer, error) {
	return wfp.Start(wfp.Rules{Interface: index, Programs: programs, BlockIPv6: blockIPv6})
}

// startKillSwitch blocks every connection outside the adapter but these
// programs', loopback's, DHCP's, and the local network's (tun.kill_switch).
func startKillSwitch(index uint32, programs []string) (io.Closer, error) {
	return wfp.StartKillSwitch(wfp.KillSwitchRules{Interface: index, Programs: programs})
}
