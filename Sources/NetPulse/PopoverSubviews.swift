import Cocoa

enum DashboardPeriod: Int {
    case today = 0
    case cycle = 1
}

/// Small rounded badge pill (`个人热点`, `代理`, `当前`, etc.).
final class PillTagView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var tint: NSColor

    init(text: String = "", tint: NSColor = NPTheme.accent) {
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = text
        label.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5)
        ])
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, tint: NSColor) {
        self.tint = tint
        label.stringValue = text
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 4.5
            layer?.backgroundColor = tint.withAlphaComponent(0.15).cgColor
            label.textColor = tint
        }
    }
}

/// Linear-style segmented pill switcher (`今日` | `本周期`).
final class PeriodSegmentedControl: NSView {
    var onChanged: ((DashboardPeriod) -> Void)?
    private(set) var selected: DashboardPeriod = .today

    private let todayBtn = NSButton(title: "今日", target: nil, action: nil)
    private let cycleBtn = NSButton(title: "本周期", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [todayBtn, cycleBtn])
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        ])

        for (idx, btn) in [todayBtn, cycleBtn].enumerated() {
            btn.tag = idx
            btn.target = self
            btn.action = #selector(segmentClicked(_:))
            btn.isBordered = false
            btn.wantsLayer = true
            btn.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 20).isActive = true
        }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setPeriod(_ period: DashboardPeriod) {
        guard selected != period else { return }
        selected = period
        applyAppearance()
    }

    @objc private func segmentClicked(_ sender: NSButton) {
        let next = DashboardPeriod(rawValue: sender.tag) ?? .today
        guard next != selected else { return }
        selected = next
        applyAppearance()
        onChanged?(next)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 12
            layer?.backgroundColor = NPTheme.surface2.cgColor
            layer?.borderColor = NPTheme.hairline.cgColor
            layer?.borderWidth = 1.0

            updateButton(todayBtn, active: selected == .today)
            updateButton(cycleBtn, active: selected == .cycle)
        }
    }

    private func updateButton(_ btn: NSButton, active: Bool) {
        btn.layer?.cornerRadius = 10
        btn.layer?.backgroundColor = active ? NPTheme.surface3.cgColor : NSColor.clear.cgColor
        let titleColor = active ? NPTheme.ink : NPTheme.inkSubtle
        btn.attributedTitle = NSAttributedString(
            string: btn.title,
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: active ? .semibold : .medium),
                         .foregroundColor: titleColor]
        )
    }
}

