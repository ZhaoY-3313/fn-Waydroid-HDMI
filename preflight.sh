#!/usr/bin/env bash
# =============================================================================
# 部署前自检 —— 在「宿主机」上跑，不是容器里：
#
#   sudo ./preflight.sh
#
# 目的：把之前踩过的坑提前暴露出来（binder 缺失、xfrm 没加载、显卡口不对、
# HDMI 无声的 UCM 缺失、旧栈还占着 DRM master、镜像没放对……），
# 换一台机器也能一条命令看清哪里没准备好，而不是等黑屏去猜。
# 只检查、不修改任何系统配置（modprobe 那两处是只读性质的按需加载）。
# =============================================================================
set -uo pipefail

cd "$(dirname "$0")" || exit 1

FAIL=0
WARN=0
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; WARN=$((WARN+1)); }
bad()  { printf '  \033[31m✗ %s\033[0m\n' "$*"; FAIL=$((FAIL+1)); }
section() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

if [ "$(id -u)" -ne 0 ]; then
  printf '\033[31m请用 root / sudo 运行：sudo ./preflight.sh\033[0m\n'
  exit 1
fi

# ------------------------------------------------------------------ docker
section "Docker"
if command -v docker >/dev/null 2>&1; then
  ok "docker $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '?')"
else
  bad "没装 docker"
fi
if docker compose version >/dev/null 2>&1; then
  ok "compose v2 ($(docker compose version --short 2>/dev/null))"
else
  bad "缺少 compose v2 插件（docker-compose-plugin）"
fi

# ------------------------------------------------------------------ 内核
section "内核模块"
if grep -qw binder /proc/filesystems 2>/dev/null; then
  ok "binderfs 可用"
else
  modprobe binder_linux 2>/dev/null || true
  if grep -qw binder /proc/filesystems 2>/dev/null; then
    ok "binderfs 可用（刚加载了 binder_linux）"
  else
    bad "内核没有 binder 支持 —— Waydroid 无法运行，需要换内核或装 linux-modules-extra"
  fi
fi

if [ -e /proc/net/xfrm_stat ]; then
  ok "XFRM 可用（Android netd 需要，否则 ATV 会无限重启）"
else
  modprobe xfrm_user 2>/dev/null || true
  if [ -e /proc/net/xfrm_stat ]; then
    ok "XFRM 可用（刚加载了 xfrm_user）"
  else
    warn "XFRM 未加载 —— 容器启动时会自己 modprobe，但仍建议装 linux-modules-extra"
  fi
fi

if [ -d "/lib/modules/$(uname -r)" ]; then
  ok "/lib/modules/$(uname -r) 存在（容器内可自动 modprobe）"
else
  warn "/lib/modules/$(uname -r) 不存在，容器无法加载模块（若模块都已内建则无妨）"
fi

# ------------------------------------------------------------------ 显示
section "显示（HDMI / DisplayPort）"
found_conn=""
for st in /sys/class/drm/card*-*/status; do
  [ -e "$st" ] || continue
  [ "$(cat "$st" 2>/dev/null)" = "connected" ] || continue
  name=${st%/status}; name=${name##*/}
  case "$name" in
    *HDMI*|*DP*) found_conn=$name; break ;;
    *) [ -z "$found_conn" ] && found_conn=$name ;;
  esac
done
if [ -n "$found_conn" ]; then
  card=${found_conn%%-*}
  mode=$(/usr/bin/head -n 1 "/sys/class/drm/$found_conn/modes" 2>/dev/null)
  ok "$found_conn 已连接，首选模式 ${mode:-未知}，将使用 /dev/dri/$card"
else
  bad "没有任何连接器处于 connected —— 电视没开 / 线没插 / 换口后要重插"
fi
if [ -d /dev/dri ]; then ok "/dev/dri 存在（$(ls /dev/dri | tr '\n' ' ')）"; else bad "/dev/dri 不存在，GPU 驱动没起来"; fi

