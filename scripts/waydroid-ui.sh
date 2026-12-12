#!/bin/bash
# Runs inside cage: starts the Waydroid session and shows Android fullscreen.
# When this process exits, cage exits, and the supervisor restarts the stack.
set -uo pipefail

export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/kiosk}
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}
export PULSE_RUNTIME_PATH=${PULSE_RUNTIME_PATH:-$XDG_RUNTIME_DIR/pulse}

log() { printf '[ui %s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

session_running() {
  waydroid status 2>/dev/null | grep -q '^Session:[[:space:]]*RUNNING'
}

start_session() {
  # `waydroid session start` is a long-lived session manager: it never returns.
  # It has to run in the background, we only wait until the session reports RUNNING.
  session_running && return 0

  for attempt in 1 2 3; do
    waydroid session start >/dev/null 2>&1 &
    for _ in $(seq 1 90); do
      session_running && return 0
      sleep 1
    done
    log "session not running yet (attempt $attempt)"
    waydroid session stop >/dev/null 2>&1 || true
    sleep 2
  done
  return 1
}

if ! start_session; then
  log "ERROR: Waydroid session did not start; showing console"
  exec /usr/local/sbin/kiosk-message.sh --error "Waydroid 会话启动失败，日志: /var/log/kiosk.log"
fi

log "session running, showing Android UI"

# Android TV's setup wizard insists on pairing a Bluetooth remote, but a 2.4G
# dongle is plain USB HID and will never show up in that scan. Upstream ATV
# documents this switch; keep it idempotent so a re-init cannot lose it.
BASE_PROP=/var/lib/waydroid/waydroid_base.prop
if [ -f "$BASE_PROP" ] && ! grep -q 'atv.setup.bt_remote_pairing' "$BASE_PROP"; then
  echo 'atv.setup.bt_remote_pairing=false' >> "$BASE_PROP"
  log "disabled ATV bluetooth remote pairing step"
fi

# 系统语言：镜像的 ro.product.locale 是 en-US，新装出来是英文，得手动去设置里切。
# 这里把它锚到 ANDROID_LOCALE（默认简体中文）。
#
# 实测（Android 16 / LineageOS ATV）两个地方都要写，缺一不可：
#   * settings system_locales —— 运行时真正生效的那个（LocaleManager 读它）；
#   * persist.sys.locale      —— 开机时 framework 的兜底，也要跟上。
# 只写 persist.sys.locale 的话，属性变了但界面仍是英文（踩过）。
# 而且 SettingsProvider 是异步落盘的，写完立刻停会话会把设置丢掉，所以等 3 秒 + sync。
#
# 返回 0 = 已经是对的 / 不需要动；返回 1 = 写好了，需要调用方重启一次会话。
ensure_locale() {
  local want="${ANDROID_LOCALE:-zh-Hans-CN}"
  local cur_sys cur_prop
  if [ -z "$want" ]; then
    log "ANDROID_LOCALE 为空，保持镜像默认语言"
    return 0
  fi

  cur_sys=$(waydroid shell -- settings get system system_locales 2>/dev/null | tr -d '\r\n')
  cur_prop=$(waydroid shell -- getprop persist.sys.locale 2>/dev/null | tr -d '\r\n')
  if [ "$cur_sys" = "$want" ] && [ "$cur_prop" = "$want" ]; then
    return 0
  fi

  waydroid shell -- settings put system system_locales "$want" >/dev/null 2>&1
  waydroid shell -- setprop persist.sys.locale "$want" >/dev/null 2>&1
  waydroid shell -- setprop persist.sys.language "${want%%-*}" >/dev/null 2>&1
  waydroid shell -- setprop persist.sys.country "${want##*-}" >/dev/null 2>&1
  sleep 3   # 等 SettingsProvider 落盘，否则停会话时会被丢掉
  sync
  log "系统语言 '${cur_sys:-未设置}' → ${want}，需要重启一次会话才能生效"
  return 1
}

# One-shot Android fixups once the framework is up. Done in the background so the
# TV picture appears immediately.
android_fixups() {
  for _ in $(seq 1 150); do
    [ "$(waydroid shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 2
  done

  # Google's captive-portal probe (connectivitycheck.gstatic.com) is unreachable
  # in mainland China, so Android marks the working ethernet link as "no internet"
  # and the ATV setup wizard refuses to continue. Turn the probe off.
  waydroid shell settings put global captive_portal_mode 0 >/dev/null 2>&1
  waydroid shell settings put global captive_portal_http_url \
    http://connect.rom.miui.com/generate_204 >/dev/null 2>&1
  waydroid shell settings put global captive_portal_https_url \
    https://connect.rom.miui.com/generate_204 >/dev/null 2>&1

  # Android defaults to UTC; keep the TV clock on local time.
  waydroid shell settings put global auto_time_zone 0 >/dev/null 2>&1
  waydroid shell setprop persist.sys.timezone "${ANDROID_TZ:-Asia/Shanghai}" >/dev/null 2>&1

  # ATV 首启向导有两条死路：
  #   1) 强制门户探测（Google 的 connectivitycheck）在国内不可达 → 判定无网，
  #      点「转到网络设置」还会冷启动卡十几秒；
  #   2) 它注册成 HOME 应用，每次重启都可能抢回前台。
  # 设备本来就是纯电视用，直接把向导标记为完成、禁用掉，然后回桌面。
  if [ "${SKIP_ATV_SETUP:-1}" = "1" ]; then
    if [ "$(waydroid shell settings get secure tv_user_setup_complete 2>/dev/null | tr -d '\r')" != "1" ]; then
      waydroid shell settings put secure user_setup_complete 1 >/dev/null 2>&1
      waydroid shell settings put secure tv_user_setup_complete 1 >/dev/null 2>&1
      waydroid shell settings put global device_provisioned 1 >/dev/null 2>&1
      log "ATV setup wizard marked complete"
    fi
    waydroid shell pm disable-user --user 0 com.google.android.tungsten.setupwraith >/dev/null 2>&1
    waydroid shell am force-stop com.google.android.tungsten.setupwraith >/dev/null 2>&1
    waydroid shell am start -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1
    log "已跳过 ATV 首启向导（强制门户探测已关，tz=${ANDROID_TZ:-Asia/Shanghai}）"
  fi

  # 语言放最后：一旦需要换语言，这里会重启一次会话，让 Android 用新 locale 重新启动。
  # 前面几步（时区 / 向导）在新会话里会再跑一遍，都是幂等的。
  locale_retries=0
  if ! ensure_locale; then
    locale_retries=$(cat /var/lib/waydroid/.locale_restart 2>/dev/null || echo 0)
    if [ "${locale_retries:-0}" -ge 2 ]; then
      # 换了两次还是没生效，就别再重启了，否则会变成开机循环
      log "WARN: 语言设置重复未生效，跳过本次重启（保留英文界面）"
    else
      echo $(( ${locale_retries:-0} + 1 )) > /var/lib/waydroid/.locale_restart
      log "重启会话以应用新语言（第 $(( ${locale_retries:-0} + 1 )) 次）"
      timeout 10 waydroid session stop >/dev/null 2>&1 || true
      pkill -f "waydroid show-full-ui" >/dev/null 2>&1 || true
      return 0
    fi
  else
    rm -f /var/lib/waydroid/.locale_restart
  fi

  log "android fixups done（语言 ${ANDROID_LOCALE:-zh-Hans-CN}，时区 ${ANDROID_TZ:-Asia/Shanghai}）"
}
android_fixups >/dev/null 2>&1 &

if [ "${WM_SIZE:-0}" = "1" ]; then
  . /run/kiosk/display.env 2>/dev/null || true
  if [ -n "${DISPLAY_WIDTH:-}" ] && [ -n "${DISPLAY_HEIGHT:-}" ]; then
    waydroid shell wm size "${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}" >/dev/null 2>&1 \
      && log "wm size set to ${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}"
  fi
fi

exec waydroid show-full-ui
