import XCTest
@testable import NetPulse

final class WiFiTrafficTests: XCTestCase {
    let home = WiFiIdentity(key: "ssid:a", name: "Home")
    let work = WiFiIdentity(key: "ssid:b", name: "Work")

    func testSwitchAndReturnCannotMisattribute() {
        var attribution = WiFiAttribution()
        XCTAssertTrue(attribution.destinations(identities: ["en3": home], generation: 1, uncertainInterval: false).isEmpty)
        XCTAssertEqual(attribution.destinations(identities: ["en3": home], generation: 1, uncertainInterval: false)["en3"], home)
        XCTAssertTrue(attribution.destinations(identities: ["en3": work], generation: 2, uncertainInterval: false).isEmpty)
        XCTAssertEqual(attribution.destinations(identities: ["en3": work], generation: 2, uncertainInterval: false)["en3"], work)
        // A -> B -> A between samples still changes generation.
        XCTAssertTrue(attribution.destinations(identities: ["en3": work], generation: 4, uncertainInterval: false).isEmpty)
        XCTAssertTrue(attribution.destinations(identities: [:], generation: 5, uncertainInterval: false).isEmpty)
        XCTAssertTrue(attribution.destinations(identities: ["en3": home], generation: 6, uncertainInterval: true).isEmpty)
    }

    func testLedgerMergesSameSSIDAndRotates() {
        var ledger = WiFiLedger(date: "2026-09-20")
        ledger.add(identity: home, bytesIn: 100, bytesOut: 25)
        ledger.add(identity: home, bytesIn: 200, bytesOut: 10)
        ledger.add(identity: nil, bytesIn: 50, bytesOut: 5, reason: .restartRecovery)
        XCTAssertEqual(ledger.records.count, 2)
        XCTAssertEqual(ledger.records[home.key]?.bytesIn, 300)
        XCTAssertEqual(ledger.records["unknown"]?.bytesOut, 5)
        XCTAssertEqual(ledger.records["unknown"]?.breakdown?[WiFiUncertainReason.restartRecovery.rawValue]?.bytesOut, 5)
        ledger.rotate(to: "2026-09-20")
        XCTAssertEqual(ledger.records.count, 2)
        ledger.rotate(to: "2026-09-21")
        XCTAssertTrue(ledger.records.isEmpty)
    }

    func withStore(now: Date = Date(),
                   _ body: (TrafficStore, URL, @escaping (Date) -> Void) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var currentClock = now
        let url = dir.appendingPathComponent("traffic.json")
        let store = TrafficStore(fileURL: url, now: { currentClock })
        try body(store, url, { currentClock = $0 })
    }

    func testPhysicalWiFiOnlyAndIndependentReset() throws {
        try withStore { store, url, _ in
            for scope in TrafficScope.allCases { _ = store.addTraffic(scope: scope, deltaIn: 900, deltaOut: 90) }
            store.addWiFiTraffic(deltas: ["en3": (100, 10), "en0": (500, 50), "utun0": (100, 10)],
                                 interfaces: ["en3"], destinations: ["en3": home])
            XCTAssertEqual(store.wiFiSnapshot().records[home.key]?.bytesIn, 100)
            store.resetToday(scope: .physical)
            XCTAssertEqual(store.wiFiSnapshot().records[home.key]?.bytesIn, 100)
            XCTAssertEqual(store.getRecord(scope: .all).todayIn, 900)
            store.resetWiFiToday()
            store.flushSync()
            XCTAssertTrue(TrafficStore(fileURL: url).wiFiSnapshot().records.isEmpty)
            XCTAssertEqual(store.getRecord(scope: .all).todayIn, 900)
        }
    }

