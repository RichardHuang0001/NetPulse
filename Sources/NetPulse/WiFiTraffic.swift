import Foundation

public enum WiFiUncertainReason: String, Codable, Sendable {
    case restartRecovery = "restartRecovery"   // 重启或离线恢复：无法证实关闭期间的网络状态
    case sampleGap       = "sampleGap"          // 采样间断或休眠：超过可信连续采样周期
    case networkChanged  = "networkChanged"     // 网络切换/瞬态：SSID变化或接口重连
    case ssidUnavailable = "ssidUnavailable"    // SSID不可用：系统未就绪或未授权
    case dateUncertain   = "dateUncertain"      // 历史/日期不确定兼容
    case unknown         = "unknown"            // 历史数据或未指定原因

    public var displayName: String {
        switch self {
        case .restartRecovery: return "离线恢复"
        case .sampleGap:       return "间断休眠"
        case .networkChanged:  return "网络变化"
        case .ssidUnavailable: return "名称不可用"
        case .dateUncertain:   return "跨日待定"
        case .unknown:         return "未归属"
        }
    }
}

public enum WiFiDateReason: String, Codable, Sendable {
    case crossDay   = "crossDay"   // 跨日
    case crossMonth = "crossMonth" // 跨月
    case clockSkew  = "clockSkew"  // 时钟回拨

    public var displayName: String {
        switch self {
        case .crossDay: return "跨日"
        case .crossMonth: return "跨月"
        case .clockSkew: return "时钟回拨"
        }
    }
}

public enum NetworkSourceKind: String, Codable, Sendable {
    case wifi
    case hotspot
    case wired
    case unknown
}

public struct WiFiIdentity: Equatable, Sendable {
    public let key: String
    public let name: String
    public let isHotspot: Bool

    public init(key: String, name: String, isHotspot: Bool = false) {
        self.key = key
        self.name = name
        self.isHotspot = isHotspot
    }
}

public struct WiFiTrafficRecord: Codable, Sendable, Equatable {
    public var name: String
    public var bytesIn: UInt64 = 0
    public var bytesOut: UInt64 = 0
    public var kind: NetworkSourceKind? = nil
    public var breakdown: [String: TrafficDelta]? = nil

    public var totalBytes: UInt64 { bytesIn + bytesOut }
    public var resolvedKind: NetworkSourceKind { kind ?? .wifi }

    enum CodingKeys: String, CodingKey {
        case name, bytesIn, bytesOut, kind, breakdown
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        bytesIn = try container.decodeIfPresent(UInt64.self, forKey: .bytesIn) ?? 0
        bytesOut = try container.decodeIfPresent(UInt64.self, forKey: .bytesOut) ?? 0
        kind = try container.decodeIfPresent(NetworkSourceKind.self, forKey: .kind)
        breakdown = try container.decodeIfPresent([String: TrafficDelta].self, forKey: .breakdown)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(bytesIn, forKey: .bytesIn)
        try container.encode(bytesOut, forKey: .bytesOut)
        try container.encodeIfPresent(kind, forKey: .kind)
        try container.encodeIfPresent(breakdown, forKey: .breakdown)
    }

    public init(name: String, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0,
                kind: NetworkSourceKind? = nil, breakdown: [String: TrafficDelta]? = nil) {
        self.name = name
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.kind = kind
        self.breakdown = breakdown
    }
}

/// Multi-source ledger keyed by period (`YYYY-MM-DD` for today, `cycleKey` for billing cycle).
public struct NetworkSourceLedger: Codable, Sendable, Equatable {
    public var periodKey: String
    public var records: [String: WiFiTrafficRecord] = [:]

    public init(periodKey: String, records: [String: WiFiTrafficRecord] = [:]) {
        self.periodKey = periodKey
        self.records = records
    }

    public mutating func add(key: String, name: String, kind: NetworkSourceKind,
                             bytesIn: UInt64, bytesOut: UInt64) {
        guard bytesIn > 0 || bytesOut > 0 else { return }
        var rec = records[key] ?? WiFiTrafficRecord(name: name, kind: kind)
        rec.name = name
        if rec.kind == nil || rec.kind == .wifi && kind == .hotspot {
            rec.kind = kind
        }
        rec.bytesIn += bytesIn
        rec.bytesOut += bytesOut
        records[key] = rec
    }

