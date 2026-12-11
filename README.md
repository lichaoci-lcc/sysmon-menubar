# 系统状态 · macOS 菜单栏系统监视

[English](#english) | 中文

一个常驻 macOS 菜单栏的系统状态监视 App：菜单栏显示「状态」两个字，点一下弹出面板，查看这台机器的 CPU、GPU、温度、内存、磁盘和网络。

## 功能

- **菜单栏浮标**：固定显示「状态」，不跳数字，不占位置；
- **点击弹出面板**：
  - CPU：总占用、P 核 / E 核分簇占用与进度条、1/5/15 分钟负载、历史曲线；
  - GPU：占用率、渲染 / 平铺占用、GPU 使用内存、历史曲线；
  - 温度：芯片最高温、P 核 / E 核 / GPU 分簇温度（读取本机 SMC）、电池传感器、热量状态；
  - 内存：已用 / 总量，已锁定 / 活跃 / 非活跃 / 已压缩 / 其他 / 空闲分项条与图例；
  - 磁盘：数据卷已用 / 可用 / 总容量；
  - 网络：上下行速率、双线历史曲线、自启动以来累计流量；
  - 底部：运行时间、采样时刻、退出按钮；
- **右键菜单**：打开面板、在程序坞中显示、开机自启、退出；
- **2 秒刷新**，纯本地采样，不联网、不上传、不需要管理员权限。

## 安装

1. 下载 [`SysMon-1.0.0.dmg`](https://github.com/lichaoci-lcc/sysmon-menubar/releases/latest/download/SysMon-1.0.0.dmg)；
2. 打开 dmg，把「系统状态」拖进「应用程序」；
3. 从「应用程序」或聚焦搜索（`Cmd + 空格` 输入「状态」）启动。

首次打开如果被 macOS 拦下（未做 Apple 公证的本地构建 App），右键点 App → **打开**，或在终端执行一次：

```bash
xattr -dr com.apple.quarantine "/Applications/系统状态.app"
```

## 使用

- 左键「状态」→ 弹出/收起面板；
- 右键「状态」→ 打开面板 / 在程序坞中显示 / 开机自启 / 退出；
- 面板右上角 **×** 只收起面板；底部 **退出** 或右键菜单 **退出** 才真正退出程序；
- 退出后重新打开：Finder → 应用程序 → 系统状态，或聚焦搜索「状态」。

## 从源码构建

```bash
cd sysmon-menubar   # 仓库根目录
./build.sh
open "build/系统状态.app"
```

构建只依赖 **Xcode Command Line Tools**（`xcode-select --install`）：`swiftc` 编译 App，`clang` 编译随附的 SMC 温度读取器，最后做 ad-hoc 签名，不需要 Xcode 工程和开发者账号。

## 温度是怎么读的

Apple Silicon 的芯片温度通过 `AppleSMC` 用户客户端读取（当前 macOS 上无需 root）。App 内置一个小的 C 读取器（`Sources/smc-helper.c`），首次运行时枚举并缓存温度键（`~/Library/Application Support/SysMon/smc-keys.txt`），之后每次只读代表键，约 40–60 ms。SMC 拒绝访问或没有传感器时，面板显示原因并退回电池温度。

## 已知限制

- 目前只在 **macOS 26 / Apple Silicon（M1 Max）** 上实测；其他 Apple Silicon 机型应可运行，Intel Mac 可能缺少 GPU 或分簇温度；
- App 使用 **ad-hoc 签名**，不是 App Store 分发，未公证；从网络下载后首次打开需要放行（见上）；
- 采样 2 秒一次，SMC 温度 4 秒一次；均在本机完成。

## 目录结构

```
Sources/main.swift      菜单栏 App（AppKit + SwiftUI 面板 + 采样）
Sources/smc-helper.c    SMC 温度读取器（C）
build.sh                一键构建（swiftc + clang + 签名）
dist/                   本地打包输出（发布走 Release 附件）
```

## License

[MIT](LICENSE)

---

<a id="english"></a>

# 系统状态 · macOS menu bar system monitor

中文 | English

A menu bar app for macOS that shows this machine's CPU, GPU, temperature, memory, disk and network in a popover.

## Features

- **Menu bar item** shows just “状态” (status) — no jumping numbers;
- **Click to open the panel**:
  - CPU: total load, P-core / E-core clusters with bars, 1/5/15-minute load, history;
  - GPU: utilization, renderer / tiler, GPU memory in use, history;
  - Temperature: hottest die temperature, P/E/GPU cluster temperatures from the local SMC, battery sensor, thermal state;
  - Memory: used / total with wired / active / inactive / compressed / other / free breakdown and legend;
  - Disk: data volume used / free / total;
  - Network: up/down rates, two-line history, totals since boot;
  - Footer: uptime, sample time, quit button;
- **Right-click menu**: open panel, show in Dock, launch at login, quit;
- Refreshes every 2 seconds, fully local (no network, no telemetry, no admin rights).

## Install

1. Download [`SysMon-1.0.0.dmg`](https://github.com/lichaoci-lcc/sysmon-menubar/releases/latest/download/SysMon-1.0.0.dmg);
2. Open the dmg and drag “系统状态” into Applications;
3. Launch it from Applications or Spotlight (`Cmd + Space`, type “状态”).

If macOS blocks the first launch (the app is locally built and not notarized), right-click the app → **Open**, or run once:

```bash
xattr -dr com.apple.quarantine "/Applications/系统状态.app"
```

## Usage

- Left-click “状态” toggles the panel;
- Right-click “状态” for open-panel / show-in-Dock / launch-at-login / quit;
- The **×** in the panel only closes the panel; use **退出** in the panel or the right-click menu to quit;
- To reopen after quitting: Applications → 系统状态, or Spotlight.

## Build from source

```bash
./build.sh
open "build/系统状态.app"
```

Requires **Xcode Command Line Tools** (`xcode-select --install`): `swiftc` builds the app, `clang` builds the bundled SMC reader, and the bundle is ad-hoc signed — no Xcode project, no developer account.

## How temperature is read

Apple Silicon die temperatures come from the `AppleSMC` user client (no root required on current macOS). The app bundles a small C reader (`Sources/smc-helper.c`), enumerates and caches the temperature keys on first run (`~/Library/Application Support/SysMon/smc-keys.txt`), then reads only the representative keys (~40–60 ms). When SMC access is refused or no sensor exists, the panel states the reason and falls back to the battery sensor.

## Known limitations

- Verified only on **macOS 26 / Apple Silicon (M1 Max)**; other Apple Silicon Macs should work, Intel Macs may lack GPU or per-cluster temperatures;
- The app is **ad-hoc signed**, not distributed through the App Store or notarized; first launch after download needs the Gatekeeper step above;
- Samples every 2 seconds (SMC every 4 seconds), entirely on this machine.

## Layout

```
Sources/main.swift      menu bar app (AppKit + SwiftUI panel + sampling)
Sources/smc-helper.c    SMC temperature reader (C)
build.sh                one-shot build (swiftc + clang + signing)
dist/                   local packaging output (releases live on the Release page)
```

## License

[MIT](LICENSE)
