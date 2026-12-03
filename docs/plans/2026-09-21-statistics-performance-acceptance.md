# NetPulse 统计与性能改造 —— 验收说明

对应计划：`docs/plans/2026-09-21-statistics-performance.md`
验收日期：2026-09-21
环境：macOS 14 (arm64e)，Swift 6.1 / swift-tools 5.9，release 构建

---

## 0. 结论摘要

1. 计划第 2–5 节的代码改造**已全部落地**，并带有回归测试（21 项，全绿）。
2. 新增两处诚实的"未分配/未归属"账目，替代原先的静默漏算与错误归属。
3. 轮询核心每轮 CPU 从 **147.1 µs 降到 53.6 µs（−64%）**；其中系统态（内核）时间从
   55.1 µs 降到 27.1 µs（−51%），对应"每轮重复系统查询"的实际减少。
4. 在真实的 2 秒采样节律下，整机侧 CPU 差异**低于 `ps` 计时分辨率**，未观测到可测差异；
   本说明不承诺"绝对 0% CPU"（见 §2.2）。
5. 仓库 HEAD 未新增任何提交；用户原有未提交改动完整保留。
6. 用户账本文件在整轮基准与替换运行中哈希不变，未被污染。

---

## 1. 逐条状态核对

### 1.1 停机与基线

| 计划条目 | 状态 | 证据 |
|---|---|---|
| 记录现有运行路径与未提交改动 | 完成 | `git status`：12 个 M + 4 个 ??，HEAD 仍为 `5403767` |
| SIGTERM 正常退出，等待刷盘与子进程回收 | 完成 | `AppDelegate.swift:43-49`（DispatchSourceSignal→`terminate`）、`AppDelegate.swift:71-84`（`pollQueue.sync` 内 `wifiMonitor.stop()`+`flush()`，再 `processAggregator.shutdown()`）；`Scripts/clean.sh` 改为 `osascript quit` → SIGTERM → 升级 `pkill -TERM`，不再直接 SIGKILL |
| 保留用户已有改动，不创建自动提交 | 完成 | HEAD 无新提交（`git log --oneline -1` 未变） |
| 保存当前 release 二进制用于新旧基准 | 完成 | 改动前的 `.build/release/NetPulse`（sha256 `d672545a…`）与 `build/NetPulse.app` 已抢救至 `/tmp/netpulse-baseline/`；旧二进制内**不含** `monthUnassignedIn` 符号，新二进制含，确认基准确为修复前版本 |

### 1.2 进程统计修复（ProcessAggregator / ProcessNetworkCollector / ProcessTrafficStore）

| 计划条目 | 状态 | 证据 |
|---|---|---|
| 回归测试覆盖 Helper 退出、新 PID、同名重启、零流量基线、采集失败恢复 | 完成 | `Tests/NetPulseTests/ProcessTrafficTests.swift` 6 项 |
| 成功快照按 PID + 原始名求差，之后归并应用 | 完成 | `ProcessAggregator.swift:178-205`（`Identity(pid:name:)` 求差）→ `:122-129` 归并 |
| 首次全局快照仅建立基线，之后新出现进程计入当前计数 | 完成 | `ProcessAggregator.swift:195` `guard initialized else { continue }`；新 PID `reset = true` 取当前值 |
| 成功快照替换基线，失败保留基线 | 完成 | `:202` `previous = current` 仅在成功后执行；`:115-118` 失败直接返回，不触碰 `accumulator` |
| 零流量进程仍参与基线 | 完成 | `:194` 对所有样本写入 `current`（含 0 值） |
| 校验 nettop 退出状态与表头 | 完成 | `ProcessNetworkCollector.swift:47` 校验 `terminationReason/terminationStatus`；`:66-72` 校验表头形态 |
| 初始化采样移至后台串行队列 | 完成 | `ProcessAggregator.swift:37-39` `queue.async`（原为在调用方线程同步执行，即阻塞主线程） |
| 热模式跳过冷采样 | 完成 | `:82` `guard !self.isHotMonitoring else { return }` |
| 短时间重复请求复用结果 | 完成 | `:111-113` 1 秒内复用 `cachedRates` |
| 一轮批量入账、统一日期、一次刷盘决策 | 完成 | `ProcessTrafficStore.swift:83-97` `addTrafficBatch` 单次 `queue.sync` + 单次 `checkDayRollover(now:)` + 单次刷盘判定 |
| 冷采样不计算实时排行 | 完成 | `ProcessAggregator.swift:135` `guard realtime else { cachedRates = []; return ([], []) }` |
| 不将通用 Electron/WebKit 武断归属 | 完成 | 已删除 `Electron → VS Code` 与 `com.apple.WebKit → Safari` 两条规则（`git show HEAD` 对照）；仅保留 `Code Helper → VS Code`（VS Code 专有 helper 名） |
| 跨午夜进程差值不冒充今日用量 | 完成 | `:121` 计算 `sameDay`；`:134` 跨日时传空数组，不写入今日 |
| 不为短命进程提高采样频率 | 完成 | 采样节律固定为冷 60 s / 热 1.5 s，未新增定时器 |

### 1.3 批量账本与跨期恢复（TrafficStore / WiFiTraffic）

| 计划条目 | 状态 | 证据 |
|---|---|---|
| 完整样本批量提交：三口径 + Wi-Fi + 检查点在一次 `queue.sync` 内 | 完成 | `TrafficStore.swift:191-207` `applySample` |
| 30 秒刷盘策略不变 | 完成 | `:205` `>= 30` 触发；`:355-372` 原子写 + 失败保留 dirty |
| 统一传入采样日期 | 完成 | `applySample(deltas:intervalStart:now:checkpoint:…)`，`now` 由聚合器传入 |
| 日期边界缓存 | 完成 | `:137-141` `dayInterval/monthInterval/cachedDay/cachedMonth/cachedTimeZone`；`:423` 命中即早退（稳态不再调用 `DateFormatter`） |
| 正常一轮只轮转一次 | 完成 | `:423` 早退守卫 |
| 同日 → 今日/本月/总计 | 完成 | `:214-224` |
| 同月跨日 → 本月/总计 + 本月未分日 | 完成 | `:225-228` `monthUnassignedIn/Out` |
| 跨月 → 总计 + 跨期未分配 | 完成 | `:229-231` `totalUnassignedIn/Out` |
| 旧 JSON 新字段 optional 兼容 | 完成 | 4 个未分配字段 + `primaryInterface`/`wifiInterfaces` + `wifi` 均为 Optional；**未新增任何非可选字段**，升级不会解码失败丢账 |
| 失败写入继续保留 dirty | 完成 | `:363-366` 失败分支不置 `isDirty = false` |
| Wi-Fi 同日离线流量记为未归属 | 完成 | 离线时 `WiFiAttribution` 返回空 → `WiFiLedger.add(identity: nil)` → key `unknown` / 名称"未归属 Wi-Fi" |
| Wi-Fi 跨日不冒充今日 Wi-Fi | 完成 | `applySample:200` 要求 `intervalStart >= day.start` 才入 Wi-Fi 台账 |
| 重置今日同步扣除月/总中的今日贡献 | 完成 | `:262-265` `min()` 保护式扣减 |
| 不重算历史用户数据 | 完成 | 仅在本次增量路径上记账，无历史回填 |
| 测试同日/跨日/跨月/旧 JSON/重置/持久化恢复 | 完成 | `TrafficStoreTests` 6 项 + `WiFiTrafficTests` 5 项 |

