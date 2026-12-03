import Foundation
import Darwin

/// 单个网卡的 64 位原生硬件统计快照
public struct InterfaceSnapshot64: Sendable {
    public let name: String
    public let bytesIn: UInt64
    public let bytesOut: UInt64
    public let packetsIn: UInt64
    public let packetsOut: UInt64
    public let timestamp: Date
    public var interfaceIndex: UInt32? = nil
    public var flags: UInt32 = 0
}

/// Tier 1: 基于 macOS XNU 内核 sysctl(NET_RT_IFLIST2) 的顶级网络采集器
/// 特点：
/// 1. 原生 64 位无符号整型 (u_int64_t)，避免 32 位 (4.29GB) 溢出问题
/// 2. 预分配复用缓冲区机制 (Reusable Buffer)，单次系统调用批量考入内核路由数据，复用路由消息缓冲区
/// 3. 与 macOS 活动监视器、netstat 同源机制
public final class SysctlNetworkCollector {
    private var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
    private var buffer: [UInt8] = []

    public init() {
        // 初始预分配 8KB 缓冲区，可容纳数十张网卡的 if_msghdr2 结构
        self.buffer = [UInt8](repeating: 0, count: 8192)
    }

    /// 执行一次高性能批量采集，获取所有活跃接口的 64 位快照映射表
    public func collectAllInterfaces() -> [String: InterfaceSnapshot64] {
        // Most polls need one syscall. Query the required size only when interfaces outgrow the buffer.
        var actualLen = buffer.count
        if sysctl(&mib, 6, &buffer, &actualLen, nil, 0) < 0 {
            guard errno == ENOMEM else { return [:] }
            var required = 0
            guard sysctl(&mib, 6, nil, &required, nil, 0) == 0, required > 0 else { return [:] }
            buffer = [UInt8](repeating: 0, count: max(required + 4096, buffer.count * 2))
            actualLen = buffer.count
            guard sysctl(&mib, 6, &buffer, &actualLen, nil, 0) == 0 else { return [:] }
        }

        var results: [String: InterfaceSnapshot64] = [:]
        let now = Date()

        let valid = buffer.withUnsafeBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress else { return false }
            var offset = 0
            let headerSize = MemoryLayout<if_msghdr2>.stride
            let nameOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
            while offset < actualLen {
                guard offset + 4 <= actualLen else { return false }
                let msgLen = Int(base.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard msgLen >= 4, offset + msgLen <= actualLen else { return false }
                let type = base.load(fromByteOffset: offset + 3, as: UInt8.self)
                if type == RTM_IFINFO2 {
                    guard msgLen >= headerSize + nameOffset else { return false }
                    let msg = base.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let sdlOffset = offset + headerSize
                    let sdlLength = Int(base.load(fromByteOffset: sdlOffset, as: UInt8.self))
                    let family = base.load(fromByteOffset: sdlOffset + 1, as: UInt8.self)
                    let nameLength = Int(base.load(fromByteOffset: sdlOffset + 5, as: UInt8.self))
                    guard family == AF_LINK, nameLength > 0,
                          nameOffset + nameLength <= sdlLength,
                          headerSize + sdlLength <= msgLen else { return false }
                    // Decode directly from the message, not a copied fixed-size sockaddr tuple.
                    let nameBytes = UnsafeRawBufferPointer(start: base.advanced(by: sdlOffset + nameOffset), count: nameLength)
                    let name = String(decoding: nameBytes, as: UTF8.self)
                    results[name] = InterfaceSnapshot64(name: name,
                        bytesIn: msg.ifm_data.ifi_ibytes, bytesOut: msg.ifm_data.ifi_obytes,
                        packetsIn: msg.ifm_data.ifi_ipackets, packetsOut: msg.ifm_data.ifi_opackets,
                        timestamp: now, interfaceIndex: UInt32(msg.ifm_index),
                        flags: UInt32(bitPattern: msg.ifm_flags))
                }
                offset += msgLen
            }
            return true
        }
        guard valid else { return [:] }

        return results
    }
}
