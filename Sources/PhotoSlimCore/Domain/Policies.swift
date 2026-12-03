import Foundation

/// 処理方針の判定(純粋関数。テスト容易性のためPhotoKit等から分離)。
public enum PhotoPolicy {
    public enum Decision: Equatable, Sendable {
        case process(PhotoOutputType, forced: Bool)   // forced = 容量以下でも形式変換する
        case skipAlreadySmall
        case skipNoConversion                         // 形式のみ変換だが変換先が元と同じ
        case exclude(SpecialKind?)
    }

    public enum PhotoOutputType: String, Sendable, Equatable { case jpeg, heic }

    /// この原本に対する目標バイト数(容量探索を行うモードのみ)。
    public static func targetBytes(settings: PhotoSettings, originalBytes: Int64) -> Int64? {
        switch settings.mode {
        case .targetSize: return settings.targetBytes
        case .reduction:
            guard settings.reductionPercent > 0, settings.reductionPercent < 100 else { return nil }
            return Int64((Double(originalBytes) * (1 - settings.reductionPercent / 100)).rounded(.down))
        case .autoQuality, .convertOnly: return nil
        }
    }

    public static func outputType(for src: PhotoFormat, settings: PhotoSettings) -> PhotoOutputType {
        switch settings.outputFormat {
        case .jpeg: .jpeg
        case .heic: .heic
        case .keepOriginal: src == .heic ? .heic : .jpeg   // PNGは写真向けのJPEGへ変換
        }
    }

    public static func decide(asset: MediaAsset, originalBytes: Int64, settings: PhotoSettings) -> Decision {
        if !asset.isProcessable { return .exclude(asset.exclusionReason) }
        guard let src = asset.photoFormat else { return .exclude(nil) }
        let out = outputType(for: src, settings: settings)
        // PNGは常に別形式へ変換される。HEIC<->JPEGは形式が変わる場合のみ。
        let converting = src == .png || (src == .heic) != (out == .heic)
        switch settings.mode {
        case .convertOnly:
            return converting ? .process(out, forced: true) : .skipNoConversion
        case .autoQuality:
            return .process(out, forced: converting)
        case .targetSize, .reduction:
            if converting { return .process(out, forced: true) }
            if let t = targetBytes(settings: settings, originalBytes: originalBytes), originalBytes <= t { return .skipAlreadySmall }
            return .process(out, forced: false)
        }
    }

    /// 結果を保存してよいか。変換のみ以外では原本より小さくない結果は保存しない。
    public static func shouldSave(outputBytes: Int64, originalBytes: Int64, mode: PhotoProcessingMode) -> Bool {
        mode == .convertOnly || outputBytes < originalBytes
    }
}

/// 原本削除の適格性判定(仕様8章)。
public enum DeletionPolicy {
    public static func isEligible(_ r: CompressionItemResult, currentModificationDate: Date?) -> Bool {
        guard r.state == .succeeded || r.state == .savedUnverified else { return false }
        guard r.state == .succeeded, r.newID != nil, let v = r.verification, v.passesForDeletion else { return false }
        guard r.deletion == .notRequested || r.deletion == .eligible || r.deletion == .denied || r.deletion == .failed else { return false }
        // 原本がジョブ開始後に変更された、または判定不能な場合は対象外
        guard let start = r.originalModificationDate, let now = currentModificationDate else { return false }
        return abs(start.timeIntervalSince(now)) < 0.001
    }
}