### 1.4 网卡差值与采样调度（TrafficAggregator / SysctlNetworkCollector / AppDelegate）

| 计划条目 | 状态 | 证据 |
|---|---|---|
| 失败样本不推进成功时间或覆盖检查点 | 完成 | `TrafficAggregator.swift:86-91` 失败即 return，不更新 `lastSnapshots/lastPollTime/lastUptime`，并注释说明不得用空值覆盖已持久化检查点 |
| 速率使用单调时钟的成功样本间隔 | 完成 | `:93` `elapsed = tick - lastUptime`（`systemUptime`），非墙钟 |
| 初始化失败保留旧 checkpoint，首次成功再恢复 | 完成 | `:104` 仅在 `lastSnapshots == nil` 且存在 checkpoint 时才追补；失败样本不写入 checkpoint |
| 退出失败不把旧计数器打上新时间 | 完成 | 同 `:86-91`：失败样本不产生新 checkpoint |
| 网卡新出现/复位计入可见当前计数 | 完成 | `:156-159` `difference()` 在 `previous == nil` 或计数回退时返回当前值 |
| 离线追补不再要求同日 | 完成 | `:104-111` 无 `isDateInToday` 限制 |
| 跨重启只补当前启动可见数据 | 完成 | `:106-107` `sameBoot` 为假时起点取开机时刻 |
| 主路由复用 SCDynamicStore、支持 IPv6 fallback、无路由不硬编码 en0 | 完成 | `:23-34` 复用同一 `SCDynamicStore` 会话，`["IPv4","IPv6"]` 顺序回退，查不到返回 `nil`（旧代码每次轮询 `SCDynamicStoreCreate` 且回退硬编码 `"en0"`） |
| 路由切换区间不猜测 | 完成 | `:117` `trustedPrimary` 仅在 `!uncertain && primary == lastPrimary` 时成立 |
| 开机时间缓存 | 完成 | `:43` `private let bootTime: Int64`，构造时取一次（旧代码每轮 `getSystemBootTimeSec()`） |
| 一次遍历汇总三种口径 | 完成 | `:119-124` 单次遍历内累加 `.all/.physical/.primary`（旧代码 3 次口径循环 + 1 次活动口径循环 = 4 遍） |
| 面板关闭不构造月图表 | 完成 | `:187` `detailsVisible ? store.getMonthDailyHistory(...) : []` |

### 1.5 展示与性能核验

| 计划条目 | 状态 | 证据 |
|---|---|---|
| 面板打开请求完整快照 | 完成 | `AppDelegate.swift:161-165` `setDetailsVisible(true)` → `state(at:)` 带图表 |
| 关闭停止生成图表 | 完成 | `AppDelegate.swift:173` `setDetailsVisible(false)` |
| 菜单栏格式化结果不变时不重绘 | 完成 | `StatusBarController.swift:194` 文本相同即返回；`Formatter.swift` 未改动 |
| 标注应用排行为采样估算 | 完成 | `PopoverViewController.swift:471` "📊 今日应用用量估算 (Top 3)" |
| 说明 Wi-Fi 未归属 / 主路由 / all 口径限制 | 完成 | `PopoverViewController.swift:551` 口径提示；Wi-Fi 卡片"仅 Wi-Fi · 含局域网"；权限按钮 |
| 显示跨日未分配月用量 | 完成 | `PopoverViewController.swift:545-549` "🗓️ 本月: … · 待分日 …" + toolTip 说明跨月未分配 |
| 旧/新核心轮询 release 基准 | 完成 | 见 §2 |
| 先规格审查再代码质量审查 | 完成 | 见 §3、§4 |
| 修复重要问题后跑 swift test / release 构建 / 签名验证 | 完成 | 见 §5 |

---

## 2. 性能基准

### 2.1 轮询核心微基准（release，同机同源）

方法：分别用 **HEAD 源码快照**与**当前源码**各构建一个 release 基准程序，把 `main.swift`
临时替换为驱动真实轮询核心的计时器（真实 sysctl、真实 SCDynamicStore、真实 DateFormatter，
无桩替身），以 `getrusage` 计量。预热 1 次不计入，计时 5000 轮，3 轮重复。

| 模式 | 每轮 wall (µs) | 每轮 CPU (µs) | 每轮 user (µs) | 每轮 sys (µs) |
|---|---|---|---|---|
| **旧核心**（每次轮询都构建月图表） | 194.6 / 187.5 / 194.6 → **192.3** | 147.5 / 145.6 / 148.1 → **147.1** | 92.5 | 55.1 |
| **新核心 · 面板关闭**（生产常态） | 69.5 / 69.8 / 68.1 → **69.1** | 53.7 / 53.7 / 53.4 → **53.6** | 26.5 | 27.1 |
| **新核心 · 面板打开**（与旧核心同口径） | 111.1 / 112.7 / 127.4 → **117.1** | 96.0 / 97.0 / 99.2 → **97.4** | 70.0 | 27.4 |

结论（三条可分辨的结论）：

1. **生产常态（面板关闭）每轮 CPU 降 64%**（147.1 → 53.6 µs）。
2. **面板打开时也有 34% 的下降**（147.1 → 97.4 µs）；这部分不是靠"少画图"省出来的。
3. **内核态时间减半**（55.1 → 27.1 µs，−51%），直接对应"每轮重复系统查询"的减少；
   user 态在面板打开时降 24%，在面板关闭时降 71%（月图表数组分配 + `DateFormatter` 的省下部分）。

