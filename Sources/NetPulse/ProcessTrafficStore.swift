import Foundation

/// 单个 App 的流量聚合记录（用于日榜与周期榜）
public struct AppTrafficRecord: Codable, Sendable {
    public var appName: String
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var isProxy: Bool?
    public var bundleIdentifier: String?
    public var bundlePath: String?

    public var isProxyApp: Bool { isProxy ?? false }
    public var totalBytes: UInt64 {
        return bytesIn + bytesOut
    }

    public init(appName: String, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0,
                isProxy: Bool? = nil, bundleIdentifier: String? = nil, bundlePath: String? = nil) {
        self.appName = appName
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.isProxy = isProxy
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
    }
}

/// 进程流量持久化模型（兼顾今日与当前账单周期）
public struct ProcessTrafficStoreModel: Codable, Sendable {
    public var dateString: String
    public var apps: [String: AppTrafficRecord]
    public var cycleKey: String?
    public var cycleStartDay: Int?
    public var cycleApps: [String: AppTrafficRecord]?
    public var lastSaved: Date

    public init(dateString: String, cycleKey: String? = nil, cycleStartDay: Int? = 1,
                cycleApps: [String: AppTrafficRecord]? = [:]) {
        self.dateString = dateString
        self.apps = [:]
        self.cycleKey = cycleKey
        self.cycleStartDay = cycleStartDay
        self.cycleApps = cycleApps
        self.lastSaved = Date()
    }
}

/// 各 App 今日及账单周期累计流量持久化引擎
public final class ProcessTrafficStore {
    private let fileURL: URL
    private let ledgerFile: LedgerFile<ProcessTrafficStoreModel>
    private let dateFormatter: DateFormatter
    private let queue = DispatchQueue(label: "com.ww.NetPulse.processtore", qos: .utility)

    private var model: ProcessTrafficStoreModel
    private var isDirty: Bool = false
    private var flushScheduled: Bool = false
    private var lastFlushTime: Date
    private let clock: () -> Date

