# NetPulse Wi-Fi 分项流量少计修复说明 (docs/WIFI_TRAFFIC_FIX.md)

本文档记录针对 NetPulse 按不同 Wi-Fi 分别统计流量时少计问题的审定实施方案、技术设计、兼容性策略、测试覆盖与实机验证限制。

---

## 1. 核心设计与技术实现

### 1.1 跨日/跨月/时钟回拨 Wi-Fi 独立账本 (`WiFiPendingLedger`)
- **根因消除**：彻底废除原实现中 `intervalStart < day.start` 时直接跳过 `addWiFiInternal` 的静默丢弃逻辑。
- **日期与网络归属解耦 (`WiFiPendingInterval`)**：
  - 独立记录 `dateReason: WiFiDateReason`（`.crossDay`、`.crossMonth`、`.clockSkew`）与 `networkReason: WiFiUncertainReason?`；
  - 跨午夜正常 2 秒同 SSID 连续采样时，保持已知网络身份（`identityKey` 与 `identityName` 完整保留，`networkReason` 为 `nil`）；仅当网络自身不确定时记录 `networkReason`；
  - 保留起止时间 (`startDate`, `endDate`) 与收发字节 (`bytesIn`, `bytesOut`)。
- **上限压缩防无限增长**：
  - 内存与存储中最多保留最近 20 条详细区间记录；
  - 超出部分自动压入 `aggregatedBytesIn/Out` 并维护 `min(startDate, endDate)` 与 `max(startDate, endDate)` 的绝对时间跨度，同时保留 `aggregatedDateReasons` 与 `aggregatedNetworkReasons`，做到**绝不静默删除任何 1 字节**，完全守恒。
- **轮转隔离**：
  - 每日零点 `WiFiLedger.rotate` 仅清空今日账本，`WiFiPendingLedger` 保持独立存在，不受日切影响；
  - 随 `TrafficStoreModel` 与 Checkpoint 一并原子化刷盘写入 `traffic_v2.json`。

### 1.2 归属安全与保守处理
- **严格防御 A → B → A 误归属**：
  - 严格遵守安全准则：**严禁以离线/休眠前后 SSID 相同就推断中途网络未变**；
  - 经历 `offline`（冷启动恢复）或 `elapsed > 6`（长间隔/睡眠）时，区间增量一律保守归入 `unknown`，分别标记为 `.restartRecovery` 或 `.sampleGap`，绝不盲目归属。
- **事件保守失效与网卡隔离**：
  - 撤回单凭前后读取相同 SSID 就不失效的激进优化；
  - `ssidDidChange`、`linkDidChange`、`powerStateDidChange` 均按对应接口调用 `invalidateInterface` 保守失效；
  - 保留按接口隔离收益（`en1` 事件不污染 `en0`），文档明确：链路抖动仍保守归为 `unknown`（`.networkChanged`），不假定中途网络连续。

### 1.3 `unknown` 细分与 UI 呈现
- **细分有界字典 (`breakdown`)**：
  - `WiFiTrafficRecord` 内部维护 `breakdown: [String: TrafficDelta]?`；
  - 后续出现的多种未知原因分别独立累加，不再被首个原因独占覆盖；
  - 旧 JSON 升级兼容：旧 unknown 记录中无 breakdown 的历史字节，在 JSON 反序列化解码阶段（`WiFiLedger.init(from decoder:)`）安全迁移至 `.unknown` 历史原因，**绝不重标旧字节**，避免周期性心跳每 2 秒全表重复 reduce。
- **UI 精简与文案修正**：
  - 汇总标题精简为：“今日 Wi-Fi 合计: X”（明确来自账本求和，不声称独立硬件对账证明）；
  - 待定标题精简为：“日期待定：X（不计入今日）”，tooltip 展示时间范围、收发量、已知归属/未知原因及压缩汇总；
  - 未归属行：单原因显示对应名称，多原因显示“未归属 Wi-Fi (多种原因)”，tooltip 列出各原因具体收发数值；文案更新为“名称不可用”。

---

## 2. 数据与协议兼容性 (Compatibility)