基准口径说明：该基准以高得多的频率调用 `poll()`（而非真实 2 s 节律），目的是把每轮的
固定开销放大到可测量。两棵树在同一循环形状下执行同类工作，相对比较成立；但**不可**由
"每轮 53.6 µs"直接外推为真实 2 s 节律下的 CPU 占用。

### 2.2 真实 2 秒节律整机对照

方法：直接把旧 / 新 release 可执行文件各跑 2 轮 × 95 s（覆盖一次 60 s 冷采样），
`CFFIXED_USER_HOME` 指向隔离目录，每 0.25 s 采样父进程累计 CPU 与 RSS。

| 轮次 | 累计 CPU (s) | CPU 占比 | peak RSS |
|---|---|---|---|
| 旧 #1 | 0.23 | 0.2420 % | 30.9 MB |
| 旧 #2 | 0.26 | 0.2731 % | 33.1 MB |
| 新 #1 | 0.26 | 0.2736 % | 32.9 MB |
| 新 #2 | 0.24 | 0.2523 % | 33.2 MB |
| **旧均值** | 0.245 | **0.2576 %** | 32.0 MB |
| **新均值** | 0.250 | **0.2630 %** | 33.1 MB |

**结论：本窗口内未观测到可测的 CPU/RSS 差异，且不把它包装成"新核心更省"。**

三点依据，避免误读：

1. 同一核心的**轮间离散度**（旧核心 0.242 % vs 0.2731 %，跨度 0.031 pp）**大于**新旧核心
   之间的均值差（0.005 pp）——差异落在噪声里。
2. 这与 §2.1 是自洽的：每轮省下 93.5 µs，在 2 s 节律下等于 0.0047 % CPU，而 `ps` 的
   `cputime` 分辨率为 10 ms，在 95 s 窗口上等价于 **0.0105 %**——**预测的收益本身低于测量分辨率**。
3. 因此本节的正确读法是"**在 2 s 节律下测不出差异**"，而不是"新核心 CPU 更低"。真正的
   收益体现在**每次唤醒要做的活少 64 %**（短唤醒、更快回到空闲），这在 `ps` 的百分比口径里
   看不见。按计划要求，此处**不承诺"绝对 0 % CPU"**。

另：进程账本证明进程统计链路在本轮基准中真实工作——隔离目录下
`process_traffic.json` 各轮分别归集到 19 / 24 / 20 / 25 个应用（总计 121 MB / 251 MB /
2 MB / 413 MB）。其中 `new2` 轮次出现了独立的 **`Electron`** 条目（239 MB），正是删除
`Electron → VS Code` 武断归属规则后的可见结果。

### 2.3 每轮系统交互次数（代码级核对）

| 每轮 2 s 轮询 | 旧核心 | 新核心 | 依据 |
|---|---|---|---|
| `sysctl(NET_RT_IFLIST2)` 调用 | 2 次（先探长、再读取） | **1 次**（缓冲复用，仅 ENOMEM 时扩容） | `SysctlNetworkCollector.swift:30-39` vs `git show HEAD:…:29-38` |
| `sysctl(KERN_BOOTTIME)` | 1 次/轮 | **0 次**（构造时缓存一次） | `TrafficAggregator.swift:43` vs HEAD `recordCurrentCheckpoint` |
| `SCDynamicStoreCreate` | 1 次/轮（新建会话） | **0 次/轮**（会话复用） | `TrafficAggregator.swift:23-25` vs HEAD `detectPrimaryInterface` |
| `SCDynamicStoreCopyValue` | 1 次/轮 | 1 次/轮 | 同上 |
| 网卡映射表遍历 | 4 遍（3 口径 + 活动口径） | **1 遍** | `TrafficAggregator.swift:119-124` |
| `DateFormatter.string` | ≈10 次/轮（5 次 `checkRollovers` × 2） | **0 次/轮**（日期边界缓存命中） | `TrafficStore.swift:420-432` |
| `queue.sync` 次数 | ≈5 次/轮（3 口径 + `getRecord` + `getMonthDailyHistory`） | 1 次提交（+ 读取时 1–2 次） | `TrafficStore.swift:191` |
| 月图表数组构造 | 每轮一次（31 元素） | **仅面板打开时** | `TrafficAggregator.swift:187` |

### 2.4 nettop 子进程启动次数（插桩精确计数）

第一版整机基准用 0.25 s 轮询 `pgrep -P <pid> -x nettop` 计数，结果恒为 0。**这是测量方法
失效，不是功能未跑**：实测 nettop 单次 **wall 仅 ~31 ms**（`/usr/bin/time` 三次 real
0.03/0.03/0.02 s；用 `getrusage(RUSAGE_CHILDREN)` 独立复核 5 次 wall 31.2–33.9 ms），
远低于 0.25 s 采样周期；同一轮次的进程账本已证明数据真实产出（见 §2.2 末）。

⚠️ 注意区分两个量：**wall ≈ 31 ms，而 CPU ≈ 34–42 ms**（`getrusage(RUSAGE_CHILDREN)`
独立复核 5 次：37.6 / 34.6 / 34.7 / 33.4 / 33.8 ms；Swift 侧循环 20 次：38.0 / 41.0 ms）。
CPU 略大于 wall 说明 nettop 在其短暂生命周期内**吃满约一个核**。早先用 `/usr/bin/time -p`
读到的 `user 0.02` 是 10 ms 精度下的低估，不要据此估算成本——**nettop 是整个应用 60 秒
预算中最大的一项**（详见 §7）。

改用插桩精确计数：在两棵源码树中把 `nettopPath` 改为可被环境变量覆写的路径，指向一个
"追加一行后 `exec /usr/bin/nettop`"的 shim 脚本，从而对每次真实调用计数。同样的插桩分别
施加于 HEAD 源码与当前源码，保证可比。

| 阶段（同一 harness 驱动） | 旧核心 | 新核心 |
|---|---|---|
| 构造时基线采样 | 1 | 1 |
| 触发一次冷采样 | 1 | 1 |
| 热模式运行 8 s | 6 | 6 |
| **热模式激活期间触发一次冷采样（3 s 窗口）** | **3**（2 次热采样 + **1 次冗余冷采样**） | **2**（2 次热采样 + **0 次冷采样**） |

两轮重复结果完全一致（旧 3 / 新 2）。

