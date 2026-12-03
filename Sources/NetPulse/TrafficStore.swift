import Foundation

/// 统计口径定义
public enum TrafficScope: String, Codable, CaseIterable, Sendable {
    case physical = "physical"   // 推荐：所有活跃物理网卡 (en*)，包含局域网接口收发，规避 VPN 双倍计算
    case primary = "primary"     // 主网卡：仅当前默认路由绑定的网卡 (如当前 Wi-Fi en0)
    case all = "all"             // 全接口：所有非本地回环网卡 (包含 utun* 虚拟隧道)

    public var displayName: String {
        switch self {
        case .physical: return "物理网卡 (Physical en*)"
        case .primary:  return "主路由网卡 (Primary Route)"
        case .all:      return "所有非回环网卡 (All Interfaces)"
        }
    }
}

public struct TrafficDelta: Codable, Sendable, Equatable {
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public init(bytesIn: UInt64 = 0, bytesOut: UInt64 = 0) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// 每日流量记录
public struct DailyTrafficRecord: Codable, Sendable {
    public var bytesIn: UInt64
    public var bytesOut: UInt64

    public var totalBytes: UInt64 {
        return bytesIn + bytesOut
    }

    public init(bytesIn: UInt64 = 0, bytesOut: UInt64 = 0) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// 供 UI 柱状图消费的单日流量展示模型
public struct DayTrafficItem: Sendable {
    public let dayNumber: Int         // 当月号数 (1...31)
    public let dateString: String     // YYYY-MM-DD
    public let bytesIn: UInt64
    public let bytesOut: UInt64
    public var totalBytes: UInt64 { bytesIn + bytesOut }
    public let isToday: Bool

    public init(dayNumber: Int, dateString: String, bytesIn: UInt64, bytesOut: UInt64, isToday: Bool) {
        self.dayNumber = dayNumber
        self.dateString = dateString
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.isToday = isToday
    }
}

/// 某统计口径下的聚合数据快照
public struct ScopeRecord: Codable {
    public var todayIn: UInt64
    public var todayOut: UInt64
    public var monthIn: UInt64
    public var monthOut: UInt64
    public var totalIn: UInt64
    public var totalOut: UInt64
    public var dateString: String     // YYYY-MM-DD
    public var monthString: String    // YYYY-MM
    public var monthUnassignedIn: UInt64?
    public var monthUnassignedOut: UInt64?
    public var totalUnassignedIn: UInt64?
    public var totalUnassignedOut: UInt64?
    public var dailyHistory: [String: DailyTrafficRecord]? // 按天历史: Key 为 YYYY-MM-DD
    public var hourlyToday: [Int: TrafficDelta]?          // 今日按小时聚合: Key 为 0...23

    public init(dateString: String, monthString: String) {
        self.todayIn = 0
        self.todayOut = 0
        self.monthIn = 0
        self.monthOut = 0
        self.totalIn = 0
        self.totalOut = 0
        self.dateString = dateString
        self.monthString = monthString
        self.dailyHistory = [:]
        self.hourlyToday = [:]
    }
}

/// 硬件检查点（Checkpoint）：记录上次退出或存盘时各网卡的 64 位绝对原始值与开机时间戳
/// 用于在 App 离线退出后重新打开时，精确推算离线期间产生的网络流量并无感追补
public struct HardwareCheckpoint: Codable, Sendable {
    public var timestamp: Date                    // 记录时的时间戳
    public var bootSessionID: String?
    public var ifaceIndices: [String: UInt32]?
    public var ifaceSampleTimes: [String: Date]?
    public var bootTimeSec: Int64                 // 系统开机微秒时间戳（用于比对是否中途关机/重启）
    public var ifaceBytesIn: [String: UInt64]     // 各网卡 64 位绝对输入字节
    public var ifaceBytesOut: [String: UInt64]    // 各网卡 64 位绝对输出字节

    public var primaryInterface: String?
    public var wifiInterfaces: Set<String>?

