import XCTest
@testable import NetPulse

final class TrafficStoreTests: XCTestCase {
    private func date(_ day: Int, month: Int = 9, hour: Int = 12) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    private func withStore(_ body: (TrafficStore, URL, @escaping (Date) -> Void) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = date(21)
        let url = dir.appendingPathComponent("traffic.json")
        let store = TrafficStore(fileURL: url, now: { now })
        try body(store, url, { now = $0 })
    }

    private func sample(_ store: TrafficStore, from start: Date, to end: Date, bytes: UInt64 = 100) {
        store.applySample(deltas: [.physical: TrafficDelta(bytesIn: bytes, bytesOut: 10)],
                          intervalStart: start, now: end,
                          checkpoint: HardwareCheckpoint(timestamp: end, bootTimeSec: 42,
                                                         ifaceBytesIn: ["en0": bytes], ifaceBytesOut: ["en0": 10],
                                                         primaryInterface: "en0", wifiInterfaces: ["en0"]),
                          wifiDeltas: ["en0": (bytes, 10)], wifiInterfaces: ["en0"], wifiDestinations: [:])
    }

    func testSameDayBatchPersistsTrafficAndCheckpointTogether() throws {
        try withStore { store, url, _ in
            let now = date(21)
            sample(store, from: now.addingTimeInterval(-2), to: now)
            store.flushSync()
            let restored = TrafficStore(fileURL: url, now: { now })
            XCTAssertEqual(restored.getRecord(scope: .physical).todayIn, 100)
            XCTAssertEqual(restored.getRecord(scope: .physical).monthIn, 100)
            XCTAssertEqual(restored.getCheckpoint()?.timestamp, now)
            XCTAssertEqual(restored.getCheckpoint()?.primaryInterface, "en0")
            XCTAssertEqual(restored.wiFiSnapshot().records["unknown"]?.bytesIn, 100)
        }
    }

    func testCrossDayPreservesMonthWithoutGuessingDay() throws {
        try withStore { store, _, setNow in
            let now = date(22, hour: 0)
            setNow(now)
            sample(store, from: now.addingTimeInterval(-2), to: now)
            let record = store.getRecord(scope: .physical)
            XCTAssertEqual(record.todayIn, 0)
            XCTAssertEqual(record.monthIn, 100)
            XCTAssertEqual(record.totalIn, 100)
            XCTAssertEqual(record.monthUnassignedIn, 100)
            XCTAssertTrue(store.wiFiSnapshot().records.isEmpty)
            XCTAssertEqual(store.wiFiPendingSnapshot().totalBytesIn, 100)
        }
    }

    func testCrossMonthPreservesTotalWithoutGuessingMonth() throws {
        try withStore { store, _, setNow in
            let now = date(1, month: 10, hour: 0)
            setNow(now)
            sample(store, from: now.addingTimeInterval(-2), to: now)
            let record = store.getRecord(scope: .physical)
            XCTAssertEqual(record.monthIn, 0)
            XCTAssertEqual(record.todayIn, 0)
            XCTAssertEqual(record.totalIn, 100)
            XCTAssertEqual(record.totalUnassignedIn, 100)
        }
    }

    func testMidnightStartBelongsToNewDayAndBackwardClockIsUnassigned() throws {
        try withStore { store, _, setNow in
            let now = date(22, hour: 0)
            setNow(now.addingTimeInterval(2))
            sample(store, from: now, to: now.addingTimeInterval(2))
            XCTAssertEqual(store.getRecord(scope: .physical).todayIn, 100)
            sample(store, from: now.addingTimeInterval(10), to: now.addingTimeInterval(2))
            let record = store.getRecord(scope: .physical)
            XCTAssertEqual(record.todayIn, 100)
            XCTAssertEqual(record.totalIn, 200)
            XCTAssertEqual(record.totalUnassignedIn, 100)
        }
    }

    func testResetSubtractsOnlyTodayAndPreservesUnassigned() throws {
        try withStore { store, _, _ in
            sample(store, from: date(20), to: date(21))
            sample(store, from: date(21).addingTimeInterval(-2), to: date(21), bytes: 50)
            store.resetToday(scope: .physical)
            let record = store.getRecord(scope: .physical)
            XCTAssertEqual(record.todayIn, 0)
            XCTAssertEqual(record.monthIn, 100)
            XCTAssertEqual(record.totalIn, 100)
            XCTAssertEqual(record.monthUnassignedIn, 100)
            XCTAssertEqual(store.getMonthDailyHistory(scope: .physical).reduce(0) { $0 + $1.bytesIn }, 0)
        }
    }

    func testLegacyCheckpointAndMissingRecordsPersistIntegrityRepair() throws {
        try withStore { _, url, _ in
            let legacy = "{\"activeScope\":\"physical\",\"records\":{},\"checkpoint\":{\"timestamp\":0,\"bootTimeSec\":42,\"ifaceBytesIn\":{},\"ifaceBytesOut\":{}},\"lastSaved\":0}"
            try Data(legacy.utf8).write(to: url)
            let now = date(21)
            let store = TrafficStore(fileURL: url, now: { now })
            XCTAssertNil(store.getCheckpoint()?.wifiInterfaces)
            let decoded = try JSONDecoder().decode(TrafficStoreModel.self, from: Data(contentsOf: url))
            XCTAssertEqual(decoded.records.count, TrafficScope.allCases.count)
        }
    }
}
