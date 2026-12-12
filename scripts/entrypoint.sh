#!/bin/bash
# PID 1 of the appliance container.
#
# 目标：在「另一台电脑」上也能直接 docker compose up -d 起来，所以凡是之前
# 需要手工做的事，全部放到这里自动完成：
#   1. 加载内核模块（binder_linux / fuse / xfrm_* / cls_bpf / dummy）
#   2. 挂 binderfs，并补齐 /dev/fuse、/dev/uhid、/dev/net/tun、/dev/loop*
#   3. 记录自动探测到的 DRM 卡号，交给 supervisor 用
# 然后交给 kiosk-supervisor.sh。
set -uo pipefail

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/kiosk}
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}
export PULSE_RUNTIME_PATH=${PULSE_RUNTIME_PATH:-$XDG_RUNTIME_DIR/pulse}
export LIBSEAT_BACKEND=${LIBSEAT_BACKEND:-builtin}
export XDG_SESSION_TYPE=wayland

log() { printf '[entry %s] %s\n' "$(date '+%F %T')" "$*"; }

# --------------------------------------------------------------- kernel modules
# Android 的 netd 依赖 XFRM，Waydroid 的 LXC 依赖 binder，Android 存储依赖 fuse。
# 之前是在宿主机上手动 modprobe 的，换台机器就会复现「ATV 无限重启 / 黑屏」。
# 这里通过只读挂进来的 /lib/modules + 宿主内核版本自动加载。
prepare_modules() {
  local kmod_dir="/lib/modules/$(uname -r)"
  if [ ! -d "$kmod_dir" ]; then
    log "no $kmod_dir (host modules not mounted or built-in kernel), skipping modprobe"
  elif ! command -v modprobe >/dev/null 2>&1; then
    log "WARN: modprobe not available"
  else
    local m
    for m in binder_linux fuse xfrm_user xfrm_interface xfrm_ipcomp cls_bpf dummy; do
      modprobe -q "$m" 2>/dev/null || true
    done
  fi

  # 不按「模块有没有加载」判断，按「能力有没有」判断：
  # 很多内核把这些编进去了，modprobe 必然失败但功能是好的。
  local missing=""
  grep -qw binder /proc/filesystems 2>/dev/null || missing="$missing binderfs"
  grep -qw fuse   /proc/filesystems 2>/dev/null || missing="$missing fuse"
  [ -e /proc/net/xfrm_stat ] || missing="$missing xfrm"
  if [ -n "$missing" ]; then
    log "WARN: 内核能力缺失:$missing （binder 缺失 Waydroid 起不来；xfrm 缺失 Android netd 会重启循环）"
  else
    log "kernel capabilities ok (binderfs fuse xfrm)"
  fi
}

# ------------------------------------------------------------------ binderfs
prepare_binder() {
  mkdir -p /dev/binderfs
  if ! mountpoint -q /dev/binderfs 2>/dev/null; then
    if mount -t binder binder /dev/binderfs 2>/dev/null; then
      log "binderfs mounted on /dev/binderfs"
    else
      log "WARN: binderfs mount failed; relying on existing /dev/binder nodes"
    fi
  fi
  for node in binder hwbinder vndbinder; do
    if [ -e "/dev/binderfs/$node" ] && [ ! -e "/dev/$node" ]; then
      ln -sfn "/dev/binderfs/$node" "/dev/$node"
    fi
  done
  if [ -e /dev/binder ]; then
    log "binder nodes ready"
  else
    log "ERROR: /dev/binder missing — 宿主内核没有 binder 支持，Waydroid 无法启动"
  fi
}

# --------------------------------------------------------------- device nodes
# compose 里不再写死 devices:（宿主机缺某个节点会让 compose 直接报错退出），
# privileged 下自己 mknod 更稳：缺哪个补哪个，已经存在的绝不覆盖。
mknod_if_absent() { # $1 path, $2 type, $3 major, $4 minor, $5 mode
  local p=$1
  [ -e "$p" ] && return 0
  mkdir -p "$(dirname "$p")" 2>/dev/null || true
  mknod "$p" "$2" "$3" "$4" 2>/dev/null || return 0
  chmod "${5:-0666}" "$p" 2>/dev/null || true
}

prepare_dev_nodes() {
  mkdir -p /dev/net /dev/dri /dev/input /dev/snd
  mknod_if_absent /dev/fuse         c 10 229 0666
  mknod_if_absent /dev/uhid         c 10 239 0666
  mknod_if_absent /dev/net/tun      c 10 200 0666
  mknod_if_absent /dev/loop-control c 10 237 0660
  local i
  for i in $(seq 0 15); do
    mknod_if_absent "/dev/loop$i" b 7 "$i" 0660
  done
  log "device nodes ready (fuse/uhid/tun/loop)"
}

prepare_runtime_dir() {
  mkdir -p "$XDG_RUNTIME_DIR" "$PULSE_RUNTIME_PATH" /run/kiosk /var/log
  chmod 700 "$XDG_RUNTIME_DIR"
}

# ------------------------------------------------------------------ DRM card
# 换一台机器 GPU 可能是 card1，写死 card0 就会黑屏。这里探测一次写进 env 文件，
# supervisor 每轮也会再探测（电视换口/换线时卡号仍可能变）。
resolve_card() {
  local card
  card=$(/usr/local/sbin/display-detect.sh --card 2>/dev/null) || card=""
  [ -n "$card" ] || card=${DRM_CARD:-card0}
  export DRM_CARD="$card"
  printf 'DRM_CARD=%s\n' "$card" > "$XDG_RUNTIME_DIR/drm.env"
  log "DRM card = $card (INPUT_MODE=${INPUT_MODE:-auto})"
}

prepare_modules
prepare_binder
prepare_dev_nodes
prepare_runtime_dir
resolve_card

if [ -d /dev/input ]; then
  log "input devices visible: $(ls /dev/input/event* 2>/dev/null | wc -l) evdev node(s)"
fi

log "starting kiosk supervisor (runtime dir $XDG_RUNTIME_DIR, wayland $WAYLAND_DISPLAY)"
exec /usr/local/sbin/kiosk-supervisor.sh
