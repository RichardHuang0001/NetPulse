import XCTest
@testable import NetPulse

// Characterization tests: assert CURRENT behavior to make the audit reproducible.
// Passing these tests does not mean the behavior is correct; expected accounting is in the report.
final class BoundaryAuditTests: XCTestCase {
    private func raw(_ bytesIn: UInt64, _ bytesOut: UInt64 = 0, pid: Int32 = 1) -> ProcessRawSample {
        ProcessRawSample(processName: "AuditProcess", pid: pid, bytesIn: bytesIn, bytesOut: bytesOut)
    }
    private final class Rig {
        var date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43200)
        var tick: TimeInterval = 100
        var counters: [String: UInt64] = ["en0": 1000, "en1": 0]
        let directory: URL
        lazy var store = TrafficStore(fileURL: directory.appendingPathComponent("traffic.json"), now: { [unowned self] in self.date })
        lazy var aggregator = TrafficAggregator(store: store, collect: { [unowned self] in
            self.counters.mapValues { InterfaceSnapshot64(name: "injected", bytesIn: $0, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: self.date) }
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
    func testStableInterfaceDeltaIsCorrect() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters["en0"] = 1100; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 100)
    }
    func testInterfaceReappearsWithPreservedCounterRecountsHistory() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters.removeValue(forKey: "en0"); r.poll()
        r.counters["en0"] = 1100; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 1100) // true delta: 100
        print("AUDIT interface-reappearance expected=100 actual=1100")
    }
    func testRapidRebootMisclassifiedAsSameBootSubtractsOldCounter() throws {
        let r = try Rig()
        let boot = Int64(r.date.timeIntervalSince1970) - 30
        r.store.updateCheckpoint(bootTime: boot - 120, inMap: ["en0": 100], outMap: ["en0": 0], timestamp: r.date.addingTimeInterval(-60))
        let a = TrafficAggregator(store: r.store, collect: {
            ["en0": InterfaceSnapshot64(name: "en0", bytesIn: 500, bytesOut: 0, packetsIn: 0, packetsOut: 0, timestamp: r.date)]
        }, primaryInterface: { "en0" }, bootTime: boot, now: { r.date }, uptime: { 30 })
        _ = a.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).totalIn, 400) // new boot counter: 500
        print("AUDIT rapid-reboot expected=500 actual=400")
    }
    func testNewlyObservedOldInterfaceBackfillsEntireCounterIntoToday() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters["en2"] = 900_000; r.poll()
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 900_000)
        print("AUDIT unseen-interface all=900000 attributed-to-current-2-seconds")
    }
    func testPrimaryLongGapDiscardsKnownStableInterfaceDelta() throws {
        let r = try Rig(); _ = r.aggregator.poll()
        r.counters["en0"] = 1200; r.poll(after: 8)
        XCTAssertEqual(r.store.getRecord(scope: .physical).todayIn, 200)
        XCTAssertEqual(r.store.getRecord(scope: .primary).totalIn, 0)
        print("AUDIT primary-gap physical=200 primary=0")
    }
    func testOneDirectionProcessDecreaseRecountsOtherDirection() {
        var a = ProcessSnapshotAccumulator()
        _ = a.consume([raw(1000, 1000)])
        let d = a.consume([raw(100, 1100)])[0]
        XCTAssertEqual(d.bytesOut, 1100) // outgoing delta is 100, incoming decrease is uncertain
        print("AUDIT process-direction-reset outgoing-expected=100 actual=1100")
    }
    func testProcessDisappearsAndReappearsRecountsOldBytes() {
        var a = ProcessSnapshotAccumulator()
        _ = a.consume([raw(1000)])
        _ = a.consume([])
        XCTAssertEqual(a.consume([raw(1100)])[0].bytesIn, 1100)
        print("AUDIT process-reappearance expected=100 actual=1100")
    }
    func testSameNamePIDReuseWithHigherCounterUndercounts() {
        var a = ProcessSnapshotAccumulator()
        _ = a.consume([raw(1000)])
        XCTAssertEqual(a.consume([raw(1200)])[0].bytesIn, 200) // different process with reused identity: 1200
        print("AUDIT PID-reuse new-process=1200 actual=200")
    }
    func testPIDZeroInvalidatesWholeNettopSnapshot() {
        let collector = ProcessNetworkCollector()
        XCTAssertNil(collector.parseNettopOutput(",bytes_in,bytes_out,\nkernel_task.0,10,20,\nAuditProcess.1,100,200,\n"))
        print("AUDIT PID-zero result=nil entire-snapshot")
    }
    func testLiveCollectorAndProcessParserWorkOnThisHost() {
        let interfaces = SysctlNetworkCollector().collectAllInterfaces()
        XCTAssertFalse(interfaces.isEmpty)
        XCTAssertNotNil(ProcessNetworkCollector().collect())
        print("AUDIT live-interface-count=\(interfaces.count) process-parser=success")
    }
    func testCorruptExistingLedgerIsSilentlyOverwritten() throws {
        let r = try Rig()
        let url = r.directory.appendingPathComponent("traffic.json")
        let damaged = Data("{ damaged existing history".utf8)
        try damaged.write(to: url)
        _ = r.store
        XCTAssertNotEqual(try Data(contentsOf: url), damaged)
        XCTAssertEqual(r.store.getRecord(scope: .physical).totalIn, 0)
        print("AUDIT corrupt-ledger existing-file=overwritten total=0")
    }
    func testWiFiResetReducesDisplayedLifetimePending() throws {
        let r = try Rig()
        let cp = HardwareCheckpoint(bootTimeSec: 1, ifaceBytesIn: [:], ifaceBytesOut: [:])
        r.store.applySample(deltas: [:], intervalStart: r.date.addingTimeInterval(-86400), now: r.date,
            checkpoint: cp, wifiDeltas: ["en0": (100, 0)], wifiInterfaces: ["en0"], wifiDestinations: [:])
        XCTAssertEqual(r.store.wiFiPendingSnapshot().lifetimeTotalBytes, 100)
        r.store.resetWiFiToday()
        XCTAssertEqual(r.store.wiFiPendingSnapshot().lifetimeTotalBytes, 0)
        print("AUDIT wifi-reset displayed-lifetime-before=100 after=0")
    }

}
