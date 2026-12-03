import Foundation
import AppKit
import Darwin

/// Resolved application identity for a raw `nettop` process sample.
public struct ResolvedAppIdentity: Sendable, Equatable {
    public let displayName: String
    public let bundleIdentifier: String?
    public let bundlePath: String?
    public let isProxy: Bool

    public init(displayName: String, bundleIdentifier: String? = nil, bundlePath: String? = nil, isProxy: Bool = false) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
        self.isProxy = isProxy
    }
}

/// Resolves truncated `nettop` process names (15-char kernel `p_comm` limit) into full
/// localized application names, outer `.app` bundle paths, and proxy-core tags.
/// Results are cached per `(pid, rawName)` + process start time to avoid repeated syscalls.
public final class ProcessIdentityResolver {
    private struct CacheKey: Hashable {
        let pid: Int32
        let rawName: String
    }

    private struct CacheEntry {
        let startTimeSec: Int64
        let identity: ResolvedAppIdentity
        var lastSeen: TimeInterval
    }

    private var cache: [CacheKey: CacheEntry] = [:]
    private var bundleCache: [String: (name: String, bundleID: String?, isProxy: Bool)] = [:]

    private static let proxyExecutableNames: [String: String] = [
        "verge-mihomo": "Clash Verge (verge-mihomo)",
        "mihomo": "Mihomo (Clash Meta)",
        "clash": "Clash",
        "clash-meta": "Clash Meta",
        "sing-box": "sing-box",
        "xray": "Xray",
        "v2ray": "V2Ray",
        "trojan": "Trojan",
        "hysteria": "Hysteria",
        "shadowsocks": "Shadowsocks",
        "ss-local": "Shadowsocks",
        "surge-cli": "Surge",
        "tailscaled": "Tailscale",
        "privoxy": "Privoxy",
        "polipo": "Polipo"
    ]

    private static let proxyBundleKeywords = [
        "clash", "mihomo", "surge", "shadowrocket", "sing-box", "quantumult", "stash", "loon", "v2ray", "nekoray"
    ]

    private static let systemDaemons: [String: String] = [
        "mDNSResponder": "系统 DNS (mDNSResponder)",
        "apsd": "Apple 推送服务 (apsd)",
        "nsurlsessiond": "系统后台传输 (nsurlsessiond)",
        "rapportd": "隔空投送与接力 (rapportd)",
        "cloudd": "iCloud 同步 (cloudd)",
        "trustd": "系统证书校验 (trustd)",
        "netbiosd": "局域网共享 (netbiosd)",
        "AMPDeviceDiscoveryAgent": "Apple 设备发现"
    ]

    public init() {}

    public func resolve(rawName: String, pid: Int32, uptime: TimeInterval = MonotonicSample.current().monotonic) -> ResolvedAppIdentity {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = CacheKey(pid: pid, rawName: trimmed)
        let startTime = pid > 0 ? Self.processStartTimeSec(pid: pid) : 0

        if var hit = cache[key], hit.startTimeSec == startTime {
            hit.lastSeen = uptime
            cache[key] = hit
            return hit.identity
        }

        let execPath = pid > 0 ? Self.executablePath(pid: pid) : nil
        let identity = resolve(rawName: trimmed, pid: pid, executablePath: execPath)

        cache[key] = CacheEntry(startTimeSec: startTime, identity: identity, lastSeen: uptime)
        if cache.count > 2048 {
            cache = cache.filter { uptime - $0.value.lastSeen <= 300 }
        }
        return identity
    }

    /// Deterministic resolution helper usable in unit tests without live PIDs.
    func resolve(rawName: String, pid: Int32, executablePath: String?) -> ResolvedAppIdentity {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)

        if let path = executablePath, !path.isEmpty {
            if let outerAppPath = Self.outermostAppBundlePath(from: path) {
                let meta = bundleMetadata(at: outerAppPath)
                return ResolvedAppIdentity(
                    displayName: meta.name,
                    bundleIdentifier: meta.bundleID,
                    bundlePath: outerAppPath,
                    isProxy: meta.isProxy
                )
            }

            let execName = URL(fileURLWithPath: path).lastPathComponent
            if let proxyName = Self.proxyExecutableNames[execName.lowercased()] {
                return ResolvedAppIdentity(displayName: proxyName, isProxy: true)
            }
            if let daemonName = Self.systemDaemons[execName] {
                return ResolvedAppIdentity(displayName: daemonName)
            }
            return Self.normalizeFallback(execName)
        }

