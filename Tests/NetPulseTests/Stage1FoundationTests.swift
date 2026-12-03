import XCTest
@testable import NetPulse

final class Stage1FoundationTests: XCTestCase {
    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testBillingCycleDefaultAndCustomStartDay() {
        let dec03 = makeDate(year: 2026, month: 12, day: 3)
        let defaultCycle = BillingCycle.resolve(for: dec03, startDay: 1)
        XCTAssertEqual(defaultCycle.cycleKey, "2026-12")
        XCTAssertEqual(defaultCycle.interval.start, makeDate(year: 2026, month: 12, day: 1, hour: 0))
        XCTAssertEqual(defaultCycle.interval.end, makeDate(year: 2027, month: 1, day: 1, hour: 0))

        let customBefore = BillingCycle.resolve(for: dec03, startDay: 15)
        XCTAssertEqual(customBefore.cycleKey, "cycle:2026-11-15")
        XCTAssertEqual(customBefore.interval.start, makeDate(year: 2026, month: 11, day: 15, hour: 0))
        XCTAssertEqual(customBefore.interval.end, makeDate(year: 2026, month: 12, day: 15, hour: 0))

        let dec15 = makeDate(year: 2026, month: 12, day: 15)
        let customOnAnchor = BillingCycle.resolve(for: dec15, startDay: 15)
        XCTAssertEqual(customOnAnchor.cycleKey, "cycle:2026-12-15")
        XCTAssertEqual(customOnAnchor.interval.start, makeDate(year: 2026, month: 12, day: 15, hour: 0))
        XCTAssertEqual(customOnAnchor.interval.end, makeDate(year: 2027, month: 1, day: 15, hour: 0))

        // Clamp startDay=31 in February
        let feb15 = makeDate(year: 2026, month: 2, day: 15)
        let febBefore = BillingCycle.resolve(for: feb15, startDay: 31)
        XCTAssertEqual(febBefore.interval.start, makeDate(year: 2026, month: 1, day: 31, hour: 0))
        XCTAssertEqual(febBefore.interval.end, makeDate(year: 2026, month: 2, day: 28, hour: 0))

        let feb28 = makeDate(year: 2026, month: 2, day: 28)
        let febOnEnd = BillingCycle.resolve(for: feb28, startDay: 31)
        XCTAssertEqual(febOnEnd.interval.start, makeDate(year: 2026, month: 2, day: 28, hour: 0))
        XCTAssertEqual(febOnEnd.interval.end, makeDate(year: 2026, month: 3, day: 31, hour: 0))
    }

    func testChangingBillingCycleRecalculatesFromPreservedHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var now = makeDate(year: 2026, month: 11, day: 20)
        let store = TrafficStore(fileURL: dir.appendingPathComponent("traffic.json"), now: { now })
        _ = store.addTraffic(scope: .physical, deltaIn: 500, deltaOut: 50)

        now = makeDate(year: 2026, month: 12, day: 2)
        _ = store.addTraffic(scope: .physical, deltaIn: 300, deltaOut: 30)
        // With default startDay=1, December only sees 300.
        XCTAssertEqual(store.getRecord(scope: .physical).monthIn, 300)

        // Switching cycle startDay to 15 pulls Nov 20 (500) + Dec 2 (300) = 800.
        store.setBillingCycleStartDay(15, now: now)
        let rec = store.getRecord(scope: .physical)
        XCTAssertEqual(rec.monthIn, 800)
        XCTAssertEqual(rec.monthOut, 80)
        XCTAssertEqual(rec.todayIn, 300)

