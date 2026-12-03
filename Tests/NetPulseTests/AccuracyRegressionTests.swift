import XCTest
@testable import NetPulse

final class AccuracyRegressionTests: XCTestCase {
    private final class Rig {
        var date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43200)
        var tick: TimeInterval = 100
        var counters: [String: UInt64] = ["en0": 1000, "en1": 0]
        let directory: URL
        lazy var store = TrafficStore(fileURL: directory.appendingPathComponent("traffic.json"), now: { [unowned self] in self.date })
        lazy var aggregator = TrafficAggregator(store: store, collect: { [unowned self] in
            self.counters.mapValues { InterfaceSnapshot64(name: "test", bytesIn: $0, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: self.date) }
        }, primaryInterface: { "en0" }, bootTime: 1000,
           now: { [unowned self] in self.date }, uptime: { [unowned self] in self.tick })
        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: directory) }
        func poll(after seconds: TimeInterval = 2) {
            date = date.addingTimeInterval(seconds); tick += seconds; _ = aggregator.poll()
        }
    }
    func testInterfaceReappearanceCountsOnlyUnseenDelta() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters.removeValue(forKey: "en0"); r.poll()
        r.counters["en0"] = 1100; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 100)
    }
    func testRapidRebootNeverSubtractsPreviousBootCounter() throws {
        let r = try Rig()
        let boot = Int64(r.date.timeIntervalSince1970) - 30
        r.store.updateCheckpoint(bootTime: boot - 120, inMap: ["en0": 100], outMap: ["en0": 0], timestamp: r.date.addingTimeInterval(-60))
        let a = TrafficAggregator(store: r.store, collect: {
            ["en0": InterfaceSnapshot64(name: "en0", bytesIn: 500, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: r.date)]
        }, primaryInterface: { "en0" }, bootTime: boot, now: { r.date }, uptime: { 30 })
        _ = a.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).totalIn, 500)
    }
    func testFirstSeenInterfaceEstablishesBaselineWithoutBackdatingHistory() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters["en2"] = 900_000; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 0)
        r.counters["en2"] = 900_100; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 100)
    }
    func testCorruptLedgerPreservedAndLastValidBackupRestored() throws {
        let r = try Rig()
        _ = r.store.addTraffic(scope: .physical, deltaIn: 42, deltaOut: 2)
        r.store.flushSync()
        _ = r.store.addTraffic(scope: .physical, deltaIn: 10, deltaOut: 0)
        r.store.flushSync()
        let url = r.directory.appendingPathComponent("traffic.json")
        let damaged = Data("{ damaged history".utf8)
        try damaged.write(to: url)
        let restored = TrafficStore(fileURL: url, now: { r.date })
        XCTAssertEqual(restored.getRecord(scope: .physical).totalIn, 42)
        let files = try FileManager.default.contentsOfDirectory(at: r.directory, includingPropertiesForKeys: nil)
        XCTAssertTrue(try files.contains { try Data(contentsOf: $0) == damaged })
    }
    func testWiFiResetPreservesCompleteLifetimePending() throws {
        let r = try Rig()
        r.store.applySample(deltas: [:], intervalStart: r.date.addingTimeInterval(-86400), now: r.date,
            checkpoint: HardwareCheckpoint(bootTimeSec: 1, ifaceBytesIn: [:], ifaceBytesOut: [:]),
            wifiDeltas: ["en0": (100, 0)], wifiInterfaces: ["en0"], wifiDestinations: [:])
        r.store.resetWiFiToday()
        XCTAssertEqual(r.store.wiFiPendingSnapshot().totalBytes, 0)
        XCTAssertEqual(r.store.wiFiPendingSnapshot().lifetimeTotalBytes, 100)
    }
    func testOneProcessDirectionResetDoesNotRecountOtherDirection() {
        var a = ProcessSnapshotAccumulator()
        _ = a.consume([ProcessRawSample(processName: "Test", pid: 1, bytesIn: 1000, bytesOut: 1000)])
        let d = a.consume([ProcessRawSample(processName: "Test", pid: 1, bytesIn: 100, bytesOut: 1100)])[0]
        XCTAssertEqual(d.bytesOut, 100)
    }
    func testPIDZeroDoesNotInvalidateValidProcessRows() {
        let rows = ProcessNetworkCollector().parseNettopOutput(",bytes_in,bytes_out,\nkernel_task.0,10,20,\nTest.1,100,200,\n")
        XCTAssertEqual(rows?.count, 2)
    }
    func testMissingInterfaceAcrossMidnightKeepsItsOwnInterval() throws {
        let r = try Rig()
        r.date = Calendar.current.startOfDay(for: r.date).addingTimeInterval(86400 - 4)
        _ = r.aggregator.poll()
        r.counters.removeValue(forKey: "en0"); r.poll(); r.poll()
        r.counters["en0"] = 1100
        r.counters["en1"] = 50
        r.poll()
        let rec = r.store.getRecord(scope: .physical)
        XCTAssertEqual(rec.todayIn, 50)
        XCTAssertEqual(rec.monthUnassignedIn, 100)
        XCTAssertEqual(rec.totalIn, 150)
    }
    func testAbsentBaselineSurvivesCheckpointAndApplicationRestart() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters.removeValue(forKey: "en0"); r.poll()
        let replacement = TrafficAggregator(store: r.store, collect: {
            r.counters.mapValues { InterfaceSnapshot64(name: "test", bytesIn: $0, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: r.date) }
        }, primaryInterface: { "en0" }, bootTime: 1000, now: { r.date }, uptime: { r.tick })
        _ = replacement.poll()
        r.date = r.date.addingTimeInterval(2); r.tick += 2; r.counters["en0"] = 1100
        _ = replacement.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 100)
    }
    func testExpiredMissingInterfaceDoesNotReplayHistoricalCounter() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters.removeValue(forKey: "en0"); r.poll(after: 301)
        XCTAssertNil(r.store.getCheckpoint()?.ifaceBytesIn["en0"])
        r.counters["en0"] = 1100; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).totalIn, 0)
        r.counters["en0"] = 1200; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).totalIn, 100)
    }
    func testBootUUIDOverridesMisleadingWallClockForSameAndDifferentBoot() throws {
        for (savedID, expected): (String, UInt64) in [("same", 400), ("other", 500)] {
            let r = try Rig()
            r.store.applySample(deltas: [:], intervalStart: r.date, now: r.date,
                checkpoint: HardwareCheckpoint(timestamp: r.date.addingTimeInterval(-60),
                    bootTimeSec: 10, ifaceBytesIn: ["en0": 100], ifaceBytesOut: ["en0": 0], bootSessionID: savedID),
                wifiDeltas: [:], wifiInterfaces: [], wifiDestinations: [:])
            let a = TrafficAggregator(store: r.store, collect: {
                ["en0": InterfaceSnapshot64(name: "en0", bytesIn: 500, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: r.date)]
            }, primaryInterface: { "en0" }, bootTime: Int64(r.date.timeIntervalSince1970) - 10,
                bootSessionID: "same", now: { r.date }, uptime: { 10 })
            _ = a.poll()
            XCTAssertEqual(r.store.getRecord(scope: .physical).totalIn, expected)
            XCTAssertEqual(r.store.getCheckpoint()?.bootSessionID, "same")
        }
    }
    func testChangedInterfaceIndexCountsTheNewInstanceNotOldDifference() throws {
        let r = try Rig()
        var index: UInt32 = 1
        let a = TrafficAggregator(store: r.store, collect: {
            ["en0": InterfaceSnapshot64(name: "en0", bytesIn: r.counters["en0"]!, bytesOut: 0,
                packetsIn: 0, packetsOut: 0, timestamp: r.date, interfaceIndex: index)]
        }, primaryInterface: { "en0" }, bootTime: 1000, now: { r.date }, uptime: { r.tick })
        _ = a.poll()
        r.date = r.date.addingTimeInterval(2); r.tick += 2; index = 2; r.counters["en0"] = 1100
        _ = a.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).totalIn, 1100)
        XCTAssertEqual(r.store.getCheckpoint()?.ifaceIndices?["en0"], 2)
    }
    func testCorruptLedgerWithoutBackupKeepsOriginalAndShowsNotice() throws {
        let r = try Rig()
        let url = r.directory.appendingPathComponent("traffic.json")
        let data = Data("not a valid ledger".utf8)
        try data.write(to: url)
        let store = TrafficStore(fileURL: url, now: { r.date })
        XCTAssertNotNil(store.recoveryNotice)
        let files = try FileManager.default.contentsOfDirectory(at: r.directory, includingPropertiesForKeys: nil)
        XCTAssertTrue(try files.contains { try Data(contentsOf: $0) == data })
        XCTAssertNoThrow(try JSONDecoder().decode(TrafficStoreModel.self, from: Data(contentsOf: url)))
    }
    func testMissingPrimaryRecoversBackup() throws {
        let r = try Rig()
        _ = r.store.addTraffic(scope: .physical, deltaIn: 42, deltaOut: 0); r.store.flushSync()
        _ = r.store.addTraffic(scope: .physical, deltaIn: 10, deltaOut: 0); r.store.flushSync()
        let url = r.directory.appendingPathComponent("traffic.json")
        try FileManager.default.removeItem(at: url)
        let store = TrafficStore(fileURL: url, now: { r.date })
        XCTAssertEqual(store.getRecord(scope: .physical).totalIn, 42)
        XCTAssertNotNil(store.recoveryNotice)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
    func testProcessLedgerRecoversBackupAndPreservesCorruptFile() throws {
        let r = try Rig()
        let url = r.directory.appendingPathComponent("process.json")
        let store = ProcessTrafficStore(fileURL: url, now: r.date)
        store.addTrafficBatch([AppTrafficRecord(appName: "Test", bytesIn: 42)], now: r.date)
        store.flushSync()
        store.addTrafficBatch([AppTrafficRecord(appName: "Test", bytesIn: 10)], now: r.date)
        store.flushSync()
        let data = Data("damaged process ledger".utf8)
        try data.write(to: url)
        let recovered = ProcessTrafficStore(fileURL: url, now: r.date)
        XCTAssertEqual(recovered.topDailyApps(now: r.date).first?.bytesIn, 42)
        XCTAssertNotNil(recovered.recoveryNotice)
        let files = try FileManager.default.contentsOfDirectory(at: r.directory, includingPropertiesForKeys: nil)
        XCTAssertTrue(try files.contains { try Data(contentsOf: $0) == data })
    }
    func testProcessReappearancePreservesBaselineForBriefGaps() {
        var a = ProcessSnapshotAccumulator()
        _ = a.consume([ProcessRawSample(processName: "Test", pid: 1, bytesIn: 1000, bytesOut: 0)], uptime: 1)
        _ = a.consume([], uptime: 2)
        let delta = a.consume([ProcessRawSample(processName: "Test", pid: 1, bytesIn: 1100, bytesOut: 0)], uptime: 3)
        XCTAssertEqual(delta.first?.bytesIn, 100)
    }
    func testKernelBootIdentifierAndInterfaceIndicesAreAvailableOnHost() {
        XCTAssertNotNil(TrafficStore.getSystemBootSessionID())
        let interfaces = SysctlNetworkCollector().collectAllInterfaces()
        XCTAssertFalse(interfaces.isEmpty)
        XCTAssertTrue(interfaces.values.allSatisfy { ($0.interfaceIndex ?? 0) > 0 })
        XCTAssertNotNil(ProcessNetworkCollector().collect())
    }

}