1. **旧 JSON 反序列化**：
   - `TrafficStoreModel` 新增 `public var wifiPending: WiFiPendingLedger?`，缺失时自动解码为 `nil`；
   - `WiFiTrafficRecord` 新增可选 `breakdown`，旧版没有该字段的记录完全平滑兼容；
   - `WiFiPendingInterval` 支持旧版本 `reason` 键的自动映射降级解码。
2. **迁移与原子保存**：
   - 读取旧版 `traffic_v2.json` 时，旧 unknown 记录原样保留；
   - 首次写入时原子升级为新版结构，零数据损坏。

---

## 3. 测试覆盖与实机验证 (Verification)

在 `Tests/NetPulseTests/WiFiTrafficTests.swift`、`TrafficStoreTests.swift`、`ProcessTrafficTests.swift`、`TrafficAggregatorTests.swift` 中全面采用固定注入时钟与真实时钟覆盖以下场景（共 30 项测试，全部执行通过）：
1. `testMixedReasonsAndLegacyUnknownMigration`: 验证旧 unknown 升级后继续累加不同原因，旧字节不被重标且多原因独立统计；
2. `testCrossMonthAndClockSkewPending`: 验证跨月（`.crossMonth`）与时钟倒退（`.clockSkew`）进入 pending 并成功重载；
3. `testMidnightRotationPreservesPending`: 验证跨越零点（`checkRollovers` 轮转）后，今日清空但 pending 账本完整保留；
4. `testCompactionUnorderedTimeRangeAndConservation`: 验证倒序时间下时间范围 `min/max` 计算正确，压缩统计保留且字节 100% 守恒；
5. `testLongIntervalAndOfflineCannotBlindlyAttributeEvenIfSameSSID`: 验证离线/长休眠保持 unknown，防 A → B → A 盲目归属；
6. `testPerInterfaceGenerationIsolation`: 验证单网卡变动不污染其他网卡；
7. `testConservationOfTotalAndWiFiAttribution`: 验证总增量数学全守恒 $\sum \text{SSID} + \sum \text{unknown} + \sum \text{pending} == \Delta_{total}$；
8. `testOldJSONCompatibilityAndOrderedWrites`: 验证旧版 JSON 无缝迁移；
9. `testLegacyPendingJSONDecoding`: 验证早期缺少 `aggregatedDateReasons`/`aggregatedNetworkReasons` 的 pending JSON 解码成功并保留全部累计字节；
10. `testLegacyPendingJSONInTrafficStore`: 验证包含早期 pending 结构的完整 TrafficStoreModel 稳定解码。

测试结果：
- `swift test --disable-sandbox`: 30/30 tests passed (0 failures, 0 unexpected).
- `swift build -c release`: 编译成功，输出二进制 `.build/release/NetPulse`。

---

## 4. 性能微基准与开销评估 (Performance Benchmark)

基准测试脚本路径：`/tmp/wifi_traffic_bench/bench.swift`
基准测试输出结果：`/tmp/wifi_traffic_bench/result.txt`

同机 `-O` 优化编译微基准（对比 `/tmp/netpulse_baseline_1790047984`，200,000 次操作，5 轮中位数）：
- **已知 SSID 累加**：
  - 基线：54.34 ns/op (10.87 ms / 200k)
  - 新版：71.21 ns/op (14.24 ms / 200k)（增量 +16.87 ns/op）
- **未知 Wi-Fi 累加**：
  - 基线：39.74 ns/op (7.95 ms / 200k，无细分字典)
  - 新版：226.79 ns/op (45.36 ms / 200k，含多原因 breakdown 维护，历史数据迁移置于解码阶段 `WiFiLedger.init(from decoder:)` 完成，避免每 2 秒重复全表 reduce)
- **基准范围说明与性能边界**：
  - **测试范围限定**：71~227 ns 仅为纯内存账本 `.add()` 累加操作的微基准开销，**不代表**应用整轮采样轮询（含 `sysctl`/`getifaddrs` 系统调用、网络监控 IPC 或定时器心跳调度）的总耗时；
  - **累加开销评估**：内存账本累加自身耗时在纳秒级，相较于 2 秒心跳周期占比极小，不引入可感知的累加计算负担；
  - **UI 与对象优化**：隐藏 Popover 时通过 `detailsVisible` 守卫跳过 WiFi 汇总计算，并复用全局单一 `DateFormatter` 避免周期性对象实例化开销。系统实际整体资源开销（CPU/RSS）以后续长效运行时监控为准。