/// Shared proportional row used by both Network Sources and App Ranking cards.
final class UsageBarRowView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let tagView = PillTagView()
    private let activeDot = NSView()
    private let rateLabel = NSTextField(labelWithString: "")
    private let totalLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let trackView = NSView()
    private let fillView = NSView()
    private var fillWidthConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15)
        ])

        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = NPTheme.ink
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        activeDot.wantsLayer = true
        activeDot.translatesAutoresizingMaskIntoConstraints = false
        activeDot.layer?.cornerRadius = 3
        NSLayoutConstraint.activate([
            activeDot.widthAnchor.constraint(equalToConstant: 6),
            activeDot.heightAnchor.constraint(equalToConstant: 6)
        ])

        rateLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        rateLabel.textColor = NPTheme.inkSubtle
        rateLabel.alignment = .right
        rateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        totalLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        totalLabel.textColor = NPTheme.ink
        totalLabel.alignment = .right
        totalLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let leftStack = NSStackView(views: [iconView, titleLabel, tagView, activeDot])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 5
        leftStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let rightStack = NSStackView(views: [rateLabel, totalLabel])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 6
        rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSStackView(views: [leftStack, spacer, rightStack])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false

        trackView.wantsLayer = true
        trackView.translatesAutoresizingMaskIntoConstraints = false
        trackView.heightAnchor.constraint(equalToConstant: 4).isActive = true

        fillView.wantsLayer = true
        fillView.translatesAutoresizingMaskIntoConstraints = false
        trackView.addSubview(fillView)
        NSLayoutConstraint.activate([
            fillView.topAnchor.constraint(equalTo: trackView.topAnchor),
            fillView.bottomAnchor.constraint(equalTo: trackView.bottomAnchor),
            fillView.leadingAnchor.constraint(equalTo: trackView.leadingAnchor)
        ])
        fillWidthConstraint = fillView.widthAnchor.constraint(equalTo: trackView.widthAnchor, multiplier: 0.01)
        fillWidthConstraint?.isActive = true

        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        detailLabel.textColor = NPTheme.inkTertiary
        detailLabel.alignment = .right
        detailLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let bottomRow = NSStackView(views: [trackView, detailLabel])
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false

        let root = NSStackView(views: [topRow, bottomRow])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 4
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            topRow.widthAnchor.constraint(equalTo: root.widthAnchor),
            bottomRow.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])

        applyBarColors(fillColor: NPTheme.downColor)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var currentFillColor: NSColor = NPTheme.downColor

    func configure(icon: NSImage?, iconTint: NSColor? = nil, title: String,
                   tag: (text: String, tint: NSColor)? = nil, isOnline: Bool = false,
                   rateText: String? = nil, totalText: String, detailText: String? = nil,
                   ratio: Double, fillColor: NSColor) {
        iconView.image = icon
        iconView.contentTintColor = iconTint
        titleLabel.stringValue = title

        if let tag {
            tagView.isHidden = false
            tagView.configure(text: tag.text, tint: tag.tint)
        } else {
            tagView.isHidden = true
        }

        activeDot.isHidden = !isOnline
        if let rateText, !rateText.isEmpty {
            rateLabel.isHidden = false
            rateLabel.stringValue = rateText
        } else {
            rateLabel.isHidden = true
        }
        totalLabel.stringValue = totalText

        if let detailText, !detailText.isEmpty {
            detailLabel.isHidden = false
            detailLabel.stringValue = detailText
        } else {
            detailLabel.isHidden = true
        }

        let clamped = max(0.02, min(1.0, ratio))
        if let old = fillWidthConstraint {
            trackView.removeConstraint(old)
        }
        let next = fillView.widthAnchor.constraint(equalTo: trackView.widthAnchor, multiplier: clamped)
        next.isActive = true
        fillWidthConstraint = next

        currentFillColor = fillColor
        applyBarColors(fillColor: fillColor)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBarColors(fillColor: currentFillColor)
    }

    private func applyBarColors(fillColor: NSColor) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            trackView.layer?.cornerRadius = 2
            trackView.layer?.backgroundColor = NPTheme.trackBackground.cgColor
            fillView.layer?.cornerRadius = 2
            fillView.layer?.backgroundColor = fillColor.cgColor
            activeDot.layer?.backgroundColor = NPTheme.liveGreen.cgColor
        }
    }
}

/// Push view listing all recorded apps with search & proxy explanation.
final class AllAppsDetailView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onBack: (() -> Void)?

    private let periodBadge = PillTagView(text: "今日", tint: NPTheme.accent)
    private let searchField = NSTextField()
    private let tableView = NSTableView()
    private var allRecords: [AppTrafficRecord] = []
    private var filteredRecords: [AppTrafficRecord] = []
    private var maxBytes: UInt64 = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        let backBtn = NSButton(title: "‹ 返回", target: self, action: #selector(handleBack))
        backBtn.isBordered = false
        backBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        backBtn.contentTintColor = NPTheme.inkMuted

        let title = NSTextField(labelWithString: "全部应用消耗")
        title.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = NPTheme.ink

        let header = NSStackView(views: [backBtn, NSView(), title, NSView(), periodBadge])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "搜索应用名称（如 飞书 / Clash / Chrome）"
        searchField.font = NSFont.systemFont(ofSize: 11.5)
        searchField.bezelStyle = .roundedBezel
        searchField.focusRingType = .none
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let noteBox = NPTheme.cardView(cornerRadius: 8, lifted: true)
        let noteLabel = NSTextField(wrappingLabelWithString: "已剥离本地回环重复计费；若开启代理，代理转发流量会合并显示在带「代理」标签的核心进程下。")
        noteLabel.font = NSFont.systemFont(ofSize: 10.5)
        noteLabel.textColor = NPTheme.inkSubtle
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteBox.addSubview(noteLabel)
        NSLayoutConstraint.activate([
            noteLabel.topAnchor.constraint(equalTo: noteBox.topAnchor, constant: 7),
            noteLabel.bottomAnchor.constraint(equalTo: noteBox.bottomAnchor, constant: -7),
            noteLabel.leadingAnchor.constraint(equalTo: noteBox.leadingAnchor, constant: 9),
            noteLabel.trailingAnchor.constraint(equalTo: noteBox.trailingAnchor, constant: -9)
        ])

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = 42
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.selectionHighlightStyle = .none
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        col.width = 320
        tableView.addTableColumn(col)
        tableView.dataSource = self
        tableView.delegate = self
        scroll.documentView = tableView

        let root = NSStackView(views: [header, searchField, noteBox, scroll])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            header.widthAnchor.constraint(equalTo: root.widthAnchor),
            searchField.widthAnchor.constraint(equalTo: root.widthAnchor),
            noteBox.widthAnchor.constraint(equalTo: root.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 360)
        ])
    }

    func update(records: [AppTrafficRecord], periodLabel: String) {
        allRecords = records
        periodBadge.configure(text: periodLabel, tint: NPTheme.accent)
        applyFilter()
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    private func applyFilter() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            filteredRecords = allRecords
        } else {
            filteredRecords = allRecords.filter { $0.appName.lowercased().contains(query) }
        }
        maxBytes = max(filteredRecords.map(\.totalBytes).max() ?? 1, 1)
        tableView.reloadData()
    }

    @objc private func handleBack() { onBack?() }

    func numberOfRows(in tableView: NSTableView) -> Int {
        max(1, filteredRecords.count)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("AllAppCell")
        let cell: UsageBarRowView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? UsageBarRowView {
            cell = reused
        } else {
            cell = UsageBarRowView()
            cell.identifier = id
        }

        guard row < filteredRecords.count else {
            cell.configure(
                icon: NPTheme.symbolImage("app.dashed", pointSize: 13),
                iconTint: NPTheme.inkTertiary,
                title: allRecords.isEmpty ? "暂无外部应用流量记录" : "无匹配应用",
                totalText: "--",
                ratio: 0.02,
                fillColor: NPTheme.trackBackground
            )
            return cell
        }

        let item = filteredRecords[row]
        let icon = AppIconCache.shared.icon(bundlePath: item.bundlePath, isProxy: item.isProxyApp)
        let tag: (String, NSColor)? = item.isProxyApp ? ("代理", NPTheme.accent) : nil
        let detail = "↓\(Formatter.formatCompact(bytes: item.bytesIn)) · ↑\(Formatter.formatCompact(bytes: item.bytesOut))"
        cell.configure(
            icon: icon,
            iconTint: item.bundlePath == nil ? (item.isProxyApp ? NPTheme.accent : NPTheme.inkSubtle) : nil,
            title: "\(row + 1). \(item.appName)",
            tag: tag,
            totalText: Formatter.formatCompact(bytes: item.totalBytes),
            detailText: detail,
            ratio: Double(item.totalBytes) / Double(maxBytes),
            fillColor: item.isProxyApp ? NPTheme.accent : NPTheme.downColor
        )
        return cell
    }
}