结论：
- 冷路径与热路径的单次启动次数**两版相同**（冷 1 次/轮、热 1 次/1.5 s），未回归。
- 唯一差异是被计划指明的冗余项：**面板打开期间每 60 s，旧核心会多启动一次完整 nettop
  冷采样，新核心跳过**（`ProcessAggregator.swift:82` 的 `guard !self.isHotMonitoring`）。
- 本次改造**没有**取消热采样，所以"热模式下的 nettop 启动次数"不会降到 0；这是设计选择，
  不是遗留缺陷。

---

## 3. 代码质量审查发现与修复

本次接管后新发现并修复的问题：

1. **死代码 `TrafficStore.saveIfNeeded()`** —— 计划改造新引入、全仓库无调用点，且注释
   （"Called only after all scopes…"）与实际控制流不符（`applySample` 已承担该职责），已删除。
2. **死代码 `ProcessTrafficStore.addTraffic(appName:)`** —— 其唯一调用方（旧 `ProcessAggregator`）
   已被本次改造移除，成为重复入口，已删除；现由 `addTrafficBatch` 单一路径入账。
3. **死代码 `ProcessAggregator.flush()`** —— 原有调用点 `AppDelegate.applicationWillTerminate`
   已改为 `shutdown()`（含最终采样 + 刷盘），该包装方法被架空，已删除。

经核对**未发现**需要修改的并发/正确性问题（逐项核验记录）：所有 `queue.sync` 调用点均无
嵌套同步（`flushAsync` 使用 `queue.async`，不在 `sync` 内再进 `sync`）；`poll()` 仅在
`pollQueue` 上执行，`ProcessAggregator` 仅在自有串行队列上执行；`WiFiNetworkMonitor` 的
CoreWLAN 回调经 `queue.async` 转发，避免在 `stop()` 的 `queue.sync` 内重入死锁。

### 3.1 额外验证：nettop 解析器与真实输出的契约

新解析器改为**严格模式**（表头不符、字段不可解析、PID 重复 → 整份快照判失败 → 保留基线），
风险是"真机输出与契约不符 → 永久返回 nil、进程统计静默失效"。因此对真实输出做了契约核验：

```
$ /usr/bin/nettop -P -L 1 -J bytes_in,bytes_out
,bytes_in,bytes_out,
configd.104,3033,2273,
apsd.134,801843,163253,
airportd.172,0,0,
...
```

对真实输出逐行套用解析器断言，结果：

- 表头在第 0 行，字段 `['', 'bytes_in', 'bytes_out', '']` → 满足 `parts[0].isEmpty &&
  parts[1] == "bytes_in" && parts[2] == "bytes_out"`；
- 全部数据行可解析（`all lines valid: True`，失败 0 条），`name.pid` 用 `lastIndex(of: ".")`
  正确分离；
- 全快照无重复完整标识（`duplicate full ids: 0`），不会误触"重复即判失败"；
- 输出中确有**零流量行**（本轮 23 行），说明"零流量进程仍参与基线"这条设计有实际意义。

结论：严格解析在真机输出上不会误判失败，`collect()` 不会持续返回 nil。

### 3.2 额外验证：旧 JSON 升级不丢账

`ScopeRecord` 新增的 4 个未分配字段、`HardwareCheckpoint` 新增的 2 个字段、
`TrafficStoreModel` 新增的 `wifi` **全部为 Optional，未新增任何非可选字段**。因此旧
`traffic_v2.json`（0.2.0 格式）可被新版本解码，不会因解码失败而整份丢账。
用户现有账本实测包含 `wifi` 键、`records` 三口径齐全、`checkpoint` 仅有旧字段——
即"新字段缺失"的形态可正常读入（`TrafficStoreTests.testLegacyCheckpointAndMissingRecordsPersistIntegrityRepair`）。


---

## 4. 验收命令与结果

| 命令 | 结果 |
|---|---|
| `swift test` | **21 项全部通过**，0 失败（`ProcessTrafficTests` 6 / `TrafficAggregatorTests` 4 / `TrafficStoreTests` 6 / `WiFiTrafficTests` 5） |
| `swift build`（debug） | `Build complete!`，变更文件**无任何警告** |
| `./Scripts/build_app.sh` | `Build complete! (9.90s)` → 打包并 ad-hoc 签名成功 |
| `codesign --verify --deep --strict --verbose=2 build/NetPulse.app` | `valid on disk` / `satisfies its Designated Requirement`；`Identifier=com.ww.NetPulse`、`flags=0x2(adhoc)`、Info.plist entries=12 |
| `git diff --check` | 无空白/冲突残留（clean） |
| `open build/NetPulse.app` | 启动成功，状态栏实例就绪 |
| `pgrep -fl NetPulse` | **恰好 1 个实例**：`17343 /Users/huangwei/Desktop/PythonProjects/NetPulse/build/NetPulse.app/Contents/MacOS/NetPulse` |
| `ps -o pid=,ppid=,state=,comm=` | `17343 1 S …/build/NetPulse.app/Contents/MacOS/NetPulse`（正常休眠态，无子进程） |
| `ps -axo pid,ppid,state,comm`（僵尸检查） | 全局仅 1 个 `<defunct>`：pid 1143，父进程为 `verge-mihomo`（Clash Verge），启动于 11:28:58，**早于本次工作数小时且与 NetPulse 无父子关系**；NetPulse 全程无子进程、无遗留 nettop |
| 跨冷采样周期观察（75 s） | `process_traffic.json` 在启动后 **60 s 整**被改写（15:06:58）→ 冷采样与刷盘按时发生；`traffic_v2.json` 按 2 s 轮询 + 30 s 刷盘节奏更新（15:07:30） |
| 生产账本内容核对 | `checkpoint` 已含新字段 `primaryInterface: en0`、`wifiInterfaces: ["en0"]`；`wifi` 台账存在且日期为 `2026-09-21`；三口径 `records` 齐全；`monthUnassignedIn: None`（当日无跨日增量，符合预期） |

补充记录：整轮基准与替换运行期间，用户账本文件哈希前后一致
（`traffic_v2.json` 5522c2c8…、`process_traffic.json` 8af5fc02…），**未被基准污染**；
基准全程使用 `CFFIXED_USER_HOME` 隔离目录。仓库 HEAD 未新增任何提交（仍为 `5403767`）。

---

## 5. 已知不可恢复信息与限制（诚实标注）

以下限制**不能靠提高采样密度消除**，本次改造只做到"不猜测、明确标注"：

