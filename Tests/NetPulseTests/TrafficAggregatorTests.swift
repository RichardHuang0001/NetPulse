import XCTest
@testable import NetPulse

final class TrafficAggregatorTests: XCTestCase {
    func testFailedSamplesKeepSuccessfulTimeAndCheckpoint() throws {
        try withRig { rig in
            _ = rig.aggregator.poll()
            rig.advance(2, bytes: nil)
            XCTAssertEqual(rig.aggregator.poll().rateInBytesPerSec, 0)
            XCTAssertEqual(rig.store.getCheckpoint()?.ifaceBytesIn["en0"], 100)
            XCTAssertEqual(rig.store.getCheckpoint()?.timestamp, rig.start)
            rig.advance(2, bytes: 500)
            XCTAssertEqual(rig.aggregator.poll().rateInBytesPerSec, 100)
            XCTAssertEqual(rig.store.getRecord(scope: .physical).todayIn, 400)
        }
    }

    func testInitialFailurePreservesOfflineCheckpoint() throws {
        try withRig { rig in
            rig.store.updateCheckpoint(bootTime: 1, inMap: ["en0": 20], outMap: ["en0": 0])
            rig.bytes = nil
            _ = rig.aggregator.poll()
            XCTAssertEqual(rig.store.getCheckpoint()?.ifaceBytesIn["en0"], 20)
            rig.advance(2, bytes: 100)
            _ = rig.aggregator.poll()
            XCTAssertEqual(rig.store.getRecord(scope: .physical).totalIn, 80)
        }
    }

    func testCounterResetAndNewInterfaceCountVisibleBytes() throws {
        try withRig { rig in
            _ = rig.aggregator.poll()
            rig.advance(2, bytes: 30)
            _ = rig.aggregator.poll()
            XCTAssertEqual(rig.store.getRecord(scope: .physical).todayIn, 30)
            rig.interface = "en1"
            rig.advance(2, bytes: 70)
            _ = rig.aggregator.poll()
            XCTAssertEqual(rig.store.getRecord(scope: .physical).todayIn, 30, "新接口首次出现只建立基线")
        }
    }

    func testPrimarySwitchDoesNotAssignWholeIntervalToNewRoute() throws {
        try withRig { rig in
            _ = rig.aggregator.poll()
            rig.route = "en1"
            rig.advance(2, bytes: 200)
            _ = rig.aggregator.poll()
            XCTAssertEqual(rig.store.getRecord(scope: .primary).todayIn, 0)
            XCTAssertEqual(rig.store.getRecord(scope: .physical).todayIn, 100)
        }
    }

    func testOneSecondBootDriftIsStillSameBootAndDoesNotRechaseSinceBoot() throws {
        try withTmpStore { store, _ in
            let now = Date()
            // 检查点写于本轮开机内，且 bootTimeSec 因 NTP 校时与当前值差 1 秒
            store.updateCheckpoint(bootTime: 1_000, inMap: ["en0": 400], outMap: ["en0": 0],
                                   timestamp: now.addingTimeInterval(-60))
            let agg = TrafficAggregator(store: store,
                collect: { ["en0": InterfaceSnapshot64(name: "en0", bytesIn: 1_000, bytesOut: 0,
                                                       packetsIn: 0, packetsOut: 0, timestamp: now)] },
                primaryInterface: { "en0" }, bootTime: 1_001,
                now: { now }, uptime: { 100 })
            _ = agg.poll()
            // 必须用检查点做基线（1000−400），而不是把整机自开机累计当成增量
            XCTAssertEqual(store.getRecord(scope: .physical).todayIn, 600)
        }
    }

