import Foundation

/// 实时应用网速快照
public struct RealtimeAppRate: Sendable {
    public let appName: String
    public let rateInBytesPerSec: UInt64
    public let rateOutBytesPerSec: UInt64
    public let isProxy: Bool
    public let bundleIdentifier: String?
    public let bundlePath: String?
    public var totalRate: UInt64 { rateInBytesPerSec + rateOutBytesPerSec }

    public init(appName: String, rateInBytesPerSec: UInt64, rateOutBytesPerSec: UInt64,
                isProxy: Bool = false, bundleIdentifier: String? = nil, bundlePath: String? = nil) {
        self.appName = appName
        self.rateInBytesPerSec = rateInBytesPerSec
        self.rateOutBytesPerSec = rateOutBytesPerSec
        self.isProxy = isProxy
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
    }
}

public final class ProcessAggregator {
    private let collect: () -> [ProcessRawSample]?
    private let collector: ProcessNetworkCollector?
    private let store: ProcessTrafficStore
    private let resolver = ProcessIdentityResolver()
    private let queue = DispatchQueue(label: "com.ww.NetPulse.processaggregator", qos: .utility)
    private var accumulator = ProcessSnapshotAccumulator()
    private var lastSuccessDate: Date?
    private var lastSuccessUptime: TimeInterval?
    private var lastAttemptUptime: TimeInterval?
    private var cachedRates: [RealtimeAppRate] = []
    private var hotTimer: DispatchSourceTimer?
    private var coldTimer: DispatchSourceTimer?
    private var isHotMonitoring = false

    public convenience init(collector: ProcessNetworkCollector, store: ProcessTrafficStore) {
        self.init(store: store, collector: collector, establishBaseline: true, collect: collector.collect)
    }

    convenience init(store: ProcessTrafficStore, establishBaseline: Bool = true,
                     collect: @escaping () -> [ProcessRawSample]?) {
        self.init(store: store, collector: nil, establishBaseline: establishBaseline, collect: collect)
    }

    private init(store: ProcessTrafficStore, collector: ProcessNetworkCollector?, establishBaseline: Bool,
                 collect: @escaping () -> [ProcessRawSample]?) {
        self.collector = collector
        self.collect = collect
        self.store = store
        if establishBaseline {
            queue.async { _ = self.sampleAndAggregate(realtime: false) }
        }
    }

    var recoveryNotice: String? { store.recoveryNotice }

