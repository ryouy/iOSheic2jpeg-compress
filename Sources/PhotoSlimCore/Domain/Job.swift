import Foundation

public enum ItemState: String, Codable, Sendable {
    case pending, fetching, encoding, validating, saving
    case savedUnverified, succeeded, skipped, targetUnreachable, failed, cancelled

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .skipped, .targetUnreachable, .failed, .cancelled, .savedUnverified: true
        default: false
        }
    }
    /// 新規アセットが保存されている状態
    public var hasSavedCopy: Bool { self == .succeeded || self == .savedUnverified }
}

/// 処理状態とは独立した原本削除の状態。
public enum OriginalDeletionState: String, Codable, Sendable {
    case notRequested, eligible, requested, deleted, denied, failed, ineligible
}

public enum ItemErrorCode: String, Codable, Sendable {
    case unsupportedFormat, specialAsset, iCloudNotAllowed, networkUnavailable
    case fetchFailed, encodeFailed, validationFailed, saveFailed, deleteFailed
    case insufficientStorage, permissionLost, targetUnreachable, notSmaller
    case alreadySmallEnough, cancelled, metadataMismatch, originalChanged, unknown
    case alreadyProcessed, noConversionNeeded, thermalStop
}

public struct VerificationResult: Codable, Sendable, Hashable {
    public var sizeWithinLimit: Bool
    public var decodable: Bool
    public var orientationOK: Bool
    public var dateOK: Bool?          // nil = 検証対象外(保持OFF等)
    public var locationOK: Bool?
    public var durationOK: Bool?      // 動画のみ
    public var audioOK: Bool?         // 動画のみ
    /// 保存後にPHAsset側を再取得して確認できたか。
    public var postSaveVerified: Bool

    public init(sizeWithinLimit: Bool = false, decodable: Bool = false, orientationOK: Bool = false,
                dateOK: Bool? = nil, locationOK: Bool? = nil, durationOK: Bool? = nil,
                audioOK: Bool? = nil, postSaveVerified: Bool = false) {
        self.sizeWithinLimit = sizeWithinLimit; self.decodable = decodable
        self.orientationOK = orientationOK; self.dateOK = dateOK; self.locationOK = locationOK
        self.durationOK = durationOK; self.audioOK = audioOK; self.postSaveVerified = postSaveVerified
    }

    /// 保持必須メタデータを含め、原本削除に足る検証が通っているか。
    public var passesForDeletion: Bool {
        sizeWithinLimit && decodable && orientationOK && postSaveVerified
            && (dateOK ?? true) && (locationOK ?? true)
            && (durationOK ?? true) && (audioOK ?? true)
    }
}

/// メタデータ1項目の保持状況。「元に無い情報は付与しない」ため notPresent を区別する。
public enum Preservation: String, Codable, Sendable {
    case kept            // 元にあり、新しい項目にも保持
    case notPresent      // 元に存在しない(新規付与していない)
    case removedByUser   // 設定で保持OFF → 除去済み
    case lost            // 保持すべきだが失われた/検証不一致
    case unverified      // 検証できなかった
}

/// 比較画面・結果に表示する保持状況。画像ファイル内部とPhotoKit(PHAsset)側を区別する。
public struct PreservationReport: Codable, Sendable, Hashable {
    public var fileDate: Preservation = .unverified
    public var assetDate: Preservation = .unverified
    public var fileLocation: Preservation = .unverified
    public var assetLocation: Preservation = .unverified
    public var altitude: Preservation = .unverified
    public var timeZone: Preservation = .unverified
    public var cameraInfo: Preservation = .unverified   // カメラ・レンズ・ISO・シャッター・絞り
    public var favorite: Preservation = .unverified
    public var albums: Preservation = .unverified
    public var hdrDropped = false                       // HDRゲインマップを破棄してSDR出力した
    public init() {}

    /// 撮影日時・位置情報(必須メタデータ)が失われていないか
    public var essentialLost: Bool { [fileDate, assetDate, fileLocation, assetLocation].contains(.lost) }
}