    func testBootSecondsJumpAfterWakeStillSameBootWhenCheckpointWrittenThisBoot() throws {
        // 复现在本机实测到的失败模式：kern.boottime 在睡眠/唤醒后跳变，
        // 秒数比对失效。只要检查点写于本轮开机之后，就必须仍以它为基线；
        // 否则会把整机自开机累计当成一轮增量，一次启动就把未分配账目抬高数 GB。
        try withTmpStore(now: Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!) { store, _ in
            let cal = Calendar.current
            let bootInstant = cal.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 8))!
            let checkpointTime = cal.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 10))!
            let now = cal.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!
            // 检查点写于本轮开机内（10:00），但记录的 bootTimeSec 比当前值早 1000 秒
            store.updateCheckpoint(bootTime: Int64(bootInstant.timeIntervalSince1970) - 1000,
                                   inMap: ["en0": 400], outMap: ["en0": 0],
                                   timestamp: checkpointTime)
            let agg = TrafficAggregator(store: store,
                collect: { ["en0": InterfaceSnapshot64(name: "en0", bytesIn: 1_000, bytesOut: 0,
                                                       packetsIn: 0, packetsOut: 0, timestamp: now)] },
                primaryInterface: { "en0" }, bootTime: Int64(bootInstant.timeIntervalSince1970),
                now: { now }, uptime: { 3600 })
            _ = agg.poll()
            let record = store.getRecord(scope: .physical)
            XCTAssertEqual(record.todayIn, 600, "应使用检查点基线 1000−400，而不是整机自开机累计")
            XCTAssertNil(record.monthUnassignedIn, "不得把整机自开机累计塞进未分配")
        }
    }

    func testRealRebootUsesAbsoluteCounterAndKeepsItUnassigned() throws {
        try withTmpStore(now: Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!) { store, _ in
            let cal = Calendar.current
            let prevBoot = cal.date(from: DateComponents(year: 2026, month: 9, day: 21, hour: 5))!
            let prevCheckpoint = cal.date(from: DateComponents(year: 2026, month: 9, day: 21, hour: 6))!
            let bootInstant = cal.date(from: DateComponents(year: 2026, month: 9, day: 21, hour: 11))!
            let now = cal.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!
            // 检查点来自上一次开机（早于本轮开机时刻）=> 计数器已归零，不得作为基线
            store.updateCheckpoint(bootTime: Int64(prevBoot.timeIntervalSince1970),
                                   inMap: ["en0": 400], outMap: ["en0": 0],
                                   timestamp: prevCheckpoint)
            let agg = TrafficAggregator(store: store,
                collect: { ["en0": InterfaceSnapshot64(name: "en0", bytesIn: 1_000, bytesOut: 0,
                                                       packetsIn: 0, packetsOut: 0, timestamp: now)] },
                primaryInterface: { "en0" }, bootTime: Int64(bootInstant.timeIntervalSince1970),
                now: { now }, uptime: { 3600 })
            _ = agg.poll()
            let record = store.getRecord(scope: .physical)
            XCTAssertEqual(record.todayIn, 0, "重启后的绝对值不应被当成今日用量")
            XCTAssertEqual(record.monthUnassignedIn, 1_000, "应落在未分配，而不是凭空归入某一天")
        }
    }

    private func withTmpStore(now: Date = Date(), _ body: (TrafficStore, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("traffic.json")
        try body(TrafficStore(fileURL: url, now: { now }), url)
    }

    private func withRig(_ test: (Rig) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try test(Rig(url: dir.appendingPathComponent("traffic.json")))
    }

    private final class Rig {
        let start = Date()
        var date = Date()
        var ticks: TimeInterval = 100
        var bytes: UInt64? = 100
        var interface = "en0"
        var route: String? = "en0"
        let store: TrafficStore
        lazy var aggregator = TrafficAggregator(store: store, collect: { [unowned self] in
            guard let bytes = self.bytes else { return [:] }
            return [self.interface: InterfaceSnapshot64(name: self.interface, bytesIn: bytes,
                bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: self.date)]
        }, primaryInterface: { [unowned self] in self.route }, bootTime: 1,
           now: { [unowned self] in self.date }, uptime: { [unowned self] in self.ticks })

        init(url: URL) { store = TrafficStore(fileURL: url); date = start }
        func advance(_ seconds: TimeInterval, bytes: UInt64?) {
            date = date.addingTimeInterval(seconds); ticks += seconds; self.bytes = bytes
        }
    }
}