    public mutating func subtract(_ todayRecords: [String: WiFiTrafficRecord]) {
        for (key, todayRec) in todayRecords {
            guard var rec = records[key] else { continue }
            rec.bytesIn -= min(rec.bytesIn, todayRec.bytesIn)
            rec.bytesOut -= min(rec.bytesOut, todayRec.bytesOut)
            if rec.totalBytes == 0 {
                records.removeValue(forKey: key)
            } else {
                records[key] = rec
            }
        }
    }

    public mutating func rotate(to newKey: String) {
        if periodKey != newKey {
            self = NetworkSourceLedger(periodKey: newKey)
        }
    }
}

/// 独立的日期不确定区间记录（跨日、跨月、时钟回拨产生的待定流量）
public struct WiFiPendingInterval: Codable, Sendable, Equatable {
    public var startDate: Date
    public var endDate: Date
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var identityKey: String?
    public var identityName: String?
    public var dateReason: WiFiDateReason
    public var networkReason: WiFiUncertainReason?

    enum CodingKeys: String, CodingKey {
        case startDate, endDate, bytesIn, bytesOut, identityKey, identityName, dateReason, networkReason
        case legacyReason = "reason"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startDate = try container.decode(Date.self, forKey: .startDate)
        endDate = try container.decode(Date.self, forKey: .endDate)
        bytesIn = try container.decode(UInt64.self, forKey: .bytesIn)
        bytesOut = try container.decode(UInt64.self, forKey: .bytesOut)
        identityKey = try container.decodeIfPresent(String.self, forKey: .identityKey)
        identityName = try container.decodeIfPresent(String.self, forKey: .identityName)
        if let dr = try container.decodeIfPresent(WiFiDateReason.self, forKey: .dateReason) {
            dateReason = dr
            networkReason = try container.decodeIfPresent(WiFiUncertainReason.self, forKey: .networkReason)
        } else if let dr = (try? container.decodeIfPresent(WiFiDateReason.self, forKey: .legacyReason)) ?? nil {
            dateReason = dr
            networkReason = try container.decodeIfPresent(WiFiUncertainReason.self, forKey: .networkReason)
        } else if let leg = (try? container.decodeIfPresent(WiFiUncertainReason.self, forKey: .legacyReason)) ?? nil {
            dateReason = .crossDay
            networkReason = leg == .dateUncertain ? nil : leg
        } else {
            dateReason = .crossDay
            networkReason = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startDate, forKey: .startDate)
        try container.encode(endDate, forKey: .endDate)
        try container.encode(bytesIn, forKey: .bytesIn)
        try container.encode(bytesOut, forKey: .bytesOut)
        try container.encodeIfPresent(identityKey, forKey: .identityKey)
        try container.encodeIfPresent(identityName, forKey: .identityName)
        try container.encode(dateReason, forKey: .dateReason)
        try container.encodeIfPresent(networkReason, forKey: .networkReason)
    }

    public init(startDate: Date, endDate: Date, bytesIn: UInt64, bytesOut: UInt64,
                identityKey: String? = nil, identityName: String? = nil,
                dateReason: WiFiDateReason = .crossDay,
                networkReason: WiFiUncertainReason? = nil) {
        self.startDate = startDate
        self.endDate = endDate
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.identityKey = identityKey
        self.identityName = identityName
        self.dateReason = dateReason
        self.networkReason = networkReason
    }
}