    /// 启动高频热模式监听（面板展开时优先使用常驻 PTY 流式采集，避免反复 fork/exec）
    public func startHotMonitoring(onUpdate: @escaping ([RealtimeAppRate], [AppTrafficRecord], [AppTrafficRecord]) -> Void) {
        queue.async {
            guard !self.isHotMonitoring else { return }
            self.isHotMonitoring = true

            // 先立即下发当前日榜、周期榜与已有缓存，避免空白闪烁
            let initialDaily = self.store.topDailyApps(limit: 50)
            let initialCycle = self.store.topCycleApps(limit: 50)
            let initialRates = self.cachedRates
            DispatchQueue.main.async {
                onUpdate(initialRates, initialDaily, initialCycle)
            }

            if let collector = self.collector,
               collector.startStreaming(intervalSeconds: 2, onSample: { [weak self] samples in
                   guard let self else { return }
                   self.queue.async {
                       guard self.isHotMonitoring else { return }
                       let (r, d, c) = self.ingestWithCycle(samples: samples, realtime: true,
                                                             now: Date(), uptime: MonotonicSample.current().monotonic)
                       DispatchQueue.main.async {
                           onUpdate(r, d, c)
                       }
                   }
               }) {
                return
            }

            // 回退路径（如单元测试注入闭包或 PTY 创建失败）
            let (realtime, daily) = self.sampleAndAggregate()
            let cycle = self.store.topCycleApps(limit: 50)
            DispatchQueue.main.async {
                onUpdate(realtime, daily, cycle)
            }

            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 1.5, repeating: .milliseconds(1500), leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in
                guard let self = self, self.isHotMonitoring else { return }
                let (r, d) = self.sampleAndAggregate()
                let c = self.store.topCycleApps(limit: 50)
                DispatchQueue.main.async {
                    onUpdate(r, d, c)
                }
            }
            timer.resume()
            self.hotTimer = timer
        }
    }

    /// 停止高频热模式（当面板关闭时由 StatusBarController 触发）
    public func stopHotMonitoring() {
        queue.async {
            guard self.isHotMonitoring else { return }
            self.isHotMonitoring = false
            self.collector?.stopStreaming()
            self.hotTimer?.cancel()
            self.hotTimer = nil
        }
    }

    /// 启动后台冷模式定时采样（直接在自有串行队列调度，减少跨队列派发）
    public func startColdMonitoring(intervalSeconds: Int = 60) {
        queue.async {
            self.coldTimer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + .seconds(intervalSeconds),
                       repeating: .seconds(intervalSeconds),
                       leeway: .seconds(5))
            t.setEventHandler { [weak self] in
                guard let self, !self.isHotMonitoring else { return }
                _ = self.sampleAndAggregate(realtime: false)
            }
            t.resume()
            self.coldTimer = t
        }
    }

    /// 后台冷模式周期调用（每 60 秒触发一次，用于后台静默累加各 App 今日与周期用量）
    public func performColdSampling() {
        queue.async {
            guard !self.isHotMonitoring else { return }
            _ = self.sampleAndAggregate(realtime: false)
        }
    }

    /// 获取当前今日 App 累计排行 Top N
    public func getTodayTopApps(limit: Int = 50) -> [AppTrafficRecord] {
        return store.topDailyApps(limit: limit)
    }

    /// 获取当前账单周期 App 累计排行 Top N
    public func getCycleTopApps(limit: Int = 50) -> [AppTrafficRecord] {
        return store.topCycleApps(limit: limit)
    }

    public func setBillingCycleStartDay(_ day: Int, onComplete: (([RealtimeAppRate], [AppTrafficRecord], [AppTrafficRecord]) -> Void)? = nil) {
        queue.async {
            self.store.setBillingCycleStartDay(day)
            if let onComplete {
                let rates = self.cachedRates
                let daily = self.store.topDailyApps(limit: 50)
                let cycle = self.store.topCycleApps(limit: 50)
                DispatchQueue.main.async {
                    onComplete(rates, daily, cycle)
                }
            }
        }
    }

    func resetToday(onComplete: (([RealtimeAppRate], [AppTrafficRecord], [AppTrafficRecord]) -> Void)? = nil) {
        queue.async {
            self.store.resetToday()
            self.cachedRates = []
            if let onComplete {
                let cycle = self.store.topCycleApps(limit: 50)
                DispatchQueue.main.async {
                    onComplete([], [], cycle)
                }
            }
        }
    }

    func handleWillSleep() {
        queue.sync {
            collector?.stopStreaming()
            store.flushSync()
        }
    }

    func shutdown() {
        queue.sync {
            isHotMonitoring = false
            collector?.stopStreaming()
            hotTimer?.cancel()
            hotTimer = nil
            coldTimer?.cancel()
            coldTimer = nil
            _ = sampleAndAggregate(realtime: false)
            store.flushSync()
        }
    }

    /// Snapshot work stays on the utility queue. Failed reads retain both counters and time.
    func sampleAndAggregate(realtime: Bool = true, now: Date = Date(),
                            uptime: TimeInterval = MonotonicSample.current().monotonic)
        -> ([RealtimeAppRate], [AppTrafficRecord]) {
        if let lastAttemptUptime, uptime - lastAttemptUptime < 1 {
            return realtime ? (cachedRates, store.topDailyApps(limit: 50, now: now)) : ([], [])
        }
        lastAttemptUptime = uptime
        guard let rawSamples = collect() else {
            cachedRates = []
            return realtime ? ([], store.topDailyApps(limit: 50, now: now)) : ([], [])
        }
        return ingest(samples: rawSamples, realtime: realtime, now: now, uptime: uptime)
    }

    private func ingestWithCycle(samples rawSamples: [ProcessRawSample], realtime: Bool, now: Date, uptime: TimeInterval)
        -> ([RealtimeAppRate], [AppTrafficRecord], [AppTrafficRecord]) {
        let (rates, daily) = ingest(samples: rawSamples, realtime: realtime, now: now, uptime: uptime)
        return (rates, daily, store.topCycleApps(limit: 50, now: now))
    }

    private func ingest(samples rawSamples: [ProcessRawSample], realtime: Bool, now: Date, uptime: TimeInterval)
        -> ([RealtimeAppRate], [AppTrafficRecord]) {
        lastAttemptUptime = uptime
        let deltas = accumulator.consume(rawSamples, uptime: uptime)
        let dt = max(uptime - (lastSuccessUptime ?? uptime), 0.1)
        let sameDay = lastSuccessDate.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false
        lastSuccessDate = now
        lastSuccessUptime = uptime

        var appDeltas: [String: AppTrafficRecord] = [:]
        for delta in deltas where delta.bytesIn > 0 || delta.bytesOut > 0 {
            let resolved = resolver.resolve(rawName: delta.processName, pid: delta.pid, uptime: uptime)
            var record = appDeltas[resolved.displayName] ?? AppTrafficRecord(
                appName: resolved.displayName,
                isProxy: resolved.isProxy,
                bundleIdentifier: resolved.bundleIdentifier,
                bundlePath: resolved.bundlePath
            )
            record.bytesIn += delta.bytesIn
            record.bytesOut += delta.bytesOut
            if resolved.isProxy { record.isProxy = true }
            if record.bundleIdentifier == nil { record.bundleIdentifier = resolved.bundleIdentifier }
            if record.bundlePath == nil { record.bundlePath = resolved.bundlePath }
            appDeltas[resolved.displayName] = record
        }

        // There is no evidence to split an interval crossing midnight. Establish a new
        // daily baseline instead of attributing previous-day traffic to today.
        store.addTrafficBatch(sameDay ? Array(appDeltas.values) : [], now: now)
        guard realtime else { cachedRates = []; return ([], []) }

        cachedRates = appDeltas.values.map {
            RealtimeAppRate(
                appName: $0.appName,
                rateInBytesPerSec: UInt64(Double($0.bytesIn) / dt),
                rateOutBytesPerSec: UInt64(Double($0.bytesOut) / dt),
                isProxy: $0.isProxyApp,
                bundleIdentifier: $0.bundleIdentifier,
                bundlePath: $0.bundlePath
            )
        }.filter { $0.totalRate > 0 }.sorted { $0.totalRate > $1.totalRate }
        cachedRates = Array(cachedRates.prefix(10))
        return (cachedRates, store.topDailyApps(limit: 50, now: now))
    }
}

