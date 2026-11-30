import Foundation

/// 処理中エラー。ログには個人情報(座標・ファイル名)を含めない。
public enum PipelineError: Error, Sendable, Equatable {
    case unsupported(SpecialKind?)
    case iCloudDownloadNotAllowed
    case network
    case fetch(String)
    case encode(String)
    case validation(String)
    case save(String)
    case insufficientStorage(required: Int64, available: Int64)
    case permission
    case cancelled

    public var code: ItemErrorCode {
        switch self {
        case .unsupported(let k): k == nil ? .unsupportedFormat : .specialAsset
        case .iCloudDownloadNotAllowed: .iCloudNotAllowed
        case .network: .networkUnavailable
        case .fetch: .fetchFailed
        case .encode: .encodeFailed
        case .validation: .validationFailed
        case .save: .saveFailed
        case .insufficientStorage: .insufficientStorage
        case .permission: .permissionLost
        case .cancelled: .cancelled
        }
    }
}
