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
        if #available(macOS 13.0, *), SMAppService.mainApp.status == .enabled {
            return true
        }
        return false
    }

    /// Re-points an existing LaunchAgent plist to the current non-temporary bundle path
    /// (for example after the user moves NetPulse.app from Downloads into /Applications).
    func syncPathIfEnabled() {
        guard FileManager.default.fileExists(atPath: plistURL.path),
              let resolvedPath = preferredInstallBundlePath(),
              isValidLaunchTarget(resolvedPath) else {
            return
        }
        _ = writeLaunchAgent(bundlePath: resolvedPath)
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        let fm = FileManager.default
        if enabled {
            guard let targetPath = preferredInstallBundlePath(),
                  isValidLaunchTarget(targetPath) else {
                return false
            }
            return writeLaunchAgent(bundlePath: targetPath)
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

    private func preferredInstallBundlePath() -> String? {
        let current = Bundle.main.bundlePath
        let canonicalApplications = "/Applications/NetPulse.app"
        if !current.hasPrefix("/Applications/") && FileManager.default.fileExists(atPath: canonicalApplications) {
            return canonicalApplications
        }
        return current
    }

    private func isValidLaunchTarget(_ path: String) -> Bool {
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") {
            return false
        }
        return path.hasSuffix(".app") || Bundle.main.executablePath != nil
    }

    private func writeLaunchAgent(bundlePath: String) -> Bool {
        let fm = FileManager.default
        let dir = plistURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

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
    }
}