    func testOldJSONCompatibilityAndOrderedWrites() throws {
        try withStore { store, url, _ in
            let old = "{\"activeScope\":\"physical\",\"records\":{},\"lastSaved\":0}"
            try Data(old.utf8).write(to: url)
            let loaded = TrafficStore(fileURL: url)
            XCTAssertTrue(loaded.wiFiSnapshot().records.isEmpty)
            XCTAssertTrue(loaded.wiFiPendingSnapshot().intervals.isEmpty)
            for i in 1...100 {
                loaded.currentScope = i % 2 == 0 ? .physical : .all
                _ = loaded.addTraffic(scope: .physical, deltaIn: 1, deltaOut: 2)
                loaded.addWiFiTraffic(deltas: ["en3": (1, 2)], interfaces: ["en3"], destinations: ["en3": home])
            }
            loaded.flushSync()
            let restored = TrafficStore(fileURL: url)
            XCTAssertEqual(restored.getRecord(scope: .physical).todayIn, 100)
            XCTAssertEqual(restored.wiFiSnapshot().records[home.key]?.bytesOut, 200)
        }
    }

    func testFailedSaveRetriesWithoutLosingDirtyState() throws {
        try withStore { store, url, _ in
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            _ = store.addTraffic(scope: .physical, deltaIn: 37, deltaOut: 9)
            store.flushSync() // Destination is deliberately a directory.
            try FileManager.default.removeItem(at: url)
            store.flushSync()
            XCTAssertEqual(TrafficStore(fileURL: url).getRecord(scope: .physical).todayIn, 37)
        }
    }

    // MARK: - Fixed-clock boundary, multi-reason & migration tests

    func testMixedReasonsAndLegacyUnknownMigration() throws {
        try withStore { _, url, _ in
            // 旧版 JSON：unknown 仅有 bytesIn/bytesOut，无 breakdown
            let legacyJSON = """
            {
                "activeScope": "physical",
                "records": {},
                "wifi": {
                    "date": "2026-09-22",
                    "records": {
                        "unknown": {
                            "name": "未归属 Wi-Fi",
                            "bytesIn": 1000,
                            "bytesOut": 100
                        }
                    }
                },
                "lastSaved": 0
            }
            """
            try Data(legacyJSON.utf8).write(to: url)
            let fixedDate = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!
            let store = TrafficStore(fileURL: url, now: { fixedDate })

            // 升级后再累加两种不同原因的 unknown 流量
            store.addWiFiTraffic(deltas: ["en0": (200, 20)], interfaces: ["en0"], destinations: [:], reasons: ["en0": .sampleGap])
            store.addWiFiTraffic(deltas: ["en0": (300, 30)], interfaces: ["en0"], destinations: [:], reasons: ["en0": .restartRecovery])

            let snapshot = store.wiFiSnapshot()
            let unknownRec = snapshot.records["unknown"]!
            // 总量 1000 + 200 + 300 = 1500
            XCTAssertEqual(unknownRec.bytesIn, 1500)
            XCTAssertEqual(unknownRec.bytesOut, 150)

            // 旧字节未被重标，保留在 .unknown 下
            XCTAssertEqual(unknownRec.breakdown?[WiFiUncertainReason.unknown.rawValue]?.bytesIn, 1000)
            XCTAssertEqual(unknownRec.breakdown?[WiFiUncertainReason.sampleGap.rawValue]?.bytesIn, 200)
            XCTAssertEqual(unknownRec.breakdown?[WiFiUncertainReason.restartRecovery.rawValue]?.bytesIn, 300)

            // 刷盘重载验证
            store.flushSync()
            let reloaded = TrafficStore(fileURL: url, now: { fixedDate })
            let reloadedRec = reloaded.wiFiSnapshot().records["unknown"]!
            XCTAssertEqual(reloadedRec.bytesIn, 1500)
            XCTAssertEqual(reloadedRec.breakdown?[WiFiUncertainReason.restartRecovery.rawValue]?.bytesIn, 300)
        }
    }

