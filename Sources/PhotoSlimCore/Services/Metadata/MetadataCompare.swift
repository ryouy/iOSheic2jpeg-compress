import Foundation
import AVFoundation

public enum MetadataCompare {
    /// 撮影日時の許容差(出力形式の精度: 初期値1秒)
    public static let dateTolerance: TimeInterval = 1.0
    /// GPS座標の許容差(丸め誤差: 初期値1m程度)
    public static let locationToleranceMeters: Double = 1.5

    public static func sameDate(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.timeIntervalSince(b)) <= dateTolerance
    }

    public static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * 111_320
        let dLon = (lon2 - lon1) * 111_320 * cos((lat1 + lat2) / 2 * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }

    public static func sameLocation(_ lat1: Double?, _ lon1: Double?, _ lat2: Double?, _ lon2: Double?) -> Bool {
        guard let lat1, let lon1, let lat2, let lon2 else { return false }
        return distanceMeters(lat1: lat1, lon1: lon1, lat2: lat2, lon2: lon2) <= locationToleranceMeters
    }
}

/// 動画ファイル内メタデータの読み取り(検証用)。
public enum VideoMetadataReader {
    public static func read(url: URL) async -> (date: Date?, latitude: Double?, longitude: Double?) {
        let asset = AVURLAsset(url: url)
        var date: Date?
        if let item = try? await asset.load(.creationDate) { date = try? await item.load(.dateValue) }
        var lat: Double?, lon: Double?
        let items = (try? await asset.load(.metadata)) ?? []
        for item in items where item.identifier == .quickTimeMetadataLocationISO6709 || item.commonKey == .commonKeyLocation {
            if let s = try? await item.load(.stringValue), let (a, o) = parseISO6709(s) { lat = a; lon = o; break }
        }
        return (date, lat, lon)
    }

    /// "+35.6812+139.7671+012.000/" → (lat, lon)
    public static func parseISO6709(_ s: String) -> (Double, Double)? {
        var parts: [Double] = []
        var cur = ""
        for ch in s {
            if (ch == "+" || ch == "-"), !cur.isEmpty { if let v = Double(cur) { parts.append(v) }; cur = "" }
            if ch == "/" { break }
            cur.append(ch)
        }
        if !cur.isEmpty, let v = Double(cur) { parts.append(v) }
        return parts.count >= 2 ? (parts[0], parts[1]) : nil
    }
}
