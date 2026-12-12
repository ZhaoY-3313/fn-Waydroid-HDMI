#!/bin/bash
# 探测接了电视的那块 DRM 卡，以及它上面 HDMI/DP 连接器的首选（EDID）模式。
#
# cage/wlroots 本来就会自己选首选模式，这个脚本只负责：
#   * 告诉 supervisor 该用 /dev/dri/cardN（换机器时卡号会变，不能写死 card0）
#   * 把同一个分辨率写进 Waydroid 的 persist.waydroid.width/height
set -uo pipefail

STATE_DIR=${XDG_RUNTIME_DIR:-/run/kiosk}
BASE_PROP=/var/lib/waydroid/waydroid_base.prop

# ------------------------------------------------------------------ 卡号探测
# 只认 /sys/class/drm/cardN 本身（cardN-DP-1 这类连接器目录要排除）。
is_card() { case "${1##*/}" in card[0-9]|card[0-9][0-9]) return 0 ;; *) return 1 ;; esac; }

connector_name() { # $1 = /sys/class/drm/cardN-XX-1/status  ->  XX-1
  local base=${1%/status}
  base=${base##*/}
  base=${base#card[0-9]-}
  base=${base#card[0-9][0-9]-}
  printf '%s\n' "$base"
}

resolve_card() {
  local want=${DRM_CARD:-auto}
  want=${want#/dev/dri/}
  if [ -n "$want" ] && [ "$want" != "auto" ] && [ -d "/sys/class/drm/$want" ]; then
    printf '%s\n' "$want"
    return 0
  fi

  local c base st name
  # 第一轮：任何卡上接了线的 HDMI / DP
  for c in /sys/class/drm/*; do
    is_card "$c" || continue
    base=${c##*/}
    for st in "$c"/"$base"-*/status; do
      [ -e "$st" ] || continue
      [ "$(cat "$st" 2>/dev/null)" = "connected" ] || continue
      name=$(connector_name "$st")
      case "$name" in
        HDMI*|DP*|DP-*) printf '%s\n' "$base"; return 0 ;;
      esac
    done
  done

  # 第二轮：任何卡上任何接了线的连接器（eDP / LVDS 之类）
  for c in /sys/class/drm/*; do
    is_card "$c" || continue
    base=${c##*/}
    for st in "$c"/"$base"-*/status; do
      [ -e "$st" ] || continue
      [ "$(cat "$st" 2>/dev/null)" = "connected" ] && { printf '%s\n' "$base"; return 0; }
    done
  done

  # 兜底：第一块存在的卡
  for c in /sys/class/drm/*; do
    is_card "$c" || continue
    printf '%s\n' "${c##*/}"
    return 0
  done
  printf 'card0\n'
}

CARD=$(resolve_card)

# ------------------------------------------------------------ 连接器与分辨率
connector=""
mode=""

for status_file in /sys/class/drm/"$CARD"-*/status; do
  [ -e "$status_file" ] || continue
  name=$(connector_name "$status_file")
  [ "$(cat "$status_file" 2>/dev/null)" = "connected" ] || continue
  modes_file=/sys/class/drm/"$CARD"-"$name"/modes
  [ -s "$modes_file" ] || continue
  preferred=$(head -n 1 "$modes_file")
  case "$name" in
    HDMI*|DP*)
      connector=$name
      mode=$preferred
      break
      ;;
    *)
      if [ -z "$connector" ]; then
        connector=$name
        mode=$preferred
      fi
      ;;
  esac
done

if [ -z "$connector" ]; then
  connector="none"
  mode="${FORCE_WIDTH:-1920}x${FORCE_HEIGHT:-1080}"
fi

width=${mode%x*}
height=${mode#*x}
width=${width//[!0-9]/}
height=${height//[!0-9]/}
[ -n "$width" ] || width=1920
[ -n "$height" ] || height=1080
if [ -n "${FORCE_WIDTH:-}" ]; then width=$FORCE_WIDTH; fi
if [ -n "${FORCE_HEIGHT:-}" ]; then height=$FORCE_HEIGHT; fi

signature="${CARD}/${connector}:${width}x${height}"

set_kv() { # $1 key, $2 value
  local key=$1 value=$2
  if grep -q "^${key}=" "$BASE_PROP" 2>/dev/null; then
    sed -i "s|^${key}=.*|${key}=${value}|" "$BASE_PROP"
  else
    printf '%s=%s\n' "$key" "$value" >>"$BASE_PROP"
  fi
}

apply_props() {
  [ -s "$BASE_PROP" ] || return 0
  set_kv persist.waydroid.width "$width"
  set_kv persist.waydroid.height "$height"
  # 电视上只要一个窗口，不要手机式多窗口
  set_kv persist.waydroid.multi_windows false
}

case "${1:-}" in
  --card)
    printf '%s\n' "$CARD"
    exit 0
    ;;
  --signature)
    printf '%s\n' "$signature"
    exit 0
    ;;
  --apply-props)
    apply_props
    printf 'applied %sx%s to %s\n' "$width" "$height" "$BASE_PROP"
    exit 0
    ;;
esac

mkdir -p "$STATE_DIR"
printf 'DISPLAY_CARD=%s\nDISPLAY_CONNECTOR=%s\nDISPLAY_MODE=%s\nDISPLAY_WIDTH=%s\nDISPLAY_HEIGHT=%s\n' \
  "$CARD" "$connector" "$signature" "$width" "$height" > "$STATE_DIR/display.env"
printf 'display: card=%s connector=%s mode=%sx%s\n' "$CARD" "$connector" "$width" "$height"

if [ -f /var/lib/waydroid/waydroid.cfg ]; then
  apply_props
fi
