import Foundation

public enum Formatter {
    /// 极致紧凑格式化（专门用于菜单栏上下双行排版，宽度缩减约一半）
    /// 规则：
    /// < 1 KB: 0B / 512B
    /// < 1 MB: 12.5K / 250K
    /// < 1 GB: 12.4M / 450M
    /// < 1 TB: 1.2G / 15.4G
    /// >= 1 TB: 1.2T
    public static func formatSuperCompact(bytes: UInt64) -> String {
        let b = Double(bytes)
        let kb: Double = 1024
        let mb: Double = kb * 1024
        let gb: Double = mb * 1024
        let tb: Double = gb * 1024

        if b < kb {
            return "\(bytes)B"
        } else if b < mb {
            let val = b / kb
            return String(format: val >= 100 ? "%.0fK" : "%.1fK", val)
        } else if b < gb {
            let val = b / mb
            return String(format: val >= 100 ? "%.0fM" : "%.1fM", val)
        } else if b < tb {
            let val = b / gb
            return String(format: val >= 100 ? "%.0fG" : "%.1fG", val)
        } else {
            let val = b / tb
            return String(format: "%.1fT", val)
        }
    }

    /// 紧凑格式化字节大小，适合菜单栏有限空间
    /// 规则：
    /// < 1 KB: 0 B 或 纯字节
    /// < 1 MB: %.1f KB
    /// < 1 GB: %.1f MB
    /// >= 1 GB: %.2f GB
    public static func formatCompact(bytes: UInt64) -> String {
        let b = Double(bytes)
        let kb: Double = 1024
        let mb: Double = kb * 1024
        let gb: Double = mb * 1024
        let tb: Double = gb * 1024

        if b < kb {
            return "\(bytes) B"
        } else if b < mb {
            let val = b / kb
            return String(format: val >= 100 ? "%.0f KB" : "%.1f KB", val)
        } else if b < gb {
            let val = b / mb
            return String(format: val >= 100 ? "%.0f MB" : "%.1f MB", val)
        } else if b < tb {
            let val = b / gb
            return String(format: "%.2f GB", val)
        } else {
            let val = b / tb
            return String(format: "%.2f TB", val)
        }
    }

    /// 详细格式化（用于下拉菜单明细展示）
    public static func formatDetailed(bytes: UInt64) -> String {
        let b = Double(bytes)
        let kb: Double = 1024
        let mb: Double = kb * 1024
        let gb: Double = mb * 1024
        let tb: Double = gb * 1024

        if b < mb {
            return String(format: "%.2f KB (%llu 字节)", b / kb, bytes)
        } else if b < gb {
            return String(format: "%.2f MB (%llu 字节)", b / mb, bytes)
        } else if b < tb {
            return String(format: "%.3f GB", b / gb)
        } else {
            return String(format: "%.3f TB", b / tb)
        }
    }
}
