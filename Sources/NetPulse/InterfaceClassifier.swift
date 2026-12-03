import Foundation
import Darwin
import SystemConfiguration

/// Monotonic dual-clock reading:
/// - `monotonic`: continuous time including system sleep (`CLOCK_MONOTONIC_RAW`)
/// - `uptime`: active awake time excluding system sleep (`CLOCK_UPTIME_RAW`)
public struct MonotonicSample: Sendable, Equatable {
    public let monotonic: TimeInterval
    public let uptime: TimeInterval

    public init(monotonic: TimeInterval, uptime: TimeInterval) {
        self.monotonic = monotonic
        self.uptime = uptime
    }

    public static func current() -> MonotonicSample {
        let monoNs = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let upNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return MonotonicSample(
            monotonic: Double(monoNs) / 1_000_000_000.0,
            uptime: Double(upNs) / 1_000_000_000.0
        )
    }
}

/// Hardware / logical role of a BSD network interface.
public enum InterfaceKind: String, Codable, Sendable {
    case wifi
    case wired
    case cellular
    case tunnel
    case bridge
    case loopback
    case peerToPeer
    case other

    public var isExternalPhysical: Bool {
        switch self {
        case .wifi, .wired, .cellular:
            return true
        case .tunnel, .bridge, .loopback, .peerToPeer, .other:
            return false
        }
    }
}

/// Classifies BSD interfaces using SystemConfiguration hardware metadata + kernel flags.
/// Falls back cleanly for synthetic test interfaces (e.g. `en0`, `utun0`).
public final class InterfaceClassifier {
    private var cachedKinds: [String: InterfaceKind] = [:]
    private var lastRefresh: TimeInterval = -1000
    private let refreshInterval: TimeInterval = 30

    public init() {}

    public func classify(name: String, flags: UInt32 = 0, nowMonotonic: TimeInterval = MonotonicSample.current().monotonic) -> InterfaceKind {
        if (flags & UInt32(IFF_LOOPBACK)) != 0 || name.hasPrefix("lo") {
            return .loopback
        }
        if name.hasPrefix("awdl") || name.hasPrefix("llw") || name.hasPrefix("anpi")
            || (name.hasPrefix("ap") && name.dropFirst(2).allSatisfy(\.isNumber)) {
            return .peerToPeer
        }
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")
            || name.hasPrefix("gif") || name.hasPrefix("stf") {
            return .tunnel
        }
        if name.hasPrefix("bridge") {
            return .bridge
        }

        if nowMonotonic - lastRefresh >= refreshInterval {
            refreshMetadata(at: nowMonotonic)
        }

        if let known = cachedKinds[name] {
            return known
        }
        if (flags & UInt32(IFF_POINTOPOINT)) != 0 {
            return .tunnel
        }
        // Fallback for unit tests or transient BSD en* interfaces not yet registered in SCNetworkInterface.
        if name.hasPrefix("en") {
            return .wired
        }
        return .other
    }

    public func invalidate() {
        lastRefresh = -1000
    }

    private func refreshMetadata(at nowMonotonic: TimeInterval) {
        lastRefresh = nowMonotonic
        guard let list = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return }
        var map: [String: InterfaceKind] = [:]
        for iface in list {
            guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String? else { continue }
            let rawType = (SCNetworkInterfaceGetInterfaceType(iface) as String?) ?? ""
            if rawType == (kSCNetworkInterfaceTypeIEEE80211 as String) {
                map[bsd] = .wifi
            } else if rawType == (kSCNetworkInterfaceTypeEthernet as String) {
                map[bsd] = .wired
            } else if rawType == (kSCNetworkInterfaceTypeWWAN as String) {
                map[bsd] = .cellular
            } else if rawType == "Bridge"
                        || rawType == (kSCNetworkInterfaceTypeBond as String)
                        || rawType == (kSCNetworkInterfaceTypeVLAN as String) {
                map[bsd] = .bridge
            } else if rawType == (kSCNetworkInterfaceTypePPP as String)
                        || rawType == (kSCNetworkInterfaceTypeL2TP as String)
                        || rawType == (kSCNetworkInterfaceTypeIPSec as String) {
                map[bsd] = .tunnel
            } else {
                map[bsd] = .other
            }
        }
        cachedKinds = map
    }
}
