#!/bin/bash
# Keeps Waydroid's NAT and Android's default route in place.
#
# Why this exists: the LXC hook (waydroid-net.sh) installs the bridge and the
# dnsmasq DHCP server, but on this setup Android ends up with a 192.168.240.x
# address and no default route, and no MASQUERADE rule is left behind — so the
# container reports "no internet" even though the bridge is up.
set -uo pipefail

BRIDGE=waydroid0
SUBNET=192.168.240.0/24
GATEWAY=192.168.240.1
log() { printf '[net %s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

ensure_nat() {
  iptables -t nat -C POSTROUTING -s "$SUBNET" -j MASQUERADE 2>/dev/null && return 0
  iptables -t nat -A POSTROUTING -s "$SUBNET" -j MASQUERADE 2>/dev/null \
    && log "added MASQUERADE for $SUBNET"
}

android_ready() {
  waydroid status 2>/dev/null | grep -q '^Session:[[:space:]]*RUNNING' || return 1
  ip link show "$BRIDGE" >/dev/null 2>&1
}

ensure_route() {
  local routes
  routes=$(timeout 8 waydroid shell ip route 2>/dev/null) || return 1
  [ -n "$routes" ] || return 1
  case "$routes" in
    *"default via"*) return 0 ;;
  esac
  timeout 8 waydroid shell ip route replace default via "$GATEWAY" dev eth0 >/dev/null 2>&1 \
    && log "added Android default route via $GATEWAY"
}

ensure_nat
while :; do
  ensure_nat
  android_ready && ensure_route
  sleep 15
done