    func testCrossMonthAndClockSkewPending() throws {
        // 固定时钟跨月
        let sep30 = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 59, second: 55))!
        let oct01 = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 0, minute: 0, second: 5))!
        try withStore(now: oct01) { store, url, setClock in
            let cp1 = HardwareCheckpoint(timestamp: oct01, bootTimeSec: 10, ifaceBytesIn: [:], ifaceBytesOut: [:])
            store.applySample(
                deltas: [:],
                intervalStart: sep30,
                now: oct01,
                checkpoint: cp1,
                wifiDeltas: ["en0": (400, 40)],
                wifiInterfaces: ["en0"],
                wifiDestinations: ["en0": home]
            )

            // 跨月必须标记为 crossMonth，且保留已知 SSID
            let pending1 = store.wiFiPendingSnapshot()
            XCTAssertEqual(pending1.totalBytesIn, 400)
            XCTAssertEqual(pending1.intervals.first?.dateReason, .crossMonth)
            XCTAssertEqual(pending1.intervals.first?.identityKey, home.key)
            XCTAssertNil(pending1.intervals.first?.networkReason)

            // 同日时钟回拨 (clockSkew: now < intervalStart)
            let skewStart = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12, minute: 0, second: 10))!
            let skewNow = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12, minute: 0, second: 0))!
            setClock(skewNow)
            let cp2 = HardwareCheckpoint(timestamp: skewNow, bootTimeSec: 10, ifaceBytesIn: [:], ifaceBytesOut: [:])
            store.applySample(
                deltas: [:],
                intervalStart: skewStart,
                now: skewNow,
                checkpoint: cp2,
                wifiDeltas: ["en0": (200, 20)],
                wifiInterfaces: ["en0"],
                wifiDestinations: [:],
                wifiReasons: ["en0": .sampleGap]
            )

            let pending2 = store.wiFiPendingSnapshot()
            XCTAssertEqual(pending2.totalBytesIn, 600)
            let skewInterval = pending2.intervals.last!
            XCTAssertEqual(skewInterval.dateReason, .clockSkew)
            XCTAssertEqual(skewInterval.networkReason, .sampleGap)

            // 重载验证
            store.flushSync()
            let reloaded = TrafficStore(fileURL: url, now: { skewNow })
            XCTAssertEqual(reloaded.wiFiPendingSnapshot().totalBytesIn, 600)
            XCTAssertEqual(reloaded.getCheckpoint()?.timestamp, skewNow)
        }
    }

    func testMidnightRotationPreservesPending() throws {
        let day1 = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 23, minute: 59))!
        let day2 = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 23, hour: 8, minute: 0))!
        try withStore(now: day1) { store, _, setClock in
            let cp = HardwareCheckpoint(timestamp: day1, bootTimeSec: 10, ifaceBytesIn: [:], ifaceBytesOut: [:])
            store.applySample(
                deltas: [:],
                intervalStart: day1.addingTimeInterval(-100),
                now: day1,
                checkpoint: cp,
                wifiDeltas: ["en0": (500, 50)],
                wifiInterfaces: ["en0"],
                wifiDestinations: ["en0": home]
            )
            // 今天已有 500 字节
            XCTAssertEqual(store.wiFiSnapshot().records[home.key]?.bytesIn, 500)

            // 注入一条待定跨日
            store.applySample(
                deltas: [:],
                intervalStart: day1.addingTimeInterval(-86400),
                now: day1,
                checkpoint: cp,
                wifiDeltas: ["en0": (300, 30)],
                wifiInterfaces: ["en0"],
                wifiDestinations: ["en0": home]
            )
            XCTAssertEqual(store.wiFiPendingSnapshot().totalBytesIn, 300)

            // 日切跨越零点（通过推进时钟并触发 checkRollovers）
            setClock(day2)
            _ = store.addTraffic(scope: .physical, deltaIn: 1, deltaOut: 1)

            // 今日账本必须已清空
            XCTAssertTrue(store.wiFiSnapshot().records.isEmpty)
            // 但 pending 账本依然完整存在！
            XCTAssertEqual(store.wiFiPendingSnapshot().totalBytesIn, 300)
        }
    }

    func testCompactionUnorderedTimeRangeAndConservation() {
        var ledger = WiFiPendingLedger()
        let tBase = Date(timeIntervalSince1970: 1774310400)
        for i in 1...25 {
            // 包含倒序时间（时钟回拨）
            let s = tBase.addingTimeInterval(Double(i * 10))
            let e = (i % 2 == 0) ? s.addingTimeInterval(-5) : s.addingTimeInterval(5)
            let dateR: WiFiDateReason = (i % 2 == 0) ? .clockSkew : .crossDay
            ledger.add(interval: WiFiPendingInterval(startDate: s, endDate: e, bytesIn: 100, bytesOut: 10,
                                                    dateReason: dateR, networkReason: .sampleGap),
                       maxIntervals: 20)
        }
        XCTAssertEqual(ledger.intervals.count, 20)
        XCTAssertEqual(ledger.aggregatedBytesIn, 500)
        XCTAssertEqual(ledger.totalBytesIn, 2500)
        XCTAssertEqual(ledger.totalBytesOut, 250)
        // 范围严格为 min / max
        XCTAssertLessThanOrEqual(ledger.earliestDate!, ledger.latestDate!)
        XCTAssertEqual(ledger.aggregatedNetworkReasons[WiFiUncertainReason.sampleGap.rawValue]?.bytesIn, 500)
    }

    func testLongIntervalAndOfflineCannotBlindlyAttributeEvenIfSameSSID() {
        var attribution = WiFiAttribution()
        _ = attribution.destinations(identities: ["en0": home], generation: 1, uncertainInterval: false)
        let verified = attribution.destinations(identities: ["en0": home], generation: 1, uncertainInterval: false)
        XCTAssertEqual(verified["en0"], home)

        let uncertainResult = attribution.destinations(
            identities: ["en0": home],
            generation: 1,
            uncertainInterval: true,
            defaultReason: .restartRecovery
        )
        XCTAssertTrue(uncertainResult.destinations.isEmpty)
        XCTAssertEqual(uncertainResult.reasons["en0"], .restartRecovery)
    }

    func testPerInterfaceGenerationIsolation() {
        var attribution = WiFiAttribution()
        _ = attribution.destinations(identities: ["en0": home, "en1": work], generations: ["en0": 1, "en1": 1], uncertainInterval: false)
        let result = attribution.destinations(
            identities: ["en0": home, "en1": work],
            generations: ["en0": 1, "en1": 2],
            uncertainInterval: false
        )
        XCTAssertEqual(result.destinations["en0"], home)
        XCTAssertNil(result.destinations["en1"])
        XCTAssertEqual(result.reasons["en1"], .networkChanged)
    }

    func testConservationOfTotalAndWiFiAttribution() throws {
        let fixedDay = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!
        try withStore(now: fixedDay) { store, _, _ in
            let startOfToday = Calendar.current.startOfDay(for: fixedDay)
            let midDay = fixedDay

            var expectedTotalIn: UInt64 = 0
            var expectedTotalOut: UInt64 = 0

            // 1. 正常归属
            let d1In: UInt64 = 1000, d1Out: UInt64 = 100
            store.addWiFiTraffic(deltas: ["en0": (d1In, d1Out)], interfaces: ["en0"], destinations: ["en0": home])
            expectedTotalIn += d1In; expectedTotalOut += d1Out

            // 2. 未归属
            let d2In: UInt64 = 2000, d2Out: UInt64 = 200
            store.addWiFiTraffic(deltas: ["en0": (d2In, d2Out)], interfaces: ["en0"], destinations: [:], reasons: ["en0": .restartRecovery])
            expectedTotalIn += d2In; expectedTotalOut += d2Out

            // 3. 待定区间
            let d3In: UInt64 = 3000, d3Out: UInt64 = 300
            let checkpoint = HardwareCheckpoint(timestamp: midDay, bootTimeSec: 10, ifaceBytesIn: [:], ifaceBytesOut: [:])
            store.applySample(
                deltas: [:],
                intervalStart: startOfToday.addingTimeInterval(-100),
                now: midDay,
                checkpoint: checkpoint,
                wifiDeltas: ["en0": (d3In, d3Out)],
                wifiInterfaces: ["en0"],
                wifiDestinations: ["en0": home],
                wifiReasons: ["en0": .sampleGap]
            )
            expectedTotalIn += d3In; expectedTotalOut += d3Out

            let wifiToday = store.wiFiSnapshot()
            let wifiPending = store.wiFiPendingSnapshot()

            let todayKnownIn = wifiToday.records[home.key]?.bytesIn ?? 0
            let todayUnknownIn = wifiToday.records["unknown"]?.bytesIn ?? 0
            let pendingIn = wifiPending.totalBytesIn

            let todayKnownOut = wifiToday.records[home.key]?.bytesOut ?? 0
            let todayUnknownOut = wifiToday.records["unknown"]?.bytesOut ?? 0
            let pendingOut = wifiPending.totalBytesOut

            XCTAssertEqual(todayKnownIn + todayUnknownIn + pendingIn, expectedTotalIn)
            XCTAssertEqual(todayKnownOut + todayUnknownOut + pendingOut, expectedTotalOut)
        }
    }

    func testLegacyPendingJSONDecoding() throws {
        // 早期 pending JSON: 有 intervals / aggregatedBytes / earliestDate / latestDate，但无 aggregatedDateReasons / aggregatedNetworkReasons
        let legacyPendingJSON = """
        {
            "intervals": [
                {
                    "startDate": 700000000,
                    "endDate": 700000010,
                    "bytesIn": 100,
                    "bytesOut": 20,
                    "identityKey": "ssid:old",
                    "identityName": "OldWiFi",
                    "reason": "crossDay"
                }
            ],
            "aggregatedBytesIn": 500,
            "aggregatedBytesOut": 50,
            "earliestDate": 700000000,
            "latestDate": 700000010
        }
        """
        let decoder = JSONDecoder()
        let ledger = try decoder.decode(WiFiPendingLedger.self, from: Data(legacyPendingJSON.utf8))
        XCTAssertEqual(ledger.intervals.count, 1)
        XCTAssertEqual(ledger.intervals[0].identityKey, "ssid:old")
        XCTAssertEqual(ledger.intervals[0].dateReason, .crossDay)
        XCTAssertEqual(ledger.aggregatedBytesIn, 500)
        XCTAssertEqual(ledger.aggregatedBytesOut, 50)
        XCTAssertEqual(ledger.totalBytesIn, 600)
        XCTAssertEqual(ledger.totalBytesOut, 70)
        XCTAssertNotNil(ledger.earliestDate)
        XCTAssertNotNil(ledger.latestDate)
        XCTAssertTrue(ledger.aggregatedDateReasons.isEmpty)
        XCTAssertTrue(ledger.aggregatedNetworkReasons.isEmpty)
    }

    func testLegacyPendingJSONInTrafficStore() throws {
        let fullLegacyJSON = """
        {
            "activeScope": "physical",
            "records": {},
            "wifiPending": {
                "intervals": [
                    {
                        "startDate": 700000000,
                        "endDate": 700000010,
                        "bytesIn": 100,
                        "bytesOut": 20,
                        "reason": "crossDay"
                    }
                ],
                "aggregatedBytesIn": 500,
                "aggregatedBytesOut": 50
            },
            "lastSaved": 0
        }
        """
        let decoder = JSONDecoder()
        let model = try decoder.decode(TrafficStoreModel.self, from: Data(fullLegacyJSON.utf8))
        XCTAssertNotNil(model.wifiPending)
        XCTAssertEqual(model.wifiPending?.totalBytesIn, 600)
        XCTAssertEqual(model.wifiPending?.totalBytesOut, 70)
        XCTAssertEqual(model.wifiPending?.aggregatedBytesIn, 500)
        XCTAssertTrue(model.wifiPending?.aggregatedDateReasons.isEmpty ?? false)
        // 旧版 JSON 无 monthString / lifetimeBytes*，应安全降级
        XCTAssertEqual(model.wifiPending?.monthString, "")
        XCTAssertEqual(model.wifiPending?.lifetimeBytesIn, 0)
        XCTAssertEqual(model.wifiPending?.lifetimeTotalBytesIn, 600)
    }

    // MARK: - 待定账本的月度轮转（本月视图 vs 终身累计）
    private func interval(_ inBytes: UInt64 = 100, _ outBytes: UInt64 = 10, offset: TimeInterval = 0) -> WiFiPendingInterval {
        WiFiPendingInterval(startDate: Date(timeIntervalSince1970: 1_000_000 + offset),
                            endDate: Date(timeIntervalSince1970: 1_000_010 + offset),
                            bytesIn: inBytes, bytesOut: outBytes, dateReason: .crossDay)
    }

    func testPendingRotatesAcrossMonthAndKeepsLifetime() {
        var ledger = WiFiPendingLedger(monthString: "2026-09")
        ledger.add(interval: interval(300, 30))
        XCTAssertEqual(ledger.totalBytesIn, 300)
        XCTAssertEqual(ledger.lifetimeBytesIn, 0)
        XCTAssertEqual(ledger.lifetimeTotalBytesIn, 300, "终身合计 = 已轮转 + 本月")

        XCTAssertTrue(ledger.rotate(toMonth: "2026-10"))
        XCTAssertEqual(ledger.totalBytesIn, 0, "跨月应清空本月视图")
        XCTAssertEqual(ledger.totalBytesOut, 0)
        XCTAssertTrue(ledger.intervals.isEmpty)
        XCTAssertEqual(ledger.lifetimeBytesIn, 300, "跨月应折入终身累计，不丢字节")
        XCTAssertEqual(ledger.lifetimeBytesOut, 30)
        XCTAssertEqual(ledger.lifetimeTotalBytesIn, 300)
        XCTAssertEqual(ledger.monthString, "2026-10")

        XCTAssertFalse(ledger.rotate(toMonth: "2026-10"), "同月重复轮转应为无操作")
        XCTAssertEqual(ledger.lifetimeBytesIn, 300)

        ledger.add(interval: interval(100, 10, offset: 100))
        XCTAssertTrue(ledger.rotate(toMonth: "2026-11"))
        XCTAssertEqual(ledger.lifetimeBytesIn, 400, "多月累计应叠加")
        XCTAssertEqual(ledger.totalBytesIn, 0)
        XCTAssertEqual(ledger.lifetimeTotalBytesIn, 400)
    }

    func testLegacyPendingWithoutMonthAdoptsInsteadOfFolding() {
        var ledger = WiFiPendingLedger()   // monthString == ""（旧版数据）
        ledger.add(interval: interval(700, 70))
        XCTAssertTrue(ledger.rotate(toMonth: "2026-09"))
        XCTAssertEqual(ledger.totalBytesIn, 700, "旧版数据应保留在本月视图，而不是被搬进累计")
        XCTAssertEqual(ledger.lifetimeBytesIn, 0)
        XCTAssertEqual(ledger.monthString, "2026-09")
    }

    func testClearMonthKeepsLifetime() {
        var ledger = WiFiPendingLedger(monthString: "2026-09", lifetimeBytesIn: 900, lifetimeBytesOut: 90)
        ledger.add(interval: interval(50, 5))
        ledger.clearMonth()
        XCTAssertEqual(ledger.totalBytes, 0)
        XCTAssertEqual(ledger.lifetimeBytesIn, 900)
        XCTAssertEqual(ledger.lifetimeTotalBytesIn, 900)
        XCTAssertEqual(ledger.monthString, "2026-09", "清空本月视图不应改变月份归属")
    }

    func testSsidUnavailableDoesNotMaskNetworkReason() {
        // 网络不确定（离线恢复/采样间断）时，必须保留网络原因
        XCTAssertEqual(WiFiAttribution.fallbackReason(networkUncertain: true, networkReason: .restartRecovery),
                       .restartRecovery)
        XCTAssertEqual(WiFiAttribution.fallbackReason(networkUncertain: true, networkReason: .sampleGap),
                       .sampleGap)
        // 网络本身没变，只是读不到名字时才归为名称不可用
        XCTAssertEqual(WiFiAttribution.fallbackReason(networkUncertain: false, networkReason: .networkChanged),
                       .ssidUnavailable)
    }

    func testPendingRotatesWithMonthThroughStoreAndSurvivesReload() throws {
        let sep = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 59))!
        let oct = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 0, minute: 1))!
        try withStore(now: sep) { store, url, setClock in
            let cp = HardwareCheckpoint(timestamp: sep, bootTimeSec: 10, ifaceBytesIn: [:], ifaceBytesOut: [:])
            store.applySample(deltas: [:], intervalStart: sep.addingTimeInterval(-86400), now: sep,
                              checkpoint: cp, wifiDeltas: ["en0": (700, 70)],
                              wifiInterfaces: ["en0"], wifiDestinations: ["en0": home],
                              wifiReasons: ["en0": .sampleGap])
            let before = store.wiFiPendingSnapshot()
            XCTAssertEqual(before.totalBytesIn, 700)
            XCTAssertEqual(before.monthString, "2026-09")
            XCTAssertEqual(before.lifetimeBytesIn, 0)

            setClock(oct)
            _ = store.addTraffic(scope: .physical, deltaIn: 1, deltaOut: 1)   // 触发跨月轮转

            let after = store.wiFiPendingSnapshot()
            XCTAssertEqual(after.totalBytesIn, 0, "跨月后本月待定视图应清空")
            XCTAssertEqual(after.lifetimeBytesIn, 700, "跨月轮转应保留在终身累计")
            XCTAssertEqual(after.monthString, "2026-10")

            store.flushSync()
            let reloaded = TrafficStore(fileURL: url, now: { oct })
            XCTAssertEqual(reloaded.wiFiPendingSnapshot().lifetimeBytesIn, 700)
            XCTAssertEqual(reloaded.wiFiPendingSnapshot().totalBytesIn, 0)
            XCTAssertEqual(reloaded.wiFiPendingSnapshot().monthString, "2026-10")
        }
    }

    func testResetWiFiClearsMonthPendingButKeepsLifetime() throws {
        let sep = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!
        let oct = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12))!
        let oct2 = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 12))!
        try withStore(now: sep) { store, url, setClock in
            let sepCp = HardwareCheckpoint(timestamp: sep, bootTimeSec: 10, ifaceBytesIn: [:], ifaceBytesOut: [:])
            store.applySample(deltas: [:], intervalStart: sep.addingTimeInterval(-86400), now: sep,
                              checkpoint: sepCp, wifiDeltas: ["en0": (500, 50)],
                              wifiInterfaces: ["en0"], wifiDestinations: ["en0": home],
                              wifiReasons: ["en0": .sampleGap])

            setClock(oct)
            _ = store.addTraffic(scope: .physical, deltaIn: 1, deltaOut: 1)
            XCTAssertEqual(store.wiFiPendingSnapshot().lifetimeBytesIn, 500, "九月待定应折入终身累计")

            setClock(oct2)
            let octCp = HardwareCheckpoint(timestamp: oct2, bootTimeSec: 10, ifaceBytesIn: [:], ifaceBytesOut: [:])
            store.applySample(deltas: [:], intervalStart: oct2.addingTimeInterval(-86400), now: oct2,
                              checkpoint: octCp, wifiDeltas: ["en0": (300, 30)],
                              wifiInterfaces: ["en0"], wifiDestinations: [:],
                              wifiReasons: ["en0": .sampleGap])
            XCTAssertEqual(store.wiFiPendingSnapshot().totalBytesIn, 300)
            XCTAssertEqual(store.wiFiPendingSnapshot().lifetimeBytesIn, 500)

            store.resetWiFiToday()

            let after = store.wiFiPendingSnapshot()
            XCTAssertEqual(after.totalBytes, 0, "清空应清掉本月待定视图")
            XCTAssertEqual(after.lifetimeBytesIn, 800, "清空前的本月待定应折入终身累计")
            XCTAssertEqual(after.monthString, "2026-10")

            store.flushSync()
            let reloaded = TrafficStore(fileURL: url, now: { oct2 })
            XCTAssertEqual(reloaded.wiFiPendingSnapshot().lifetimeBytesIn, 800)
            XCTAssertEqual(reloaded.wiFiPendingSnapshot().totalBytes, 0)
        }
    }
}
