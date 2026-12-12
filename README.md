# Waydroid HDMI —— 把 x86 飞牛主机变成 Android TV电视盒子

插上 HDMI 就是一台 Android TV：**没有桌面环境、没有远程桌面、没有 VNC**。
开机直接把 ATV 画面送到电视，声音从同一个 HDMI 口出，USB / 2.4G / 蓝牙遥控器直接可用。

| 项目 | 实测值 |
|---|---|
| 镜像大小 | ≈ 660 MB |
| 容器空载内存 | ≈ 100 MB |
| Android 起来后 | 1.2 – 1.8 GB |
| 冷启动到出画面 | 40 – 60 s |
| 系统 | x86_64，fnOS / Debian 12 / Ubuntu 22.04+，内核带 binder |

```
┌──────────────── container: waydroid-hdmi ─────────────────┐
│  cage ──(DRM/KMS)──► /dev/dri/cardN ──► HDMI/DP ──► 电视   │
│    │                                                      │
│    └─ waydroid show-full-ui ──► Android ATV（内置 LXC）    │
│                                    │                      │
│  PipeWire(pulse) ◄── Android audio ┘ ──► HDMI/DP PCM ──► 电视│
│  /dev/input ◄── USB / 2.4G / 蓝牙 HID ──► libinput ──► 按键 │
└───────────────────────────────────────────────────────────┘
```

---

# 第一部分：安装指南

## 0. 准备

**硬件**：x86_64 主机（N100 / J4125 / 老笔记本都行），一根 HDMI 线，电视开机。
**系统要求**：Docker + Compose v2；内核有 `binder`（`binder_linux` 或 binderfs）和 `xfrm_user`。

```bash
docker compose version        # 要有 v2，即 "Docker Compose version v2.x"
grep -qw binder /proc/filesystems && echo binder-ok
ls /dev/dri /dev/snd          # 显卡与声卡
```

不想记这些也没关系，下一步的自检脚本会逐项告诉你。

## 1. 把目录拷到目标机器

```bash
# 假设放到 NAS 的 docker 目录下
cd /vol1/1000/docker
unzip waydroid-hdmi-atv.zip
cd waydroid-hdmi
```

## 2. 先自检（只读，不改系统）

```bash
sudo ./preflight.sh
```

输出示例：

```
== Docker ==
  ✓ docker 27.3.1
  ✓ compose v2 (2.29.7)
== 内核模块 ==
  ✓ binderfs 可用
  ✓ XFRM 可用
== 显示（HDMI / DisplayPort）==
  ✓ card0-DP-2 已连接，首选模式 1920x1080
== 声音 ==
  ✓ /dev/snd 存在
  ✓ ALSA 里有 HDMI/DisplayPort 输出
== 输入设备 ==
  ✓ /dev/input 下 9 个 evdev 节点
== Android 镜像 ==
  ! images/ 里没有 system.img + vendor.img
```

`✗` 必须修，`!` 一般容器里会自动兜住。看到 `✓` 就能往下走。

## 3. 放 Android 镜像（必须）

需要两个**同批次**的 x86_64 文件：

| 文件 | 大小 |
|---|---|
| `lineage-23.0-xxxx-GAPPS-waydroid_tv_x86_64-system.zip` | ≈ 1002 MB |
| `lineage-23.0-xxxx-MAINLINE-waydroid_tv_x86_64-vendor.zip` | ≈ 219 MB |

来源：

- GitHub（WayDroid-ATV 构建仓库）：<https://github.com/WayDroid-ATV/waydroid-androidtv-builds>
- SourceForge 镜像：<https://sourceforge.net/projects/waydroid-atv/files/images/>
  （`system/waydroid_tv_x86_64/` 与 `vendor/waydroid_tv_x86_64/`）

两个文件的**日期必须一致**（同一个 build），混用不同日期的 system/vendor 会起不来。

把两个 zip 丢进 `downloads/`，然后：

```bash
sudo ./import-images.sh
```

它会自动解压、把 `system.img` / `vendor.img` 放到 `images/`、删掉 zip，再重启容器。
这一步不做的话，电视上会显示一块中文提示屏告诉你缺什么 —— 不会黑屏。