/// 独立的日期不确定账本，持久化存储跨天待定区间并做紧凑聚合，杜绝静默删字节。
///
/// 两段式结构，与三口径的 `monthUnassigned*` / `totalUnassigned*` 对称：
/// - **本月待定**（`intervals` + `aggregated*`）在跨月时轮转清空；
/// - **终身累计**（`lifetimeBytesIn/Out`）只累加，永不重置。
public struct WiFiPendingLedger: Codable, Sendable, Equatable {
    public var intervals: [WiFiPendingInterval] = []
    public var aggregatedBytesIn: UInt64 = 0
    public var aggregatedBytesOut: UInt64 = 0
    public var earliestDate: Date? = nil
    public var latestDate: Date? = nil
    public var aggregatedDateReasons: [String: TrafficDelta] = [:]
    public var aggregatedNetworkReasons: [String: TrafficDelta] = [:]
    /// 本月待定所属月份（YYYY-MM）。空字符串表示旧版数据未记录，首次轮转时采用当前月份。
    public var monthString: String = ""
    /// 历史（已轮转过）的待定累计，永不重置。
    public var lifetimeBytesIn: UInt64 = 0
    public var lifetimeBytesOut: UInt64 = 0

    enum CodingKeys: String, CodingKey {
        case intervals, aggregatedBytesIn, aggregatedBytesOut, earliestDate, latestDate
        case aggregatedDateReasons, aggregatedNetworkReasons
        case monthString, lifetimeBytesIn, lifetimeBytesOut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        intervals = try container.decodeIfPresent([WiFiPendingInterval].self, forKey: .intervals) ?? []
        aggregatedBytesIn = try container.decodeIfPresent(UInt64.self, forKey: .aggregatedBytesIn) ?? 0
        aggregatedBytesOut = try container.decodeIfPresent(UInt64.self, forKey: .aggregatedBytesOut) ?? 0
        earliestDate = try container.decodeIfPresent(Date.self, forKey: .earliestDate)
        latestDate = try container.decodeIfPresent(Date.self, forKey: .latestDate)
        aggregatedDateReasons = try container.decodeIfPresent([String: TrafficDelta].self, forKey: .aggregatedDateReasons) ?? [:]
        aggregatedNetworkReasons = try container.decodeIfPresent([String: TrafficDelta].self, forKey: .aggregatedNetworkReasons) ?? [:]
        // 旧版 JSON 无这两个字段：月份留空（首次轮转采用当前月），终身累计从 0 起算。
        monthString = try container.decodeIfPresent(String.self, forKey: .monthString) ?? ""
        lifetimeBytesIn = try container.decodeIfPresent(UInt64.self, forKey: .lifetimeBytesIn) ?? 0
        lifetimeBytesOut = try container.decodeIfPresent(UInt64.self, forKey: .lifetimeBytesOut) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(intervals, forKey: .intervals)
        try container.encode(aggregatedBytesIn, forKey: .aggregatedBytesIn)
        try container.encode(aggregatedBytesOut, forKey: .aggregatedBytesOut)
        try container.encodeIfPresent(earliestDate, forKey: .earliestDate)
        try container.encodeIfPresent(latestDate, forKey: .latestDate)
        try container.encode(aggregatedDateReasons, forKey: .aggregatedDateReasons)
        try container.encode(aggregatedNetworkReasons, forKey: .aggregatedNetworkReasons)
        try container.encode(monthString, forKey: .monthString)
        try container.encode(lifetimeBytesIn, forKey: .lifetimeBytesIn)
        try container.encode(lifetimeBytesOut, forKey: .lifetimeBytesOut)
    }

    /// 本月待定合计。
    public var totalBytesIn: UInt64 {
        intervals.reduce(0) { $0 + $1.bytesIn } + aggregatedBytesIn
    }
    public var totalBytesOut: UInt64 {
        intervals.reduce(0) { $0 + $1.bytesOut } + aggregatedBytesOut
    }
    public var totalBytes: UInt64 { totalBytesIn + totalBytesOut }

    /// 终身待定合计 = 历史已轮转 + 本月。
    public var lifetimeTotalBytesIn: UInt64 { lifetimeBytesIn + totalBytesIn }
    public var lifetimeTotalBytesOut: UInt64 { lifetimeBytesOut + totalBytesOut }
    public var lifetimeTotalBytes: UInt64 { lifetimeTotalBytesIn + lifetimeTotalBytesOut }

