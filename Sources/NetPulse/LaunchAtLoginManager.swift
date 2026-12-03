import Foundation
import ServiceManagement

/// Manages auto-launch at login for NetPulse using a per-user LaunchAgent
/// (works reliably for ad-hoc signed local builds without TCC Automation prompts)
/// while keeping SMAppService in sync when unregistering.
final class LaunchAtLoginManager {
    static let shared = LaunchAtLoginManager()

    private let label = "com.ww.NetPulse"
    private var plistURL: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return lib.appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    private init() {}

    var isEnabled: Bool {
        if FileManager.default.fileExists(atPath: plistURL.path) {
            return true
        }
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        let fm = FileManager.default
        if enabled {
            let dir = plistURL.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

            let bundlePath = Bundle.main.bundlePath
            let args: [String]
            if bundlePath.hasSuffix(".app") {
                args = ["/usr/bin/open", "-a", bundlePath]
            } else if let execPath = Bundle.main.executablePath {
                args = [execPath]
            } else {
                return false
            }

            let dict: [String: Any] = [
                "Label": label,
                "ProgramArguments": args,
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            do {
                let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
                try data.write(to: plistURL, options: .atomic)
                return true
            } catch {
                NSLog("NetPulse: failed to enable launch at login: %@", error.localizedDescription)
                return false
            }
        } else {
            if fm.fileExists(atPath: plistURL.path) {
                try? fm.removeItem(at: plistURL)
            }
            if #available(macOS 13.0, *), SMAppService.mainApp.status == .enabled {
                try? SMAppService.mainApp.unregister()
            }
            return true
        }
    }
}
