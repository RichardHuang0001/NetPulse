import XCTest
import AppKit
@testable import NetPulse

final class PopoverWidthStabilityTests: XCTestCase {
    func testPopoverWidthRemainsFixedAcrossHoverCaptionsAndLongSSID() {
        _ = NSApplication.shared
        let vc = PopoverViewController()
        let view = vc.view
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.fittingSize.width, PopoverViewController.fixedWidth, accuracy: 0.5)
        XCTAssertEqual(vc.preferredContentSize.width, PopoverViewController.fixedWidth, accuracy: 0.5)

        let state = AggregatedTrafficState(
            currentWiFi: [
                "en0": WiFiIdentity(key: "ssid:long", name: "SuperLongCorporateWiFiNetworkNameThatShouldTruncateCleanly", isHotspot: false)
            ],
            wifiPermissionStatus: .denied,
            scope: .physical,
            rateInBytesPerSec: 12_345_678,
            rateOutBytesPerSec: 987_654,
            todayInBytes: 12_345_678_901,
            todayOutBytes: 987_654_321,
            monthInBytes: 98_765_432_109,
            monthOutBytes: 12_345_678_901,
            activeInterfaceName: "en0_very_long_interface_name_for_layout_check",
            timestamp: Date(),
            monthDailyHistory: [
                DayTrafficItem(dayNumber: 1, dateString: "2026-12-01", bytesIn: 0, bytesOut: 0, isToday: false),
                DayTrafficItem(dayNumber: 20, dateString: "2026-12-20", bytesIn: 88_888_888_888, bytesOut: 9_999_999_999, isToday: true)
            ]
        )

        vc.updateOverview(state: state)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.fittingSize.width, PopoverViewController.fixedWidth, accuracy: 0.5)
        XCTAssertEqual(vc.preferredContentSize.width, PopoverViewController.fixedWidth, accuracy: 0.5)

        func findChart(in v: NSView) -> TrafficBarChartView? {
            if let c = v as? TrafficBarChartView { return c }
            for sub in v.subviews {
                if let found = findChart(in: sub) { return found }
            }
            return nil
        }

        guard let chart = findChart(in: view) else {
            XCTFail("Expected TrafficBarChartView inside PopoverViewController")
            return
        }

        let cases: [TrafficChartBar?] = [
            nil,
            TrafficChartBar(id: "d1", label: "1日", axisLabel: "1", bytesIn: 0, bytesOut: 0, isHighlighted: false),
            TrafficChartBar(id: "d20", label: "20日 (今日)", axisLabel: "20", bytesIn: 123_456_789_012, bytesOut: 98_765_432_109, isHighlighted: true),
            TrafficChartBar(id: "d99", label: "31日 (超长测试日期标签用于验证宽度绝对固定)", axisLabel: nil, bytesIn: 999_999_999_999, bytesOut: 888_888_888_888, isHighlighted: false),
            nil
        ]

        for bar in cases {
            chart.onHoverChanged?(bar)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.fittingSize.width, PopoverViewController.fixedWidth, accuracy: 0.5)
            XCTAssertEqual(vc.preferredContentSize.width, PopoverViewController.fixedWidth, accuracy: 0.5)
        }
    }
}
