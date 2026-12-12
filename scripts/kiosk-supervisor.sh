#!/bin/bash
# Supervises everything the appliance needs:
#   system D-Bus + `waydroid container start` daemon (holds id.waydro.Container)
#   session D-Bus (Waydroid session manager registers id.waydro.Session)
#   PipeWire + WirePlumber + pipewire-pulse (Android audio -> HDMI/DP PCM)
#   watchers (audio sink / display mode)
#   cage on the DRM connector, running the Waydroid UI fullscreen
set -uo pipefail

STATE_DIR=${XDG_RUNTIME_DIR:-/run/kiosk}
export XDG_RUNTIME_DIR="$STATE_DIR"
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}
export PULSE_RUNTIME_PATH=${PULSE_RUNTIME_PATH:-$STATE_DIR/pulse}
export LIBSEAT_BACKEND=builtin
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=waydroid

LOG=/var/log/kiosk.log
mkdir -p "$STATE_DIR" "$PULSE_RUNTIME_PATH"
chmod 700 "$STATE_DIR"

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }

# ------------------------------------------------------------------- system bus
start_system_bus() {
  mkdir -p /run/dbus
  if [ ! -s /etc/machine-id ] && command -v dbus-uuidgen >/dev/null; then
    dbus-uuidgen --ensure=/etc/machine-id 2>/dev/null || true
  fi
  if [ -S /run/dbus/system_bus_socket ] && \
     dbus-send --system --dest=org.freedesktop.DBus --type=method_call \
       --print-reply / org.freedesktop.DBus.ListNames >/dev/null 2>&1; then
    return 0
  fi
  rm -f /run/dbus/system_bus_socket /run/dbus/pid
  dbus-daemon --system --fork --nopidfile >>"$LOG" 2>&1 || log "WARN: system bus failed"
}

# ------------------------------------------------------------------ session bus
start_session_bus() {
  if [ -S "$STATE_DIR/bus" ]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$STATE_DIR/bus"
    if dbus-send --session --dest=org.freedesktop.DBus --type=method_call \
         --print-reply / org.freedesktop.DBus.ListNames >/dev/null 2>&1; then
      return 0
    fi
    rm -f "$STATE_DIR/bus"
  fi
  dbus-daemon --session --fork --address="unix:path=$STATE_DIR/bus" \
              --print-pid > "$STATE_DIR/dbus.pid" 2>>"$LOG"
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$STATE_DIR/bus"
  log "session bus started"
}

# ------------------------------------------------------------------- container
ensure_container_daemon() {
  if pgrep -f "waydroid container start" >/dev/null 2>&1; then
    return 0
  fi
  log "starting waydroid container daemon"
  setsid waydroid container start >>"$LOG" 2>&1 &
  for _ in $(seq 1 40); do
    dbus-send --system --dest=org.freedesktop.DBus --type=method_call \
      --print-reply / org.freedesktop.DBus.GetNameOwner \
      string:id.waydro.Container >/dev/null 2>&1 && return 0
    sleep 0.5
  done
  log "WARN: id.waydro.Container did not appear on the system bus"
  return 1
}

# ----------------------------------------------------------------------- audio
ensure_audio() {
  if ! pgrep -x pipewire >/dev/null; then
    pipewire >>"$LOG" 2>&1 &
    for _ in $(seq 1 40); do [ -S "$STATE_DIR/pipewire-0" ] && break; sleep 0.25; done
    log "pipewire started"
  fi
  if ! pgrep -x wireplumber >/dev/null; then
    wireplumber >>"$LOG" 2>&1 &
    log "wireplumber started"
  fi
  if ! pgrep -x pipewire-pulse >/dev/null; then
    pipewire-pulse >>"$LOG" 2>&1 &
    for _ in $(seq 1 40); do [ -S "$PULSE_RUNTIME_PATH/native" ] && break; sleep 0.25; done
    log "pipewire-pulse started"
  fi
}

# ----------------------------------------------------------------------- state
has_images() {
  [ -s /usr/share/waydroid-extra/images/system.img ] && \
  [ -s /usr/share/waydroid-extra/images/vendor.img ]
}

is_initialized() {
  # Waydroid's own definition (cfg + rootfs) plus a real check that the images
  # it points at still exist, so a half-finished init cannot loop forever.
  [ -f /var/lib/waydroid/waydroid.cfg ] || return 1
  [ -d /var/lib/waydroid/rootfs ] || return 1
  local images
  images=$(awk -F'=' '/^[[:space:]]*images_path[[:space:]]*=/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit}' /var/lib/waydroid/waydroid.cfg)
  [ -n "$images" ] || images=/var/lib/waydroid/images
  [ -s "$images/system.img" ] && [ -s "$images/vendor.img" ]
}