1. **两次 nettop 采样之间已退出的短命进程**：其流量只能落在外层网卡账目，无法归属到 App。
2. **系统重启前未持久化且已消失的计数器**：`sysctl` 网卡计数器在重启后归零，重启前的尾段
   无法恢复。本次改造通过"检查点与账本同一次原子写"把丢失窗口压到 ≤30 s，但无法归零。
3. **没有午夜样本时的精确日分配**：跨午夜的增量进入"本月未分日"，跨月进入"跨期未分配"，
   面板以"待分日"标注。系统在同一自然日内日期回退（改时区/改时钟）也归入未分配。
4. **离线期间的 SSID 与主路由变化**：离线区间只能整体记为"未归属 Wi-Fi"，无法还原中途换网。
5. **路由切换区间**：`primary` 口径只统计可确认的连续区间；切换当轮不计入 `primary`，
   与 `physical/all` 存在口径差。
6. **进程"今日"账目在午夜的一次跳变**：跨午夜那一轮的进程差值不写入任何一天（丢弃 ≤30 s
   的 App 级用量）。这是"不冒充今日"的代价，过程行改改造无更细粒度可依。
7. **`all` 口径可能重复计算隧道流量**，`physical` 口径包含局域网流量；均在面板 toolTip 标注。
8. **绝对 0% CPU 不作承诺**：2 s 轮询 + 30 s 检查点 + 60 s 冷采样本身有固定成本。
9. **热模式下 nettop 子进程启动次数**：为维持 1.5 s 热榜刷新，热模式期间仍会周期性拉起
   nettop；本次改造只是**跳过冗余的冷采样**，不是取消热采样。
10. **App Nap / 系统休眠导致的轮询延迟 >6 s** 时，该轮 `primary` 口径主动让路（不计入），
    以避免错误归属；代价是长尾期间 `primary` 会低于 `physical`。

---

## 6. 未能验证 / 待人工确认

- **GUI 交互路径未经自动化验证**：面板 Wi-Fi 卡片、定位权限按钮、月图表在真实点击下的
  渲染，仅通过代码核对与启动观察，未做自动化 UI 断言（无 UI 测试目标）。
- **CoreWLAN 授权后的 SSID 归因**：需要用户在弹出的系统权限对话框中授权后才能真实产生
  "已归属 Wi-Fi"账目；未授权时全部落入"未归属"，这一路径已按设计实现但未经真实授权验证。
- **跨真实午夜的自然轮转**：测试通过注入时钟覆盖（`TrafficStoreTests`），未等待真实午夜。

---

## 7. 稳态运行开销简报（60 秒预算）

测试机：MacBook Air (M1)，8 核，16 GB。全部为 release 实测，隔离 `CFFIXED_USER_HOME`。

### 7.1 单次事件成本（微基准，`getrusage` 自测 + `RUSAGE_CHILDREN` 计子进程）

| 事件 | 单次本进程 CPU | 单次子进程 CPU | 每 60 s 次数 |
|---|---|---|---|
| 2 秒网卡轮询（采样代码本身） | **54 µs** | 0 | 30 |
| 2 秒轮询计入主线程派发后在真实应用中的实际开销 | **1.0–1.5 ms** | 0 | 30 |
| 菜单栏重绘（仅在显示数字变化时） | **≈3.3 ms/次** | 0 | 最多 30（实测疯长期 26） |
| 60 秒冷进程采样 · nettop | — | **35–42 ms** | 1 |
| 60 秒冷进程采样 · 解析 + 入账 | **≈1.0 ms** | — | 1 |
| 账本原子写盘（3.4 KB 真实规模） | **0.32–0.40 ms** | 0 | 2 |
| Wi-Fi 身份刷新（CoreWLAN 查询） | 0.12 ms | 0 | 1 |
| 菜单栏格式化（不重绘也执行） | 0.02 ms | 0 | 30 |

**60 秒内"工作脉冲"合计约 34 次**：30 次 2 秒轮询 + 1 次冷采样（含 1 个子进程创建）+ 2 次写盘 +
1 次 CoreWLAN 查询。即平均**每 1.8 秒一次**。

### 7.2 整机占用（真实应用，直接测量）

| 口径 | 60 秒 CPU | 单核 | 8 核整机 |
|---|---|---|---|
| 长期均值（运行 30.2 分钟，含启动） | 73 ms | 0.1224 % | **0.0153 %** |
| 稳态 60 秒窗口（自身，含菜单栏） | 50 ms | 0.0832 % | **0.0104 %** |
| 加计 nettop 子进程 | **≈89–92 ms** | ≈0.15 % | **≈0.019 %** |
| 极端：显示数字持续变化（实测疯长期） | 130–220 ms | 0.22–0.37 % | 0.027–0.046 % |

### 7.3 关键结论

1. **单次最贵的是 nettop（35–42 ms），占总开销约 43 %，且它每 60 秒只跑一次。**
   次数最多的 2 秒轮询反而是最便宜的（54 µs）。"次数"与"成本"完全错位。
2. **最大的可变项是菜单栏重绘**：单次 ≈3.3 ms（2 秒轮询采样代码的 60 倍）。
   关闭呈现后 60 秒自身 CPU 从 130 ms 降到 40–50 ms（同一二进制、单一开关验证）。
   幸运的是它已被 `updateViewText` 的"文本未变即返回"守卫抑制——长期运行时显示的是
   GB 级数字，变化很慢，因此**稳态实测 50 ms 与"关闭呈现"的 40–50 ms 基本重合**，
   说明真实使用中重绘极少发生。
3. **本进程 54 µs 的采样代码与真实应用 1.0–1.5 ms/tick 之间存在约 1 ms 差额，
   未进一步分解**：已排除采样代码本身（微基准）与菜单栏呈现（开关对照），
   剩余指向 GCD 定时器唤醒 + `DispatchQueue.main.async` 派发 + AppKit 运行循环唤醒。
   该差额在 `cputime` 10 ms 分辨率下每窗口仅 1–2 格，**不敢断言更多**。
4. **整机语境**：同时刻整机 30.1 % 忙（user 17.58 % + sys 12.52 %）；单进程 CPU 前列为
   WorkBuddy Helper 42.0 %、kernel_task 23.0 %、WindowServer 14.8 %、微信 12.4 %、WeType 10.8 %。
   NetPulse 的 0.01–0.019 % 比这些低 2–3 个数量级。
