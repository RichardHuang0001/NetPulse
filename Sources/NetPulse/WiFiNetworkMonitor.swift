import Foundation
import CoreWLAN
import Network

/// All state is confined to the existing polling queue. No scanning or extra timer.
final class WiFiNetworkMonitor: NSObject, CWEventDelegate {
    private let queue: DispatchQueue
    private let client = CWWiFiClient()
    private let pathMonitor = NWPathMonitor()
    private var nextRefresh = Date.distantPast
    private var monitoring = false
    private var stopped = false
    private(set) var interfaces: Set<String> = []
    private(set) var identities: [String: WiFiIdentity] = [:]
    private(set) var expensiveInterfaces: Set<String> = []
    private(set) var generations: [String: UInt64] = [:]
    private(set) var generation: UInt64 = 0

    init(queue: DispatchQueue) {
        self.queue = queue
        super.init()
        client.delegate = self
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self, !self.stopped else { return }
            let nextExpensive: Set<String>
            if path.isExpensive {
                nextExpensive = Set(path.availableInterfaces.map(\.name))
            } else {
                nextExpensive = []
            }
            if nextExpensive != self.expensiveInterfaces {
                self.expensiveInterfaces = nextExpensive
                self.refresh()
            }
        }
        pathMonitor.start(queue: queue)
    }

    func isHotspot(interface: String) -> Bool {
        expensiveInterfaces.contains(interface)
    }

    func refreshIfNeeded(now: Date) {
        guard !stopped, !monitoring || now >= nextRefresh else { return }
        refresh()
    }

    func invalidate() {
        guard !stopped else { return }
        generation &+= 1
        for name in interfaces {
            generations[name, default: 0] &+= 1
        }
        refresh()
    }

    private func invalidateInterface(_ name: String) {
        guard !stopped else { return }
        generation &+= 1
        generations[name, default: 0] &+= 1
        refresh()
    }

    private func refresh() {
        if !monitoring {
            do {
                try client.startMonitoringEvent(with: .ssidDidChange)
                try client.startMonitoringEvent(with: .linkDidChange)
                try client.startMonitoringEvent(with: .powerDidChange)
                monitoring = true
            } catch {
                try? client.stopMonitoringAllEvents()
            }
        }
        let devices = client.interfaces() ?? []
        var fresh: [String: WiFiIdentity] = [:]
        for device in devices {
            guard let name = device.interfaceName else { continue }
            interfaces.insert(name)
            if device.powerOn(), let data = device.ssidData(), !data.isEmpty {
                fresh[name] = WiFiIdentity(
                    key: "ssid:" + data.base64EncodedString(),
                    name: device.ssid() ?? "Wi-Fi (\(data.base64EncodedString()))",
                    isHotspot: expensiveInterfaces.contains(name)
                )
            }
        }
        for name in interfaces {
            if fresh[name] != identities[name] {
                generations[name, default: 0] &+= 1
                generation &+= 1
            }
        }
        identities = fresh
        // Fall back on existing ticks if CoreWLAN notifications are unavailable.
        nextRefresh = Date().addingTimeInterval(monitoring ? 60 : 10)
    }

    func stop() {
        stopped = true
        pathMonitor.cancel()
        try? client.stopMonitoringAllEvents()
        client.delegate = nil
    }

    // MARK: - Event handling with interface discrimination

    func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        queue.async { [weak self] in
            self?.invalidateInterface(interfaceName)
        }
    }

    func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        queue.async { [weak self] in
            // linkDidChange conservatively invalidates the interface to avoid assuming continuity
            self?.invalidateInterface(interfaceName)
        }
    }

    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        queue.async { [weak self] in
            self?.invalidateInterface(interfaceName)
        }
    }
}
