import Cocoa

/// 悬浮面板交互代理
public protocol PopoverViewControllerDelegate: AnyObject {
    func popoverDidSelectScope(_ scope: TrafficScope)
    func popoverDidSelectBillingCycleStartDay(_ day: Int)
    func popoverDidToggleLaunchAtLogin(_ enabled: Bool)
    func popoverDidRequestResetToday()
    func popoverDidRequestWiFiPermission()
    func popoverDidRequestResetWiFi()
    func popoverDidRequestQuit()
}

/// 轻微透明感背景层，跟随系统浅/深色自动更新 CGColor
private final class BackdropTintView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyColor()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NPTheme.backdropTint.cgColor
        }
    }
}

/// Linear 风格原生 AppKit 悬浮卡片控制器
public final class PopoverViewController: NSViewController {
    public weak var delegate: PopoverViewControllerDelegate?
    var onContentSizeChanged: ((NSSize) -> Void)?

    private enum ActiveSubView {
        case main, allApps, diagnostics
    }

    static let fixedWidth: CGFloat = 360

    private var activeSubView: ActiveSubView = .main
    private var selectedPeriod: DashboardPeriod = .today
    private var latestState: AggregatedTrafficState?
    private var latestRealtimeApps: [RealtimeAppRate] = []
    private var latestDailyApps: [AppTrafficRecord] = []
    private var latestCycleApps: [AppTrafficRecord] = []

    // View containers
    private var mainContainer: NSStackView!
    private var allAppsView: AllAppsDetailView!
    private var diagnosticsView: DiagnosticsSettingsView!

    // Header
    private var liveDot: NSView!
    private var activeNetPill: PillTagView!
    private var periodControl: PeriodSegmentedControl!
    private var warningLabel: NSTextField!

    // Hero Overview
    private var heroTitleLabel: NSTextField!
    private var heroTotalLabel: NSTextField!
    private var heroDownLabel: NSTextField!
    private var heroUpLabel: NSTextField!
    private var liveSpeedDot: NSView!
    private var liveDownLabel: NSTextField!
    private var liveUpLabel: NSTextField!
    private var chartCaptionLabel: NSTextField!
    private var chartMetaLabel: NSTextField!
    private var defaultChartMetaText: String = "本周期 0 B"
    private var barChartView: TrafficBarChartView!
    private var hoveredBar: TrafficChartBar?

    // Network Sources
    private var sourcesPeriodHint: NSTextField!
    private var wifiPermissionBanner: NSView!
    private var wifiPermissionLabel: NSTextField!
    private var wifiPermissionActionBtn: NSButton!
    private var sourcesStack: NSStackView!
    private var sourceRowPool: [UsageBarRowView] = []
    private var sourcesFootnoteBtn: NSButton!

    // Launch at Login cache before view load
    private var pendingLaunchAtLogin = false

    // Apps Ranking
    private var allAppsButton: NSButton!
    private var appsStack: NSStackView!
    private var appRowPool: [UsageBarRowView] = []

    // Footer & Reset
    private var footerInfoLabel: NSTextField!
    private var resetConfirmBar: NSView!

    public init() {
        super.init(nibName: nil, bundle: nil)
        _ = self.view
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        _ = self.view
    }

    public override func loadView() {
        let maxHeight = min(595.0, (NSScreen.main?.visibleFrame.height ?? 800) - 40)
        let size = NSSize(width: Self.fixedWidth, height: maxHeight)

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.widthAnchor.constraint(equalToConstant: Self.fixedWidth).isActive = true

        let tint = BackdropTintView(frame: effect.bounds)
        tint.autoresizingMask = [.width, .height]
        effect.addSubview(tint)

        self.view = effect
        self.preferredContentSize = size
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
    }

    public override func viewWillAppear() {
        super.viewWillAppear()
        switchTo(.main)
        resetConfirmBar.isHidden = true
        updatePreferredContentSize()
    }

    func prepareForPresentation() {
        switchTo(.main)
        resetConfirmBar.isHidden = true
        updatePreferredContentSize()
    }

