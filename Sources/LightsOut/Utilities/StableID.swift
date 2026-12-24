import Foundation

/// 跨启动稳定的 ID 生成工具。
///
/// Swift 的 `hashValue` 每次启动都会随机化（`Hasher` 带随机种子），
/// 不能用来生成需要持久化的 ID（本地文件、搜索结果、历史去重等），
/// 否则每次打开 App 同一内容都会变成新 ID。
/// 这里用 FNV-1a 64 位摘要：纯函数、结果只取决于输入字节，
/// 同一输入在任何一次启动、任何一台设备上都得到相同 ID。
///
/// 用法（替换原有的 `hashValue` 拼接）：
/// ```swift
/// // 旧："local-item-\(url.path.hashValue)"   // 每次启动都变
/// let id = StableID.stableID(prefix: "local-item", value: url.path)
///
/// // 多个字段组合时用 components，避免简单拼接产生歧义（"ab"+"c" 与 "a"+"bc"）
/// let searchID = StableID.stableID(prefix: "ps", components: [sourceName, url])
/// ```
enum StableID {
    /// FNV-1a 64 位偏移基数与质数（官方参数，不要改动，否则已有 ID 全部失效）。
    private static let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    /// 计算字符串的 FNV-1a 64 位摘要。空字符串返回偏移基数本身。
    static func fnv1a64(_ value: String) -> UInt64 {
        var hash = offsetBasis
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return hash
    }

    /// 摘要的 16 位小写十六进制表示（补零，保证长度固定、排序稳定）。
    static func hexDigest(_ value: String) -> String {
        String(format: "%016llx", fnv1a64(value))
    }

    /// 生成带前缀的稳定 ID，例如 `local-item-85944171f73967e8`。
    /// 前缀为空时只返回摘要本身。
    static func stableID(prefix: String, value: String) -> String {
        let digest = hexDigest(value)
        return prefix.isEmpty ? digest : "\(prefix)-\(digest)"
    }

    /// 由多个字段组合生成稳定 ID。字段间用单元分隔符连接，
    /// 避免不同字段划分拼出同一字符串导致 ID 冲突。
    static func stableID(prefix: String, components: [String]) -> String {
        // Length-prefix each field so [] and [""] (and any repartitioning
        // of the same characters) cannot collide.
        let encoded = "\(components.count)" + components
            .map { "\u{1F}\($0.utf8.count):\($0)" }
            .joined()
        return stableID(prefix: prefix, value: encoded)
    }
}
