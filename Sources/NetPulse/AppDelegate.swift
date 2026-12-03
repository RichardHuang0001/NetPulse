import Cocoa
import CoreLocation

public final class AppDelegate: NSObject, NSApplicationDelegate, StatusBarControllerDelegate, CLLocationManagerDelegate {
    private var wifiMonitor: WiFiNetworkMonitor!
    private var locationManager: CLLocationManager!
    private var workspaceObservers: [NSObjectProtocol] = []
    private var signalSources: [DispatchSourceSignal] = []
    private var terminating = false
    private var collector: SysctlNetworkCollector!
    private var store: TrafficStore!
    private var aggregator: TrafficAggregator!
    private var statusController: StatusBarController!

    // 进程级流量监控组件
    private var processCollector: ProcessNetworkCollector!
    private var processStore: ProcessTrafficStore!
    private var processAggregator: ProcessAggregator!

    private var timer: DispatchSourceTimer?
    private let pollQueue = DispatchQueue(label: "com.ww.NetPulse.poll", qos: .utility)

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // 1. 初始化 Tier 1 级 64 位网卡采集器、多口径存储与聚合器
        self.collector = SysctlNetworkCollector()
        self.store = TrafficStore()
        self.aggregator = TrafficAggregator(collector: collector, store: store)

        wifiMonitor = WiFiNetworkMonitor(queue: pollQueue)
        aggregator.attachWiFiMonitor(wifiMonitor)
        locationManager = CLLocationManager()
        locationManager.delegate = self
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.pollQueue.sync {
                self.wifiMonitor.invalidate()
                self.aggregator.handleWillSleep()
            }
            self.processAggregator.handleWillSleep()
        })
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.pollQueue.async {
                self.wifiMonitor.invalidate()
                self.aggregator.markDidWake()
            }
        })
        // Dispatch signals through AppKit so shutdown drains queues and persists data.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApplication.shared.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }

        // 2. 初始化进程级免 Root 采集器、存储与聚合器
        self.processCollector = ProcessNetworkCollector(externalOnly: true)
        self.processStore = ProcessTrafficStore(cycleStartDay: store.billingCycleStartDay)
        self.processAggregator = ProcessAggregator(collector: processCollector, store: processStore)

        // 3. 初始化高品质状态栏渲染控制器
        self.statusController = StatusBarController()
        self.statusController.delegate = self
        self.statusController.processRecoveryNotice = processAggregator.recoveryNotice
        self.statusController.wifiPermissionStatus = currentWiFiPermissionStatus()
        LaunchAtLoginManager.shared.syncPathIfEnabled()
        self.statusController.launchAtLoginEnabled = LaunchAtLoginManager.shared.isEnabled

        // 4. 首次启动执行一次初始化渲染
        let initialState = pollQueue.sync { aggregator.poll() }
        statusController.render(state: initialState)

        // 5. 启动后台超轻 4.0 秒静默网卡轮询（面板展开时自动切为 2.0 秒）
        pollQueue.sync { aggregator.setSampleGapThreshold(13.0) }
        startPolling(intervalSeconds: 4)

        // 6. 启动后台每 60 秒冷模式静默采样（直接调度在 ProcessAggregator 队列）
        processAggregator.startColdMonitoring(intervalSeconds: 60)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        timer?.cancel()
        terminating = true
        pollQueue.sync {
            wifiMonitor.stop()
            _ = aggregator.poll()
            aggregator.flush()
        }
        processAggregator.shutdown()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for source in signalSources { source.cancel() }
    }

    private func startPolling(intervalSeconds: Int) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: pollQueue)
        let leewayMs = intervalSeconds >= 4 ? 500 : 200
        t.schedule(deadline: .now() + .seconds(intervalSeconds),
                   repeating: .seconds(intervalSeconds),
                   leeway: .milliseconds(leewayMs))
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            let state = self.aggregator.poll()

            DispatchQueue.main.async {
                self.statusController.render(state: state)
            }
        }
        t.resume()
        self.timer = t
    }

    // MARK: - StatusBarControllerDelegate

    public func didSelectScope(_ scope: TrafficScope) {
        pollQueue.async {
            self.aggregator.setScope(scope)
            let state = self.aggregator.poll()
            DispatchQueue.main.async { self.statusController.render(state: state) }
        }
    }

    public func didSelectBillingCycleStartDay(_ day: Int) {
        pollQueue.async {
            self.aggregator.setBillingCycleStartDay(day)
            let state = self.aggregator.poll()
            DispatchQueue.main.async { self.statusController.render(state: state) }
        }
        processAggregator.setBillingCycleStartDay(day) { [weak self] realtime, daily, cycle in
            self?.statusController.updateProcessData(realtime: realtime, daily: daily, cycle: cycle)
        }
    }

    public func didToggleLaunchAtLogin(_ enabled: Bool) {
        _ = LaunchAtLoginManager.shared.setEnabled(enabled)
        statusController.launchAtLoginEnabled = LaunchAtLoginManager.shared.isEnabled
    }

    public func didRequestResetToday() {
        pollQueue.async {
            _ = self.aggregator.poll()
            self.aggregator.resetAllToday()
            let state = self.aggregator.poll()
            DispatchQueue.main.async { self.statusController.render(state: state) }
        }
        processAggregator.resetToday { [weak self] realtime, daily, cycle in
            self?.statusController.updateProcessData(realtime: realtime, daily: daily, cycle: cycle)
        }
    }

    public func didRequestWiFiPermission() {
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        default:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func currentWiFiPermissionStatus() -> WiFiPermissionStatus {
        switch locationManager.authorizationStatus {
        case .authorizedAlways, .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard wifiMonitor != nil, !terminating else { return }
        statusController.wifiPermissionStatus = currentWiFiPermissionStatus()
        pollQueue.async {
            self.wifiMonitor.invalidate()
            let state = self.aggregator.poll()
            DispatchQueue.main.async { self.statusController.render(state: state) }
        }
    }

    public func didRequestResetWiFi() {
        pollQueue.async {
            _ = self.aggregator.poll()
            self.aggregator.resetWiFiToday()
            let state = self.aggregator.poll()
            DispatchQueue.main.async { self.statusController.render(state: state) }
        }
    }

    public func didRequestQuit() {
        NSApplication.shared.terminate(nil)
    }

    public func popoverWillOpen() {
        pollQueue.async {
            self.aggregator.setSampleGapThreshold(6.0)
            _ = self.aggregator.setDetailsVisible(true)
            let state = self.aggregator.poll()
            self.startPolling(intervalSeconds: 2)
            DispatchQueue.main.async { self.statusController.render(state: state) }
        }
        // 用户展开悬浮卡片面板：立即激活热模式，启动常驻流式采集刷新应用网速、日榜与周期榜
        processAggregator.startHotMonitoring { [weak self] realtime, daily, cycle in
            self?.statusController.updateProcessData(realtime: realtime, daily: daily, cycle: cycle)
        }
    }

    public func popoverDidClose() {
        pollQueue.async {
            _ = self.aggregator.setDetailsVisible(false)
            self.aggregator.setSampleGapThreshold(13.0)
            self.startPolling(intervalSeconds: 4)
        }
        // 用户收起面板：立即注销热定时器，回归极低唤醒状态
        processAggregator.stopHotMonitoring()
    }
}