    private func setupViews() {
        setupMainView()

        allAppsView = AllAppsDetailView()
        allAppsView.onBack = { [weak self] in self?.switchTo(.main) }
        view.addSubview(allAppsView)
        pinTopAndSides(allAppsView, to: view)

        diagnosticsView = DiagnosticsSettingsView()
        diagnosticsView.setLaunchAtLogin(pendingLaunchAtLogin)
        diagnosticsView.onBack = { [weak self] in self?.switchTo(.main) }
        diagnosticsView.onSelectBillingDay = { [weak self] day in
            self?.delegate?.popoverDidSelectBillingCycleStartDay(day)
        }
        diagnosticsView.onSelectScope = { [weak self] scope in
            self?.delegate?.popoverDidSelectScope(scope)
        }
        diagnosticsView.onToggleLaunchAtLogin = { [weak self] enabled in
            self?.pendingLaunchAtLogin = enabled
            self?.delegate?.popoverDidToggleLaunchAtLogin(enabled)
        }
        diagnosticsView.onRequestWiFiPermission = { [weak self] in
            self?.delegate?.popoverDidRequestWiFiPermission()
        }
        diagnosticsView.onRequestResetWiFi = { [weak self] in
            self?.delegate?.popoverDidRequestResetWiFi()
        }
        view.addSubview(diagnosticsView)
        pinTopAndSides(diagnosticsView, to: view)

        switchTo(.main)
    }

    private func setupMainView() {
        mainContainer = NSStackView()
        mainContainer.orientation = .vertical
        mainContainer.alignment = .leading
        mainContainer.spacing = 8
        mainContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainContainer)

