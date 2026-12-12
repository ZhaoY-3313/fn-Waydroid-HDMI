FROM ubuntu:24.04

ARG DEBIAN_FRONTEND=noninteractive
ARG WAYDROID_REPO_DIST=noble

# 注意：Android 的 userdata 在 /root/.local/share/waydroid/data（Waydroid 的
# 默认路径，由 XDG_DATA_HOME 推导）。compose 把这个目录单独 bind 到宿主
# ./data/userdata，否则它会落在容器可写层里，一重建容器 app 就全没了。
ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Asia/Shanghai \
    XDG_RUNTIME_DIR=/run/kiosk \
    WAYLAND_DISPLAY=wayland-0 \
    LIBSEAT_BACKEND=builtin \
    XDG_SESSION_TYPE=wayland

# Minimal appliance stack:
#   cage                -> kiosk Wayland compositor with a DRM/KMS backend
#   pipewire(+pulse)    -> Android audio out to the HDMI/DP PCM
#   waydroid            -> the only “desktop” in this image
# No GNOME, no GDM, no XRDP, no web desktop: ~1.4 GB instead of ~10 GB.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl \
      dbus dbus-user-session \
      cage libseat1 \
      libgl1-mesa-dri libegl-mesa0 libgbm1 mesa-vulkan-drivers \
      pipewire pipewire-pulse wireplumber \
      alsa-ucm-conf alsa-utils \
      grim libinput-tools \
      foot fonts-wqy-microhei fonts-dejavu-core \
      iptables iproute2 procps psmisc unzip \
      kmod util-linux \
 && install -d -m 0755 /usr/share/keyrings \
 && curl -fsSL --retry 3 https://repo.waydro.id/waydroid.gpg -o /usr/share/keyrings/waydroid.gpg \
 && printf 'deb [signed-by=/usr/share/keyrings/waydroid.gpg] https://repo.waydro.id/ %s main\n' "$WAYDROID_REPO_DIST" \
      > /etc/apt/sources.list.d/waydroid.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends waydroid \
 && rm -rf /var/lib/apt/lists/*

# Docker already pins net.ipv4.ip_forward=1 through compose sysctls; /proc/sys is
# read-only here, so upstream’s unconditional `echo 1 > ...` would abort the
# waydroid network hook. Make the write conditional (same fix the fnOS project
# used, applied at build time so it survives container re-creation).
RUN f=/usr/lib/waydroid/data/scripts/waydroid-net.sh; \
    if [ -f "$f" ]; then \
      sed -i 's|^\(\s*\)echo 1 > /proc/sys/net/ipv4/ip_forward$|\1[ "$(cat /proc/sys/net/ipv4/ip_forward)" = "1" ] \|\| echo 1 > /proc/sys/net/ipv4/ip_forward|' "$f"; \
    fi; \
    grep -n "ip_forward" "$f" || true

# Android's ueventd never cold-boots the input devices on this kernel, so
# /dev/input inside Android stays empty and USB / 2.4G dongles / Bluetooth HID
# never reach InputReader (no keyboard, no remote). Bind the host input tree
# straight through; the node list is regenerated on every start, so patch the
# generator instead of the generated file.
RUN f=/usr/lib/waydroid/tools/helpers/lxc.py; \
    if [ -f "$f" ] && ! grep -q 'dev/input' "$f"; then \
      cp -n "$f" "$f.orig"; \
      sed -i 's|^\(\s*\)make_entry("/dev/tty")$|\1make_entry("/dev/tty")\n\1make_entry("/dev/input", "dev/input", "none", "bind,create=dir,optional 0 0")|' "$f"; \
    fi; \
    grep -n 'dev/input' "$f" || true

# Keep the runtime dirs even though /run is a tmpfs at runtime.
RUN mkdir -p /run/kiosk /var/lib/waydroid /usr/share/waydroid-extra/images /screenshots

# There is no Bluetooth stack inside this container on purpose: HID devices are
# paired on the fnOS host and arrive through /dev/input. WirePlumber's bluez
# monitor insists on talking to logind and aborts the whole session manager
# when logind is absent (docker has no systemd), which used to kill audio.
RUN install -d /etc/wireplumber/bluetooth.lua.d \
 && printf '%s\n' \
      '-- kiosk appliance: no bluez/logind inside the container' \
      'bluez_monitor = bluez_monitor or {}' \
      'bluez_monitor.enabled = false' \
      > /etc/wireplumber/bluetooth.lua.d/85-kiosk.lua

COPY scripts/ /usr/local/sbin/
# 在 Windows 上编辑过的脚本会带 CRLF，而 #!/bin/bash 遇到 "\r" 会直接
# "invalid option name" 起不来；这里统一洗掉，免得换台机器一编辑就翻车。
RUN sed -i 's/\r$//' /usr/local/sbin/*.sh \
 && chmod 0755 /usr/local/sbin/*.sh \
 && ln -sf /usr/local/sbin/entrypoint.sh /usr/local/sbin/entrypoint

VOLUME ["/var/lib/waydroid"]
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/sbin/entrypoint.sh"]