---

## 5. 切换上线与运行基线 (Production Switch)

- **切换执行与上线状态**：
  - 原进程（PID 17343）优雅退出，新进程（PID 60629）已拉起运行；
  - 运行路径：`/Users/huangwei/Desktop/PythonProjects/NetPulse/build/NetPulse.app/Contents/MacOS/NetPulse`；
  - 签名与 Mach-O UUID：代码签名有效，UUID `FA8CF849-93EF-3A9E-848A-C86EA43FA7BF` 与 release 构建完全一致；
  - 临时 Staging 目录已迁移归档至备份产物目录，避免源码工作区残留构建产物。
- **数据连续性与备份验证**：
  - 私有备份目录：`/tmp/netpulse_backup_switch_1790057516`（权限 `700`，内含旧 app 与完整用户数据备份）；
  - 数据文件正常推进：`checkpoint.timestamp` 从 811750253 推进至 811750409，历史总累计（366.2 GB）及今日累计保持守恒推进，未出现异常归零。
- **运行时监控抽样与局限**：
  - 抽样资源：CPU 0.0%，RSS 25,120 KB；
  - **边界说明**：短时静态观测不等于长期复杂网络场景无回退，真实物理网卡长期负载及休眠唤醒行为以后续长周期采样监控为准。

---

## 6. 后续修订（2026-09-22 晚）

本节记录 §1–§5 之后针对本方案缺口所做的修订；完整证据（复现方法与实测数据）见
`docs/plans/2026-09-21-statistics-performance-acceptance.md` §9–§10。

1. **待定账本改为两段式并可轮转。** 原实现只增不减：`checkRollovers` 不触碰 `wifiPending`，
   `resetWiFiToday` 也不清它，面板无清除入口，故显示值无上界。现新增 `monthString` 与
   `lifetimeBytesIn/Out`；跨月时本月视图折入终身累计后清空，与三口径
   `monthUnassigned*` / `totalUnassigned*` 的月度语义对齐。旧 JSON 无 `monthString` 时
   **采用当月、不折入累计**，避免升级瞬间搬走仍在展示的数据。
   - 面板文案改为「本月待定：X（不计入今日）」，tooltip 另列「终身累计待定」；
   - 「清空今日 Wi-Fi」按钮改名「清空 Wi-Fi 账目」，一并清本月待定、保留终身累计。
2. **未归属原因不再被 `ssidUnavailable` 遮蔽。** 新增纯函数
   `WiFiAttribution.fallbackReason(networkUncertain:networkReason:)`。原先若离线恢复区间
   恰好发生在读取 SSID 失败时，原因会被误标为「名称不可用」而丢失真实的网络原因。
3. **`wiFiPendingSnapshot()` 补调 `checkRollovers()`**，与 `wiFiSnapshot()` 保持一致。
4. **修正"是否同一轮开机"的判据（本次最重要）。** 原判据
   `checkpoint.bootTimeSec == bootTime` 不可靠：`kern.boottime` 由 `(墙钟 − uptime)` 反算，
   在睡眠/唤醒与 NTP 步进时会跳变（本机实测：数分钟内变化 1 秒，跨一次唤醒可达数分钟）。
   判据失配时，`difference(current, nil)` 会把**整机自开机以来的累计计数器**当作一轮增量，
   一次启动即可让 `monthUnassigned` 膨胀约 6 GB 并追加一条与既有条目重叠的待定区间。
   现改为「**检查点时间戳是否落在本轮开机之内**」（`checkpoint.timestamp >= bootInstant − 容差`），
   并与秒数一致（容差 300 秒）取**并集**兜底。真重启时两者同为假，仍按原设计使用绝对值
   并把起算点夹到开机时刻。

> 注意：§1.3 中「待定标题精简为『日期待定』」与 §5 中记录的进程 PID 均已被本节修订取代。