        NSLayoutConstraint.activate([
            mainContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            mainContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            mainContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14)
        ])

        let header = buildHeader()
        mainContainer.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: mainContainer.widthAnchor).isActive = true

        warningLabel = NSTextField(wrappingLabelWithString: "")
        warningLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        warningLabel.textColor = .systemOrange
        warningLabel.isHidden = true
        mainContainer.addArrangedSubview(warningLabel)
        warningLabel.widthAnchor.constraint(equalTo: mainContainer.widthAnchor).isActive = true

        let hero = buildHeroCard()
        mainContainer.addArrangedSubview(hero)
        hero.widthAnchor.constraint(equalTo: mainContainer.widthAnchor).isActive = true

        let sources = buildSourcesCard()
        mainContainer.addArrangedSubview(sources)
        sources.widthAnchor.constraint(equalTo: mainContainer.widthAnchor).isActive = true

        let apps = buildAppsCard()
        mainContainer.addArrangedSubview(apps)
        apps.widthAnchor.constraint(equalTo: mainContainer.widthAnchor).isActive = true

        let footer = buildFooter()
        mainContainer.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: mainContainer.widthAnchor).isActive = true

        resetConfirmBar = buildResetConfirmBar()
        resetConfirmBar.isHidden = true
        mainContainer.addArrangedSubview(resetConfirmBar)
        resetConfirmBar.widthAnchor.constraint(equalTo: mainContainer.widthAnchor).isActive = true
    }

    // MARK: - Section Builders

    private func buildHeader() -> NSView {
        liveDot = makeDotView(size: 7)
        let titleLabel = NSTextField(labelWithString: "NetPulse")
        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = NPTheme.ink

        activeNetPill = PillTagView(text: "在线", tint: NPTheme.inkSubtle)
        activeNetPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let left = NSStackView(views: [liveDot, titleLabel, activeNetPill])
        left.orientation = .horizontal
        left.alignment = .centerY
        left.spacing = 6
        left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        periodControl = PeriodSegmentedControl()
        periodControl.onChanged = { [weak self] period in
            self?.selectedPeriod = period
            self?.hoveredBar = nil
            self?.refreshAllViews()
        }

        let diagBtn = NSButton()
        diagBtn.image = NPTheme.symbolImage("gearshape", pointSize: 12, weight: .medium)
        diagBtn.isBordered = false
        diagBtn.toolTip = "设置账单周期与采集诊断"
        diagBtn.contentTintColor = NPTheme.inkSubtle
        diagBtn.target = self
        diagBtn.action = #selector(openDiagnostics)
        diagBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            diagBtn.widthAnchor.constraint(equalToConstant: 24),
            diagBtn.heightAnchor.constraint(equalToConstant: 24)
        ])

        let right = NSStackView(views: [periodControl, diagBtn])
        right.orientation = .horizontal
        right.alignment = .centerY
        right.spacing = 6

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let bar = NSStackView(views: [left, spacer, right])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        return bar
    }

    private func buildHeroCard() -> NSView {
        let card = NPTheme.cardView(cornerRadius: 12)
        let stack = makeCardStack(inside: card, padding: 12, spacing: 10)

        heroTitleLabel = NSTextField(labelWithString: "今日已用流量")
        heroTitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        heroTitleLabel.textColor = NPTheme.inkSubtle

        heroTotalLabel = NSTextField(labelWithString: "0 B")
        heroTotalLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .bold)
        heroTotalLabel.textColor = NPTheme.ink

        heroDownLabel = NSTextField(labelWithString: "↓ 0 B")
        heroDownLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        heroDownLabel.textColor = NPTheme.downColor

        heroUpLabel = NSTextField(labelWithString: "↑ 0 B")
        heroUpLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        heroUpLabel.textColor = NPTheme.upColor

        let breakdown = NSStackView(views: [heroDownLabel, heroUpLabel])
        breakdown.orientation = .horizontal
        breakdown.spacing = 10

        let leftCol = NSStackView(views: [heroTitleLabel, heroTotalLabel, breakdown])
        leftCol.orientation = .vertical
        leftCol.alignment = .leading
        leftCol.spacing = 3

        // Right lifted box: Real-time upload & download speed
        let speedBox = NPTheme.cardView(cornerRadius: 9, lifted: true)
        let speedStack = makeCardStack(inside: speedBox, padding: 8, spacing: 3)
        speedStack.alignment = .trailing

        liveSpeedDot = makeDotView(size: 5.5)
        let speedTitle = NSTextField(labelWithString: "实时网速")
        speedTitle.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        speedTitle.textColor = NPTheme.inkSubtle
        let speedHeader = NSStackView(views: [liveSpeedDot, speedTitle])
        speedHeader.orientation = .horizontal
        speedHeader.alignment = .centerY
        speedHeader.spacing = 4

        liveDownLabel = NSTextField(labelWithString: "↓ 0 B/s")
        liveDownLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        liveDownLabel.textColor = NPTheme.downColor
        liveDownLabel.alignment = .right

        liveUpLabel = NSTextField(labelWithString: "↑ 0 B/s")
        liveUpLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        liveUpLabel.textColor = NPTheme.upColor
        liveUpLabel.alignment = .right

        speedStack.addArrangedSubview(speedHeader)
        speedStack.addArrangedSubview(liveDownLabel)
        speedStack.addArrangedSubview(liveUpLabel)
        speedBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 108).isActive = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSStackView(views: [leftCol, spacer, speedBox])
        topRow.orientation = .horizontal
        topRow.alignment = .top
        stack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let divider = NSBox()
        divider.boxType = .separator
        stack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        chartCaptionLabel = NSTextField(labelWithString: "今日分时段趋势")
        chartCaptionLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        chartCaptionLabel.textColor = NPTheme.inkSubtle
        chartCaptionLabel.lineBreakMode = .byTruncatingTail
        chartCaptionLabel.usesSingleLineMode = true
        chartCaptionLabel.cell?.truncatesLastVisibleLine = true
        chartCaptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chartCaptionLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        chartMetaLabel = NSTextField(labelWithString: "本周期 0 B")
        chartMetaLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        chartMetaLabel.textColor = NPTheme.inkMuted
        chartMetaLabel.alignment = .right
        chartMetaLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let chartSpacer = NSView()
        chartSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let chartHeader = NSStackView(views: [chartCaptionLabel, chartSpacer, chartMetaLabel])
        chartHeader.orientation = .horizontal
        chartHeader.alignment = .centerY
        chartHeader.spacing = 8
        stack.addArrangedSubview(chartHeader)
        chartHeader.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        barChartView = TrafficBarChartView()
        barChartView.translatesAutoresizingMaskIntoConstraints = false
        barChartView.heightAnchor.constraint(equalToConstant: 56).isActive = true
        barChartView.onHoverChanged = { [weak self] bar in
            self?.hoveredBar = bar
            self?.updateChartCaption()
        }
        stack.addArrangedSubview(barChartView)
        barChartView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return card
    }

    private func buildSourcesCard() -> NSView {
        let card = NPTheme.cardView(cornerRadius: 11)
        let stack = makeCardStack(inside: card, padding: 10, spacing: 6)

        let title = NSTextField(labelWithString: "网络来源")
        title.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        title.textColor = NPTheme.inkMuted

        sourcesPeriodHint = NSTextField(labelWithString: "今日")
        sourcesPeriodHint.font = NSFont.systemFont(ofSize: 10.5)
        sourcesPeriodHint.textColor = NPTheme.inkSubtle

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [title, spacer, sourcesPeriodHint])
        header.orientation = .horizontal
        header.alignment = .centerY
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        wifiPermissionBanner = NPTheme.cardView(cornerRadius: 8, lifted: true)
        let warnIcon = NSImageView()
        warnIcon.image = NPTheme.symbolImage("wifi.exclamationmark", pointSize: 12)
        warnIcon.contentTintColor = .systemOrange

        wifiPermissionLabel = NSTextField(labelWithString: "授权定位权限以显示 Wi-Fi 名称")
        wifiPermissionLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        wifiPermissionLabel.textColor = NPTheme.inkMuted
        wifiPermissionLabel.lineBreakMode = .byTruncatingTail
        wifiPermissionLabel.usesSingleLineMode = true
        wifiPermissionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        wifiPermissionActionBtn = NSButton(title: "去授权 ›", target: self, action: #selector(handleWiFiPermAction))
        wifiPermissionActionBtn.isBordered = false
        wifiPermissionActionBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        wifiPermissionActionBtn.contentTintColor = .systemOrange

        let bannerSpacer = NSView()
        bannerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bannerRow = NSStackView(views: [warnIcon, wifiPermissionLabel, bannerSpacer, wifiPermissionActionBtn])
        bannerRow.orientation = .horizontal
        bannerRow.alignment = .centerY
        bannerRow.spacing = 6
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        wifiPermissionBanner.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.topAnchor.constraint(equalTo: wifiPermissionBanner.topAnchor, constant: 6),
            bannerRow.bottomAnchor.constraint(equalTo: wifiPermissionBanner.bottomAnchor, constant: -6),
            bannerRow.leadingAnchor.constraint(equalTo: wifiPermissionBanner.leadingAnchor, constant: 8),
            bannerRow.trailingAnchor.constraint(equalTo: wifiPermissionBanner.trailingAnchor, constant: -8)
        ])
        wifiPermissionBanner.isHidden = true
        stack.addArrangedSubview(wifiPermissionBanner)
        wifiPermissionBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        sourcesStack = NSStackView()
        sourcesStack.orientation = .vertical
        sourcesStack.alignment = .leading
        sourcesStack.spacing = 7
        sourcesStack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(sourcesStack)
        sourcesStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        for _ in 0..<3 {
            let row = UsageBarRowView()
            row.isHidden = true
            sourceRowPool.append(row)
            sourcesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sourcesStack.widthAnchor).isActive = true
        }

        sourcesFootnoteBtn = NSButton(title: "", target: self, action: #selector(openDiagnostics))
        sourcesFootnoteBtn.isBordered = false
        sourcesFootnoteBtn.font = NSFont.systemFont(ofSize: 10)
        sourcesFootnoteBtn.contentTintColor = NPTheme.inkTertiary
        sourcesFootnoteBtn.alignment = .left
        sourcesFootnoteBtn.isHidden = true
        stack.addArrangedSubview(sourcesFootnoteBtn)

        return card
    }

    private func buildAppsCard() -> NSView {
        let card = NPTheme.cardView(cornerRadius: 11)
        let stack = makeCardStack(inside: card, padding: 10, spacing: 6)

        let title = NSTextField(labelWithString: "应用消耗")
        title.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        title.textColor = NPTheme.inkMuted

        let extTag = PillTagView(text: "外部净流量", tint: NPTheme.accent)

        allAppsButton = NSButton(title: "全部 ›", target: self, action: #selector(openAllApps))
        allAppsButton.isBordered = false
        allAppsButton.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        allAppsButton.contentTintColor = NPTheme.inkSubtle

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [title, extTag, spacer, allAppsButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        appsStack = NSStackView()
        appsStack.orientation = .vertical
        appsStack.alignment = .leading
        appsStack.spacing = 7
        appsStack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(appsStack)
        appsStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        for _ in 0..<4 {
            let row = UsageBarRowView()
            row.isHidden = true
            appRowPool.append(row)
            appsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: appsStack.widthAnchor).isActive = true
        }

        return card
    }

    private func buildFooter() -> NSView {
        footerInfoLabel = NSTextField(labelWithString: "物理外网 · 2s")
        footerInfoLabel.font = NSFont.systemFont(ofSize: 10.5)
        footerInfoLabel.textColor = NPTheme.inkTertiary
        footerInfoLabel.lineBreakMode = .byTruncatingTail
        footerInfoLabel.usesSingleLineMode = true
        footerInfoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let resetBtn = NSButton(title: "重置今日…", target: self, action: #selector(toggleResetSheet))
        resetBtn.isBordered = false
        resetBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        resetBtn.contentTintColor = NPTheme.inkSubtle

        let quitBtn = NSButton(title: "退出", target: self, action: #selector(handleQuitClicked))
        quitBtn.isBordered = false
        quitBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        quitBtn.contentTintColor = NPTheme.inkSubtle

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [footerInfoLabel, spacer, resetBtn, quitBtn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func buildResetConfirmBar() -> NSView {
        let box = NPTheme.cardView(cornerRadius: 9, lifted: true)
        let stack = makeCardStack(inside: box, padding: 9, spacing: 6)

        let prompt = NSTextField(labelWithString: "确认清空今日所有已统计流量（总览 + 来源 + 应用）？")
        prompt.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        prompt.textColor = NPTheme.inkMuted

        let confirmBtn = NSButton(title: "确认清空今日", target: self, action: #selector(confirmResetToday))
        confirmBtn.bezelStyle = .recessed
        confirmBtn.controlSize = .small
        confirmBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)

        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(cancelResetSheet))
        cancelBtn.bezelStyle = .recessed
        cancelBtn.controlSize = .small
        cancelBtn.font = NSFont.systemFont(ofSize: 10.5)

        let actions = NSStackView(views: [confirmBtn, cancelBtn])
        actions.orientation = .horizontal
        actions.spacing = 8

        stack.addArrangedSubview(prompt)
        stack.addArrangedSubview(actions)
        return box
    }

    // MARK: - Public Data Updates

    public func updateOverview(state: AggregatedTrafficState) {
        _ = self.view
        latestState = state
        refreshOverviewViews()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        pendingLaunchAtLogin = enabled
        _ = self.view
        diagnosticsView?.setLaunchAtLogin(enabled)
    }

    public func updateProcessData(realtime: [RealtimeAppRate], daily: [AppTrafficRecord], cycle: [AppTrafficRecord] = []) {
        _ = self.view
        latestRealtimeApps = realtime
        latestDailyApps = daily
        if !cycle.isEmpty || daily.isEmpty {
            latestCycleApps = cycle
        }
        refreshProcessViews()
    }

    // MARK: - View Synchronization

    private func refreshAllViews() {
        refreshOverviewViews()
        refreshProcessViews()
    }

    private func refreshOverviewViews() {
        guard let state = latestState else { return }

        warningLabel.stringValue = state.recoveryNotice ?? ""
        warningLabel.isHidden = state.recoveryNotice == nil

        // Header active connection pill
        if let firstWiFi = state.currentWiFi.values.first {
            activeNetPill.configure(text: firstWiFi.name, tint: firstWiFi.isHotspot ? NPTheme.accent : NPTheme.liveGreen)
            liveDot.layer?.backgroundColor = NPTheme.liveGreen.cgColor
        } else {
            activeNetPill.configure(text: state.activeInterfaceName, tint: NPTheme.inkSubtle)
            liveDot.layer?.backgroundColor = NPTheme.inkSubtle.cgColor
        }
        liveSpeedDot.layer?.backgroundColor = NPTheme.liveGreen.cgColor

        let isToday = (selectedPeriod == .today)
        let downBytes = isToday ? state.todayInBytes : state.monthInBytes
        let upBytes = isToday ? state.todayOutBytes : state.monthOutBytes
        heroTitleLabel.stringValue = isToday
            ? "今日已用流量"
            : "本周期已用流量（每月 \(state.billingCycleStartDay) 日起）"
        heroTotalLabel.stringValue = Formatter.formatCompact(bytes: downBytes + upBytes)
        heroDownLabel.stringValue = "↓ " + Formatter.formatCompact(bytes: downBytes)
        heroUpLabel.stringValue = "↑ " + Formatter.formatCompact(bytes: upBytes)

        liveDownLabel.stringValue = "↓ " + Formatter.formatCompact(bytes: state.rateInBytesPerSec) + "/s"
        liveUpLabel.stringValue = "↑ " + Formatter.formatCompact(bytes: state.rateOutBytesPerSec) + "/s"

        if isToday {
            defaultChartMetaText = "本周期 " + Formatter.formatCompact(bytes: state.monthInBytes + state.monthOutBytes)
            let currentHour = Calendar.current.component(.hour, from: state.timestamp)
            let bars: [TrafficChartBar] = (0...23).map { h in
                let delta = state.hourlyToday[h] ?? TrafficDelta()
                let showAxis = (h == 0 || h == 6 || h == 12 || h == 18 || h == 23)
                return TrafficChartBar(
                    id: "h-\(h)",
                    label: String(format: "%02d:00", h),
                    axisLabel: showAxis ? "\(h)" : nil,
                    bytesIn: delta.bytesIn,
                    bytesOut: delta.bytesOut,
                    isHighlighted: h == currentHour
                )
            }
            barChartView.update(bars: bars)
        } else {
            let days = state.monthDailyHistory
            let avg = days.isEmpty ? 0 : (state.monthInBytes + state.monthOutBytes) / UInt64(days.count)
            defaultChartMetaText = "日均 " + Formatter.formatCompact(bytes: avg)
            let totalCount = days.count
            let bars: [TrafficChartBar] = days.enumerated().map { idx, item in
                let showAxis: Bool
                if totalCount <= 14 {
                    showAxis = true
                } else {
                    showAxis = (idx == 0 || idx == totalCount - 1 || idx % 4 == 0)
                }
                return TrafficChartBar(
                    id: item.dateString,
                    label: "\(item.dayNumber)日" + (item.isToday ? " (今日)" : ""),
                    axisLabel: showAxis ? "\(item.dayNumber)" : nil,
                    bytesIn: item.bytesIn,
                    bytesOut: item.bytesOut,
                    isHighlighted: item.isToday
                )
            }
            barChartView.update(bars: bars)
        }
        updateChartCaption()

        // Network Sources
        updateSourcesCard(state: state)

        // Footer
        let scopeName: String
        switch state.scope {
        case .physical: scopeName = "物理外网"
        case .primary: scopeName = "主路由"
        case .all: scopeName = "全接口"
        }
        footerInfoLabel.stringValue = "\(scopeName) · \(state.activeInterfaceName) · 4s/2s"

        if activeSubView == .diagnostics {
            diagnosticsView.update(state: state)
        }
        updatePreferredContentSize()
    }

    private func updateChartCaption() {
        if let bar = hoveredBar {
            if bar.totalBytes > 0 {
                chartCaptionLabel.stringValue = "\(bar.label)  ↓\(Formatter.formatCompact(bytes: bar.bytesIn)) · ↑\(Formatter.formatCompact(bytes: bar.bytesOut))"
                chartCaptionLabel.textColor = NPTheme.ink
                chartMetaLabel.stringValue = "共 \(Formatter.formatCompact(bytes: bar.totalBytes))"
                chartMetaLabel.textColor = NPTheme.inkMuted
            } else {
                chartCaptionLabel.stringValue = bar.label
                chartCaptionLabel.textColor = NPTheme.inkSubtle
                chartMetaLabel.stringValue = "暂无流量"
                chartMetaLabel.textColor = NPTheme.inkSubtle
            }
        } else {
            chartCaptionLabel.stringValue = selectedPeriod == .today ? "今日分时段趋势（悬停查看）" : "本周期每日用量（悬停查看）"
            chartCaptionLabel.textColor = NPTheme.inkSubtle
            chartMetaLabel.stringValue = defaultChartMetaText
            chartMetaLabel.textColor = NPTheme.inkMuted
        }
    }

    private func updateSourcesCard(state: AggregatedTrafficState) {
        let isToday = (selectedPeriod == .today)
        sourcesPeriodHint.stringValue = isToday ? "今日" : "本周期累计"

        switch state.wifiPermissionStatus {
        case .authorized:
            wifiPermissionBanner.isHidden = true
        case .notDetermined:
            wifiPermissionBanner.isHidden = false
            wifiPermissionLabel.stringValue = "授权定位权限以识别 Wi-Fi 名称"
            wifiPermissionActionBtn.title = "立即授权 ›"
        case .denied:
            wifiPermissionBanner.isHidden = false
            wifiPermissionLabel.stringValue = "定位权限未开启，无法读取 Wi-Fi 名称"
            wifiPermissionActionBtn.title = "去开启 ›"
        }

        var recordsMap = (isToday ? state.sourceToday?.records : state.sourceCycle?.records) ?? [:]
        // Ensure active Wi-Fi appears even if today's delta is 0 so user sees current connection
        let onlineKeys = Set(state.currentWiFi.values.map(\.key))
        for identity in state.currentWiFi.values where recordsMap[identity.key] == nil {
            recordsMap[identity.key] = WiFiTrafficRecord(
                name: identity.name,
                kind: identity.isHotspot ? .hotspot : .wifi
            )
        }

        let sorted = recordsMap.map { (key: $0.key, rec: $0.value, online: onlineKeys.contains($0.key)) }
            .filter { $0.rec.totalBytes > 0 || $0.online }
            .sorted {
                if $0.online != $1.online { return $0.online }
                if $0.rec.totalBytes != $1.rec.totalBytes { return $0.rec.totalBytes > $1.rec.totalBytes }
                return $0.rec.name < $1.rec.name
            }

        let maxBytes = max(sorted.map(\.rec.totalBytes).max() ?? 1, 1)
        for i in 0..<sourceRowPool.count {
            let row = sourceRowPool[i]
            if sorted.isEmpty && i == 0 {
                row.isHidden = false
                row.configure(
                    icon: NPTheme.symbolImage("wifi", pointSize: 12),
                    iconTint: NPTheme.inkTertiary,
                    title: "暂无网络来源记录",
                    totalText: "0 B",
                    ratio: 0.02,
                    fillColor: NPTheme.trackBackground
                )
            } else if i < sorted.count {
                row.isHidden = false
                let entry = sorted[i]
                let kind = entry.rec.resolvedKind
                let iconName: String
                let tagText: String?
                let fill: NSColor
                switch kind {
                case .hotspot:
                    iconName = "personalhotspot"
                    tagText = "热点"
                    fill = NPTheme.accent
                case .wired:
                    iconName = "cable.connector"
                    tagText = "有线"
                    fill = NPTheme.downColor
                case .wifi:
                    iconName = "wifi"
                    tagText = "Wi-Fi"
                    fill = NPTheme.downColor
                case .unknown:
                    iconName = "questionmark.circle"
                    tagText = nil
                    fill = NPTheme.inkTertiary
                }
                let tag: (String, NSColor)? = tagText.map { ($0, kind == .hotspot ? NPTheme.accent : NPTheme.inkSubtle) }
                let detail = "↓\(Formatter.formatCompact(bytes: entry.rec.bytesIn)) · ↑\(Formatter.formatCompact(bytes: entry.rec.bytesOut))"
                row.configure(
                    icon: NPTheme.symbolImage(iconName, pointSize: 12),
                    iconTint: entry.online ? NPTheme.liveGreen : NPTheme.inkSubtle,
                    title: entry.rec.name,
                    tag: tag,
                    isOnline: entry.online,
                    totalText: Formatter.formatCompact(bytes: entry.rec.totalBytes),
                    detailText: detail,
                    ratio: Double(entry.rec.totalBytes) / Double(maxBytes),
                    fillColor: fill
                )
            } else {
                row.isHidden = true
            }
        }

        let unassigned = isToday
            ? (state.wifi?.records["unknown"]?.totalBytes ?? 0)
            : state.monthUnassignedBytes
        if unassigned > 0 {
            sourcesFootnoteBtn.isHidden = false
            let label = isToday ? "含瞬态未归属" : "含跨日待分日"
            sourcesFootnoteBtn.title = "\(label) \(Formatter.formatCompact(bytes: unassigned)) · 查看诊断 ›"
        } else {
            sourcesFootnoteBtn.isHidden = true
        }
    }

    private func refreshProcessViews() {
        let list = (selectedPeriod == .today) ? latestDailyApps : latestCycleApps
        let rateByApp = Dictionary(uniqueKeysWithValues: latestRealtimeApps.map { ($0.appName, $0.totalRate) })
        let maxBytes = max(list.map(\.totalBytes).max() ?? 1, 1)

        allAppsButton.title = list.isEmpty ? "全部 ›" : "全部 \(list.count) 个 ›"

        for i in 0..<appRowPool.count {
            let row = appRowPool[i]
            if list.isEmpty && i == 0 {
                row.isHidden = false
                row.configure(
                    icon: NPTheme.symbolImage("app.dashed", pointSize: 12),
                    iconTint: NPTheme.inkTertiary,
                    title: "正在采样外部应用流量…",
                    totalText: "--",
                    ratio: 0.02,
                    fillColor: NPTheme.trackBackground
                )
            } else if i < list.count {
                row.isHidden = false
                let app = list[i]
                let icon = AppIconCache.shared.icon(bundlePath: app.bundlePath, isProxy: app.isProxyApp)
                let tag: (String, NSColor)? = app.isProxyApp ? ("代理", NPTheme.accent) : nil
                let rateText: String? = (selectedPeriod == .today && (rateByApp[app.appName] ?? 0) > 0)
                    ? Formatter.formatCompact(bytes: rateByApp[app.appName]!) + "/s"
                    : nil
                let detail = "↓\(Formatter.formatCompact(bytes: app.bytesIn)) · ↑\(Formatter.formatCompact(bytes: app.bytesOut))"
                row.configure(
                    icon: icon,
                    iconTint: app.bundlePath == nil ? (app.isProxyApp ? NPTheme.accent : NPTheme.inkSubtle) : nil,
                    title: app.appName,
                    tag: tag,
                    rateText: rateText,
                    totalText: Formatter.formatCompact(bytes: app.totalBytes),
                    detailText: detail,
                    ratio: Double(app.totalBytes) / Double(maxBytes),
                    fillColor: app.isProxyApp ? NPTheme.accent : NPTheme.downColor
                )
            } else {
                row.isHidden = true
            }
        }

        if activeSubView == .allApps {
            allAppsView.update(records: list, periodLabel: selectedPeriod == .today ? "今日" : "本周期")
        }
        updatePreferredContentSize()
    }

    // MARK: - Subview Switching & Actions

    private func switchTo(_ target: ActiveSubView) {
        activeSubView = target
        mainContainer.isHidden = (target != .main)
        allAppsView.isHidden = (target != .allApps)
        diagnosticsView.isHidden = (target != .diagnostics)

        if target == .allApps {
            let list = (selectedPeriod == .today) ? latestDailyApps : latestCycleApps
            allAppsView.update(records: list, periodLabel: selectedPeriod == .today ? "今日" : "本周期")
        } else if target == .diagnostics, let state = latestState {
            diagnosticsView.update(state: state)
        }
        updatePreferredContentSize()
    }

    private func updatePreferredContentSize() {
        let activeView: NSView
        let extraPadding: CGFloat
        switch activeSubView {
        case .main:
            activeView = mainContainer
            extraPadding = 24
        case .allApps:
            activeView = allAppsView
            extraPadding = 0
        case .diagnostics:
            activeView = diagnosticsView
            extraPadding = 0
        }
        view.layoutSubtreeIfNeeded()
        let maxHeight = (NSScreen.main?.visibleFrame.height ?? 900) - 40
        let measured = ceil(activeView.fittingSize.height + extraPadding)
        let target = NSSize(width: Self.fixedWidth, height: min(maxHeight, max(320, measured)))
        if abs(preferredContentSize.height - target.height) > 0.5 || abs(preferredContentSize.width - target.width) > 0.5 {
            preferredContentSize = target
            onContentSizeChanged?(target)
        }
    }

    @objc private func openAllApps() { switchTo(.allApps) }
    @objc private func openDiagnostics() { switchTo(.diagnostics) }
    @objc private func handleWiFiPermAction() { delegate?.popoverDidRequestWiFiPermission() }
    @objc private func toggleResetSheet() {
        resetConfirmBar.isHidden.toggle()
        updatePreferredContentSize()
    }
    @objc private func cancelResetSheet() {
        resetConfirmBar.isHidden = true
        updatePreferredContentSize()
    }
    @objc private func confirmResetToday() {
        resetConfirmBar.isHidden = true
        updatePreferredContentSize()
        delegate?.popoverDidRequestResetToday()
    }
    @objc private func handleQuitClicked() { delegate?.popoverDidRequestQuit() }

    // MARK: - Layout Helpers

    private func makeDotView(size: CGFloat) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer?.cornerRadius = size / 2.0
        v.layer?.backgroundColor = NPTheme.liveGreen.cgColor
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: size),
            v.heightAnchor.constraint(equalToConstant: size)
        ])
        return v
    }

    private func makeCardStack(inside card: NSView, padding: CGFloat, spacing: CGFloat) -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = spacing
        s.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: card.topAnchor, constant: padding),
            s.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -padding),
            s.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: padding),
            s.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -padding)
        ])
        return s
    }

    private func pinTopAndSides(_ subview: NSView, to parent: NSView) {
        subview.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            subview.topAnchor.constraint(equalTo: parent.topAnchor),
            subview.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            subview.trailingAnchor.constraint(equalTo: parent.trailingAnchor)
        ])
    }
}
