import Foundation
import SystemConfiguration

public enum WiFiPermissionStatus: Sendable, Equatable {
    case authorized
    case notDetermined
    case denied
}

/// Snapshot consumed by the status item and, on demand, the popover.
public struct AggregatedTrafficState: Sendable {
    public var recoveryNotice: String? = nil
    public var wifi: WiFiLedger? = nil
    public var wifiPending: WiFiPendingLedger? = nil
    public var sourceToday: NetworkSourceLedger? = nil
    public var sourceCycle: NetworkSourceLedger? = nil
    public var currentWiFi: [String: WiFiIdentity] = [:]
    public var wifiPermissionStatus: WiFiPermissionStatus = .authorized
    public var wifiInterfaceTotalToday: UInt64 = 0
    public var monthUnassignedBytes: UInt64 = 0
    public var totalUnassignedBytes: UInt64 = 0
    public var billingCycleStartDay: Int = 1
    public var tunnelInBytes: UInt64 = 0
    public var tunnelOutBytes: UInt64 = 0
    public var hourlyToday: [Int: TrafficDelta] = [:]
    public let scope: TrafficScope
    public let rateInBytesPerSec: UInt64
    public let rateOutBytesPerSec: UInt64
    public let todayInBytes: UInt64
    public let todayOutBytes: UInt64
    public let monthInBytes: UInt64
    public let monthOutBytes: UInt64
    public let activeInterfaceName: String
    public let timestamp: Date
    public let monthDailyHistory: [DayTrafficItem]
}

/// Reuses the configuration connection; no helper process or additional timer.
private final class PrimaryInterfaceResolver {
    private let session = SCDynamicStoreCreate(nil, "com.ww.NetPulse" as CFString, nil, nil)

    func current() -> String? {
        guard let session = session else { return nil }
        for family in ["IPv4", "IPv6"] {
            if let value = SCDynamicStoreCopyValue(session, "State:/Network/Global/\(family)" as CFString) as? [String: Any],
               let name = value["PrimaryInterface"] as? String { return name }
        }
        return nil
    }
}

/// Confined to AppDelegate's polling queue. Only successful samples advance baselines.
public final class TrafficAggregator {
    private let store: TrafficStore
    private let collect: () -> [String: InterfaceSnapshot64]
    private let primaryInterface: () -> String?
    private let now: () -> Date
    private let clock: () -> MonotonicSample
    private let classifier = InterfaceClassifier()
    private let bootTime: Int64
    private let bootSessionID: String?
    private var interfaceTimes: [String: Date] = [:]
    private var wifiMonitor: WiFiNetworkMonitor?
    private var wifiAttribution = WiFiAttribution()
    private var lastSnapshots: [String: InterfaceSnapshot64]?
    private var lastPollTime: Date?
    private var lastMonotonic: TimeInterval?
    private var lastUptime: TimeInterval?
    private var wokeSinceLastPoll = false
    private var lastPrimary: String?
    private var previousSampleFailed = false
    private var detailsVisible = false
    private var lastRates: [TrafficScope: TrafficDelta] = [:]
    private var tunnelTodayIn: UInt64 = 0
    private var tunnelTodayOut: UInt64 = 0
    private var tunnelDayKey: String = ""
    private var sampleGapThreshold: TimeInterval = 6.0

    /// Retain missing interfaces briefly, without accumulating stale tunnel entries forever.
    private static let missingInterfaceRetention: TimeInterval = 300

    public convenience init(collector: SysctlNetworkCollector, store: TrafficStore) {
        let resolver = PrimaryInterfaceResolver()
        self.init(store: store, collect: { collector.collectAllInterfaces() },
                  primaryInterface: { resolver.current() }, bootTime: TrafficStore.getSystemBootTimeSec(),
                  bootSessionID: TrafficStore.getSystemBootSessionID(),
                  monotonicClock: MonotonicSample.current)
    }

