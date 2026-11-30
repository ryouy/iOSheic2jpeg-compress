import Foundation
import PhotoSlimCore

/// 日本語を原文キーとするString Catalog(Resources/Localizable.xcstrings)を参照する。
/// 英訳は Scripts/gen_strings.py で生成。
func loc(_ key: String) -> String {
    NSLocalizedString(key, bundle: .module, comment: "")
}

func loc(_ key: String, _ args: CVarArg...) -> String {
    String(format: NSLocalizedString(key, bundle: .module, comment: ""), arguments: args)
}

func bytesText(_ b: Int64?) -> String { b.map { ByteUnit.format($0) } ?? "—" }

extension SpecialKind {
    var localizedReason: String { loc(reasonKey) }
}

extension ItemState {
    var localizedName: String {
        switch self {
        case .pending: loc("state.pending")
        case .fetching: loc("state.fetching")
        case .encoding: loc("state.encoding")
        case .validating: loc("state.validating")
        case .saving: loc("state.saving")
        case .savedUnverified: loc("state.savedUnverified")
        case .succeeded: loc("state.succeeded")
        case .skipped: loc("state.skipped")
        case .targetUnreachable: loc("state.targetUnreachable")
        case .failed: loc("state.failed")
        case .cancelled: loc("state.cancelled")
        }
    }
}

extension ItemErrorCode {
    var localizedName: String { loc("error.\(rawValue)") }
}

extension OriginalDeletionState {
    var localizedName: String { loc("deletion.\(rawValue)") }
}