    public init(fileURL: URL? = nil, now: Date = Date(), cycleStartDay: Int = 1, clock: (() -> Date)? = nil) {
        self.clock = clock ?? { Date() }
        self.lastFlushTime = now
        self.dateFormatter = DateFormatter()
        self.dateFormatter.dateFormat = "yyyy-MM-dd"
        self.dateFormatter.locale = Locale(identifier: "en_US_POSIX")

        if let fileURL {
            self.fileURL = fileURL
        } else {
            let fm = FileManager.default
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = appSupport.appendingPathComponent("NetPulse", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("process_traffic.json")
        }

        let clampedStart = BillingCycle.clampStartDay(cycleStartDay)
        let today = dateFormatter.string(from: now)
        let currentCycle = BillingCycle.resolve(for: now, startDay: clampedStart).cycleKey

        self.ledgerFile = LedgerFile(url: self.fileURL)
        if var loaded = ledgerFile.load() {
            let effectiveStart = BillingCycle.clampStartDay(loaded.cycleStartDay ?? clampedStart)
            let resolvedCycle = BillingCycle.resolve(for: now, startDay: effectiveStart).cycleKey
            var dirty = ledgerFile.recoveryNotice != nil

            if loaded.cycleApps == nil {
                loaded.cycleApps = loaded.apps
                dirty = true
            }
            if loaded.cycleKey == nil {
                loaded.cycleKey = resolvedCycle
                loaded.cycleStartDay = effectiveStart
                dirty = true
            } else if let storedKey = loaded.cycleKey, BillingCycle.isKey(storedKey, strictlyOlderThan: resolvedCycle) {
                loaded.cycleApps = [:]
                loaded.cycleKey = resolvedCycle
                dirty = true
            }
            if today > loaded.dateString {
                loaded.dateString = today
                loaded.apps = [:]
                dirty = true
            }
            self.model = loaded
            self.isDirty = dirty
        } else {
            self.model = ProcessTrafficStoreModel(dateString: today, cycleKey: currentCycle, cycleStartDay: clampedStart)
            self.isDirty = true
        }

        if isDirty {
            flushSync()
        }
    }

    var recoveryNotice: String? { ledgerFile.recoveryNotice }

    public var billingCycleStartDay: Int {
        queue.sync { BillingCycle.clampStartDay(model.cycleStartDay ?? 1) }
    }

    public func setBillingCycleStartDay(_ day: Int, now: Date? = nil) {
        queue.sync {
            let ref = now ?? clock()
            let clamped = BillingCycle.clampStartDay(day)
            let prev = BillingCycle.clampStartDay(model.cycleStartDay ?? 1)
            model.cycleStartDay = clamped
            guard prev != clamped else { return }
            let newCycle = BillingCycle.resolve(for: ref, startDay: clamped).cycleKey
            model.cycleKey = newCycle
            isDirty = true
            flushAsync()
        }
    }

    /// One queue hop, date check, and persistence decision per successful snapshot.
    func addTrafficBatch(_ records: [AppTrafficRecord], now: Date = Date()) {
        queue.sync {
            checkRollovers(now: now)
            var cycleMap = model.cycleApps ?? [:]
            for delta in records where delta.totalBytes > 0 {
                model.apps[delta.appName] = mergedRecord(existing: model.apps[delta.appName], delta: delta)
                cycleMap[delta.appName] = mergedRecord(existing: cycleMap[delta.appName], delta: delta)
                isDirty = true
            }
            model.cycleApps = cycleMap
            if isDirty && now.timeIntervalSince(lastFlushTime) >= 30.0 {
                flushAsync()
            }
        }
    }

    private func mergedRecord(existing: AppTrafficRecord?, delta: AppTrafficRecord) -> AppTrafficRecord {
        var record = existing ?? AppTrafficRecord(appName: delta.appName)
        record.bytesIn += delta.bytesIn
        record.bytesOut += delta.bytesOut
        if let isProxy = delta.isProxy { record.isProxy = isProxy }
        if let bundleID = delta.bundleIdentifier { record.bundleIdentifier = bundleID }
        if let bundlePath = delta.bundlePath { record.bundlePath = bundlePath }
        return record
    }

    /// 获取今日应用流量消耗 Top N 榜单
    public func topDailyApps(limit: Int = 5, now: Date = Date()) -> [AppTrafficRecord] {
        queue.sync {
            checkRollovers(now: now)
            let sorted = model.apps.values.sorted { $0.totalBytes > $1.totalBytes }
            return Array(sorted.prefix(limit))
        }
    }

    /// 获取当前账单周期的应用流量消耗 Top N 榜单
    public func topCycleApps(limit: Int = 50, now: Date = Date()) -> [AppTrafficRecord] {
        queue.sync {
            checkRollovers(now: now)
            let sorted = (model.cycleApps ?? model.apps).values.sorted { $0.totalBytes > $1.totalBytes }
            return Array(sorted.prefix(limit))
        }
    }

    /// 清空今日应用流量排行（并从本周期累计中扣减今日已统计部分，保持口径一致）
    public func resetToday(now: Date? = nil) {
        queue.sync {
            let ref = now ?? clock()
            checkRollovers(now: ref)
            var cycleMap = model.cycleApps ?? [:]
            for (name, todayRec) in model.apps {
                if var cRec = cycleMap[name] {
                    cRec.bytesIn -= min(cRec.bytesIn, todayRec.bytesIn)
                    cRec.bytesOut -= min(cRec.bytesOut, todayRec.bytesOut)
                    if cRec.totalBytes == 0 {
                        cycleMap.removeValue(forKey: name)
                    } else {
                        cycleMap[name] = cRec
                    }
                }
            }
            model.cycleApps = cycleMap
            model.apps = [:]
            isDirty = true
            flushInternal(now: ref)
        }
    }

    /// 安全原子化刷盘
    public func flushSync() {
        queue.sync {
            flushInternal(now: clock())
        }
    }

    private func flushInternal(now: Date = Date()) {
        flushScheduled = false
        guard isDirty else { return }
        model.lastSaved = now
        do {
            try ledgerFile.save(model)
            isDirty = false
            lastFlushTime = now
        } catch {
            NSLog("NetPulse: process save failed: %@", error.localizedDescription)
        }
    }

    private func flushAsync() {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.async { self.flushInternal(now: self.clock()) }
    }

    private func checkRollovers(now: Date) {
        let today = dateFormatter.string(from: now)
        let startDay = BillingCycle.clampStartDay(model.cycleStartDay ?? 1)
        let cycleKey = BillingCycle.resolve(for: now, startDay: startDay).cycleKey

        if model.cycleKey == nil {
            model.cycleKey = cycleKey
            model.cycleStartDay = startDay
            if model.cycleApps == nil { model.cycleApps = model.apps }
            isDirty = true
        } else if let existingKey = model.cycleKey, BillingCycle.isKey(existingKey, strictlyOlderThan: cycleKey) {
            model.cycleApps = [:]
            model.cycleKey = cycleKey
            isDirty = true
        }

        // Clock rollback guard: only clear when date moves strictly forward.
        if today > model.dateString {
            model.dateString = today
            model.apps = [:]
            isDirty = true
        }
    }
}
