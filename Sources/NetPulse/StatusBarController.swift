import Cocoa

public protocol StatusBarControllerDelegate: AnyObject {
    func didSelectScope(_ scope: TrafficScope)
    func didSelectBillingCycleStartDay(_ day: Int)
    func didToggleLaunchAtLogin(_ enabled: Bool)
    func didRequestResetToday()
    func didRequestWiFiPermission()
    func didRequestResetWiFi()
    func didRequestQuit()
    func popoverWillOpen()
    func popoverDidClose()
}

/// V2 双向对向运动状态栏视图：
/// 左侧双轨实时能量柱（蓝紫上传：底→上，薄荷绿下载：顶→下），右侧无箭头 10pt Bold 今日累计数字。
/// 仅在数字或 4 档离散速率变化时重绘，待机稳态零多余绘制。
final class DualLineStatusView: NSView {
    var downText: String = "0B"
    var upText: String = "0B"
    var upTier: Int = 0
    var downTier: Int = 0

    private let font = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .bold)
    private let railWidth: CGFloat = 2.8
    private let railHeight: CGFloat = 16.0
    private let railGap: CGFloat = 2.0
    private let leftPadding: CGFloat = 3.0
    private let digitsOffset: CGFloat = 15.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 点击事件完全穿透给父级 NSStatusBarButton，由其触发 NSPopover
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    static func speedTier(for bytesPerSec: UInt64) -> Int {
        if bytesPerSec < 8 * 1024 { return 0 }          // < 8 KB/s: 待机
        if bytesPerSec < 256 * 1024 { return 1 }        // < 256 KB/s: 轻度
        if bytesPerSec < 4 * 1024 * 1024 { return 2 }   // < 4 MB/s: 中速
        return 3                                        // >= 4 MB/s: 高速
    }

    private func fillHeight(for tier: Int) -> CGFloat {
        switch tier {
        case 0: return 2.8
        case 1: return 6.5
        case 2: return 11.2
        default: return railHeight
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let h = bounds.height
            let trackY = floor((h - railHeight) / 2.0)

            // 1. 左轨：上传（靛蓝紫，底 → 上）
            let upTrackRect = NSRect(x: leftPadding, y: trackY, width: railWidth, height: railHeight)
            let upTrackPath = NSBezierPath(roundedRect: upTrackRect, xRadius: railWidth / 2.0, yRadius: railWidth / 2.0)
            NPTheme.upColor.withAlphaComponent(0.24).setFill()
            upTrackPath.fill()

            let upH = fillHeight(for: upTier)
            NSGraphicsContext.saveGraphicsState()
            upTrackPath.addClip()
            NPTheme.upColor.setFill()
            NSRect(x: leftPadding, y: trackY, width: railWidth, height: upH).fill()
            NSGraphicsContext.restoreGraphicsState()

            // 2. 右轨：下载（薄荷绿，顶 → 下）
            let dnX = leftPadding + railWidth + railGap
            let dnTrackRect = NSRect(x: dnX, y: trackY, width: railWidth, height: railHeight)
            let dnTrackPath = NSBezierPath(roundedRect: dnTrackRect, xRadius: railWidth / 2.0, yRadius: railWidth / 2.0)
            NPTheme.downColor.withAlphaComponent(0.24).setFill()
            dnTrackPath.fill()

            let dnH = fillHeight(for: downTier)
            NSGraphicsContext.saveGraphicsState()
            dnTrackPath.addClip()
            NPTheme.downColor.setFill()
            NSRect(x: dnX, y: trackY + (railHeight - dnH), width: railWidth, height: dnH).fill()
            NSGraphicsContext.restoreGraphicsState()

            // 3. 右侧无箭头粗体数字：上行上传，下行下载
            let upAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.labelColor.withAlphaComponent(0.84)
            ]
            let downAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.labelColor
            ]

            let line1Y: CGFloat = (h >= 24.0) ? 11.4 : 10.4
            let line2Y: CGFloat = (h >= 24.0) ? 1.6 : 0.7

            (upText as NSString).draw(at: NSPoint(x: digitsOffset, y: line1Y), withAttributes: upAttrs)
            (downText as NSString).draw(at: NSPoint(x: digitsOffset, y: line2Y), withAttributes: downAttrs)
        }
    }

    func calculatedWidth() -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let w1 = (downText as NSString).size(withAttributes: attrs).width
        let w2 = (upText as NSString).size(withAttributes: attrs).width
        return ceil(digitsOffset + max(w1, w2)) + 4.0
    }
}

/// 高性能原生状态栏与高颜值悬浮卡片控制器
public final class StatusBarController: NSObject, NSPopoverDelegate, PopoverViewControllerDelegate {
    var processRecoveryNotice: String?
    var wifiPermissionStatus: WiFiPermissionStatus = .authorized
    var launchAtLoginEnabled: Bool = false {
        didSet { popoverVC?.setLaunchAtLogin(launchAtLoginEnabled) }
    }
    public weak var delegate: StatusBarControllerDelegate?

    private var statusItem: NSStatusItem!
    private var customView: DualLineStatusView!
    private var popover: NSPopover!
    private var popoverVC: PopoverViewController!