5. **功耗不做量化**：本简报只给 CPU 时间与唤醒次数，**不换算电池百分比**——那需要功耗仪，
   不能由 CPU 时间推断。可以确定的是：31 次/60 秒的定时器唤醒（网卡轮询给了 200 ms leeway、
   冷采样给了 5 s leeway，允许内核合并唤醒）是设计上已被考虑过的量级。

### 7.4 测量方法与踩坑记录（供复核）

- 整机 A/B 若从进程启动即开始计时，会把启动瞬态（Swift/AppKit 初始化、账本解码、首次 nettop）
  摊入均值，得到的数字显著高于稳态。**必须先静置 10–15 秒再开窗**——这是第一版"0.2576 %"
  与后来"0.0832 %"差异的主因。
- 受控剥离用三个开关（均在隔离源码树内，**未改动项目源码**）：
  `NP_NO_TIMERS`（关两个周期性定时器）、`NP_NO_WIFI`（不初始化 CoreWLAN 监视器）、
  `NP_NO_UI`（`render()` 直接返回）。同一二进制 + 单一开关，避免跨二进制差异。
- nettop 的 CPU 不能用 `/usr/bin/time -p` 估（10 ms 精度会低估成 20 ms），
  必须用 `getrusage(RUSAGE_CHILDREN)`：5 次独立复核 33.4–37.6 ms，Swift 侧 38.0–41.0 ms。
- ⚠️ 该 35–42 ms 与机器当时的进程/套接字数量相关，换机器或高负载时会变；不要当常数用。


---

## 8. 采样频率可调性的实测约束（改频率前必读）

### 8.1 网卡轮询降频会静默废掉两个功能（已实测）

`TrafficAggregator.swift:114` 的 `elapsed > 6` 是**为 2 秒节律标定**的（允许丢约 3 拍）。
把轮询间隔改成 10 s 而**不动这个阈值**，实测后果：

| 指标 | 2 秒节律（真实应用基线） | 10 秒节律（实测） |
|---|---|---|
| `physical` 累计 | 有数据 | 1,368,064 B |
| `primary` 累计 | 达 `physical` 的约 95 % | **0 B**（占比 0.00 %） |
| Wi-Fi 台账条目 | 3 个真实 SSID + `unknown` | **仅 `unknown`** |

根因链：轮询间隔 > 6 s → 每拍 `elapsed` ≈ 间隔 > 6 → `uncertain` 恒为真 →
- `trustedPrimary = nil` → `.primary` 收不到任何字节；
- `uncertain` 同时作为 `uncertainInterval` 传给 `WiFiAttribution.destinations`，
  该函数 `guard !uncertainInterval` 直接返回空 → 所有 Wi-Fi 流量落进"未归属"。

**反证（用于确认"唯一能进 primary 的是退出时那次 poll"）**：退出前手动 poll 发生在最后一次
定时器 tick 之后，间隔 < 6 s，因此能把那一小段 delta 计入 `primary`。

| 终止距最后 tick | `primary.todayIn` |
|---|---|
| 4 s（< 6，被信任） | 38,912 B |
| 8 s（> 6，被拒绝） | **精确为 0** |

结论：降频**必须同时**把阈值放宽到 ≥ 3 × 新间隔（10 s → 30 s，30 s → 90 s）。
但该阈值的语义是"容忍丢几拍仍相信主路由未变"——**放宽等于按比例削弱
"路由切换不猜测"的保护**：30 s 节律下，路由切换后最长 90 s 的流量可能被错归到 `primary`。
这不是"改个数字"。

### 8.2 网卡轮询降频的真实收益

- **CPU 几乎不省**：30 次轮询合计 1.6 ms/60 s，仅占总量 3.7 %。
- **省的是唤醒次数**：30 次/分 → 6 次/分（10 s）或 2 次/分（30 s）。
- **附带收益**：菜单栏重绘上限同步降到 6 或 2 次/分。重绘单次 ≈3.3 ms，是应用内最贵的
  可变项；但稳态下本就极少发生（稳态 50 ms ≈ 关闭呈现的 40–50 ms），只有显示数字
  狂跳时才省得多。
- ⚠️ 收益无法换算成电池百分比（需功耗仪）。只能说唤醒次数下降。

### 8.3 nettop 降频的取舍（与轮询不同，它动的是数据完整性）

- 无 8.1 那种阈值耦合：`ProcessAggregator.swift:111` 的 1 秒判定是**下限去重**，放宽间隔安全。
- **常驻进程完全不受影响**：累加器按 `(pid, 原始名)` 对绝对计数器求差，
  微信/飞书/Chrome 这类进程无论间隔 60 s 还是 300 s 都精确。
- **受影响的是两次采样之间生灭的短命进程**（命令行工具、构建脚本、curl）：
  间隔越大越可能整个漏掉，漏算窗口与间隔成正比。
- **被忽略的副作用**：进程账本刷盘由采样触发，故刷盘间隔 = 采样间隔。
  60 s → 300 s 后，崩溃最多丢 300 秒的按应用数据（当前是 ≤60 秒）。
- 跨午夜被整体丢弃的窗口，也从 ~2 s 放大到 ~采样间隔。
- 收益：nettop 是最大单项（39 ms/60 s，占 43 %）。60 s → 120 s 省约一半；
  → 300 s 省约 80 %。

### 8.4 建议

| 目标 | 动作 | 代价 |
|---|---|---|
| 省电 / 少唤醒 | 网卡轮询 2 s → 10 s，**同时**把 `elapsed > 6` 改为 30 | 实时速率颗粒度变粗；主路由保护阈值放宽 5 倍 |
| 折中（推荐） | **只把 60 s 冷采样放宽到 120 s** | nettop 成本减半；短命进程漏算窗口翻倍；无阈值耦合需改 |
| 省 CPU | 动 nettop | "今日应用用量估算"变糊——它是唯一的按应用分账手段 |
| 维持现状 | 不动 | 当前 0.12 % 单核，比 WindowServer（14.8 %）低两个数量级 |

**不建议为了"0.12 % 看起来有点多"而降频**：为此牺牲口径可信度或功能完整性不划算。

---

## 9. 2026-09-22 Wi-Fi 记账修复的复核

复核对象：当日对 `WiFiTraffic` / `WiFiNetworkMonitor` / `TrafficAggregator` / `TrafficStore` /
`PopoverViewController` 的改动（`git status` 中这 5 个文件 + 2 个测试文件的当日修改）。
复核结论基于：代码审查 + 30 项单测 + 同一套微基准重跑 + **生产账本实测**。

### 9.1 修复是否有效：有效，且有两类独立证据

**修的两个问题**