        let days = store.getMonthDailyHistory(scope: .physical)
        XCTAssertEqual(days.first?.dateString, "2026-11-15")
        XCTAssertEqual(days.last?.dateString, "2026-12-02")
        XCTAssertEqual(days.reduce(0) { $0 + $1.bytesIn }, 800)
    }

    func testClockRollbackDoesNotWipeTodayLedgers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dec03 = makeDate(year: 2026, month: 12, day: 3, hour: 15)
        let dec02 = makeDate(year: 2026, month: 12, day: 2, hour: 15)
        var now = dec03

        let store = TrafficStore(fileURL: dir.appendingPathComponent("traffic.json"), now: { now })
        _ = store.addTraffic(scope: .physical, deltaIn: 777, deltaOut: 77)
        store.addWiFiTraffic(deltas: ["en0": (777, 77)], interfaces: ["en0"],
                             destinations: ["en0": WiFiIdentity(key: "ssid:a", name: "WW18")])

        let procStore = ProcessTrafficStore(fileURL: dir.appendingPathComponent("proc.json"), now: dec03)
        procStore.addTrafficBatch([AppTrafficRecord(appName: "Feishu", bytesIn: 400, bytesOut: 40)], now: dec03)

        // Simulate backward system clock skew to Dec 02
        now = dec02
        XCTAssertEqual(store.getRecord(scope: .physical).todayIn, 777)
        XCTAssertEqual(store.wiFiSnapshot().records["ssid:a"]?.bytesIn, 777)
        XCTAssertEqual(procStore.topDailyApps(now: dec02).first?.bytesIn, 400)

        // Clock returns to Dec 03
        now = dec03
        XCTAssertEqual(store.getRecord(scope: .physical).todayIn, 777)
    }

    func testSleepGapWithFrozenUptimeSuppressesFakeSpikeAndUncertainPrimary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var now = makeDate(year: 2026, month: 12, day: 3, hour: 21)
        var clock = MonotonicSample(monotonic: 100, uptime: 100)
        var bytes: UInt64 = 1_000
        let store = TrafficStore(fileURL: dir.appendingPathComponent("traffic.json"), now: { now })

        let agg = TrafficAggregator(
            store: store,
            collect: {
                ["en0": InterfaceSnapshot64(name: "en0", bytesIn: bytes, bytesOut: 0,
                                            packetsIn: 0, packetsOut: 0, timestamp: now)]
            },
            primaryInterface: { "en0" },
            bootTime: 1,
            now: { now },
            monotonicClock: { clock }
        )

        _ = agg.poll()
        // Sleep for 30 minutes: wall & CLOCK_MONOTONIC_RAW advance 1800s, while CLOCK_UPTIME_RAW only advances 2s!
        now = now.addingTimeInterval(1800)
        clock = MonotonicSample(monotonic: 1900, uptime: 102)
        bytes = 10_001_000

        let state = agg.poll()
        XCTAssertEqual(state.rateInBytesPerSec, 0, "Sleep recovery tick must not compute a bogus spike rate")
        XCTAssertEqual(store.getRecord(scope: .physical).todayIn, 10_000_000)
        XCTAssertEqual(store.getRecord(scope: .primary).todayIn, 0, "Sleep gap must mark primary uncertain")
    }

    func testInterfaceClassifierExcludesInternalPeerAndCountsTunnelSeparately() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var now = makeDate(year: 2026, month: 12, day: 3, hour: 21)
        var clock = MonotonicSample(monotonic: 10, uptime: 10)
        var factor: UInt64 = 1
        let store = TrafficStore(fileURL: dir.appendingPathComponent("traffic.json"), now: { now })

        let agg = TrafficAggregator(
            store: store,
            collect: {
                [
                    "lo0": InterfaceSnapshot64(name: "lo0", bytesIn: 9_000 * factor, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: now),
                    "anpi0": InterfaceSnapshot64(name: "anpi0", bytesIn: 5_000 * factor, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: now),
                    "ap1": InterfaceSnapshot64(name: "ap1", bytesIn: 4_000 * factor, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: now),
                    "bridge0": InterfaceSnapshot64(name: "bridge0", bytesIn: 3_000 * factor, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: now),
                    "utun4": InterfaceSnapshot64(name: "utun4", bytesIn: 2_000 * factor, bytesOut: 100 * factor, packetsIn: 0, packetsOut: 0, timestamp: now),
                    "en0": InterfaceSnapshot64(name: "en0", bytesIn: 1_000 * factor, bytesOut: 200 * factor, packetsIn: 0, packetsOut: 0, timestamp: now)
                ]
            },
            primaryInterface: { "en0" },
            bootTime: 1,
            now: { now },
            monotonicClock: { clock }
        )

        _ = agg.poll()
        now = now.addingTimeInterval(2)
        clock = MonotonicSample(monotonic: 12, uptime: 12)
        factor = 2
        let state = agg.poll()

        XCTAssertEqual(store.getRecord(scope: .physical).todayIn, 1_000)
        XCTAssertEqual(store.getRecord(scope: .all).todayIn, 3_000, "anpi/ap/bridge/lo should be excluded from all")
        XCTAssertEqual(state.tunnelInBytes, 2_000)
        XCTAssertEqual(state.tunnelOutBytes, 100)
    }

    func testUnifiedResetClearsAllScopesWiFiAndProcessToday() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = makeDate(year: 2026, month: 12, day: 3, hour: 15)
        let store = TrafficStore(fileURL: dir.appendingPathComponent("traffic.json"), now: { now })
        _ = store.addTraffic(scope: .physical, deltaIn: 100, deltaOut: 10)
        _ = store.addTraffic(scope: .all, deltaIn: 200, deltaOut: 20)
        store.addWiFiTraffic(deltas: ["en0": (100, 10)], interfaces: ["en0"],
                             destinations: ["en0": WiFiIdentity(key: "ssid:a", name: "WW18")])

        store.resetAllToday()
        XCTAssertEqual(store.getRecord(scope: .physical).todayIn, 0)
        XCTAssertEqual(store.getRecord(scope: .all).todayIn, 0)
        XCTAssertTrue(store.wiFiSnapshot().records.isEmpty)

        let procStore = ProcessTrafficStore(fileURL: dir.appendingPathComponent("proc.json"), now: now)
        procStore.addTrafficBatch([AppTrafficRecord(appName: "Feishu", bytesIn: 300, bytesOut: 30)], now: now)
        XCTAssertEqual(procStore.topDailyApps(now: now).count, 1)
        procStore.resetToday(now: now)
        XCTAssertTrue(procStore.topDailyApps(now: now).isEmpty)
    }
}