        return Self.normalizeFallback(trimmed)
    }

    static func outermostAppBundlePath(from executablePath: String) -> String? {
        // Walk path components from root so nested helpers like
        // `/Applications/Lark.app/Contents/Frameworks/.../Lark Helper.app/...`
        // resolve to `/Applications/Lark.app`.
        let components = (executablePath as NSString).pathComponents
        var rebuilt: [String] = []
        for comp in components {
            rebuilt.append(comp)
            if comp.hasSuffix(".app") && comp != ".app" {
                return NSString.path(withComponents: rebuilt)
            }
        }
        return nil
    }

    private func bundleMetadata(at bundlePath: String) -> (name: String, bundleID: String?, isProxy: Bool) {
        if let cached = bundleCache[bundlePath] {
            return cached
        }
        let bundle = Bundle(path: bundlePath)
        let bundleID = bundle?.bundleIdentifier
        let localized = bundle?.localizedInfoDictionary
        let info = bundle?.infoDictionary
        let rawBundleName = (localized?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleDisplayName"] as? String)
            ?? (localized?["CFBundleName"] as? String)
            ?? (info?["CFBundleName"] as? String)

        let diskDisplayName: String = {
            let dn = FileManager.default.displayName(atPath: bundlePath)
            return dn.hasSuffix(".app") ? String(dn.dropLast(4)) : dn
        }()

        let chosen = (rawBundleName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? diskDisplayName
        let normalized = Self.canonicalAppName(chosen, bundleID: bundleID)
        let lowerID = (bundleID ?? "").lowercased()
        let lowerName = normalized.lowercased()
        let isProxy = Self.proxyBundleKeywords.contains { lowerID.contains($0) || lowerName.contains($0) }

        let result = (name: normalized, bundleID: bundleID, isProxy: isProxy)
        bundleCache[bundlePath] = result
        return result
    }

    private static func canonicalAppName(_ name: String, bundleID: String?) -> String {
        let lowerID = (bundleID ?? "").lowercased()
        if lowerID.contains("electron.lark") || name == "Lark" || name == "Feishu" || name == "飞书" {
            return "飞书 (Feishu)"
        }
        if lowerID == "com.tencent.xinwechat" || name == "WeChat" || name == "微信" {
            return "微信 (WeChat)"
        }
        if lowerID == "com.tencent.inputmethod.wetype" || name == "WeType" || name == "微信输入法" {
            return "微信输入法 (WeType)"
        }
        return name
    }

    static func normalizeFallback(_ raw: String) -> ResolvedAppIdentity {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if let proxyName = proxyExecutableNames[lower] {
            return ResolvedAppIdentity(displayName: proxyName, isProxy: true)
        }
        if lower.hasPrefix("clash") || lower.hasPrefix("verge-mihomo") || lower.hasPrefix("mihomo") {
            return ResolvedAppIdentity(displayName: "Clash (\(trimmed))", isProxy: true)
        }
        if let daemon = systemDaemons[trimmed] {
            return ResolvedAppIdentity(displayName: daemon)
        }

        if trimmed.hasPrefix("Lark") || trimmed.hasPrefix("Feishu") { return ResolvedAppIdentity(displayName: "飞书 (Feishu)") }
        if trimmed.hasPrefix("WeChat") { return ResolvedAppIdentity(displayName: "微信 (WeChat)") }
        if trimmed.hasPrefix("WeType") { return ResolvedAppIdentity(displayName: "微信输入法 (WeType)") }
        if trimmed.hasPrefix("Google Chrome") { return ResolvedAppIdentity(displayName: "Google Chrome") }
        if trimmed.hasPrefix("Notion") { return ResolvedAppIdentity(displayName: "Notion") }
        if trimmed.hasPrefix("Safari") { return ResolvedAppIdentity(displayName: "Safari") }
        if trimmed.hasPrefix("node") { return ResolvedAppIdentity(displayName: "Node.js") }
        if trimmed.hasPrefix("python") { return ResolvedAppIdentity(displayName: "Python") }
        if trimmed.hasPrefix("Code Helper") { return ResolvedAppIdentity(displayName: "VS Code") }
        if trimmed.hasPrefix("Telegram") { return ResolvedAppIdentity(displayName: "Telegram") }
        if trimmed.hasPrefix("DingTalk") { return ResolvedAppIdentity(displayName: "钉钉") }
        if trimmed.hasPrefix("QQ") { return ResolvedAppIdentity(displayName: "QQ") }

        if trimmed.hasSuffix(" Helper") {
            return ResolvedAppIdentity(displayName: String(trimmed.dropLast(7)))
        }
        if trimmed.hasSuffix("Helper") {
            return ResolvedAppIdentity(displayName: String(trimmed.dropLast(6)))
        }
        return ResolvedAppIdentity(displayName: trimmed)
    }

    private static func executablePath(pid: Int32) -> String? {
        // MAXPATHLEN on macOS is 1024; PROC_PIDPATHINFO_MAXSIZE is 4096.
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func processStartTimeSec(pid: Int32) -> Int64 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard ret == size else { return 0 }
        return Int64(info.pbi_start_tvsec)
    }
}