    public init(intervals: [WiFiPendingInterval] = [], aggregatedBytesIn: UInt64 = 0, aggregatedBytesOut: UInt64 = 0,
                earliestDate: Date? = nil, latestDate: Date? = nil,
                aggregatedDateReasons: [String: TrafficDelta] = [:],
                aggregatedNetworkReasons: [String: TrafficDelta] = [:],
                monthString: String = "", lifetimeBytesIn: UInt64 = 0, lifetimeBytesOut: UInt64 = 0) {
        self.intervals = intervals
        self.aggregatedBytesIn = aggregatedBytesIn
        self.aggregatedBytesOut = aggregatedBytesOut
        self.earliestDate = earliestDate
        self.latestDate = latestDate
        self.aggregatedDateReasons = aggregatedDateReasons
        self.aggregatedNetworkReasons = aggregatedNetworkReasons
        self.monthString = monthString
        self.lifetimeBytesIn = lifetimeBytesIn
        self.lifetimeBytesOut = lifetimeBytesOut
    }

    /// 跨月轮转：把本月待定折入终身累计后清空本月视图。返回是否发生变更。
    ///
    /// 旧版数据（`monthString` 为空）**只采用当前月份、不折入累计**，避免升级瞬间
    /// 把仍在展示中的待定记录一次性搬走。
    @discardableResult
    public mutating func rotate(toMonth month: String) -> Bool {
        if monthString.isEmpty {
            monthString = month
            return true
        }
        guard monthString != month else { return false }
        lifetimeBytesIn += totalBytesIn
        lifetimeBytesOut += totalBytesOut
        clearMonth()
        monthString = month
        return true
    }

    /// 清空本月待定视图（终身累计保留）。
    public mutating func clearMonth() {
        intervals = []
        aggregatedBytesIn = 0
        aggregatedBytesOut = 0
        earliestDate = nil
        latestDate = nil
        aggregatedDateReasons = [:]
        aggregatedNetworkReasons = [:]
    }

    public mutating func add(interval: WiFiPendingInterval, maxIntervals: Int = 20) {
        guard interval.bytesIn > 0 || interval.bytesOut > 0 else { return }
        intervals.append(interval)
        if intervals.count > maxIntervals {
            let overflow = intervals.removeFirst()
            aggregatedBytesIn += overflow.bytesIn
            aggregatedBytesOut += overflow.bytesOut
            let s = min(overflow.startDate, overflow.endDate)
            let e = max(overflow.startDate, overflow.endDate)
            earliestDate = earliestDate.map { min($0, s) } ?? s
            latestDate = latestDate.map { max($0, e) } ?? e

            var dr = aggregatedDateReasons[overflow.dateReason.rawValue] ?? TrafficDelta()
            dr.bytesIn += overflow.bytesIn
            dr.bytesOut += overflow.bytesOut
            aggregatedDateReasons[overflow.dateReason.rawValue] = dr

            if let nr = overflow.networkReason {
                var nrDelta = aggregatedNetworkReasons[nr.rawValue] ?? TrafficDelta()
                nrDelta.bytesIn += overflow.bytesIn
                nrDelta.bytesOut += overflow.bytesOut
                aggregatedNetworkReasons[nr.rawValue] = nrDelta
            }
        }
    }
}

public struct WiFiLedger: Codable, Sendable {
    public var date: String
    public var records: [String: WiFiTrafficRecord] = [:]

    enum CodingKeys: String, CodingKey {
        case date, records
    }

    public init(date: String, records: [String: WiFiTrafficRecord] = [:]) {
        self.date = date
        self.records = records
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        var recs = try container.decodeIfPresent([String: WiFiTrafficRecord].self, forKey: .records) ?? [:]
        if var unknownRec = recs["unknown"] {
            var bd = unknownRec.breakdown ?? [:]
            let sumIn = bd.values.reduce(0) { $0 + $1.bytesIn }
            let sumOut = bd.values.reduce(0) { $0 + $1.bytesOut }
            let diffIn = unknownRec.bytesIn > sumIn ? unknownRec.bytesIn - sumIn : 0
            let diffOut = unknownRec.bytesOut > sumOut ? unknownRec.bytesOut - sumOut : 0
            if diffIn > 0 || diffOut > 0 {
                var unmapped = bd[WiFiUncertainReason.unknown.rawValue] ?? TrafficDelta()
                unmapped.bytesIn += diffIn
                unmapped.bytesOut += diffOut
                bd[WiFiUncertainReason.unknown.rawValue] = unmapped
            }
            if !bd.isEmpty {
                unknownRec.breakdown = bd
                recs["unknown"] = unknownRec
            }
        }
        self.records = recs
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(date, forKey: .date)
        try container.encode(records, forKey: .records)
    }

