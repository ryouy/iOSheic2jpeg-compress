import Foundation

/// 写真の容量探索(仕様5.2 手順3-4)。エンコードはクロージャで注入し純粋にテスト可能。
public struct SizeSearch {
    public struct Trial: Sendable, Equatable {
        public let quality: Double
        public let longEdge: Int
        public let bytes: Int64
    }

    public struct Outcome: Sendable {
        public let best: Trial?           // 上限以下で最高品質の候補
        public let trials: [Trial]        // 実測値を全て保持
    }

    /// - Parameters:
    ///   - originalLongEdge: 元の長辺
    ///   - encode: (品質, 長辺) → 実測バイト数
    public static func run(settings: PhotoSettings, originalLongEdge: Int,
                           encode: (Double, Int) throws -> Int64) rethrows -> Outcome {
        var trials: [Trial] = []
        var edge = initialEdge(settings: settings, originalLongEdge: originalLongEdge)
        let minEdge = min(settings.minLongEdge, edge)   // 小さい入力は拡大しない
        var level = 0
        while true {
            if let hit = try searchQuality(settings: settings, edge: edge, encode: encode, trials: &trials) {
                return Outcome(best: hit, trials: trials)
            }
            level += 1
            if level > settings.maxDownscaleSteps { break }
            let next = Int((Double(edge) * settings.downscaleStep).rounded(.down))
            if next < minEdge || next >= edge {
                // 最小長辺ちょうどを一度だけ試す
                if edge > minEdge { edge = minEdge; continue }
                break
            }
            edge = next
        }
        return Outcome(best: nil, trials: trials)
    }

    static func initialEdge(settings: PhotoSettings, originalLongEdge: Int) -> Int {
        switch settings.resolution {
        case .keepOriginal: originalLongEdge
        case .maxLongEdge(let m): min(m, originalLongEdge)
        }
    }

    /// 品質 maxQuality…minQuality を探索。容量は単調とは限らないため、
    /// 二分探索で得た全試行の実測から「上限以下で最高品質」を選ぶ。
    static func searchQuality(settings: PhotoSettings, edge: Int,
                              encode: (Double, Int) throws -> Int64,
                              trials: inout [Trial]) rethrows -> Trial? {
        let target = settings.targetBytes
        var local: [Trial] = []
        func probe(_ q: Double) throws -> Trial {
            let q = (q * 1000).rounded() / 1000
            if let t = local.first(where: { $0.quality == q }) { return t }
            let t = Trial(quality: q, longEdge: edge, bytes: try encode(q, edge))
            local.append(t); trials.append(t)
            return t
        }
        var lo = settings.minQuality, hi = settings.maxQuality
        var count = 0
        // 最高品質で達成できるならそれが最良
        let top = try probe(hi); count += 1
        if top.bytes <= target { return top }
        // 最低品質でも超えるなら、この解像度では達成不能
        let bottom = try probe(lo); count += 1
        if bottom.bytes > target { return nil }
        while count < settings.maxIterationsPerResolution, hi - lo > 0.005 {
            let mid = (lo + hi) / 2
            let t = try probe(mid); count += 1
            if t.bytes <= target { lo = mid } else { hi = mid }
        }
        return local.filter { $0.bytes <= target }.max { $0.quality < $1.quality }
    }
}
