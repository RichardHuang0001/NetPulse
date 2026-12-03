import XCTest
@testable import NetPulse

final class Stage3LedgerTests: XCTestCase {
    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testMultiSourceLedgerTracksHotspotWiFiWiredAcrossCycleAndReset() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let nov20 = makeDate(year: 2026, month: 11, day: 20, hour: 10)
        let dec03 = makeDate(year: 2026, month: 12, day: 3, hour: 14)
        var now = nov20

        let store = TrafficStore(fileURL: dir.appendingPathComponent("traffic.json"), now: { now })
        store.setBillingCycleStartDay(15, now: now)

        let cp1 = HardwareCheckpoint(timestamp: nov20, bootTimeSec: 1, ifaceBytesIn: [:], ifaceBytesOut: [:])
        _ = store.applySampleAndSnapshot(
            includeDetails: true,
            deltas: [.physical: TrafficDelta(bytesIn: 1000, bytesOut: 100)],
            intervalStart: nov20.addingTimeInterval(-2),
            now: nov20,
            checkpoint: cp1,
            wifiDeltas: [:], wifiInterfaces: [], wifiDestinations: [:],
            sourceDeltas: [
                NetworkSourceDelta(key: "ssid:hotspot", name: "Xiaomi 17 Pro Max", kind: .hotspot, intervalStart: nov20.addingTimeInterval(-2), bytesIn: 700, bytesOut: 70),
                NetworkSourceDelta(key: "wired:en1", name: "有线以太网 (en1)", kind: .wired, intervalStart: nov20.addingTimeInterval(-2), bytesIn: 300, bytesOut: 30)
            ]
        )

        now = dec03
        let cp2 = HardwareCheckpoint(timestamp: dec03, bootTimeSec: 1, ifaceBytesIn: [:], ifaceBytesOut: [:])
        let snap = store.applySampleAndSnapshot(
            includeDetails: true,
            deltas: [.physical: TrafficDelta(bytesIn: 500, bytesOut: 50)],
            intervalStart: dec03.addingTimeInterval(-2),
            now: dec03,
            checkpoint: cp2,
            wifiDeltas: [:], wifiInterfaces: [], wifiDestinations: [:],
            sourceDeltas: [
                NetworkSourceDelta(key: "ssid:hotspot", name: "Xiaomi 17 Pro Max", kind: .hotspot, intervalStart: dec03.addingTimeInterval(-2), bytesIn: 500, bytesOut: 50)
            ]
        )

        XCTAssertEqual(snap.sourceToday?.records["ssid:hotspot"]?.bytesIn, 500)
        XCTAssertNil(snap.sourceToday?.records["wired:en1"])
        XCTAssertEqual(snap.sourceCycle?.records["ssid:hotspot"]?.bytesIn, 1200)
        XCTAssertEqual(snap.sourceCycle?.records["ssid:hotspot"]?.resolvedKind, .hotspot)
        XCTAssertEqual(snap.sourceCycle?.records["wired:en1"]?.bytesIn, 300)
        XCTAssertEqual(snap.hourlyToday[14]?.bytesIn, 500)

        store.resetAllToday()
        let afterReset = store.snapshot(includeDetails: true, at: dec03)
        XCTAssertTrue(afterReset.sourceToday?.records.isEmpty ?? false)
        XCTAssertEqual(afterReset.sourceCycle?.records["ssid:hotspot"]?.bytesIn, 700)
        XCTAssertTrue(afterReset.hourlyToday.isEmpty)
    }

    func testLegacyTrafficJSONSeedsSourceTodayAndCycleFromWiFi() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dec03 = makeDate(year: 2026, month: 12, day: 3, hour: 12)
        let url = dir.appendingPathComponent("traffic.json")
        let legacy = """
        {
          "activeScope": "physical",
          "records": {},
          "wifi": {
            "date": "2026-12-03",
            "records": {
              "ssid:ww18": { "name": "WW18", "bytesIn": 2000, "bytesOut": 100 }
            }
          },
          "lastSaved": 0
        }
        """
        try Data(legacy.utf8).write(to: url)

        let store = TrafficStore(fileURL: url, now: { dec03 })
        let snap = store.snapshot(includeDetails: true, at: dec03)
        XCTAssertEqual(snap.sourceToday?.records["ssid:ww18"]?.bytesIn, 2000)
        XCTAssertEqual(snap.sourceCycle?.records["ssid:ww18"]?.bytesIn, 2000)
    }
}