    convenience init(store: TrafficStore, collect: @escaping () -> [String: InterfaceSnapshot64],
                     primaryInterface: @escaping () -> String?, bootTime: Int64, bootSessionID: String? = nil,
                     now: @escaping () -> Date = Date.init,
                     uptime: @escaping () -> TimeInterval) {
        self.init(store: store, collect: collect, primaryInterface: primaryInterface,
                  bootTime: bootTime, bootSessionID: bootSessionID, now: now,
                  monotonicClock: {
                      let t = uptime()
                      return MonotonicSample(monotonic: t, uptime: t)
                  })
    }

    init(store: TrafficStore, collect: @escaping () -> [String: InterfaceSnapshot64],
         primaryInterface: @escaping () -> String?, bootTime: Int64, bootSessionID: String? = nil,
         now: @escaping () -> Date = Date.init,
         monotonicClock: @escaping () -> MonotonicSample = MonotonicSample.current) {
        self.store = store
        self.collect = collect
        self.primaryInterface = primaryInterface
        self.bootTime = bootTime
        self.bootSessionID = bootSessionID
        self.now = now
        self.clock = monotonicClock
    }

    func attachWiFiMonitor(_ monitor: WiFiNetworkMonitor) { wifiMonitor = monitor }
    func setSampleGapThreshold(_ threshold: TimeInterval) { sampleGapThreshold = max(6.0, threshold) }
    func resetWiFiToday() { store.resetWiFiToday() }
    func resetAllToday() {
        tunnelTodayIn = 0
        tunnelTodayOut = 0
        store.resetAllToday()
    }
    func setBillingCycleStartDay(_ day: Int) { store.setBillingCycleStartDay(day, now: now()) }
    var billingCycleStartDay: Int { store.billingCycleStartDay }

    func handleWillSleep() {
        classifier.invalidate()
        _ = poll()
        flush()
    }

    func markDidWake() {
        wokeSinceLastPoll = true
        classifier.invalidate()
    }

    /// Includes chart history only while the popover is actually visible.
    func setDetailsVisible(_ visible: Bool) -> AggregatedTrafficState {
        detailsVisible = visible
        return state(at: now())
    }

