import XCTest
@testable import NetPulse

final class Stage2ProcessTests: XCTestCase {
    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testIdentityResolverExtractsOuterBundleAndTagsProxyCores() {
        let resolver = ProcessIdentityResolver()

        XCTAssertEqual(
            ProcessIdentityResolver.outermostAppBundlePath(
                from: "/Applications/Lark.app/Contents/Frameworks/Lark Framework.framework/Versions/147/Helpers/Lark Helper.app/Contents/MacOS/Lark Helper"
            ),
            "/Applications/Lark.app"
        )
        XCTAssertEqual(
            ProcessIdentityResolver.outermostAppBundlePath(
                from: "/Applications/ego lite.app/Contents/Frameworks/ego Framework.framework/Helpers/ego Helper (Aperitif).app/Contents/MacOS/ego Helper (Aperitif)"
            ),
            "/Applications/ego lite.app"
        )

        let proxy = resolver.resolve(
            rawName: "verge-mihomo",
            pid: 0,
            executablePath: "/Library/Application Support/clash-verge-service/cores/verge-mihomo"
        )
        XCTAssertEqual(proxy.displayName, "Clash Verge (verge-mihomo)")
        XCTAssertTrue(proxy.isProxy)

        let feishu = resolver.resolve(rawName: "Feishu", pid: 0, executablePath: nil)
        XCTAssertEqual(feishu.displayName, "飞书 (Feishu)")
        XCTAssertFalse(feishu.isProxy)

        let amp = resolver.resolve(
            rawName: "AMPDeviceDiscov",
            pid: 0,
            executablePath: "/System/Library/PrivateFrameworks/AMPDevices.framework/Versions/A/Support/AMPDeviceDiscoveryAgent"
        )
        XCTAssertEqual(amp.displayName, "Apple 设备发现")
    }

    func testNettopStreamParserHandlesChunkedBatchesAndRejectsCorruptBatch() {
        var parser = NettopStreamParser()

        let chunk1 = Data(",bytes_in,bytes_out,\nWeChat.100,50,10,\nFeishu.2".utf8)
        let chunk2 = Data("00,80,20,\n,bytes_in,bytes_out,\nbroken_line\nWeChat.100,10,10,\n,bytes_in,bytes_out,\nkernel_task.0,0,0,\nTelegram.300,400,50,\n".utf8)

        let out1 = parser.append(data: chunk1)
        XCTAssertTrue(out1.isEmpty)

        let out2 = parser.append(data: chunk2)
        // Batch 1 completed cleanly on arrival of batch 2 header; batch 2 was corrupt and discarded on batch 3 header.
        XCTAssertEqual(out2.count, 1)
        XCTAssertEqual(out2[0].count, 2)
        XCTAssertEqual(out2[0][0].processName, "WeChat")
        XCTAssertEqual(out2[0][1].processName, "Feishu")

        let trailing = parser.flushPendingBatch()
        XCTAssertEqual(trailing?.count, 2)
        XCTAssertEqual(trailing?[0].pid, 0)
        XCTAssertEqual(trailing?[1].processName, "Telegram")
    }

    func testProcessTrafficStoreTracksCycleAcrossMidnightAndSubtractsOnResetToday() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("process.json")
        let nov20 = makeDate(year: 2026, month: 11, day: 20)
        let dec02 = makeDate(year: 2026, month: 12, day: 2)
        let dec16 = makeDate(year: 2026, month: 12, day: 16)

        let store = ProcessTrafficStore(fileURL: url, now: nov20, cycleStartDay: 15)
        store.addTrafficBatch([
            AppTrafficRecord(appName: "Clash Verge (verge-mihomo)", bytesIn: 500, bytesOut: 100, isProxy: true),
            AppTrafficRecord(appName: "飞书 (Feishu)", bytesIn: 200, bytesOut: 50, isProxy: false)
        ], now: nov20)

        // Cross day within same billing cycle (Nov 15 -> Dec 14): daily resets, cycle keeps Nov 20 usage.
        store.addTrafficBatch([
            AppTrafficRecord(appName: "飞书 (Feishu)", bytesIn: 100, bytesOut: 20, isProxy: false)
        ], now: dec02)

        let dailyDec02 = store.topDailyApps(limit: 10, now: dec02)
        XCTAssertEqual(dailyDec02.count, 1)
        XCTAssertEqual(dailyDec02.first?.bytesIn, 100)

        let cycleDec02 = store.topCycleApps(limit: 10, now: dec02)
        XCTAssertEqual(cycleDec02.first(where: { $0.appName == "Clash Verge (verge-mihomo)" })?.isProxyApp, true)
        XCTAssertEqual(cycleDec02.first(where: { $0.appName == "飞书 (Feishu)" })?.bytesIn, 300)

        // Resetting today removes today's 100 from cycle (300 -> 200) without wiping Nov 20.
        store.resetToday(now: dec02)
        XCTAssertTrue(store.topDailyApps(now: dec02).isEmpty)
        XCTAssertEqual(store.topCycleApps(now: dec02).first(where: { $0.appName == "飞书 (Feishu)" })?.bytesIn, 200)

        // Crossing Dec 15 starts new cycle.
        let cycleDec16 = store.topCycleApps(now: dec16)
        XCTAssertTrue(cycleDec16.isEmpty)
    }

    func testLegacyProcessJSONMigratesTodayIntoCycle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("process.json")
        let dec03 = makeDate(year: 2026, month: 12, day: 3)
        let legacyJSON = """
        {
          "dateString": "2026-12-03",
          "apps": {
            "Telegram": { "appName": "Telegram", "bytesIn": 1234, "bytesOut": 56 }
          },
          "lastSaved": 0
        }
        """
        try Data(legacyJSON.utf8).write(to: url)

        let store = ProcessTrafficStore(fileURL: url, now: dec03, cycleStartDay: 1)
        XCTAssertEqual(store.topDailyApps(now: dec03).first?.bytesIn, 1234)
        XCTAssertEqual(store.topCycleApps(now: dec03).first?.bytesIn, 1234)
    }
}