    public mutating func rotate(to date: String) {
        if self.date != date { self = WiFiLedger(date: date) }
    }

    public mutating func add(identity: WiFiIdentity?, bytesIn: UInt64, bytesOut: UInt64,
                             reason: WiFiUncertainReason? = nil) {
        guard bytesIn > 0 || bytesOut > 0 else { return }
        let key = identity?.key ?? "unknown"
        let kind: NetworkSourceKind = identity.map { $0.isHotspot ? .hotspot : .wifi } ?? .unknown
        var record = records[key] ?? WiFiTrafficRecord(name: identity?.name ?? "未归属 Wi-Fi", kind: kind)
        if identity?.isHotspot == true {
            record.kind = .hotspot
        } else if record.kind == nil {
            record.kind = kind
        }

        if key == "unknown" {
            var bd = record.breakdown ?? [:]
            if bd.isEmpty && (record.bytesIn > 0 || record.bytesOut > 0) {
                bd[WiFiUncertainReason.unknown.rawValue] = TrafficDelta(bytesIn: record.bytesIn, bytesOut: record.bytesOut)
            }
            let rKey = (reason ?? .unknown).rawValue
            var currentReasonDelta = bd[rKey] ?? TrafficDelta()
            currentReasonDelta.bytesIn += bytesIn
            currentReasonDelta.bytesOut += bytesOut
            bd[rKey] = currentReasonDelta
            record.breakdown = bd
        }

        record.bytesIn += bytesIn
        record.bytesOut += bytesOut
        records[key] = record
    }
}

/// A changed generation invalidates the entire sample interval, including A → B → A.
public struct WiFiAttribution {
    /// Reason to record for an interface whose SSID could not be read at all.
    ///
    /// A network-uncertain interval (offline recovery, sample gap) must keep its network
    /// cause — otherwise "SSID unavailable" silently masks why the bytes are unattributed.
    public static func fallbackReason(networkUncertain: Bool,
                                      networkReason: WiFiUncertainReason) -> WiFiUncertainReason {
        networkUncertain ? networkReason : .ssidUnavailable
    }

    private var previous: [String: WiFiIdentity] = [:]
    private var generations: [String: UInt64] = [:]

    public init() {}

    public mutating func destinations(
        identities: [String: WiFiIdentity],
        generations: [String: UInt64],
        uncertainInterval: Bool,
        defaultReason: WiFiUncertainReason = .sampleGap
    ) -> (destinations: [String: WiFiIdentity], reasons: [String: WiFiUncertainReason]) {
        defer {
            previous = identities
            self.generations = generations
        }
        var verified: [String: WiFiIdentity] = [:]
        var reasons: [String: WiFiUncertainReason] = [:]

        for (iface, current) in identities {
            if uncertainInterval {
                reasons[iface] = defaultReason
            } else if self.generations[iface] == generations[iface] && previous[iface] == current {
                verified[iface] = current
            } else {
                reasons[iface] = .networkChanged
            }
        }
        return (verified, reasons)
    }

    public mutating func destinations(
        identities: [String: WiFiIdentity],
        generation: UInt64,
        uncertainInterval: Bool,
        defaultReason: WiFiUncertainReason = .sampleGap
    ) -> (destinations: [String: WiFiIdentity], reasons: [String: WiFiUncertainReason]) {
        var gens: [String: UInt64] = [:]
        for key in identities.keys { gens[key] = generation }
        return destinations(identities: identities, generations: gens,
                            uncertainInterval: uncertainInterval, defaultReason: defaultReason)
    }

    public mutating func destinations(identities: [String: WiFiIdentity], generation: UInt64,
                                      uncertainInterval: Bool) -> [String: WiFiIdentity] {
        return destinations(identities: identities, generation: generation,
                            uncertainInterval: uncertainInterval, defaultReason: .sampleGap).destinations
    }
}
