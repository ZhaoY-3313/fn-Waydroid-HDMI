#!/bin/bash
# 电视上的全屏提示屏。foot 是 Wayland 原生终端，cage 会把它铺满整个屏。
#
#   kiosk-message.sh                         缺镜像（默认）
#   kiosk-message.sh --error "..."           Waydroid 启动失败
#   kiosk-message.sh --binder "..."          宿主内核没有 binder
set -uo pipefail

export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/kiosk}
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}

MODE=${1:-images}
ERROR_TEXT=${2:-}
MSG=/run/kiosk/message.txt
mkdir -p /run/kiosk

case "$MODE" in
  --binder)
    title="宿主内核缺少 binder 支持"
    subtitle="Waydroid 依赖 binderfs 运行 Android，这个内核里没有 /dev/binder。"
    ;;
  --error)
    title="Waydroid 启动失败"
    subtitle="详细原因见容器内 /var/log/kiosk.log"
    ;;
  *)
    title="还没有 Android 镜像"
    subtitle=""
    ;;
esac

{
  echo
  echo "  $title"
  echo "  ================================"
  echo
  if [ -n "$subtitle" ]; then echo "  $subtitle"; echo; fi
  if [ -n "$ERROR_TEXT" ]; then echo "  $ERROR_TEXT"; echo; fi

  case "$MODE" in
    --binder)
      echo "  在宿主机上执行（不是容器里）："
      echo "    ls /proc/filesystems | grep binder"
      echo "    sudo modprobe binder_linux"
      echo
      echo "  如果内核里根本没有 binder，需要换内核（fnOS 6.18 自带该模块）。"
      ;;
    --error)
      echo "  依次检查："
      echo "    docker exec waydroid-hdmi kiosk-status.sh"
      echo "    docker exec waydroid-hdmi tail -n 40 /var/log/kiosk.log"
      echo "    ls -l images/   # system.img 与 vendor.img 必须是同批次"
      ;;
    *)
      echo "  把这两个文件放到这台机器的这个目录:"
      echo "    $(pwd)/images/"
      echo
      echo "      system.img    (WayDroid-ATV  system 包解压后)"
      echo "      vendor.img    (WayDroid-ATV  vendor 包解压后)"
      echo
      echo "  然后执行:"
      echo "    ./import-images.sh      # 或 docker restart waydroid-hdmi"
      ;;
  esac

  echo
  echo "  当前状态:"
  echo "    images 目录内容:"
  ls -1sh /usr/share/waydroid-extra/images 2>/dev/null | sed 's/^/      /' || echo "      (空)"
  echo "    显示:"
  /usr/local/sbin/display-detect.sh 2>/dev/null | sed 's/^/      /'
  echo "    输入设备数: $(ls /dev/input/event* 2>/dev/null | wc -l)"
  echo
  if [ -s /var/log/kiosk.log ]; then
    echo "  最近日志:"
    tail -n 8 /var/log/kiosk.log | sed 's/^/      /'
  fi
} > "$MSG"

exec foot --font="WenQuanYi Micro Hei Mono:size=14" \
  sh -c "cat $MSG; exec sleep 86400"
