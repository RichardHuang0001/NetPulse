# NetPulse Statistics & Performance Implementation Plan

> **For Hermes:** Use subagent-driven-development skill to implement this plan task-by-task.

**Goal:** 修复可恢复的严重漏算和错误归属，在既有采样频率下减少重复工作，完成测试、替换运行和清理。

**Architecture:** 保留 sysctl 64 位采集与 2 秒轮询、nettop 冷 60 秒/热 1.5 秒以及 30 秒原子存盘。先按进程身份求差再归一化；网卡成功样本、检查点和账本一起提交。跨日无法精确拆分的增量进入未分配账目，不按时间比例捏造每日用量。

**Tech Stack:** Swift 5.9+, AppKit, SystemConfiguration, CoreWLAN, XCTest；无新增依赖、常驻 helper 或定时器。

## 1. 停机与基线

- 记录现有运行路径与未提交改动；SIGTERM 正常退出，等待刷盘与子进程回收。
- 保留用户已有改动，不创建包含这些改动的自动提交。
- 保存当前 release 二进制用于隔离的旧版/新版采样基准，完成后删除临时目录。

## 2. 进程统计修复（ProcessAggregator / ProcessNetworkCollector / ProcessTrafficStore）

- 回归测试先覆盖 Helper 退出、新 PID、同名重启、零流量基线、采集失败恢复。
- 成功快照按 PID + 原始名求差，之后归并应用；首次全局快照仅建立基线，之后新出现的进程计入当前计数。
- 成功快照替换基线，失败保留基线；零流量进程仍参与基线；校验 nettop 退出状态和表头。
- 初始化采样移至后台串行队列；热模式跳过冷采样，短时间重复请求复用结果。
- 一轮批量入账、统一日期和一次刷盘决策；冷采样不计算实时排行。
- 不将通用 Electron/WebKit 武断归属于 VS Code/Safari。
- 跨午夜的进程差值不冒充今日精确用量，记录无法分日的限制；不为短命进程提高采样频率。

## 3. 批量账本与跨期恢复（TrafficStore / WiFiTraffic）

- 引入完整样本批量提交：三口径、Wi-Fi 和检查点在一次 queue.sync 内更新，30 秒刷盘策略不变。
- 统一传入采样日期；日期边界缓存；正常一轮只轮转一次。
- 同日区间进入今日/本月/总计；同月跨日区间进入本月/总计及本月未分日；跨月区间进入总计及跨期未分配。
- 旧 JSON 新增字段用 optional 兼容；失败写入继续保留 dirty。
- Wi-Fi 同日离线流量记为未归属，跨日不冒充今日 Wi-Fi。
- 重置今日同步扣除月/总累计中的今日贡献，保持新产生账本的一致性；不重算历史用户数据。
- 测试同日、跨日、跨月、旧 JSON、重置与持久化恢复。

## 4. 网卡差值与采样调度（TrafficAggregator / SysctlNetworkCollector / AppDelegate）

- 失败样本不推进成功时间或覆盖检查点；速率使用单调时钟的成功样本间隔。
- 初始化失败保留旧 checkpoint，首次成功再恢复；退出失败不把旧计数器打上新时间。
- 网卡新出现/复位计入可见的当前计数，接口持续缺失的尾段无法恢复则文档说明。
- 离线追补不再要求同日；跨重启只补当前启动可见数据，不声称恢复关机前未采到的数据。
- 主路由复用 SCDynamicStore，支持 IPv6 fallback，无路由时不硬编码 en0；路由切换区间和离线主路由无法恢复则不猜测。
- 开机时间缓存；一次遍历汇总三种口径；面板关闭不构造月图表。

## 5. 展示与性能核验

- 面板打开请求完整快照，关闭停止生成图表；菜单栏格式化结果不变时不重绘。
- 标注应用排行为采样估算；说明 Wi-Fi 未归属、主路由与 all 口径限制；显示跨日未分配月用量。
- 对旧/新核心轮询做同环境 release 基准，检查重复系统查询、进程启动次数、CPU/RSS；结果记录到验收说明，不承诺绝对 0% CPU。
- 先规格审查再代码质量审查；修复所有重要问题后运行 swift test、release 构建和签名验证。

## 6. 替换、启动与清理

- 执行 Scripts/build_app.sh，成功后立即 open build/NetPulse.app。
- 确认只运行一个目标路径 NetPulse，无本次工作遗留的 nettop 或僵尸进程；观察跨冷采样周期与账本刷盘。
- 删除临时基准程序与构建缓存（保留最终 app、源码、测试和计划），报告验证结果与不能靠稀疏采样消除的限制。

## 验收命令

```sh
swift test
./Scripts/build_app.sh
codesign --verify --deep --strict build/NetPulse.app
open build/NetPulse.app
pgrep -fl NetPulse
ps -axo pid,ppid,state,comm
git diff --check
```

已知不可恢复信息：两次 nettop 采样之间已退出的进程、系统重启前未持久化且已消失的计数器、没有午夜样本时精确的日分配、离线期间的 SSID/主路由变化。使用诚实的估算/未分配说明，不用更密采样掩盖限制。
