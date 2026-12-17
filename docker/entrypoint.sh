#!/bin/sh
# Starts the core. The data folder is the volume /var/lib/lolo-vpn.
# The first start opens the panel and the proxy to the network
# (lolo-vpn-core -setup-server) and prints the logins.
set -eu

data=/var/lib/lolo-vpn
mkdir -p "$data"
if [ ! -f "$data/config.json" ]; then
  lolo-vpn-core -data-dir "$data" -setup-server=-
fi
exec lolo-vpn-core -plain -data-dir "$data"