    public init(timestamp: Date = Date(), bootTimeSec: Int64, ifaceBytesIn: [String: UInt64], ifaceBytesOut: [String: UInt64], primaryInterface: String? = nil, wifiInterfaces: Set<String>? = nil, bootSessionID: String? = nil, ifaceIndices: [String: UInt32]? = nil, ifaceSampleTimes: [String: Date]? = nil) {
        self.bootSessionID = bootSessionID
        self.ifaceIndices = ifaceIndices
        self.ifaceSampleTimes = ifaceSampleTimes
        self.primaryInterface = primaryInterface
        self.wifiInterfaces = wifiInterfaces
        self.timestamp = timestamp
        self.bootTimeSec = bootTimeSec
        self.ifaceBytesIn = ifaceBytesIn
        self.ifaceBytesOut = ifaceBytesOut
    }
}

/// 全局多口径持久化模型
public struct TrafficStoreModel: Codable {
    public var activeScope: TrafficScope
    public var billingCycleStartDay: Int?
    public var records: [String: ScopeRecord]
    public var checkpoint: HardwareCheckpoint?
    var wifi: WiFiLedger?
    public var wifiPending: WiFiPendingLedger?
    public var sourceToday: NetworkSourceLedger?
    public var sourceCycle: NetworkSourceLedger?
    public var lastSaved: Date

    public init(activeScope: TrafficScope = .physical, billingCycleStartDay: Int? = 1) {
        self.activeScope = activeScope
        self.billingCycleStartDay = billingCycleStartDay
        self.records = [:]
        self.checkpoint = nil
        self.wifi = nil
        self.wifiPending = nil
        self.sourceToday = nil
        self.sourceCycle = nil
        self.lastSaved = Date()
    }
}

/// One interval with a shared date boundary for scope accumulation.
struct ScopeTrafficInterval {
    let start: Date
    let deltas: [TrafficScope: TrafficDelta]
}

struct NetworkSourceDelta {
    let key: String
    let name: String
    let kind: NetworkSourceKind
    let intervalStart: Date
    let bytesIn: UInt64
    let bytesOut: UInt64
}

struct TrafficStoreSnapshot {
    let scope: TrafficScope
    let billingCycleStartDay: Int
    let record: ScopeRecord
    let recoveryNotice: String?
    let wifi: WiFiLedger?
    let wifiPending: WiFiPendingLedger?
    let sourceToday: NetworkSourceLedger?
    let sourceCycle: NetworkSourceLedger?
    let monthDailyHistory: [DayTrafficItem]
    let hourlyToday: [Int: TrafficDelta]
}

/// Serial, atomic persistence for traffic and its checkpoint.
public final class TrafficStore {
    private let fileURL: URL
    private let ledgerFile: LedgerFile<TrafficStoreModel>
    private let dateFormatter: DateFormatter
    private let monthFormatter: DateFormatter
    private let queue = DispatchQueue(label: "com.ww.NetPulse.trafficstore", qos: .utility)
    
    private var model: TrafficStoreModel
    private var isDirty: Bool = false
    private var flushScheduled: Bool = false
    private var lastFlushTime: Date
    private let clock: () -> Date
    private var dayInterval: DateInterval?
    private var monthInterval: DateInterval?
    private var cachedDay = ""
    private var cachedMonth = ""
    private var cachedTimeZone: TimeZone?
    private var cachedCycleStartDay: Int = 1
    private var activeCycle: BillingCycle?

