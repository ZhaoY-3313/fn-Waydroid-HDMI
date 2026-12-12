#!/bin/bash
# Watches the HDMI connector/mode. When the TV is re-plugged, powered on with a
# different mode, or the cable moves to another HDMI input, restart Android so
# it re-reads persist.waydroid.width/height.
set -uo pipefail

log() { printf '[display %s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

prev=""
while :; do
  current=$(/usr/local/sbin/display-detect.sh --signature 2>/dev/null || echo unknown)
  if [ -n "$prev" ] && [ "$current" != "$prev" ]; then
    log "changed: $prev -> $current, restarting Waydroid session"
    /usr/local/sbin/display-detect.sh --apply-props >/dev/null 2>&1 || true
    waydroid session stop >/dev/null 2>&1 || true
    pkill -f "waydroid show-full-ui" 2>/dev/null || true
  fi
  prev=$current
  sleep 5
done
