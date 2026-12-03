import XCTest
@testable import NetPulse

final class ProcessTrafficTests: XCTestCase {
    private func sample(_ pid: Int32, _ bytes: UInt64, _ name: String = "Chrome Helper") -> ProcessRawSample {
        ProcessRawSample(processName: name, pid: pid, bytesIn: bytes, bytesOut: 0)
    }
    func testHelperExitDoesNotCancelOtherProcessTraffic() {
        var ledger = ProcessSnapshotAccumulator()
        XCTAssertTrue(ledger.consume([sample(1, 100), sample(2, 100)]).isEmpty)
        let deltas = ledger.consume([sample(1, 150)])
        XCTAssertEqual(deltas.map(\.bytesIn).reduce(0, +), 50)
    }
    func testNewProcessAndZeroBaseline() {
        var ledger = ProcessSnapshotAccumulator()
        _ = ledger.consume([sample(1, 0)])
        XCTAssertEqual(ledger.consume([sample(1, 50), sample(2, 150)]).map(\.bytesIn).reduce(0, +), 200)
        XCTAssertEqual(ledger.consume([sample(3, 80)]).map(\.bytesIn).reduce(0, +), 80)
    }
    func testEmptySuccessRetainsBaselineAndResetCountsNewCounter() {
        var ledger = ProcessSnapshotAccumulator()
        _ = ledger.consume([sample(1, 100)])
        XCTAssertEqual(ledger.consume([sample(1, 20)]).first?.bytesIn, 20)
        _ = ledger.consume([])
        XCTAssertEqual(ledger.consume([sample(1, 30)]).first?.bytesIn, 10)
    }
    func testParserRejectsPartialSnapshotsAndKeepsZeroCounters() {
        let collector = ProcessNetworkCollector()
        XCTAssertNil(collector.parseNettopOutput(""))
        XCTAssertNil(collector.parseNettopOutput(",bytes_in,bytes_out,\nChrome.1,20,30,\nbroken\n"))
        XCTAssertEqual(collector.parseNettopOutput(",bytes_in,bytes_out,\nChrome.1,0,0,\n")?.count, 1)
        XCTAssertEqual(collector.parseNettopOutput(",bytes_in,bytes_out,\n")?.count, 0)
    }
    func testFailedReadPreservesBaselineAndTimeAndNearSamplesDeduplicate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let store = ProcessTrafficStore(fileURL: directory.appendingPathComponent("test.json"), now: now)
        let snapshots: [[ProcessRawSample]?] = [[sample(1, 100)], nil, [sample(1, 160)]]
        var calls = 0
        let aggregator = ProcessAggregator(store: store, establishBaseline: false) {
            defer { calls += 1 }
            return snapshots[calls]
        }
        _ = aggregator.sampleAndAggregate(now: now, uptime: 1)
        _ = aggregator.sampleAndAggregate(now: now, uptime: 1.5)
        XCTAssertEqual(calls, 1)
        _ = aggregator.sampleAndAggregate(now: now.addingTimeInterval(2), uptime: 3)
        let result = aggregator.sampleAndAggregate(now: now.addingTimeInterval(4), uptime: 5)
        XCTAssertEqual(result.0.first?.rateInBytesPerSec, 15)
        XCTAssertEqual(result.1.first?.bytesIn, 60)
    }

    func testMidnightDoesNotChargeOldIntervalToNewDay() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tomorrow = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400)
        let store = ProcessTrafficStore(fileURL: directory.appendingPathComponent("test.json"), now: tomorrow.addingTimeInterval(-1))
        var bytes: UInt64 = 100
        let aggregator = ProcessAggregator(store: store, establishBaseline: false) {
            [self.sample(1, bytes)]
        }
        _ = aggregator.sampleAndAggregate(now: tomorrow.addingTimeInterval(-1), uptime: 1)
        bytes = 200
        XCTAssertTrue(aggregator.sampleAndAggregate(now: tomorrow.addingTimeInterval(1), uptime: 3).1.isEmpty)
        bytes = 250
        XCTAssertEqual(aggregator.sampleAndAggregate(now: tomorrow.addingTimeInterval(3), uptime: 5).1.first?.bytesIn, 50)
    }

}