# DRM master 是独占的：旧桌面栈（GNOME/GDM/xrdp）还开着就会抢不到。
# 本容器自己的 cage 持有 card 是正常的，不算冲突。
if command -v fuser >/dev/null 2>&1; then
  busy=$(fuser /dev/dri/card* 2>/dev/null | tr -s ' ' | sed 's/^ //')
  conflict=""
  for pid in $busy; do
    cmd=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)
    case "$cmd" in
      *cage*) : ;;                 # 本套栈的 cage，正常
      "") : ;;                     # 进程已经退出了
      *) conflict="$conflict $pid(${cmd%% *})" ;;
    esac
  done
  if [ -n "$conflict" ]; then
    warn "还有别的进程占着 DRM:$conflict —— 同一个 HDMI 口只能有一个 DRM master，先停掉旧栈"
  else
    ok "没有其它进程占用 DRM（cage 独占是正常的）"
  fi
fi

# ------------------------------------------------------------------ 声音
section "声音"
if [ -d /dev/snd ]; then ok "/dev/snd 存在"; else bad "/dev/snd 不存在"; fi
if command -v aplay >/dev/null 2>&1; then
  if aplay -l 2>/dev/null | grep -qiE 'hdmi|displayport'; then
    ok "ALSA 里有 HDMI/DisplayPort 输出"
  else
    warn "aplay -l 里没看到 HDMI 输出（可能 UCM 名字不同，容器里 audio-watch.sh 会自动找）"
  fi
else
  warn "宿主机没装 alsa-utils，跳过 aplay 检查（容器里有，不影响）"
fi

# ------------------------------------------------------------------ 输入
section "输入设备（USB / 2.4G / 蓝牙 HID）"
n=$(ls /dev/input/event* 2>/dev/null | wc -l)
if [ "$n" -gt 0 ]; then
  ok "/dev/input 下 $n 个 evdev 节点"
  for d in /dev/input/by-id/*; do
    [ -e "$d" ] || continue
    printf '      %s\n' "${d##*/}"
  done
else
  bad "/dev/input 下没有 evdev 节点"
fi

# ------------------------------------------------------------------ 镜像
section "Android 镜像"
if [ -s "${IMAGES_DIR:-./images}/system.img" ] && [ -s "${IMAGES_DIR:-./images}/vendor.img" ]; then
  ok "system.img / vendor.img 已就位（$(du -sh "${IMAGES_DIR:-./images}" 2>/dev/null | cut -f1)）"
else
  warn "images/ 里没有 system.img + vendor.img，首次启动电视上会显示提示屏（把 ATV 镜像放进去再 ./import-images.sh）"
fi

# ------------------------------------------------------------------ 其它
section "其它"
if [ -d ./data ]; then
  ok "data/ 已存在（$(du -sh ./data 2>/dev/null | cut -f1)）"
else
  ok "data/ 会在首次启动时创建"
fi
if [ -f .env ]; then ok ".env 已配置"; else ok "没有 .env，将使用 compose 里的默认值"; fi
fs=$(stat -f -c %T . 2>/dev/null || true)
[ -n "$fs" ] || fs=$(df -T . 2>/dev/null | awk 'NR==2{print $2}')
printf '  · 数据目录文件系统：%s\n' "${fs:-未知}"
if [ "$fs" = "btrfs" ]; then
  warn "btrfs：别用 cp --reflink 往这里拷脚本（trimacl 会落成 0700 无法执行）；本套脚本都打进镜像，不受影响"
fi

# ------------------------------------------------------------------ 结果
printf '\n'
if [ "$FAIL" -gt 0 ]; then
  printf '\033[31m有 %d 项必须修复，%d 项提醒。修好再启动。\033[0m\n' "$FAIL" "$WARN"
  exit 1
fi
if [ "$WARN" -gt 0 ]; then
  printf '\033[33m可以启动，但有 %d 项提醒（多半会在容器里自动处理）。\033[0m\n' "$WARN"
else
  printf '\033[32m全部通过，可以 docker compose up -d\033[0m\n'
fi