    public init(fileURL: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.clock = now
        self.lastFlushTime = now()
        self.dateFormatter = DateFormatter()
        self.dateFormatter.dateFormat = "yyyy-MM-dd"
        self.dateFormatter.locale = Locale(identifier: "en_US_POSIX")

        self.monthFormatter = DateFormatter()
        self.monthFormatter.dateFormat = "yyyy-MM"
        self.monthFormatter.locale = Locale(identifier: "en_US_POSIX")

        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("NetPulse", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        self.fileURL = fileURL ?? dir.appendingPathComponent("traffic_v2.json")

        self.ledgerFile = LedgerFile(url: self.fileURL)
        if let loaded = ledgerFile.load() {
            self.model = loaded
            self.isDirty = ledgerFile.recoveryNotice != nil
        } else {
            self.model = TrafficStoreModel(activeScope: .physical)
            self.isDirty = true
        }

        // 初始确保所有口径的记录对象已就绪并检查跨日/跨月轮转
        ensureRecordsIntegrity()
        if isDirty {
            flushSync()
        }
    }

    var recoveryNotice: String? { ledgerFile.recoveryNotice }

    /// 当前用户选定的统计口径
    public var currentScope: TrafficScope {
        get { queue.sync { model.activeScope } }
        set {
            queue.sync {
                model.activeScope = newValue
                isDirty = true
                flushAsync()
            }
        }
    }

    /// 自定义月度周期起始日（1...31，默认 1 号）
    public var billingCycleStartDay: Int {
        get { queue.sync { BillingCycle.clampStartDay(model.billingCycleStartDay ?? 1) } }
        set {
            queue.sync {
                setBillingCycleStartDayInternal(newValue)
            }
        }
    }

    public func setBillingCycleStartDay(_ day: Int, now: Date? = nil) {
        queue.sync {
            setBillingCycleStartDayInternal(day, now: now ?? clock())
        }
    }

    private func setBillingCycleStartDayInternal(_ day: Int, now: Date? = nil) {
        let clamped = BillingCycle.clampStartDay(day)
        let refNow = now ?? clock()
        let prev = BillingCycle.clampStartDay(model.billingCycleStartDay ?? 1)
        model.billingCycleStartDay = clamped
        guard prev != clamped else { return }

        // Invalidate cached cycle interval so checkRollovers recomputes against new start day.
        dayInterval = nil
        checkRollovers(at: refNow)

        let cycle = activeCycle ?? BillingCycle.resolve(for: refNow, startDay: clamped)
        let startDayStr = dateFormatter.string(from: cycle.interval.start)
        let endDayStr = dateFormatter.string(from: refNow)

        for scope in TrafficScope.allCases {
            guard var rec = model.records[scope.rawValue] else { continue }
            var sumIn: UInt64 = 0
            var sumOut: UInt64 = 0
            for (dayKey, item) in rec.dailyHistory ?? [:] {
                if dayKey >= startDayStr && dayKey <= endDayStr {
                    sumIn += item.bytesIn
                    sumOut += item.bytesOut
                }
            }
            // Ensure today's live counter is reflected even if dailyHistory had not mirrored it.
            if (rec.dailyHistory?[cachedDay]?.bytesIn ?? 0) < rec.todayIn ||
                (rec.dailyHistory?[cachedDay]?.bytesOut ?? 0) < rec.todayOut {
                let extraIn = rec.todayIn > (rec.dailyHistory?[cachedDay]?.bytesIn ?? 0)
                    ? rec.todayIn - (rec.dailyHistory?[cachedDay]?.bytesIn ?? 0) : 0
                let extraOut = rec.todayOut > (rec.dailyHistory?[cachedDay]?.bytesOut ?? 0)
                    ? rec.todayOut - (rec.dailyHistory?[cachedDay]?.bytesOut ?? 0) : 0
                sumIn += extraIn
                sumOut += extraOut
            }
            rec.monthIn = sumIn
            rec.monthOut = sumOut
            rec.monthString = cycle.cycleKey
            rec.monthUnassignedIn = nil
            rec.monthUnassignedOut = nil
            model.records[scope.rawValue] = rec
        }
        if var sc = model.sourceCycle {
            sc.periodKey = cycle.cycleKey
            model.sourceCycle = sc
        }
        isDirty = true
        flushAsync()
    }

    /// Commit one complete sample under one lock. Uncertain boundary-spanning bytes
    /// remain in the widest provably correct period instead of being assigned to today.
    func applySample(deltas: [TrafficScope: TrafficDelta], intervalStart: Date, now: Date,
                     checkpoint: HardwareCheckpoint,
                     wifiDeltas: [String: (deltaIn: UInt64, deltaOut: UInt64)],
                     wifiInterfaces: Set<String>, wifiDestinations: [String: WiFiIdentity],
                     wifiReasons: [String: WiFiUncertainReason] = [:],
                     scopeIntervals: [ScopeTrafficInterval]? = nil,
                     wifiIntervalStarts: [String: Date] = [:],
                     sourceDeltas: [NetworkSourceDelta] = []) {
        queue.sync {
            applySampleLocked(deltas: deltas, intervalStart: intervalStart, now: now, checkpoint: checkpoint,
                              wifiDeltas: wifiDeltas, wifiInterfaces: wifiInterfaces,
                              wifiDestinations: wifiDestinations, wifiReasons: wifiReasons,
                              scopeIntervals: scopeIntervals, wifiIntervalStarts: wifiIntervalStarts,
                              sourceDeltas: sourceDeltas)
        }
    }

    func applySampleAndSnapshot(scope: TrafficScope? = nil, includeDetails: Bool,
                                deltas: [TrafficScope: TrafficDelta], intervalStart: Date, now: Date,
                                checkpoint: HardwareCheckpoint,
                                wifiDeltas: [String: (deltaIn: UInt64, deltaOut: UInt64)],
                                wifiInterfaces: Set<String>, wifiDestinations: [String: WiFiIdentity],
                                wifiReasons: [String: WiFiUncertainReason] = [:],
                                scopeIntervals: [ScopeTrafficInterval]? = nil,
                                wifiIntervalStarts: [String: Date] = [:],
                                sourceDeltas: [NetworkSourceDelta] = []) -> TrafficStoreSnapshot {
        queue.sync {
            applySampleLocked(deltas: deltas, intervalStart: intervalStart, now: now, checkpoint: checkpoint,
                              wifiDeltas: wifiDeltas, wifiInterfaces: wifiInterfaces,
                              wifiDestinations: wifiDestinations, wifiReasons: wifiReasons,
                              scopeIntervals: scopeIntervals, wifiIntervalStarts: wifiIntervalStarts,
                              sourceDeltas: sourceDeltas)
            return buildSnapshotLocked(scope: scope ?? model.activeScope, includeDetails: includeDetails, at: now)
        }
    }

    func snapshot(scope: TrafficScope? = nil, includeDetails: Bool, at date: Date) -> TrafficStoreSnapshot {
        queue.sync {
            checkRollovers(at: date)
            return buildSnapshotLocked(scope: scope ?? model.activeScope, includeDetails: includeDetails, at: date)
        }
    }

    private func applySampleLocked(deltas: [TrafficScope: TrafficDelta], intervalStart: Date, now: Date,
                                   checkpoint: HardwareCheckpoint,
                                   wifiDeltas: [String: (deltaIn: UInt64, deltaOut: UInt64)],
                                   wifiInterfaces: Set<String>, wifiDestinations: [String: WiFiIdentity],
                                   wifiReasons: [String: WiFiUncertainReason],
                                   scopeIntervals: [ScopeTrafficInterval]?,
                                   wifiIntervalStarts: [String: Date],
                                   sourceDeltas: [NetworkSourceDelta]) {
        checkRollovers(at: now)
        for interval in scopeIntervals ?? [ScopeTrafficInterval(start: intervalStart, deltas: deltas)] {
            for (scope, delta) in interval.deltas {
                accumulate(scope: scope, delta: delta, intervalStart: interval.start, now: now)
            }
        }
        for name in wifiInterfaces {
            let start = wifiIntervalStarts[name] ?? intervalStart
            let interfaces: Set<String> = [name]
            if start <= now, let day = dayInterval, start >= day.start {
                addWiFiInternal(deltas: wifiDeltas, interfaces: interfaces,
                                destinations: wifiDestinations, reasons: wifiReasons)
            } else {
                addWiFiPendingInternal(deltas: wifiDeltas, interfaces: interfaces,
                                       destinations: wifiDestinations, reasons: wifiReasons,
                                       startDate: start, endDate: now)
            }
        }
        applyNetworkSourcesLocked(sourceDeltas, now: now)
        model.checkpoint = checkpoint
        isDirty = true
        if now.timeIntervalSince(lastFlushTime) >= 30 { flushAsync() }
    }

    private func applyNetworkSourcesLocked(_ sourceDeltas: [NetworkSourceDelta], now: Date) {
        guard !sourceDeltas.isEmpty else { return }
        if model.sourceToday == nil { model.sourceToday = NetworkSourceLedger(periodKey: cachedDay) }
        if model.sourceCycle == nil { model.sourceCycle = NetworkSourceLedger(periodKey: cachedMonth) }

        for item in sourceDeltas where item.bytesIn > 0 || item.bytesOut > 0 {
            if item.intervalStart <= now, let day = dayInterval, item.intervalStart >= day.start {
                model.sourceToday?.add(key: item.key, name: item.name, kind: item.kind,
                                       bytesIn: item.bytesIn, bytesOut: item.bytesOut)
            }
            if item.intervalStart <= now, let month = monthInterval, item.intervalStart >= month.start {
                model.sourceCycle?.add(key: item.key, name: item.name, kind: item.kind,
                                       bytesIn: item.bytesIn, bytesOut: item.bytesOut)
            }
        }
    }

    private func buildSnapshotLocked(scope: TrafficScope, includeDetails: Bool, at now: Date) -> TrafficStoreSnapshot {
        let record = model.records[scope.rawValue] ?? ScopeRecord(dateString: todayString(), monthString: currentMonthString())
        let startDay = BillingCycle.clampStartDay(model.billingCycleStartDay ?? 1)
        if includeDetails && model.wifi == nil {
            model.wifi = WiFiLedger(date: cachedDay)
            isDirty = true
        }
        return TrafficStoreSnapshot(
            scope: scope,
            billingCycleStartDay: startDay,
            record: record,
            recoveryNotice: ledgerFile.recoveryNotice,
            wifi: includeDetails ? model.wifi : nil,
            wifiPending: includeDetails ? (model.wifiPending ?? WiFiPendingLedger(monthString: cachedMonth)) : nil,
            sourceToday: includeDetails ? (model.sourceToday ?? NetworkSourceLedger(periodKey: cachedDay)) : nil,
            sourceCycle: includeDetails ? (model.sourceCycle ?? NetworkSourceLedger(periodKey: cachedMonth)) : nil,
            monthDailyHistory: includeDetails ? buildMonthDailyHistoryLocked(scope: scope, at: now) : [],
            hourlyToday: includeDetails ? (record.hourlyToday ?? [:]) : [:]
        )
    }

    private func accumulate(scope: TrafficScope, delta: TrafficDelta, intervalStart: Date, now: Date) {
        guard delta.bytesIn > 0 || delta.bytesOut > 0 else { return }
        var rec = model.records[scope.rawValue]!
        rec.totalIn += delta.bytesIn
        rec.totalOut += delta.bytesOut
        if intervalStart <= now, let month = monthInterval, intervalStart >= month.start {
            rec.monthIn += delta.bytesIn
            rec.monthOut += delta.bytesOut
            if let day = dayInterval, intervalStart >= day.start {
                rec.todayIn += delta.bytesIn
                rec.todayOut += delta.bytesOut
                var daily = rec.dailyHistory?[cachedDay] ?? DailyTrafficRecord()
                daily.bytesIn += delta.bytesIn
                daily.bytesOut += delta.bytesOut
                if rec.dailyHistory == nil { rec.dailyHistory = [:] }
                rec.dailyHistory?[cachedDay] = daily

                let hour = Calendar.current.component(.hour, from: now)
                var hourly = rec.hourlyToday?[hour] ?? TrafficDelta()
                hourly.bytesIn += delta.bytesIn
                hourly.bytesOut += delta.bytesOut
                if rec.hourlyToday == nil { rec.hourlyToday = [:] }
                rec.hourlyToday?[hour] = hourly
            } else {
                rec.monthUnassignedIn = (rec.monthUnassignedIn ?? 0) + delta.bytesIn
                rec.monthUnassignedOut = (rec.monthUnassignedOut ?? 0) + delta.bytesOut
            }
        } else {
            rec.totalUnassignedIn = (rec.totalUnassignedIn ?? 0) + delta.bytesIn
            rec.totalUnassignedOut = (rec.totalUnassignedOut ?? 0) + delta.bytesOut
        }
        model.records[scope.rawValue] = rec
        isDirty = true
    }

    /// Compatibility entry point for callers with known current-day deltas.
    @discardableResult
    public func addTraffic(scope: TrafficScope, deltaIn: UInt64, deltaOut: UInt64) -> ScopeRecord {
        queue.sync {
            let now = clock()
            checkRollovers(at: now)
            accumulate(scope: scope, delta: TrafficDelta(bytesIn: deltaIn, bytesOut: deltaOut), intervalStart: now, now: now)
            return model.records[scope.rawValue]!
        }
    }

    /// 获取某口径当前快照
    public func getRecord(scope: TrafficScope) -> ScopeRecord {
        queue.sync {
            checkRollovers()
            return model.records[scope.rawValue] ?? ScopeRecord(dateString: todayString(), monthString: currentMonthString())
        }
    }

    /// 重置某口径的今日数据
    public func resetToday(scope: TrafficScope) {
        queue.sync {
            checkRollovers()
            resetTodayInternal(scope: scope)
            flushInternal()
        }
    }

    /// 统一重置今日所有口径及今日网络来源明细
    public func resetAllToday() {
        queue.sync {
            checkRollovers()
            for scope in TrafficScope.allCases {
                resetTodayInternal(scope: scope)
            }
            model.wifi = WiFiLedger(date: cachedDay)
            if let todaySources = model.sourceToday?.records {
                model.sourceCycle?.subtract(todaySources)
            }
            model.sourceToday = NetworkSourceLedger(periodKey: cachedDay)
            isDirty = true
            flushInternal()
        }
    }

    private func resetTodayInternal(scope: TrafficScope) {
        let today = todayString()
        if var rec = model.records[scope.rawValue] {
            rec.monthIn -= min(rec.monthIn, rec.todayIn)
            rec.monthOut -= min(rec.monthOut, rec.todayOut)
            rec.totalIn -= min(rec.totalIn, rec.todayIn)
            rec.totalOut -= min(rec.totalOut, rec.todayOut)
            rec.todayIn = 0
            rec.todayOut = 0
            rec.hourlyToday = [:]
            if var history = rec.dailyHistory {
                history[today] = DailyTrafficRecord(bytesIn: 0, bytesOut: 0)
                rec.dailyHistory = history
            }
            model.records[scope.rawValue] = rec
            isDirty = true
        }
    }

    /// 获取当前账单周期内每日流量历史（供柱状图渲染）
    public func getMonthDailyHistory(scope: TrafficScope) -> [DayTrafficItem] {
        queue.sync {
            let now = clock()
            checkRollovers(at: now)
            return buildMonthDailyHistoryLocked(scope: scope, at: now)
        }
    }

    private func buildMonthDailyHistoryLocked(scope: TrafficScope, at now: Date) -> [DayTrafficItem] {
        let rec = model.records[scope.rawValue] ?? ScopeRecord(dateString: todayString(), monthString: currentMonthString())
        var history = rec.dailyHistory ?? [:]

        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current

        // 补全今日最新数据（保证即时性）
        let todayStr = todayString()
        var todayItem = history[todayStr] ?? DailyTrafficRecord()
        todayItem.bytesIn = max(todayItem.bytesIn, rec.todayIn)
        todayItem.bytesOut = max(todayItem.bytesOut, rec.todayOut)
        history[todayStr] = todayItem

        let cycle = activeCycle ?? BillingCycle.resolve(for: now, startDay: model.billingCycleStartDay ?? 1, calendar: calendar)
        let days = cycle.dailyDates(through: now, calendar: calendar)
        return days.map { entry in
            let recForDay = history[entry.dateString] ?? DailyTrafficRecord()
            return DayTrafficItem(
                dayNumber: entry.dayNumber,
                dateString: entry.dateString,
                bytesIn: recForDay.bytesIn,
                bytesOut: recForDay.bytesOut,
                isToday: entry.isToday
            )
        }
    }

    /// 获取持久化的最新硬件检查点快照
    public func getCheckpoint() -> HardwareCheckpoint? {
        queue.sync {
            return model.checkpoint
        }
    }

    /// 更新硬件检查点（心跳与退出时触发）
    public func updateCheckpoint(bootTime: Int64, inMap: [String: UInt64], outMap: [String: UInt64], timestamp: Date? = nil) {
        queue.sync {
            model.checkpoint = HardwareCheckpoint(
                timestamp: timestamp ?? clock(),
                bootTimeSec: bootTime,
                ifaceBytesIn: inMap,
                ifaceBytesOut: outMap
            )
            isDirty = true
        }
    }

    /// 获取系统本次开机启动时间戳（微秒/秒，用于跨重启判定）
    public static func getSystemBootTimeSec() -> Int64 {
        var mib = [CTL_KERN, KERN_BOOTTIME]
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        if sysctl(&mib, 2, &boottime, &size, nil, 0) == 0 {
            return Int64(boottime.tv_sec)
        }
        return 0
    }

    /// Stable across sleep, NTP corrections and application restarts; changes on reboot.
    static func getSystemBootSessionID() -> String? {
        var length = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &length, nil, 0) == 0, length > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &length, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    /// 安全刷盘保存
    public func flushSync() {
        queue.sync {
            flushInternal()
        }
    }

    private func flushInternal() {
        flushScheduled = false
        guard isDirty else { return }
        model.lastSaved = clock()
        do {
            try ledgerFile.save(model)
            isDirty = false
            lastFlushTime = clock()
        } catch {
            // Keep dirty state so the next batch or shutdown retries.
            NSLog("NetPulse: traffic save failed: %@", error.localizedDescription)
        }
    }

    private func flushAsync() {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.async { self.flushInternal() }
    }

    func addWiFiTraffic(deltas: [String: (deltaIn: UInt64, deltaOut: UInt64)],
                        interfaces: Set<String>, destinations: [String: WiFiIdentity],
                        reasons: [String: WiFiUncertainReason] = [:]) {
        queue.sync {
            checkRollovers()
            addWiFiInternal(deltas: deltas, interfaces: interfaces, destinations: destinations, reasons: reasons)
        }
    }

    private func addWiFiInternal(deltas: [String: (deltaIn: UInt64, deltaOut: UInt64)],
                                 interfaces: Set<String>, destinations: [String: WiFiIdentity],
                                 reasons: [String: WiFiUncertainReason] = [:]) {
        if model.wifi == nil { model.wifi = WiFiLedger(date: cachedDay); isDirty = true }
        for name in interfaces {
            guard let delta = deltas[name], delta.deltaIn > 0 || delta.deltaOut > 0 else { continue }
            let dest = destinations[name]
            let reason = dest == nil ? (reasons[name] ?? .unknown) : nil
            model.wifi!.add(identity: dest, bytesIn: delta.deltaIn, bytesOut: delta.deltaOut, reason: reason)
            isDirty = true
        }
    }

    private func addWiFiPendingInternal(deltas: [String: (deltaIn: UInt64, deltaOut: UInt64)],
                                       interfaces: Set<String>, destinations: [String: WiFiIdentity],
                                       reasons: [String: WiFiUncertainReason],
                                       startDate: Date, endDate: Date) {
        if model.wifiPending == nil {
            model.wifiPending = WiFiPendingLedger(monthString: cachedMonth)
            isDirty = true
        } else if model.wifiPending!.monthString.isEmpty {
            // Legacy ledger without a recorded month: adopt the current one.
            model.wifiPending!.monthString = cachedMonth
            isDirty = true
        }
        let isSameCycle = monthInterval.map { startDate >= $0.start && startDate <= endDate }
            ?? Calendar.current.isDate(endDate, equalTo: startDate, toGranularity: .month)
        let dateReason: WiFiDateReason
        if endDate < startDate {
            dateReason = .clockSkew
        } else if !isSameCycle {
            dateReason = .crossMonth
        } else {
            dateReason = .crossDay
        }

        for name in interfaces {
            guard let delta = deltas[name], delta.deltaIn > 0 || delta.deltaOut > 0 else { continue }
            let dest = destinations[name]
            let networkReason: WiFiUncertainReason? = (dest == nil) ? (reasons[name] ?? .unknown) : nil
            let interval = WiFiPendingInterval(startDate: startDate, endDate: endDate,
                                              bytesIn: delta.deltaIn, bytesOut: delta.deltaOut,
                                              identityKey: dest?.key, identityName: dest?.name,
                                              dateReason: dateReason,
                                              networkReason: networkReason)
            model.wifiPending!.add(interval: interval)
            isDirty = true
        }
    }

    func wiFiSnapshot() -> WiFiLedger {
        queue.sync {
            checkRollovers()
            if model.wifi == nil { model.wifi = WiFiLedger(date: cachedDay); isDirty = true }
            return model.wifi!
        }
    }

    public func wiFiPendingSnapshot() -> WiFiPendingLedger {
        queue.sync {
            checkRollovers()
            return model.wifiPending ?? WiFiPendingLedger(monthString: cachedMonth)
        }
    }

    func resetWiFiToday() {
        queue.sync {
            checkRollovers()
            model.wifi = WiFiLedger(date: cachedDay)
            // Clearing the Wi-Fi card also drops this month's pending view; the lifetime
            // total is a cumulative figure and is deliberately preserved.
            if var pending = model.wifiPending {
                pending.lifetimeBytesIn += pending.totalBytesIn
                pending.lifetimeBytesOut += pending.totalBytesOut
                pending.clearMonth()
                model.wifiPending = pending
            }
            isDirty = true
            flushAsync()
        }
    }

    private func ensureRecordsIntegrity() {
        checkRollovers()
    }

    private func checkRollovers(at date: Date? = nil) {
        let now = date ?? clock()
        let zone = TimeZone.current
        let startDay = BillingCycle.clampStartDay(model.billingCycleStartDay ?? 1)
        if let day = dayInterval, now >= day.start && now < day.end,
           cachedTimeZone == zone, cachedCycleStartDay == startDay { return }

        var calendar = Calendar.current
        calendar.timeZone = zone
        cachedTimeZone = zone
        cachedCycleStartDay = startDay
        dayInterval = calendar.dateInterval(of: .day, for: now)
        let cycle = BillingCycle.resolve(for: now, startDay: startDay, calendar: calendar)
        activeCycle = cycle
        monthInterval = cycle.interval
        dateFormatter.timeZone = zone
        monthFormatter.timeZone = zone
        cachedDay = dateFormatter.string(from: now)
        cachedMonth = cycle.cycleKey

        let retentionCutoff = calendar.date(byAdding: .day, value: -95, to: now).map { dateFormatter.string(from: $0) }

        for scope in TrafficScope.allCases {
            guard var rec = model.records[scope.rawValue] else {
                model.records[scope.rawValue] = ScopeRecord(dateString: cachedDay, monthString: cachedMonth)
                isDirty = true
                continue
            }
            var changed = false
            // Clock rollback guard: only advance & clear today's counter when date moves strictly forward.
            if cachedDay > rec.dateString {
                rec.todayIn = 0
                rec.todayOut = 0
                rec.hourlyToday = [:]
                rec.dateString = cachedDay
                changed = true
            }
            if BillingCycle.isKey(rec.monthString, strictlyOlderThan: cachedMonth) {
                rec.monthIn = 0
                rec.monthOut = 0
                rec.monthUnassignedIn = nil
                rec.monthUnassignedOut = nil
                rec.monthString = cachedMonth
                if let cutoff = retentionCutoff, let history = rec.dailyHistory {
                    rec.dailyHistory = history.filter { $0.key >= cutoff }
                }
                changed = true
            }
            if changed { model.records[scope.rawValue] = rec; isDirty = true }
        }
        if let wifi = model.wifi, cachedDay > wifi.date {
            // Rotation is only reached when date moves strictly forward.
            model.wifi!.rotate(to: cachedDay)
            isDirty = true
        }
        // Seed & rotate multi-source ledgers (today + cycle), migrating legacy wifi records on first run.
        if model.sourceToday == nil {
            let seeded = (model.wifi?.date == cachedDay) ? (model.wifi?.records ?? [:]) : [:]
            model.sourceToday = NetworkSourceLedger(periodKey: cachedDay, records: seeded)
            isDirty = true
        } else if cachedDay > model.sourceToday!.periodKey {
            model.sourceToday!.rotate(to: cachedDay)
            isDirty = true
        }
        if model.sourceCycle == nil {
            let seeded = model.sourceToday?.records ?? [:]
            model.sourceCycle = NetworkSourceLedger(periodKey: cachedMonth, records: seeded)
            isDirty = true
        } else if BillingCycle.isKey(model.sourceCycle!.periodKey, strictlyOlderThan: cachedMonth) {
            model.sourceCycle!.rotate(to: cachedMonth)
            isDirty = true
        }
        // Pending ledger rotates with the cycle, mirroring records.*.monthUnassigned*.
        if var pending = model.wifiPending {
            if pending.monthString.isEmpty || BillingCycle.isKey(pending.monthString, strictlyOlderThan: cachedMonth) {
                if pending.rotate(toMonth: cachedMonth) {
                    model.wifiPending = pending
                    isDirty = true
                }
            }
        }
    }

    private func todayString() -> String { cachedDay }
    private func currentMonthString() -> String { cachedMonth }
}