    // 点击空白处与外部窗口关闭监听
    private var eventMonitor: Any?
    private var latestState: AggregatedTrafficState?
    private var lastCloseTime: Date = Date.distantPast

    public override init() {
        super.init()
        setupPopover()
        setupStatusItem()
        setupAppActiveObserver()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func setupAppActiveObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
    }

    @objc private func handleAppResignActive() {
        closePopover()
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient // 点击外部区域自动柔和关闭
        popover.animates = true
        popover.delegate = self

        popoverVC = PopoverViewController()
        popoverVC.delegate = self
        popoverVC.onContentSizeChanged = { [weak self] size in
            guard let self, self.popover.isShown else { return }
            self.popover.contentSize = size
        }
        popover.contentViewController = popoverVC
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        guard let button = statusItem.button else { return }
        button.image = nil
        button.title = ""
        button.target = self
        button.action = #selector(handleStatusItemClicked)

        // 挂载原汁原味、完全不改动的状态栏紧凑双行视图
        customView = DualLineStatusView(frame: button.bounds)
        customView.autoresizingMask = [.width, .height]
        button.addSubview(customView)

        statusItem.length = customView.calculatedWidth()
    }

    @objc private func handleStatusItemClicked() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            closePopover()
        } else {
            // 防抖：防止点击状态栏按钮触发瞬态关闭后立即又重新弹出的问题
            if Date().timeIntervalSince(lastCloseTime) < 0.25 {
                return
            }
            showPopover(button)
        }
    }

    private func showPopover(_ button: NSStatusBarButton) {
        // 激活当前应用，确保毛玻璃窗口获得焦点以正常接收事件
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

        // 监听全局鼠标点击：点击桌面、其他窗口、系统菜单栏任意空白处立即收起面板
        if eventMonitor == nil {
            eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    self.closePopover()
                }
            }
        }
    }

    public func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
        removeEventMonitor()
    }

    private func removeEventMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    /// 渲染状态栏流量数据
    public func render(state: AggregatedTrafficState) {
        var state = state
        state.wifiPermissionStatus = wifiPermissionStatus
        if let processRecoveryNotice {
            let notices = [state.recoveryNotice, "应用账本：" + processRecoveryNotice].compactMap { $0 }
            state.recoveryNotice = notices.joined(separator: "\n")
        }
        let downCompact = Formatter.formatSuperCompact(bytes: state.todayInBytes)
        let upCompact = Formatter.formatSuperCompact(bytes: state.todayOutBytes)
        let downTier = DualLineStatusView.speedTier(for: state.rateInBytesPerSec)
        let upTier = DualLineStatusView.speedTier(for: state.rateOutBytesPerSec)

        updateView(down: downCompact, up: upCompact, downTier: downTier, upTier: upTier)

        // 同步更新弹出面板的全局指标
        latestState = state
        if popover.isShown { popoverVC.updateOverview(state: state) }
    }

    /// 刷新弹出面板中的进程级排行榜单
    public func updateProcessData(realtime: [RealtimeAppRate], daily: [AppTrafficRecord], cycle: [AppTrafficRecord] = []) {
        guard popover.isShown else { return }
        popoverVC.updateProcessData(realtime: realtime, daily: daily, cycle: cycle)
    }

    private func updateView(down: String, up: String, downTier: Int, upTier: Int) {
        guard let customView = customView else { return }
        guard customView.downText != down || customView.upText != up
                || customView.downTier != downTier || customView.upTier != upTier else { return }
        customView.downText = down
        customView.upText = up
        customView.downTier = downTier
        customView.upTier = upTier

        let newWidth = customView.calculatedWidth()
        if statusItem.length != newWidth {
            statusItem.length = newWidth
        }
        customView.needsDisplay = true
    }

    // MARK: - NSPopoverDelegate (热模式分级调度)

    public func popoverWillShow(_ notification: Notification) {
        if let state = latestState { popoverVC.updateOverview(state: state) }
        popoverVC.prepareForPresentation()
        popover.contentSize = popoverVC.preferredContentSize
        delegate?.popoverWillOpen()
    }

    public func popoverDidClose(_ notification: Notification) {
        lastCloseTime = Date()
        removeEventMonitor()
        delegate?.popoverDidClose()
    }

    // MARK: - PopoverViewControllerDelegate

    public func popoverDidSelectScope(_ scope: TrafficScope) {
        delegate?.didSelectScope(scope)
    }

    public func popoverDidSelectBillingCycleStartDay(_ day: Int) {
        delegate?.didSelectBillingCycleStartDay(day)
    }

    public func popoverDidToggleLaunchAtLogin(_ enabled: Bool) {
        delegate?.didToggleLaunchAtLogin(enabled)
    }

    public func popoverDidRequestResetToday() {
        delegate?.didRequestResetToday()
    }

    public func popoverDidRequestWiFiPermission() { delegate?.didRequestWiFiPermission() }
    public func popoverDidRequestResetWiFi() { delegate?.didRequestResetWiFi() }

    public func popoverDidRequestQuit() {
        delegate?.didRequestQuit()
    }
}