## 4. 可选：改参数

```bash
cp .env.example .env
vi .env          # 一般不用改，默认值就是给你这台电视准备的
```

全部参数见[第二部分](#第二部分参数说明)。

## 5. 启动

```bash
sudo docker compose up -d --build
```

`--build` 只在第一次需要（本机构建镜像）。之后 `docker compose up -d` 就够了。

### 首次启动会发生什么（时间线）

| 时间 | 现象 |
|---|---|
| 0 – 5 s | 电视上出现提示屏 / 黑屏交替（正常，正在建 Android） |
| 5 – 30 s | `waydroid init` 用本地镜像初始化，不走网络 |
| 30 – 60 s | **英文** ATV 桌面出现（镜像是 en-US 默认） |
| +5 s | 后台自动写 locale → 重启一次 Android 会话 |
| 再 30 s | **中文** ATV 桌面，之后每次开机都直接中文 |

首次为什么会有一次重启？镜像里 `ro.product.locale=en-US`，语言必须在下一次启动时才生效。
这一动作只发生一次，之后 `system_locales` 已经是中文，不再重启。想直接英文就把 `ANDROID_LOCALE` 设成 `en-US`。

不用登陆 Google 账号也能用：设置向导会被自动跳过（它在国内会卡在“以太网无法连接互联网”）。

## 6. 装应用（可选）

```bash
# 方式一：容器内安装
sudo docker cp /path/app.apk waydroid-hdmi:/data/local/tmp/app.apk
sudo docker exec waydroid-hdmi waydroid shell -- pm install -r /data/local/tmp/app.apk

# 方式二：ARM 包在 x86 上装不上时，指定 ABI 绕过校验
sudo docker exec waydroid-hdmi waydroid shell -- pm install -r --abi arm64-v8a /data/local/tmp/app.apk
```

X86 设备跑 ARM 应用靠 NDK 翻译层，**64 位 ARM 基本能用，32 位 ARM（armeabi-v7a）会崩**。
Chrome 这类只有 ARM 包的应用因此不可用，电视端建议用 TV Bro（复用系统 WebView，原生 x86_64）。

---

# 第二部分：参数说明

改参数就两步：写进 `.env`，然后 `sudo docker compose up -d`。

## 2.1 全部环境变量

| 参数 | 默认 | 取值 / 说明 |
|---|---|---|
| `TZ` | `Asia/Shanghai` | 容器自身时区（日志时间戳） |
| `ANDROID_TZ` | `Asia/Shanghai` | **Android 内部时区**（状态栏时钟）。Android 只认 `setprop`，和宿主分开 |
| `ANDROID_LOCALE` | `zh-Hans-CN` | **Android 系统语言**。`zh-Hans-CN` 简中 / `zh-Hant-TW` 繁中 / `en-US` 英文 / 留空 = 保持镜像默认（英文）。改完首次会自动重启一次会话生效 |
| `SYSTEM_TYPE` | `GAPPS` | `GAPPS` 带谷歌框架 / `VANILLA` 纯净 / `FOSS`。**只在第一次 `waydroid init` 生效**，改它必须清掉 userdata |
| `DRM_CARD` | `auto` | `auto` = 自动找接了电视的那块卡；也可写死 `card0` / `card1` |
| `HDMI_SINK_MATCH` | `auto` | `auto` = 用 ELD 判断哪一路真的接了电视（推荐）；多口机器可写死 `"DisplayPort 2"`，名字先看 `kiosk-status.sh` |
| `FORCE_WIDTH` / `FORCE_HEIGHT` | 空 | 留空 = 跟电视 EDID 首选模式走。电视 EDID 有毛病（比如报 4096x2160）时才手动指定，例如 `1920` / `1080` |
| `WM_SIZE` | `0` | `1` = 额外用 `wm size` 压 Android 逻辑分辨率，一般不用 |
| `INPUT_MODE` | `auto` | `usb` / `bluetooth` / `auto`。**只影响日志和体检输出**，输入通路只有一条，两种遥控器通用 |
| `SKIP_ATV_SETUP` | `1` | `1` = 自动跳过 ATV 首启向导。想自己走一遍设 `0`，之后要恢复向导：`waydroid shell -- pm enable com.google.android.tungsten.setupwraith` |
| `WAYDROID_DATA` | `./data` | Waydroid 的 overlay / cfg / 日志目录（Android `/data` 另在命名卷） |
| `IMAGES_DIR` | `./images` | `system.img` + `vendor.img` 所在目录，只读挂入 |
| `SCREENSHOT_DIR` | `./screenshots` | `kiosk-screenshot.sh` 的输出目录 |
| `WAYDROID_REPO_DIST` | `noble` | 构建参数：用哪个 Ubuntu 发行版的 Waydroid apt 源 |

## 2.2 compose 里那些不常改的设置

| 设置 | 为什么必须有 |
|---|---|
| `privileged: true` | Waydroid 在容器里再起一个 LXC，需要完整的 capability 才能挂 binderfs / 建 loop 设备 |
| `apparmor` / `seccomp: unconfined` | 同上，否则 LXC 里的 mount 被拦 |
| `net.ipv4.ip_forward: "1"` | Android 走 NAT 出网，`net-watch.sh` 靠它 |
| 挂 `/dev/dri` | cage 走 KMS 出画面，gralloc.gbm 也要 render 节点 |
| 挂 `/dev/input` | 遥控器/键鼠的唯一通路（宿主 event 节点全量透传） |
| 挂 `/dev/snd` | Android 音频 → PipeWire → HDMI PCM |
| 挂 `/run/udev:ro` | libinput 靠 udev 数据库识别设备类型 |
| 挂 `/lib/modules:ro` | 入口脚本按需 `modprobe`（binder / xfrm / fuse） |
| 挂 `/screenshots` | 截图输出。**不能挂在 `/var/lib/waydroid` 里面**，父目录已被 data 卷占，嵌套 bind 会被吞掉 |
| `shm_size: 2gb` | Android 图形缓冲，给小了会崩 SurfaceFlinger |
| `stop_grace_period: 30s` | 给 `waydroid session stop` 留时间（实测 3 s 内完成，留余量是为了老内核） |
| `restart: unless-stopped` | 崩溃自愈；手动 `docker stop` 不会自己爬起来 |

没有 `ports:` —— 这台机器是纯显示设备，不对外提供任何服务。

## 2.3 数据存放在哪

| 内容 | 位置 | 重建容器后 |
|---|---|---|
| Android `/data`（装的 app、设置、登录态、语言、时区） | **命名卷** `waydroid-userdata` | 保留（`down` 也保留，`down -v` 才删） |
| Waydroid overlay / cfg / 日志 | `./data` | 保留 |
| `system.img` / `vendor.img` | `./images` | 保留（只读挂入） |
| 电视截图 | `./screenshots` | 保留 |

换机器想连应用一起搬：`docker run --rm -v waydroid-userdata:/d -v $PWD:/b alpine tar czf /b/userdata.tgz -C /d .`

---

# 第三部分：遥控器

两种遥控器在容器里走**同一条**输入通路（`/dev/input/eventX` → libinput → Android），
所以只有一份 compose，差别只在宿主机侧要不要配对。

```bash
sudo docker compose up -d                                  # 通用（推荐）
sudo docker compose -f docker-compose.yml -f docker-compose.24g-dongle.yml up -d   # 显式标 2.4G
sudo docker compose -f docker-compose.yml -f docker-compose.bt-remote.yml up -d     # 显式标蓝牙
```

后面两个覆盖文件只设了 `INPUT_MODE`，功能完全一样，纯粹为了让 `docker ps` 一眼看出接的哪种。

## 3.1 2.4G USB 接收器

标准 USB HID 复合设备（键盘 + 鼠标 + 消费类控制）。插上宿主就有 `/dev/input/eventX`，
容器天然可见。**不用配对、不用蓝牙栈、不用装驱动。**

```bash
sudo docker exec waydroid-hdmi kiosk-status.sh    # input 列表里应看到 XING WEI 2.4G ...
```

## 3.2 蓝牙遥控器

Waydroid 里蓝牙是空实现，容器里也不跑 bluez，所以**在宿主机配对一次**：

```bash
sudo bluetoothctl
  power on
  agent on
  default-agent
  scan on
  pair    XX:XX:XX:XX:XX:XX
  trust   XX:XX:XX:XX:XX:XX     # 关键：不 trust 重启后不会自动连
  connect XX:XX:XX:XX:XX:XX
```

配对完它就是一个普通 evdev 设备，和 2.4G 一样进容器。
A2DP 耳机这类音频设备不走这条路（声音固定从 HDMI 出）。

## 3.3 键位

| 键 | 作用 |
|---|---|
| 方向键 / Tab | 焦点移动 |
| Enter / 空格 | 确定 |
| Esc / Backspace | 返回 |
| Home | 回首页 |
| 鼠标 | 指针 |

有些遥控器把「返回」映射成 `Alt+Left`，等价于 Esc。

---

# 第四部分：日常运维

| 想做的事 | 命令 |
|---|---|
| 体检（显示 / 音频 / 输入 / Android / 网络） | `sudo docker exec waydroid-hdmi kiosk-status.sh` |
| 截电视画面 | `sudo docker exec waydroid-hdmi kiosk-screenshot.sh`（落到 `./screenshots`） |
| 看日志 | `sudo docker exec waydroid-hdmi tail -f /var/log/kiosk.log` |
| 重启 Android | `sudo docker restart waydroid-hdmi` |
| 临时改分辨率 | `.env` 写 `FORCE_WIDTH` / `FORCE_HEIGHT` → `docker compose up -d` |
| 临时改语言 | `.env` 写 `ANDROID_LOCALE` → `docker compose up -d`（会自动重启一次会话） |
| 根目录清空重来 | `docker compose down -v`（**会删掉装的 app**） |

> 注意：`docker compose up -d` 在配置变化时会**重建容器**。因为 Android `/data` 在命名卷上，
> app 和设置不会丢；但容器内的临时文件会丢，这是预期行为。

---

# 第五部分：目录结构

```
waydroid-hdmi/
├── docker-compose.yml              # 主文件（两种遥控器通用）
├── docker-compose.24g-dongle.yml   # 可选覆盖：2.4G 接收器
├── docker-compose.bt-remote.yml    # 可选覆盖：蓝牙遥控器
├── .env.example                    # 全部可调项
├── .dockerignore                   # 别把 3GB 镜像塞进构建上下文
├── Dockerfile                      # 最小镜像：cage + pipewire + waydroid
├── preflight.sh                    # 部署前自检（宿主跑）
├── import-images.sh                # 解压 ATV 镜像 + 重启
├── images/                         # system.img / vendor.img（只读挂入）
├── data/                           # /var/lib/waydroid：overlay、cfg、日志
├── downloads/                      # 放 zip，import-images.sh 解压
├── screenshots/                    # 截图输出
└── scripts/
    ├── entrypoint.sh               # PID 1：modprobe + binderfs + 设备节点 + 找卡号
    ├── kiosk-supervisor.sh         # dbus + 容器守护 + 音频/显示/网络监听 + cage 主循环
    ├── waydroid-ui.sh              # 会话启动 + Android 修整（语言/时区/向导）+ show-full-ui
    ├── display-detect.sh           # 找 DRM 卡 + EDID 首选模式 → Android 属性
    ├── display-watch.sh            # 模式变化 → 重启会话
    ├── audio-watch.sh              # 用 ELD 把默认 sink 锁到接了电视的那一路
    ├── net-watch.sh                # Android 默认路由 + NAT
    ├── kiosk-message.sh            # 提示屏（缺镜像 / 缺 binder / 启动失败）
    ├── kiosk-status.sh             # 体检
    └── kiosk-screenshot.sh         # 截图
```

---

# 第六部分：常见问题

| 现象 | 处理 |
|---|---|
| 提示屏“宿主内核缺少 binder” | 宿主 `modprobe binder_linux`；内核里真没有就得换内核（Debian 系装 `linux-modules-extra`） |
| 提示屏“还没有 Android 镜像” | 把 `system.img` + `vendor.img` 放进 `images/`，再 `./import-images.sh` |
| ATV 无限重启 | 宿主 `lsmod \| grep xfrm` 为空 → `modprobe xfrm_user`。容器也会自己加载，看 `kiosk.log` |
| 黑屏但容器 Up | `kiosk-status.sh` 看 display / compositor；`tail -40 /var/log/kiosk.log` |
| 有画面没声音 | `kiosk-status.sh` 看默认 sink；电视静音；多口机器把 `HDMI_SINK_MATCH` 指到具体那路 |
| 遥控器没反应 | `kiosk-status.sh` 的 input 列表为空 → 换 USB 口（2.4G）/ 宿主 `bluetoothctl` 里 trust + connect（蓝牙） |
| 画面四边被裁 | 电视 overscan，去电视「图像 → 画面比例 → 点对点 / 全屏」，软件侧无解 |
| 界面还是英文 | `kiosk-status.sh` 看 locale；或在 `.env` 写 `ANDROID_LOCALE=zh-Hans-CN` 再 `up -d` |
| 首次开机等了 2 分钟 | 正常：init + 两次 Android 启动（第二次是应用语言），之后就快了 |
| 同一个 HDMI 口两套栈 | DRM master 独占，旧栈（GNOME/GDM/xrdp）必须先 `docker stop` |
| fnOS 自带「hdmi-tv」应用 | 它在宿主跑 `Xorg` 占着同一块卡（`preflight.sh` 会提示），建议停掉，免得抢 DRM master |
| 重建容器后 app 没了 | `/data` 没落在命名卷上，`docker volume ls` 里应该有 `waydroid-userdata` |
| 想自己走一遍设置向导 | `.env` 里 `SKIP_ATV_SETUP=0`，再 `waydroid shell -- pm enable com.google.android.tungsten.setupwraith` |

---

# 附：为什么需要这些“修整”

这些不是补丁堆叠，每一条都是实际踩出来的，且都写进了脚本，换机器自动生效。

| 坑 | 脚本里的兜法 |
|---|---|
| 宿主没 `modprobe xfrm_user` → ATV 无限重启 | `entrypoint.sh` 按需 modprobe `binder_linux fuse xfrm_user xfrm_interface xfrm_ipcomp cls_bpf dummy` |
| 宿主没有 `/dev/binder` | 入口脚本挂 `binderfs`；真没有就上提示屏，不黑屏 |
| 宿主缺 `/dev/fuse` 等节点时 compose 直接报错 | compose 不写 `devices:`，容器内 `mknod` 缺什么补什么 |
| GPU 是 card1，写死 card0 → 黑屏 | `display-detect.sh` 扫 `/sys/class/drm/card*-*/status` 找接了电视的那块 |
| 多 HDMI 口时选到空口 → 没声音 | `audio-watch.sh` 用 ELD（`eld_valid=1 && monitor_present=1`）反查真正接电视的 sink |
| `waydroid session start` 前台阻塞 → 黑屏 | `waydroid-ui.sh` 后台起 + 轮询 `Session: RUNNING` |
| Android 里 `/dev/input` 空 → 遥控器没反应 | 构建时给 `lxc.py` 补 `/dev/input` bind 挂载 |
| ATV 向导卡在蓝牙遥控配对 | 写 `atv.setup.bt_remote_pairing=false`（幂等） |
| 向导判定「无网络」点不动 | 关掉 Google 强制门户探测，探测地址换国内 `connect.rom.miui.com` |
| 时区 UTC 慢 8 小时 | `persist.sys.timezone` + `auto_time_zone 0` |
| 界面英文 | `settings system_locales` + `persist.sys.locale` 双写，然后重启一次会话 |
| Android 无默认路由 → 显示无网络 | `net-watch.sh` 每 15 s 补默认路由 + MASQUERADE |
| 容器重建后 app 全丢 | Android `/data` 挂命名卷 `waydroid-userdata` |
| `docker compose up` 卡在 recreate | cage 后台跑 + `wait`，`timeout` 限住 `session stop`（41 s → 3 s） |
| Windows 编辑过的脚本 CRLF → `pipefail: invalid option` | Dockerfile 里 `sed -i 's/\r$//'` 兜一遍 |
