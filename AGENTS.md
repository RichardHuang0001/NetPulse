# AGENTS.md — NetPulse 维护与开发指南

本文件面向后续维护者与 AI 编码代理，集中记录 NetPulse 的模块结构、核心不变量、构建发布流程与测试规范（终端用户文档见 [README.md](README.md)）。

## 1. 环境与目标平台

- **语言与框架**：Swift 5.9+ / AppKit（无第三方包依赖，仅 Swift Package Manager）
- **最低系统**：macOS 13.0+（`Package.swift` 中 `.macOS(.v13)`）
- **目标架构**：Apple Silicon (`arm64`)
- **签名方式**：仅 Ad-hoc 本地签名（`codesign --force --deep --sign -`），不使用付费 Developer ID

## 2. 目录与核心模块

`Sources/NetPulse/`：

| 模块 | 职责 |
| :--- | :--- |
| `main.swift` / `AppDelegate.swift` | 应用入口、主轮询定时器（收起 `4.0s` / 展开 `2.0s`）、睡眠/唤醒与关机落账、菜单栏与权限协调 |
| `SysctlNetworkCollector.swift` | 通过 `sysctl(NET_RT_IFLIST2)` 单次系统调用批量采集 64 位硬件字节计数（`InterfaceSnapshot64`），复用预分配 8KB 缓冲区 |
| `InterfaceClassifier.swift` | 识别物理外网接口（Wi-Fi / Wired / Cellular）、隧道（`utun*`）及当前默认路由；提供 `MonotonicSample`（`CLOCK_MONOTONIC_RAW` + `CLOCK_UPTIME_RAW`） |
| `TrafficAggregator.swift` | 核心状态机：`TrafficScope` 过滤、重启/接口重建/索引变更探测、跨日与睡眠未归属增量收敛、Wi-Fi 归因与 `WiFiPermissionStatus` |
| `TrafficStore.swift` | 界面展示聚合结果缓存及按天 / 周期账本持久化接口 |
| `LedgerFile.swift` | `~/Library/Application Support/NetPulse/traffic.json` 原子写入、损坏备份隔离与最近健康快照恢复 |
| `BillingCycle.swift` | 1–31 日自定义结算周期边界解析（短月自动 clamp 至当月最后一天） |
| `WiFiNetworkMonitor.swift` / `WiFiTraffic.swift` | `CWWiFiClient` + `CoreLocation` 授权状态监测、个人热点识别、网络来源归属账本与 `wifi_pending` |
| `ProcessNetworkCollector.swift` | 通过伪终端（PTY）长驻子进程 `nettop -P -n -t external -L 0 -J bytes_in,bytes_out` 消费每进程字节样本（避免重复拉起 `nettop` 开销与管道块缓冲） |
| `ProcessAggregator.swift` / `ProcessIdentityResolver.swift` / `ProcessTrafficStore.swift` | 进程 PID / 代际去重、App Bundle 图标与代理标签识别、分应用日/周期累计存储 |
| `LaunchAtLoginManager.swift` | 通过用户级 `~/Library/LaunchAgents/com.ww.NetPulse.plist` 控制开机自启动（兼容 Ad-hoc 签名并避免系统事件弹窗），关闭时同步清理 `SMAppService.mainApp` |
| `StatusBarController.swift` | V2 对向动态双轨状态栏（`DualLineStatusView`：左轨上传 `#828FFF/#5E6AD2` 底→上，右轨下载 `#34D399/#129468` 顶→下；4 档速率离散重绘）与 `NSPopover` 管理 |
| `ThemePalette.swift` / `PopoverViewController.swift` / `PopoverSubviews.swift` | 自适应深浅色（Linear Dark / macOS Light）动态色板、无滚动自适应高度 Popover、主面板 / 全部应用 / 设置与采集诊断视图 |

`Tests/NetPulseTests/`：
- `AccuracyRegressionTests.swift`、`Stage1FoundationTests.swift`、`Stage2ProcessTests.swift`、`Stage3LedgerTests.swift`
- `TrafficAggregatorTests.swift`、`TrafficStoreTests.swift`、`ProcessTrafficTests.swift`、`WiFiTrafficTests.swift`

## 3. 关键工程不变量

1. **进程与构建生命周期**：
   - 修改代码前及打包编译前，优先使用 `./Scripts/clean.sh` 优雅退出运行中的 `NetPulse` 进程，避免留下孤儿 `nettop` 子进程或旧版副本。
   - 发布构建使用 `./Scripts/build_app.sh`（产物为 `build/NetPulse.app`）；完成后执行 `open build/NetPulse.app`，并确认仅存在 1 个 `NetPulse` 进程。
2. **双时钟与休眠落账**：
   - 真实物理睡眠会冻结 `CLOCK_UPTIME_RAW` 但持续推进 `CLOCK_MONOTONIC_RAW`；`AppDelegate` 监听 `NSWorkspace.willSleepNotification` / `didWakeNotification` / `willPowerOffNotification` 强制冲刷状态。
   - **禁止**对无法证明日期归属的大跨度唤醒增量硬行猜测归属；必须先走未分日 / Wi-Fi 待定账目收敛保护。
3. **重启动与接口重建识别**：
   - 重启判定优先依赖系统 `kern.bootsessionuuid`，不得单凭 wall-clock 与 `uptime` 反推替代；同时校验接口 `interfaceIndex` 与累计计数回退。
4. **测试隔离红线**：
   - 单元测试必须使用临时目录隔离，**严禁**读写宿主用户真实目录 `~/Library/Application Support/NetPulse/`。
   - 默认运行 `swift test` 验证全部用例；如测试依赖环境 home 隔离，可使用临时 `CFFIXED_USER_HOME` / `HOME`。
5. **开机自启动说明**：
   - 由于发布产物仅作 Ad-hoc 签名，每次覆盖更新 `.app` 后 CDHash 会变化，使用 `SMAppService.mainApp` 容易失效；因此 `LaunchAtLoginManager` 固定使用 `/usr/bin/open -a <bundlePath>` 写入用户级 `LaunchAgents` plist。

## 4. 构建与发布脚本

- **开发期全量测试**：
  ```bash
  swift test
  ```
- **打包本地 `.app`**：
  ```bash
  ./Scripts/build_app.sh
  ```
- **生成 GitHub Release 安装镜像（`.dmg` + SHA-256）**：
  ```bash
  ./Scripts/package_release.sh
  # 输出 dist/NetPulse-<version>-macOS-arm64.dmg 与 .sha256（dist/ 已加入 .gitignore）
  ```
- **重建应用图标**：
  ```bash
  swift Scripts/generate_icon.swift /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns
  ```
- 提交前确认 `git diff --check` 无告警，且工作区不提交 `.build/`、`build/`、`dist/`、`.DS_Store` 等构建或系统文件。