| # | 问题 | 修法 | 依据 |
|---|---|---|---|
| 1 | **全局 generation 连坐**：任一网卡身份变化，会让**所有**网卡在该区间丢失归属 | `WiFiNetworkMonitor.generations` 按接口维护；`WiFiAttribution.destinations(identities:generations:…)` 逐接口判定 | `testPerInterfaceGenerationIsolation` |
| 2 | **跨日 Wi-Fi 字节被静默丢弃**：`applySample` 的 `else` 分支原本什么都不做 | 新增 `WiFiPendingLedger`，跨日/跨月/时钟回拨区间按 `dateReason`+`networkReason` 入待定账本 | `testCrossMonthAndClockSkewPending`、`testMidnightRotationPreservesPending`、`testConservationOfTotalAndWiFiAttribution` |

问题 2 是"计少了"的主因：凡 `intervalStart` 不在今天的区间（离线恢复、跨午夜、休眠）整段消失。
**生产账本里现有一条 26.7 小时、5,609,428,992 B 的 `crossDay` 待定区间**——这条在旧版会凭空不见。

**证据 A：生产数据上守恒精确成立**

```
physical 今日  收 2,266,691,584   发 900,686,848
Wi-Fi   今日  收 2,266,691,584   发 900,686,848     ← 逐字节相等（100.00%）
```
（本机只有 en0 处于 active，`physical` 即 Wi-Fi 网卡。）

**证据 B：两侧记账互相吻合**

| 账目 | 值 |
|---|---|
| `wifiPending` 待定合计 | 5,609,428,992 B |
| `physical.monthUnassigned` 合计 | 5,609,561,088 B |
| 差 | 132,096 B（**0.0024%**） |

两条独立账目对同一段跨日流量给出几乎相同的值，差异来自两次记账的截断点不同。

**证据 C：归属质量**——归属率 **97.77%**，未归属仅 2.23%，且原因已细分：
`ssidUnavailable` 62,495,744 B（88%）、`unknown` 8,134,656 B、`networkChanged` 10,240 B。

### 9.2 新增性能开销：约 0.1–0.3 µs/轮，整轮测不出增加

同一套 harness、同机、隔离 `CFFIXED_USER_HOME`，与 09-21 数据直接对照：

| 项目 | 09-21（改动前） | 09-22（改动后） | 判定 |
|---|---|---|---|
| 2 秒轮询整轮（面板关闭） | 53.3 / 54.4 / 54.7 µs | 48.4 / 48.7 / 48.8 / 49.1 / 49.9 µs | 无增加（见下方说明） |
| 2 秒轮询整轮（面板打开） | 95.8 µs | 96.5 µs | 持平 |
| 冷采样 · 本进程 | 1,067 µs | 1,027 µs | 持平 |
| 冷采样 · nettop 子进程 | 38.2 ms | 38.6 ms | 持平 |
| 刷盘（约 3.8 KB 账本） | 350 µs | 358 µs | 持平（+2%） |
| Wi-Fi 身份刷新 | 113 µs | 119 µs | 持平（噪声内） |
| 菜单栏格式化 + 宽度测量 | 20.9 µs | 20.3 µs | 持平 |

> ⚠️ 整轮 48.9 µs 比 54.1 µs 低 **不能归因于本次改动**：两版 harness 都未在紧循环里产生
> 非零接口增量，因此 `addWiFiInternal` 的台账写入在两边都没有执行，差异属测量漂移。

**新增代码的隔离成本（09-22 新测）**

| 新增路径 | 单次成本 |
|---|---|
| 按接口归属计算 `WiFiAttribution.destinations` | **0.23 µs** |
| 台账写入 · 已归属 | 1.12 µs |
| 台账写入 · 未归属（含 `breakdown`） | 1.22 µs → **breakdown 净增 0.10 µs** |
| `wiFiPendingSnapshot()`（仅面板打开时调用） | 0.59 µs |

**端到端复测**（关闭菜单栏呈现口径，隔离出采样与记账路径）

- 09-21：40 / 50 ms per 60 s
- 09-22：20 / 40 / 30 ms per 60 s

两组都处在 `ps cputime` 的 10 ms 分辨率附近，**未观测到增加**。

> 含菜单栏呈现的"新实例"口径（09-21：130/150/220/130 ms；09-22：110/90 ms）**不可比**——
> 该口径被重绘次数主导（显示数字从 0 攀升时每 2 秒几乎都变），与本次改动无关。

**账本体积**：待定账本最坏情况（20 条区间）给持久化文件加约 **3.8 KB**；刷盘成本随体积弱增长
（1.4 KB → 258 µs；3.8 KB → 355 µs），即生产账本从约 3.6 KB 增至最多约 8 KB，
折算每 60 秒增加约 **0.14 ms**，可忽略。

### 9.3 复核发现的问题（需决策，未擅自改动）

**问题 1（主要）：`wifiPending` 没有任何轮转或清空路径。**
- `checkRollovers()` 只轮转 `model.wifi`，**不触碰 `wifiPending`**。
- 与之对称的三口径"未分配"账目（`records.*.monthUnassigned*`）**会**在跨月时被重置——
  这个不对称看起来是遗漏而非决定。
- `resetWiFiToday()` 同样不清 pending；面板上没有任何清除入口。
- 后果：那条 5.6 GB / 26.7 小时的待定记录会**永久**留在面板上，橙色
  "日期待定：X（不计入今日）"只增不减。`intervals` 上限 20 条后溢出折进
  `aggregatedBytes*`，故显示值无上界。
- 另：标签语义偏了——它显示的是**历史累计**待定，而"（不计入今日）"读起来像当日状态。

**问题 2（小）：原因标签被 `ssidUnavailable` 遮蔽。**
`TrafficAggregator.poll()` 中：

```swift
for iface in monitor.interfaces where monitor.identities[iface] == nil && reasons[iface] == nil {
    reasons[iface] = .ssidUnavailable
}
```
`destinations()` 只为出现在 `identities` 里的接口写 `reasons`；因此当区间本身是离线恢复、
但那一刻恰好读不到 SSID 时，原因被标成"名称不可用"。生产数据中那条 26.7 小时的区间
**本应标"离线恢复"**，实际是 `ssidUnavailable`（`identityName` 也为 `None`）。
建议让网络不确定原因优先于 `ssidUnavailable`。仅影响标签，不影响字节数。