    public func poll() -> AggregatedTrafficState {
        wifiMonitor?.refreshIfNeeded(now: now())
        let snapshots = collect()
        let date = now()
        let sampleClock = clock()
        guard !snapshots.isEmpty else {
            previousSampleFailed = true
            lastRates = [:]
            // In particular, do not replace a persisted startup checkpoint with an empty one.
            return state(at: date)
        }
        let primary = primaryInterface()
        let elapsed = lastMonotonic.map { max(sampleClock.monotonic - $0, 0.001) } ?? 0
        let awakeElapsed = lastUptime.map { max(sampleClock.uptime - $0, 0) } ?? 0
        let slept = wokeSinceLastPoll || (lastMonotonic != nil && (elapsed - awakeElapsed) > 2.0)
        let offline = lastSnapshots == nil
        var start = lastPollTime ?? date
        var deltas: [String: (deltaIn: UInt64, deltaOut: UInt64)] = [:]

        var intervalStarts: [String: Date] = [:]
        var continuousInterfaces = Set<String>()
        if let previous = lastSnapshots {
            for (name, current) in snapshots {
                guard let old = previous[name] else { continue } // New identity: establish a baseline.
                let oldTime = interfaceTimes[name] ?? start
                let changedIndex = old.interfaceIndex != nil && current.interfaceIndex != nil
                    && old.interfaceIndex != current.interfaceIndex
                deltas[name] = changedIndex
                    ? (current.bytesIn, current.bytesOut)
                    : (difference(current.bytesIn, old.bytesIn), difference(current.bytesOut, old.bytesOut))
                intervalStarts[name] = oldTime
                if oldTime == lastPollTime && !changedIndex { continuousInterfaces.insert(name) }
            }
        } else if let checkpoint = store.getCheckpoint(), bootTime > 0, checkpoint.bootTimeSec > 0 {
            let bootInstant = Date(timeIntervalSince1970: Double(bootTime))
            // Prefer the kernel boot UUID; wall-clock timestamps are only a legacy fallback.
            // Never use a tolerance window that would subtract the previous boot's counters.
            let sameBoot: Bool
            if let currentID = bootSessionID, let savedID = checkpoint.bootSessionID {
                sameBoot = currentID == savedID
            } else {
                sameBoot = checkpoint.timestamp >= bootInstant
            }
            start = sameBoot ? checkpoint.timestamp : bootInstant
            for (name, current) in snapshots {
                if sameBoot {
                    guard let oldIn = checkpoint.ifaceBytesIn[name],
                          let oldOut = checkpoint.ifaceBytesOut[name] else { continue }
                    let oldIndex = checkpoint.ifaceIndices?[name]
                    let changedIndex = oldIndex != nil && current.interfaceIndex != nil
                        && oldIndex != current.interfaceIndex
                    deltas[name] = changedIndex
                        ? (current.bytesIn, current.bytesOut)
                        : (difference(current.bytesIn, oldIn), difference(current.bytesOut, oldOut))
                    intervalStarts[name] = checkpoint.ifaceSampleTimes?[name] ?? start
                } else {
                    deltas[name] = (current.bytesIn, current.bytesOut)
                    intervalStarts[name] = bootInstant
                }
            }
            if sameBoot {
                // Preserve temporarily absent baselines across a graceful application restart.
                var recovered: [String: InterfaceSnapshot64] = [:]
                for (name, bytesIn) in checkpoint.ifaceBytesIn where snapshots[name] == nil {
                    let seen = checkpoint.ifaceSampleTimes?[name] ?? checkpoint.timestamp
                    guard date.timeIntervalSince(seen) <= Self.missingInterfaceRetention,
                          let bytesOut = checkpoint.ifaceBytesOut[name] else { continue }
                    recovered[name] = InterfaceSnapshot64(name: name, bytesIn: bytesIn, bytesOut: bytesOut,
                        packetsIn: 0, packetsOut: 0, timestamp: seen, interfaceIndex: checkpoint.ifaceIndices?[name])
                    interfaceTimes[name] = seen
                }
                lastSnapshots = recovered
            }
        }

        let uncertain = offline || previousSampleFailed || slept || elapsed > sampleGapThreshold || date < start
            || !Calendar.current.isDate(date, inSameDayAs: start)
        // Current default-route identity cannot reconstruct a route switch or an offline route history.
        let trustedPrimary = !uncertain && primary == lastPrimary ? primary : nil
        var totals: [TrafficScope: TrafficDelta] = [:]
        var rateTotals: [TrafficScope: TrafficDelta] = [:]
        var grouped: [Date: [TrafficScope: TrafficDelta]] = [:]
        var ifaceKinds: [String: InterfaceKind] = [:]

        let dayStr = Self.dayKeyFormatter.string(from: date)
        if dayStr > tunnelDayKey {
            tunnelTodayIn = 0
            tunnelTodayOut = 0
            tunnelDayKey = dayStr
        }

        for (name, delta) in deltas {
            let flags = snapshots[name]?.flags ?? 0
            let kind = classifier.classify(name: name, flags: flags, nowMonotonic: sampleClock.monotonic)
            guard kind != .loopback, kind != .peerToPeer, kind != .bridge else { continue }
            if kind == .other && (name.hasPrefix("XHC") || name.hasPrefix("gif") || name.hasPrefix("stf")) { continue }
            ifaceKinds[name] = kind

            if kind == .tunnel {
                let tunnelStart = intervalStarts[name] ?? start
                if Calendar.current.isDate(date, inSameDayAs: tunnelStart), date >= tunnelStart {
                    tunnelTodayIn += delta.deltaIn
                    tunnelTodayOut += delta.deltaOut
                }
            }

            let intervalStart = intervalStarts[name] ?? start
            var batch = grouped[intervalStart] ?? [:]
            add(delta, to: .all, totals: &batch)
            if kind.isExternalPhysical { add(delta, to: .physical, totals: &batch) }
            if name == trustedPrimary && continuousInterfaces.contains(name) {
                add(delta, to: .primary, totals: &batch)
            }
            grouped[intervalStart] = batch
            // A recovered interface's bytes span its own gap, not the last global tick.
            if continuousInterfaces.contains(name) && !slept {
                add(delta, to: .all, totals: &rateTotals)
                if kind.isExternalPhysical { add(delta, to: .physical, totals: &rateTotals) }
                if name == trustedPrimary { add(delta, to: .primary, totals: &rateTotals) }
            }
        }
        for batch in grouped.values {
            for (scope, delta) in batch {
                add((delta.bytesIn, delta.bytesOut), to: scope, totals: &totals)
            }
        }
        let wifiNetworkUncertain = offline || previousSampleFailed || slept || elapsed > sampleGapThreshold || date < start
        let wifiReason: WiFiUncertainReason
        if offline {
            wifiReason = .restartRecovery
        } else if slept || elapsed > sampleGapThreshold || previousSampleFailed {
            wifiReason = .sampleGap
        } else {
            wifiReason = .networkChanged
        }

        var destinations: [String: WiFiIdentity] = [:]
        var reasons: [String: WiFiUncertainReason] = [:]
        if let monitor = wifiMonitor {
            let result = wifiAttribution.destinations(
                identities: monitor.identities,
                generations: monitor.generations,
                uncertainInterval: wifiNetworkUncertain,
                defaultReason: wifiReason
            )
            destinations = result.destinations
            reasons = result.reasons
            for iface in monitor.interfaces {
                guard reasons[iface] == nil, monitor.identities[iface] == nil else { continue }
                reasons[iface] = WiFiAttribution.fallbackReason(networkUncertain: wifiNetworkUncertain,
                                                                networkReason: wifiReason)
            }
        }
        // Missing baselines survive brief gaps, but not indefinitely. Unknown interfaces
        // after expiry start from zero delta, so historical counters are never recounted.
        var retained = lastSnapshots ?? [:]
        retained = retained.filter { name, _ in
            snapshots[name] != nil || date.timeIntervalSince(interfaceTimes[name] ?? date) <= Self.missingInterfaceRetention
        }
        retained.merge(snapshots) { _, fresh in fresh }
        for name in snapshots.keys { interfaceTimes[name] = date }
        interfaceTimes = interfaceTimes.filter { retained[$0.key] != nil }
        for name in deltas.keys where !continuousInterfaces.contains(name) && !offline {
            destinations.removeValue(forKey: name)
            reasons[name] = .sampleGap
        }
        let checkpoint = HardwareCheckpoint(timestamp: date, bootTimeSec: bootTime,
            ifaceBytesIn: retained.mapValues(\.bytesIn), ifaceBytesOut: retained.mapValues(\.bytesOut),
            primaryInterface: primary, wifiInterfaces: wifiMonitor?.interfaces,
            bootSessionID: bootSessionID,
            ifaceIndices: retained.compactMapValues(\.interfaceIndex), ifaceSampleTimes: interfaceTimes)

        var sourceDeltas: [NetworkSourceDelta] = []
        let wifiIfaceSet = wifiMonitor?.interfaces ?? []
        for (name, delta) in deltas where delta.deltaIn > 0 || delta.deltaOut > 0 {
            guard let kind = ifaceKinds[name], kind.isExternalPhysical else { continue }
            let iStart = intervalStarts[name] ?? start
            if wifiIfaceSet.contains(name) {
                if let dest = destinations[name] {
                    sourceDeltas.append(NetworkSourceDelta(
                        key: dest.key, name: dest.name,
                        kind: dest.isHotspot ? .hotspot : .wifi,
                        intervalStart: iStart, bytesIn: delta.deltaIn, bytesOut: delta.deltaOut
                    ))
                } else {
                    sourceDeltas.append(NetworkSourceDelta(
                        key: "unknown", name: "未归属 Wi-Fi", kind: .unknown,
                        intervalStart: iStart, bytesIn: delta.deltaIn, bytesOut: delta.deltaOut
                    ))
                }
            } else {
                let isHotspot = wifiMonitor?.isHotspot(interface: name) ?? false
                let srcKind: NetworkSourceKind = (kind == .cellular || isHotspot) ? .hotspot : (kind == .wifi ? .wifi : .wired)
                let srcName = srcKind == .hotspot ? "个人热点 (\(name))" : "有线以太网 (\(name))"
                sourceDeltas.append(NetworkSourceDelta(
                    key: "\(srcKind.rawValue):\(name)", name: srcName, kind: srcKind,
                    intervalStart: iStart, bytesIn: delta.deltaIn, bytesOut: delta.deltaOut
                ))
            }
        }

        lastRates = [:]
        if !offline && !slept && elapsed > 0 {
            for (scope, delta) in rateTotals {
                lastRates[scope] = TrafficDelta(bytesIn: rate(delta.bytesIn, elapsed),
                                               bytesOut: rate(delta.bytesOut, elapsed))
            }
        }
        lastSnapshots = retained
        lastPollTime = date
        lastMonotonic = sampleClock.monotonic
        lastUptime = sampleClock.uptime
        wokeSinceLastPoll = false
        lastPrimary = primary
        previousSampleFailed = false

        let snap = store.applySampleAndSnapshot(
            includeDetails: detailsVisible,
            deltas: totals, intervalStart: start, now: date, checkpoint: checkpoint,
            wifiDeltas: deltas, wifiInterfaces: wifiIfaceSet,
            wifiDestinations: destinations, wifiReasons: reasons,
            scopeIntervals: grouped.map { ScopeTrafficInterval(start: $0.key, deltas: $0.value) },
            wifiIntervalStarts: intervalStarts,
            sourceDeltas: sourceDeltas
        )
        return buildState(from: snap, at: date)
    }

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    public func setScope(_ scope: TrafficScope) { store.currentScope = scope }
    public var currentScope: TrafficScope { store.currentScope }
    public func resetCurrentToday() { store.resetToday(scope: store.currentScope) }
    public func flush() { store.flushSync() }

