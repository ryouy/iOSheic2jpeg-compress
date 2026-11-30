import Foundation

/// 容量単位。仕様: KB = 1,000 bytes, MB = 1,000,000 bytes。
public enum ByteUnit {
    public static let kb: Int64 = 1_000
    public static let mb: Int64 = 1_000_000

    public static func bytes(megabytes: Double) -> Int64 { Int64((megabytes * Double(mb)).rounded(.down)) }
    public static func bytes(kilobytes: Double) -> Int64 { Int64((kilobytes * Double(kb)).rounded(.down)) }

    public static func format(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .decimal   // 1000ベース
        return f.string(fromByteCount: bytes)
    }
}

/// 任意入力値の検証(正の有限値)。
public enum InputValidation {
    public static func positiveFinite(_ v: Double) -> Bool { v.isFinite && v > 0 }
}