**问题 3（极小）：** `wiFiPendingSnapshot()` 未调用 `checkRollovers()`，而 `wiFiSnapshot()` 有。
当前只读无副作用；若日后给 pending 加轮转则会产生不一致，建议补上以保持一致。

### 9.4 复现方法

1. 复制源码树到 `/tmp`，把 `Sources/NetPulse/main.swift` 换成成本 harness（同模块 `internal` 可访问），
   `swift build -c release`，以 `CFFIXED_USER_HOME` 指向隔离目录运行。
2. harness 用 `getrusage(RUSAGE_SELF)` 与 `getrusage(RUSAGE_CHILDREN)` 分别记本进程与子进程 CPU；
   预热 1 次不计时。
3. 整轮测量必须在同一二进制上加环境开关做对照，且**先静置 10–15 秒**跳过启动瞬态。
4. 生产守恒核对：直接比对 `records.physical` 与 `wifi.records` 的收/发四元组。

---

## 10. 2026-09-22 缺口修复记录（承接 §9）

### 10.1 修复清单

| # | 缺口 | 修法 | 位置 |
|---|---|---|---|
| 1 | `wifiPending` 无轮转/清空路径 | 改为**两段式**：`monthString` + 本月视图随月轮转折入 `lifetimeBytesIn/Out`（与 `records.*.monthUnassigned*` / `totalUnassigned*` 对称）；`clearMonth()` 供清空；「清空 Wi-Fi 账目」按钮一并清本月待定、保留终身累计 | `WiFiTraffic.swift` `TrafficStore.checkRollovers/resetWiFiToday` `PopoverViewController` |
| 2 | 原因标签被 `ssidUnavailable` 遮蔽 | 抽出纯函数 `WiFiAttribution.fallbackReason(networkUncertain:networkReason:)`：网络不确定时保留网络原因，否则才标名称不可用 | `WiFiTraffic.swift` `TrafficAggregator.poll` |
| 3 | `wiFiPendingSnapshot()` 未调 `checkRollovers()` | 补上，与 `wiFiSnapshot()` 一致 | `TrafficStore.swift` |
| 4 | **（复核中新发现）`sameBoot` 判据不可靠** | 见 §10.2 | `TrafficAggregator.swift` |

测试：**30 → 39 项全过**，构建无警告。

### 10.2 新发现的严重问题：`kern.boottime` 秒数比对导致整机累计被重复计入

**原实现**（`TrafficAggregator.swift`）用 `checkpoint.bootTimeSec == bootTime` 判断"是否同一轮开机"。
该判据不成立：`kern.boottime` 由 `(墙钟 − uptime)` 反算，**在睡眠/唤醒与 NTP 步进时会跳变**。
本机实测：30 秒内稳定不变，但数分钟内变化 1 秒；跨一次唤醒的跳变可达数分钟。

判据一旦失败，代码会把**整机自开机以来的累计计数器**当作一轮增量：

```swift
deltas[name] = difference(current.bytesIn, sameBoot ? checkpoint.ifaceBytesIn[name] : nil)  // nil ⇒ 取绝对值
```

**复现**（人为把 `bootTimeSec` 拉开 1000 秒，但检查点确实写于本轮开机内）：

| 场景 | secAgree | writtenThisBoot | sameBoot | `monthUnassigned` 变化 |
|---|---|---|---|---|
| A 秒数一致、检查点 5 分钟前 | true | true | true | 不增长 |
| **B 秒数差 1000 s、检查点 5 分钟前** | false | true | **修复前 false → true** | **修复前 +6,090,249,216 B** |
| C 真重启（检查点来自上一次开机） | false | false | false | +6.1 GB（**设计如此**：计数器已归零） |

**修复**：判据改为"**检查点是否写于本轮开机之内**"——这是它自己的时间戳能直接回答的问题，
与 boot 秒数漂移无关：

```swift
let bootInstant = Date(timeIntervalSince1970: Double(bootTime))
let bootSecondsAgree = abs(checkpoint.bootTimeSec - bootTime) <= bootTimeToleranceSec
let writtenThisBoot  = checkpoint.timestamp >= bootInstant.addingTimeInterval(-Double(bootTimeToleranceSec))
let sameBoot = bootSecondsAgree || writtenThisBoot       // 取并集，两个方向都兜住
```

容差 300 s 作为墙钟微调余量。真重启时 `bootSecondsAgree` 与 `writtenThisBoot` 同时为假 →
仍按设计使用绝对值并把起算点夹到开机时刻（且 `difference()` 对计数器归零本就安全）。

### 10.3 真实账本受影响情况

本机账本在修复前已被该缺陷污染（本轮重建重启时又叠加一次）：

| | 值 |
|---|---|
| 15:01:47 重启前 `monthUnassigned` | 5,609,561,088 B |
| 15:01:47 重启后 `monthUnassigned` | **11,677,228,032 B**（+6,067,666,944 B，即整机自开机累计） |
| `wifiPending` 区间数 | 1 → **2**（多出的一条与原有条目时间范围几乎完全重叠） |
| 修复后再次重启 | 待定区间仍 2 条 / 11,677,008,896 B，`monthUnassigned` 仍 11,677,228,032 B —— **完全不变** ✓ |

**注意**：历史上创建的 `wifiPending` 条目本身也是这类"整机累计追补"的产物
（起点均为开机时刻），因此这两个辅助账目的现状值是**膨胀的**，且无法事后可靠拆分出合法部分。
两条处置路径：

1. **不动（默认）**：`monthUnassigned*` 跨月自动清空，`wifiPending` 现已随月轮转，
   两个膨胀值会在 **10 月 1 日归零**。
2. **立即归零这两个辅助账目**（先备份账本）。需要明确授权。

**未擅自改动用户账本数据。**

### 10.4 复现方法

1. 源码树复制到 `/tmp`，在 `TrafficAggregator` 的 `sameBoot` 计算处插入 env 门控日志
   （打印 `checkpoint.bootTimeSec` / `bootTime` / `secAgree` / `writtenThisBoot` / `sameBoot`）。
2. 取真实账本副本，改写 `checkpoint.bootTimeSec = 当前 kern.boottime − Δ`、
   `checkpoint.timestamp = 现在 − N 小时`（注意该字段是 **2001 纪元秒**），放入隔离 `CFFIXED_USER_HOME`。
3. 启动 11 秒后 SIGTERM，读日志与账本，对照 `monthUnassigned` 增量。
4. 判据是否生效：B 场景应给出 `writtenThisBoot=true ⇒ sameBoot=true` 且 `monthUnassigned` 不增长。