    private func difference(_ current: UInt64, _ previous: UInt64?) -> UInt64 {
        guard let previous = previous else { return 0 }
        guard current >= previous else { return current }
        return current - previous
    }

    private func rate(_ bytes: UInt64, _ seconds: TimeInterval) -> UInt64 {
        let value = Double(bytes) / seconds
        return value >= Double(UInt64.max) ? UInt64.max : UInt64(value)
    }

    private func add(_ delta: (deltaIn: UInt64, deltaOut: UInt64), to scope: TrafficScope,
                     totals: inout [TrafficScope: TrafficDelta]) {
        var sum = totals[scope] ?? TrafficDelta(bytesIn: 0, bytesOut: 0)
        sum.bytesIn += delta.deltaIn
        sum.bytesOut += delta.deltaOut
        totals[scope] = sum
    }

    private func state(at date: Date) -> AggregatedTrafficState {
        let snap = store.snapshot(includeDetails: detailsVisible, at: date)
        return buildState(from: snap, at: date)
    }

    private func buildState(from snap: TrafficStoreSnapshot, at date: Date) -> AggregatedTrafficState {
        let rates = lastRates[snap.scope] ?? TrafficDelta(bytesIn: 0, bytesOut: 0)
        let wifiTotal: UInt64 = snap.wifi?.records.values.reduce(0) { $0 + $1.bytesIn + $1.bytesOut } ?? 0

        return AggregatedTrafficState(
            recoveryNotice: snap.recoveryNotice,
            wifi: snap.wifi,
            wifiPending: snap.wifiPending,
            sourceToday: snap.sourceToday,
            sourceCycle: snap.sourceCycle,
            currentWiFi: detailsVisible ? (wifiMonitor?.identities ?? [:]) : [:],
            wifiInterfaceTotalToday: wifiTotal,
            monthUnassignedBytes: (snap.record.monthUnassignedIn ?? 0) + (snap.record.monthUnassignedOut ?? 0),
            totalUnassignedBytes: (snap.record.totalUnassignedIn ?? 0) + (snap.record.totalUnassignedOut ?? 0),
            billingCycleStartDay: snap.billingCycleStartDay,
            tunnelInBytes: tunnelTodayIn,
            tunnelOutBytes: tunnelTodayOut,
            hourlyToday: snap.hourlyToday,
            scope: snap.scope, rateInBytesPerSec: rates.bytesIn, rateOutBytesPerSec: rates.bytesOut,
            todayInBytes: snap.record.todayIn, todayOutBytes: snap.record.todayOut,
            monthInBytes: snap.record.monthIn, monthOutBytes: snap.record.monthOut,
            activeInterfaceName: lastPrimary ?? "无默认路由", timestamp: date,
            monthDailyHistory: snap.monthDailyHistory)
    }
}
