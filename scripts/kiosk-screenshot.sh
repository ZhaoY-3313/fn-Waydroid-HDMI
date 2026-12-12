#!/bin/bash
# 截一张电视当前画面（用于远程确认）。
# 输出目录固定挂在 /screenshots（compose 把宿主 ./screenshots 挂到这里），
# 不要放进 /var/lib/waydroid 下面，那个目录已经被 data 卷占住了。
set -uo pipefail

export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/kiosk}
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}

out_dir=${SCREENSHOT_DIR:-/screenshots}
mkdir -p "$out_dir" 2>/dev/null || out_dir=/var/lib/waydroid/screenshots
mkdir -p "$out_dir"
out="$out_dir/$(date +%Y%m%d-%H%M%S).png"

if grim "$out" 2>/dev/null; then
  echo "$out"
else
  echo "grim failed: is cage running? (${WAYLAND_DISPLAY} in ${XDG_RUNTIME_DIR})" >&2
  exit 1
fi