/// Diff raw process identities before merging helpers. No per-PID system calls are added.
/// Processes born and gone between snapshots, and same-name PID reuse whose counters
/// exceed the old counters, cannot be distinguished by nettop's snapshot format.
struct ProcessSnapshotAccumulator {
    private struct Identity: Hashable {
        let pid: Int32
        let name: String
    }
    private var previous: [Identity: ProcessRawSample] = [:]
    private var lastSeen: [Identity: TimeInterval] = [:]
    private var initialized = false

    mutating func consume(_ samples: [ProcessRawSample], uptime: TimeInterval = MonotonicSample.current().monotonic) -> [ProcessRawSample] {
        var current: [Identity: ProcessRawSample] = [:]
        var deltas: [ProcessRawSample] = []
        current.reserveCapacity(samples.count)
        for sample in samples {
            let key = Identity(pid: sample.pid, name: sample.processName)
            current[key] = sample
            lastSeen[key] = uptime
            guard initialized else { continue }
            let old = previous[key]
            deltas.append(ProcessRawSample(processName: sample.processName, pid: sample.pid,
                bytesIn: difference(sample.bytesIn, old?.bytesIn),
                bytesOut: difference(sample.bytesOut, old?.bytesOut)))
        }
        // Keep baselines for temporarily absent rows. Bound storage under PID churn.
        previous.merge(current) { _, fresh in fresh }
        previous = previous.filter { uptime - (lastSeen[$0.key] ?? uptime) <= 300 }
        if previous.count > 4096 {
            previous = current
        }
        lastSeen = lastSeen.filter { previous[$0.key] != nil }
        initialized = true
        return deltas
    }

    private func difference(_ current: UInt64, _ old: UInt64?) -> UInt64 {
        guard let old, current >= old else { return current }
        return current - old
    }
}