public struct CompressionItemResult: Codable, Sendable, Identifiable, Hashable {
    public var id: String { originalID }
    public let originalID: String
    public let kind: MediaKind
    public var newID: String?
    public var originalBytes: Int64?
    public var outputBytes: Int64?
    public var state: ItemState
    public var errorCode: ItemErrorCode?
    public var verification: VerificationResult?
    public var deletion: OriginalDeletionState
    public var originalModificationDate: Date?   // ジョブ開始時点。削除前の再照合に使う
    public var appliedDescription: String?       // 例: "JPEG q0.82 3024px"
    public var attempts: Int
    /// 保存途中で中断され結果が不明な項目。自動再試行せず手動確認とする(仕様9章)。
    public var needsManualReview: Bool
    public var preservation: PreservationReport?
    /// ライブラリへ保存しない(共有のみ)場合に保持する出力ファイルの相対パス(Outputs配下)
    public var outputFile: String?

    public init(originalID: String, kind: MediaKind, newID: String? = nil, originalBytes: Int64? = nil,
                outputBytes: Int64? = nil, state: ItemState = .pending, errorCode: ItemErrorCode? = nil,
                verification: VerificationResult? = nil, deletion: OriginalDeletionState = .notRequested,
                originalModificationDate: Date? = nil, appliedDescription: String? = nil, attempts: Int = 0,
                needsManualReview: Bool = false, preservation: PreservationReport? = nil, outputFile: String? = nil) {
        self.originalID = originalID; self.kind = kind; self.newID = newID
        self.originalBytes = originalBytes; self.outputBytes = outputBytes; self.state = state
        self.errorCode = errorCode; self.verification = verification; self.deletion = deletion
        self.originalModificationDate = originalModificationDate
        self.appliedDescription = appliedDescription; self.attempts = attempts
        self.needsManualReview = needsManualReview; self.preservation = preservation; self.outputFile = outputFile
    }

    /// 論理的な削減量(原本削除後に初めて端末容量へ反映され得る)。
    public var potentialSavings: Int64? {
        guard state.hasSavedCopy, let o = originalBytes, let n = outputBytes else { return nil }
        return o - n
    }
}

public enum JobStatus: String, Codable, Sendable {
    case running, completed, cancelled, interrupted
}

public struct JobTotals: Codable, Sendable, Hashable {
    public var succeeded = 0, unreached = 0, failed = 0, skipped = 0, cancelled = 0, pending = 0
    public var originalBytes: Int64 = 0
    public var outputBytes: Int64 = 0
    public var potentialSavings: Int64 { originalBytes - outputBytes }
    public init() {}
}

public struct CompressionJob: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var targetIDs: [String]             // 開始時スナップショット
    public var settings: CompressionSettings   // 設定スナップショット
    public let createdAt: Date
    public var status: JobStatus
    public var results: [CompressionItemResult]
    public var finishedAt: Date?

    public init(id: UUID = UUID(), targetIDs: [String], settings: CompressionSettings,
                createdAt: Date = Date(), status: JobStatus = .running,
                results: [CompressionItemResult], finishedAt: Date? = nil) {
        self.id = id; self.targetIDs = targetIDs; self.settings = settings
        self.createdAt = createdAt; self.status = status; self.results = results; self.finishedAt = finishedAt
    }

    /// 集計は完了分(保存コピーがあるもの)の実測値のみ。
    public var totals: JobTotals {
        var t = JobTotals()
        for r in results {
            switch r.state {
            case .succeeded, .savedUnverified: t.succeeded += 1
            case .targetUnreachable: t.unreached += 1
            case .failed: t.failed += 1
            case .skipped: t.skipped += 1
            case .cancelled: t.cancelled += 1
            default: t.pending += 1
            }
            if r.state.hasSavedCopy, let o = r.originalBytes, let n = r.outputBytes {
                t.originalBytes += o; t.outputBytes += n
            }
        }
        return t
    }
}
