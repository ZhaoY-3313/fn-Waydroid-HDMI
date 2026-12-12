#!/bin/bash
# 一次性体检：显示 / 输入 / 音频 / Waydroid 状态。
#   docker exec waydroid-hdmi kiosk-status.sh
set -uo pipefail

export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/kiosk}
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}

card=$(/usr/local/sbin/display-detect.sh --card 2>/dev/null) || card=${DRM_CARD:-card0}

echo "== display =="
/usr/local/sbin/display-detect.sh 2>/dev/null || true
for f in /sys/class/drm/"$card"-*/status; do
  [ -e "$f" ] || continue
  printf '  %-24s %s\n' "${f%/status}" "$(cat "$f")"
done

echo
echo "== input (INPUT_MODE=${INPUT_MODE:-auto}) =="
devs=$(libinput list-devices 2>/dev/null | awk '
  /^Device:/ {dev=$0}
  /^Kernel:/ {printf "  %-46s %s\n", substr(dev,10), $2}
')
if [ -n "$devs" ]; then
  printf '%s\n' "$devs"
else
  echo "  (没有任何输入设备 —— 2.4G 接收器换个 USB 口，蓝牙遥控器先在宿主机 bluetoothctl 里 trust)"
fi

echo
echo "== audio sinks =="
wpctl status 2>/dev/null | sed -n '/Sinks:/,/Sources:/p' | head -n 12

echo
echo "== kernel =="
echo -n "  binder:        "; [ -e /dev/binder ] && echo "ok" || echo "缺失（宿主内核没有 binder_linux）"
echo -n "  xfrm (netd):   "; [ -e /proc/net/xfrm_stat ] && echo "ok" || echo "未加载（Android 会无限重启）"
echo -n "  DRM card:      "; echo "$card"

echo
echo "== waydroid =="
waydroid status 2>/dev/null || echo "  (status unavailable)"
echo -n "  container daemon: "; pgrep -f "waydroid container start" >/dev/null && echo running || echo missing
echo -n "  compositor:       "; pgrep -x cage >/dev/null && echo running || echo missing
echo -n "  images:           "
if [ -s /usr/share/waydroid-extra/images/system.img ]; then
  du -sh /usr/share/waydroid-extra/images 2>/dev/null
else
  echo "not imported"
fi

echo
echo "== android =="
echo -n "  boot_completed:   "; waydroid shell getprop sys.boot_completed 2>/dev/null | tr -d '\r\n'; echo
# 语言：system_locales 决定界面，persist.sys.locale 是开机兜底，两个都得对
echo -n "  locale (runtime): "; waydroid shell -- settings get system system_locales 2>/dev/null | tr -d '\r'
echo -n "  locale (prop):    "; waydroid shell -- getprop persist.sys.locale 2>/dev/null | tr -d '\r'
echo -n "  timezone:         "; waydroid shell -- getprop persist.sys.timezone 2>/dev/null | tr -d '\r'