init_waydroid() {
  log "first boot: initializing Waydroid from local images"
  if waydroid init -f -i /usr/share/waydroid-extra/images -s "${SYSTEM_TYPE:-GAPPS}" >>"$LOG" 2>&1; then
    /usr/local/sbin/display-detect.sh --apply-props >>"$LOG" 2>&1 || true
    log "Waydroid init finished"
    return 0
  fi
  log "ERROR: Waydroid init failed, see $LOG"
  return 1
}

# -------------------------------------------------------------------- shutdown
cleanup() {
  log "SIGTERM received, fast shutdown"
  # 退出路径必须够快：`waydroid session stop` 在会话忙的时候会卡十几秒甚至更久，
  # 一旦超过 stop_grace_period 就被 docker SIGKILL，而 SIGKILL 会重新触发
  # restart: unless-stopped，让下一次 `docker compose up` 卡死在 recreate 阶段。
  timeout 6 waydroid session stop >/dev/null 2>&1 || true
  pkill -TERM -f "waydroid show-full-ui" 2>/dev/null || true
  pkill -TERM -f "waydroid session start" 2>/dev/null || true
  pkill -TERM -f "waydroid container start" 2>/dev/null || true
  pkill -TERM -x pipewire-pulse 2>/dev/null || true
  pkill -TERM -x wireplumber 2>/dev/null || true
  pkill -TERM -x pipewire 2>/dev/null || true
  sleep 1
  pkill -KILL -f "waydroid " 2>/dev/null || true
  log "shutdown done"
  exit 0
}
trap cleanup TERM INT

# bash 在「等待前台子进程」期间不会立即执行 trap —— 如果 cage 直接前台跑，
# SIGTERM 要等 cage/Android 自己退出才会被处理，30 秒 grace 一过就被 SIGKILL，
# 然后 restart 策略把容器重新拉起，把正在 recreate 的 compose 卡死。
# 所以 cage 一律后台起、再用可被打断的 `wait` 等它。
run_cage() { # $@ = cage 之后的全部参数
  local pid rc
  rm -f "$STATE_DIR"/wayland-*
  env -u WAYLAND_DISPLAY \
      WLR_BACKENDS=drm \
      WLR_DRM_DEVICES=/dev/dri/"${DRM_CARD:-card0}" \
      cage -- "$@" >>"$LOG" 2>&1 &
  pid=$!
  wait "$pid"
  rc=$?
  return "$rc"
}

start_system_bus
start_session_bus
ensure_audio

/usr/local/sbin/audio-watch.sh >>"$LOG" 2>&1 &
/usr/local/sbin/display-watch.sh >>"$LOG" 2>&1 &
/usr/local/sbin/net-watch.sh >>"$LOG" 2>&1 &
log "watchers started (hdmi audio + display mode + android NAT/route)"

log "appliance stack up: only Waydroid, compositor=cage, output=DRM"

while :; do
  # 每轮重新探测：换机器、换显卡、电视换口之后 cardN 都可能变。
  card=$(/usr/local/sbin/display-detect.sh --card 2>/dev/null) || card=""
  [ -n "$card" ] && export DRM_CARD="$card"
  /usr/local/sbin/display-detect.sh >>"$LOG" 2>&1 || true
  ensure_audio

  # 宿主内核没有 binder（模块没编进去也没加载成功）时，Waydroid 起不来，
  # 直接上提示屏，别让用户对着黑屏猜。
  if [ ! -e /dev/binder ] && [ ! -e /dev/binderfs/binder ]; then
    log "ERROR: 宿主内核没有 binder 支持，Waydroid 无法启动"
    CLIENT=/usr/local/sbin/kiosk-message.sh
    log "launching cage -> $CLIENT (no binder)"
    run_cage "$CLIENT" --binder "内核里没有 binder_linux / binderfs，Android 无法运行。"
    log "cage exited (rc=$?)"
    sleep 10
    continue
  fi

  if is_initialized; then
    ensure_container_daemon || true
    CLIENT=/usr/local/sbin/waydroid-ui.sh
  elif has_images; then
    if init_waydroid; then
      ensure_container_daemon || true
      CLIENT=/usr/local/sbin/waydroid-ui.sh
    else
      CLIENT=/usr/local/sbin/kiosk-message.sh
    fi
  else
    CLIENT=/usr/local/sbin/kiosk-message.sh
  fi

  log "launching cage -> $CLIENT"
  # WAYLAND_DISPLAY 必须在 cage 的父进程里不存在，否则 wlroots 会选 Wayland
  # 后端而不是 DRM/KMS；cage 自己会创建 wayland-0 再传给子进程。
  run_cage "$CLIENT"
  log "cage exited (rc=$?)"
  sleep 3
done