/// Push view for billing cycle start day settings, launch at login, diagnostics, and Wi-Fi permissions.
final class DiagnosticsSettingsView: NSView {
    var onBack: (() -> Void)?
    var onSelectBillingDay: ((Int) -> Void)?
    var onSelectScope: ((TrafficScope) -> Void)?
    var onToggleLaunchAtLogin: ((Bool) -> Void)?
    var onRequestWiFiPermission: (() -> Void)?
    var onRequestResetWiFi: (() -> Void)?

    private let healthPill = PillTagView(text: "健康", tint: NPTheme.liveGreen)
    private let billingDayPopup = NSPopUpButton()
    private let scopePopup = NSPopUpButton()
    private let launchAtLoginSwitch = NSSwitch()
    private let ifaceValue = NSTextField(labelWithString: "--")
    private let tunnelValue = NSTextField(labelWithString: "--")
    private let unassignedValue = NSTextField(labelWithString: "--")
    private let pendingValue = NSTextField(labelWithString: "--")
    private let wifiPermStatusPill = PillTagView(text: "已授权", tint: NPTheme.liveGreen)
    private let wifiPermHint = NSTextField(wrappingLabelWithString: "macOS 需要定位权限以读取当前 Wi-Fi 名称（仅用于识别网络，不采集位置信息）。")
    private let permButton = NSButton(title: "立即授权读取 Wi-Fi", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        let backBtn = NSButton(title: "‹ 返回", target: self, action: #selector(handleBack))
        backBtn.isBordered = false
        backBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        backBtn.contentTintColor = NPTheme.inkMuted

        let title = NSTextField(labelWithString: "设置与采集诊断")
        title.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = NPTheme.ink

        let header = NSStackView(views: [backBtn, NSView(), title, NSView(), healthPill])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        // Card 1: General, Billing Cycle & Scope Settings
        let settingsCard = NPTheme.cardView()
        let settingsStack = makeCardStack(inside: settingsCard)

        let sTitle = NSTextField(labelWithString: "常规与统计口径")
        sTitle.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        sTitle.textColor = NPTheme.inkMuted
        settingsStack.addArrangedSubview(sTitle)

        for day in 1...31 {
            let item = NSMenuItem(title: "\(day)", action: nil, keyEquivalent: "")
            item.tag = day
            billingDayPopup.menu?.addItem(item)
        }
        billingDayPopup.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        billingDayPopup.controlSize = .small
        billingDayPopup.target = self
        billingDayPopup.action = #selector(handleBillingDayChanged(_:))
        billingDayPopup.translatesAutoresizingMaskIntoConstraints = false
        billingDayPopup.widthAnchor.constraint(equalToConstant: 56).isActive = true

        let prefixLabel = NSTextField(labelWithString: "每月")
        prefixLabel.font = NSFont.systemFont(ofSize: 11.5)
        prefixLabel.textColor = NPTheme.inkMuted
        let suffixLabel = NSTextField(labelWithString: "日")
        suffixLabel.font = NSFont.systemFont(ofSize: 11.5)
        suffixLabel.textColor = NPTheme.inkMuted

        let billingControlGroup = NSStackView(views: [prefixLabel, billingDayPopup, suffixLabel])
        billingControlGroup.orientation = .horizontal
        billingControlGroup.alignment = .centerY
        billingControlGroup.spacing = 6
        addSettingRow(label: "套餐周期起点", control: billingControlGroup, to: settingsStack)

        for scope in TrafficScope.allCases {
            let item = NSMenuItem(title: scope.displayName, action: nil, keyEquivalent: "")
            item.representedObject = scope
            scopePopup.menu?.addItem(item)
        }
        scopePopup.font = NSFont.systemFont(ofSize: 11)
        scopePopup.controlSize = .small
        scopePopup.target = self
        scopePopup.action = #selector(handleScopeChanged(_:))
        addSettingRow(label: "统计口径", control: scopePopup, to: settingsStack)

        launchAtLoginSwitch.controlSize = .small
        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(handleLaunchAtLoginChanged(_:))
        addSettingRow(label: "开机自动启动", control: launchAtLoginSwitch, to: settingsStack)

        // Card 2: Hardware & Accounting Diagnostics
        let diagCard = NPTheme.cardView()
        let diagStack = makeCardStack(inside: diagCard)

        let dTitle = NSTextField(labelWithString: "底层采集与待定明细")
        dTitle.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        dTitle.textColor = NPTheme.inkMuted
        diagStack.addArrangedSubview(dTitle)

        addKVRow(label: "默认路由接口", valueLabel: ifaceValue, to: diagStack)
        addKVRow(label: "今日隧道参考 (utun*)", valueLabel: tunnelValue, to: diagStack)
        addKVRow(label: "本周期未分日", valueLabel: unassignedValue, to: diagStack)
        addKVRow(label: "Wi-Fi 待定账目", valueLabel: pendingValue, to: diagStack)

        let sleepHint = NSTextField(wrappingLabelWithString: "已启用睡前自动落账与 64 位 sysctl 采样；仅无法证实日期归属的极少跨界增量会保守留在未分日。")
        sleepHint.font = NSFont.systemFont(ofSize: 10.5)
        sleepHint.textColor = NPTheme.inkTertiary
        sleepHint.preferredMaxLayoutWidth = 304
        diagStack.addArrangedSubview(sleepHint)

        // Card 3: Wi-Fi Permissions & Reset
        let wifiCard = NPTheme.cardView()
        let wifiStack = makeCardStack(inside: wifiCard)

        let wTitle = NSTextField(labelWithString: "Wi-Fi 名称权限与清理")
        wTitle.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        wTitle.textColor = NPTheme.inkMuted
        let wifiHeaderSpacer = NSView()
        wifiHeaderSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let wifiHeaderRow = NSStackView(views: [wTitle, wifiHeaderSpacer, wifiPermStatusPill])
        wifiHeaderRow.orientation = .horizontal
        wifiHeaderRow.alignment = .centerY
        wifiStack.addArrangedSubview(wifiHeaderRow)
        wifiHeaderRow.widthAnchor.constraint(equalTo: wifiStack.widthAnchor).isActive = true

        wifiPermHint.font = NSFont.systemFont(ofSize: 10.5)
        wifiPermHint.textColor = NPTheme.inkTertiary
        wifiPermHint.preferredMaxLayoutWidth = 304
        wifiStack.addArrangedSubview(wifiPermHint)

        permButton.bezelStyle = .recessed
        permButton.controlSize = .small
        permButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        permButton.target = self
        permButton.action = #selector(handlePermClicked)

        let clearWiFiBtn = NSButton(title: "清空今日网络来源", target: self, action: #selector(handleResetWiFiClicked))
        clearWiFiBtn.bezelStyle = .recessed
        clearWiFiBtn.controlSize = .small
        clearWiFiBtn.font = NSFont.systemFont(ofSize: 11)

        let btnRow = NSStackView(views: [permButton, clearWiFiBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 8
        wifiStack.addArrangedSubview(btnRow)

        let root = NSStackView(views: [header, settingsCard, diagCard, wifiCard])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            header.widthAnchor.constraint(equalTo: root.widthAnchor),
            settingsCard.widthAnchor.constraint(equalTo: root.widthAnchor),
            diagCard.widthAnchor.constraint(equalTo: root.widthAnchor),
            wifiCard.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginSwitch.state = enabled ? .on : .off
    }

    func update(state: AggregatedTrafficState) {
        if let notice = state.recoveryNotice, !notice.isEmpty {
            healthPill.configure(text: "备份已恢复", tint: .systemOrange)
        } else {
            healthPill.configure(text: "账本正常", tint: NPTheme.liveGreen)
        }

        billingDayPopup.selectItem(withTag: state.billingCycleStartDay)
        for item in scopePopup.itemArray {
            if let s = item.representedObject as? TrafficScope, s == state.scope {
                scopePopup.select(item)
                break
            }
        }

        ifaceValue.stringValue = state.activeInterfaceName
        tunnelValue.stringValue = "↓\(Formatter.formatCompact(bytes: state.tunnelInBytes))  ↑\(Formatter.formatCompact(bytes: state.tunnelOutBytes))"
        unassignedValue.stringValue = Formatter.formatCompact(bytes: state.monthUnassignedBytes)
            + (state.totalUnassignedBytes > 0 ? " (总 \(Formatter.formatCompact(bytes: state.totalUnassignedBytes)))" : "")

        let pendingBytes = state.wifiPending?.totalBytes ?? 0
        let lifetimePending = state.wifiPending?.lifetimeTotalBytes ?? 0
        pendingValue.stringValue = "\(Formatter.formatCompact(bytes: pendingBytes)) (终身 \(Formatter.formatCompact(bytes: lifetimePending)))"

        switch state.wifiPermissionStatus {
        case .authorized:
            wifiPermStatusPill.configure(text: "已授权", tint: NPTheme.liveGreen)
            wifiPermHint.stringValue = "已获得定位授权，可正常识别 Wi-Fi 与热点名称（不采集位置信息）。"
            permButton.title = "系统 Wi-Fi 权限设置"
            permButton.contentTintColor = nil
        case .notDetermined:
            wifiPermStatusPill.configure(text: "待授权", tint: .systemOrange)
            wifiPermHint.stringValue = "macOS 需要定位权限才能读取当前 Wi-Fi 名称；未授权时来源会显示为 unknown。"
            permButton.title = "立即授权读取 Wi-Fi"
            permButton.contentTintColor = NPTheme.accent
        case .denied:
            wifiPermStatusPill.configure(text: "未开启", tint: .systemOrange)
            wifiPermHint.stringValue = "定位权限当前关闭。请在「系统设置 → 隐私与安全性 → 定位服务」中开启 NetPulse。"
            permButton.title = "前往系统设置开启"
            permButton.contentTintColor = NPTheme.accent
        }
    }

    private func makeCardStack(inside card: NSView) -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 8
        s.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: card.topAnchor, constant: 11),
            s.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -11),
            s.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            s.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12)
        ])
        return s
    }

    private func addSettingRow(label: String, control: NSView, to stack: NSStackView) {
        let lbl = NSTextField(labelWithString: label)
        lbl.font = NSFont.systemFont(ofSize: 11.5)
        lbl.textColor = NPTheme.inkSubtle
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [lbl, spacer, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func addKVRow(label: String, valueLabel: NSTextField, to stack: NSStackView) {
        let lbl = NSTextField(labelWithString: label)
        lbl.font = NSFont.systemFont(ofSize: 11)
        lbl.textColor = NPTheme.inkSubtle
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.textColor = NPTheme.inkMuted
        valueLabel.alignment = .right
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [lbl, spacer, valueLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    @objc private func handleBack() { onBack?() }
    @objc private func handleBillingDayChanged(_ sender: NSPopUpButton) {
        if let item = sender.selectedItem { onSelectBillingDay?(item.tag) }
    }
    @objc private func handleScopeChanged(_ sender: NSPopUpButton) {
        if let s = sender.selectedItem?.representedObject as? TrafficScope { onSelectScope?(s) }
    }
    @objc private func handleLaunchAtLoginChanged(_ sender: NSSwitch) {
        onToggleLaunchAtLogin?(sender.state == .on)
    }
    @objc private func handlePermClicked() { onRequestWiFiPermission?() }
    @objc private func handleResetWiFiClicked() { onRequestResetWiFi?() }
}
