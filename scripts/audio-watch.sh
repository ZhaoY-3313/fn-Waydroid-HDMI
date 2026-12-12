#!/bin/bash
# 把默认 PipeWire sink 锁在「真正接了电视的那一路」HDMI/DisplayPort 上。
#
# 难点：一台机器可能有 3 个 HDMI/DP 端口（HDMI1/HDMI2/HDMI3），只有一路真的
# 接着电视。按名字数字猜是不可靠的，所以这里用 ELD（EDID 里的音频描述）判定：
# 接了显示器的那个端口，/proc/asound/cardX/eld#X.Y 里 eld_valid=1、
# monitor_present=1；空端口是 0。再用 PipeWire 节点的 alsa.card/alsa.device
# 反查是哪个 sink。
#
# HDMI_SINK_MATCH：
#   auto（默认）  用 ELD 自动判，判不出来才退回「名字里带 hdmi/displayport 的第一路」
#   DisplayPort 2 直接指定某一路（先用 kiosk-status.sh 看名字）
set -uo pipefail

MATCH=${HDMI_SINK_MATCH:-auto}
case "$MATCH" in
  auto|AUTO|"") MATCH="" ;;
esac
log() { printf '[audio %s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

list_sinks() {
  wpctl status 2>/dev/null | awk '
    /Sinks:/            {insink=1; next}
    /Sources:|Filters:|Streams:|Clients:|Devices:|Video/ {insink=0}
    insink && match($0, /[0-9]+\./) {
      id   = substr($0, RSTART, RLENGTH-1)
      name = substr($0, RSTART+RLENGTH)
      gsub(/^[ \t]+/, "", name)
      sub(/[ \t]*\[.*$/, "", name)
      def = ($0 ~ /\*/) ? "1" : "0"
      print id "\t" def "\t" name
    }'
}

# sink 的 ALSA 定位信息 -> "card device"
sink_alsa() {
  wpctl inspect "$1" 2>/dev/null | awk -F'"' '
    /alsa\.card[ ]*=/   {c=$2}
    /alsa\.device[ ]*=/ {d=$2}
    END {if (c != "" && d != "") print c, d}'
}

# 这个 card/device 上是否真接着显示器
eld_active() { # $1 card, $2 device
  local f="/proc/asound/card$1/eld#$1.$2"
  [ -e "$f" ] || return 1
  awk '/^[ \t]*eld_valid/{v=$2} /^[ \t]*monitor_present/{m=$2} END{exit !(v+0==1 && m+0==1)}' "$f"
}

pick_sink() {
  local sinks="" id="" first="" name="" alsa=""
  sinks=$(list_sinks)
  [ -n "$sinks" ] || return 1

  # 1) 用户显式指定
  if [ -n "$MATCH" ]; then
    id=$(printf '%s\n' "$sinks" | grep -iF -- "$MATCH" | head -n 1 | cut -f1)
    [ -n "$id" ] && { printf '%s\n' "$id"; return 0; }
  fi

  # 2) ELD：真正接着显示器的那一路
  while IFS=$'\t' read -r id _ name; do
    case "$name" in
      *HDMI*|*hdmi*|*DisplayPort*|*displayport*) ;;
      *) continue ;;
    esac
    alsa=$(sink_alsa "$id")
    [ -n "$alsa" ] || continue
    if eld_active ${alsa% *} ${alsa#* }; then
      printf '%s\n' "$id"
      return 0
    fi
  done <<< "$sinks"

  # 3) 兜底：名字里带 hdmi/displayport 的第一路
  first=$(printf '%s\n' "$sinks" | grep -i -E 'hdmi|displayport' | head -n 1 | cut -f1)
  [ -n "$first" ] || return 1
  printf '%s\n' "$first"
}

apply() {
  local sinks="" pick="" current="" name=""
  sinks=$(list_sinks)
  [ -n "$sinks" ] || return 0

  pick=$(pick_sink) || return 0
  [ -n "$pick" ] || return 0

  current=$(printf '%s\n' "$sinks" | awk -F'\t' '$2=="1"{print $1; exit}')
  if [ "$current" != "$pick" ]; then
    name=$(printf '%s\n' "$sinks" | awk -F'\t' -v id="$pick" '$1==id{print $3}')
    # 启动瞬间 sink 列表可能在变，取不到名字就再查一次，日志里别留空括号
    [ -n "$name" ] || name=$(list_sinks | awk -F'\t' -v id="$pick" '$1==id{print $3; exit}')
    if wpctl set-default "$pick" >/dev/null 2>&1; then
      log "default sink -> ${pick} (${name})"
    fi
  fi
  wpctl set-volume "$pick" 1.0 >/dev/null 2>&1 || true
}

# 立刻跑一次，之后每 5 秒跑一次 —— 幂等，代价很小，
# 这样别的程序把默认设备改走之后也能自己拉回来。
apply
while :; do
  sleep 5
  apply
done
