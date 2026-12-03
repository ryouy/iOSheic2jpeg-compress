import Foundation
import PhotoSlimCore

/// 日本語を原文キーとするString Catalog(Resources/Localizable.xcstrings)を参照する。
/// 英訳は Scripts/gen_strings.py で生成。
func loc(_ key: String) -> String {
    NSLocalizedString(key, bundle: LanguageStore.bundle, comment: "")
}

func loc(_ key: String, _ args: CVarArg...) -> String {
    String(format: NSLocalizedString(key, bundle: LanguageStore.bundle, comment: ""),
           locale: LanguageStore.locale, arguments: args)
}

/// アプリ内の言語設定。system = 端末の言語に従う。
enum AppLanguage: String, CaseIterable, Identifiable, Codable {
    case system, ja, en
    var id: String { rawValue }
    /// 各言語の自称で表示する(今どの言語になっていても選べるように)
    var displayName: String {
        switch self { case .system: loc("language.system"); case .ja: "日本語"; case .en: "English" }
    }
}

/// loc() が参照するバンドルを切り替える。メインスレッドから設定し、読み取りは任意のスレッドから行う。
enum LanguageStore {
    nonisolated(unsafe) private(set) static var bundle: Bundle = .module
    nonisolated(unsafe) private(set) static var locale: Locale = .current

    static func apply(_ lang: AppLanguage) {
        switch lang {
        case .system:
            bundle = .module; locale = .current
        case .ja, .en:
            // String CatalogはXcodeのビルドで <lang>.lproj に展開される。無い環境(swift test等)は既定バンドルにフォールバック。
            bundle = Bundle.module.path(forResource: lang.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .module
            locale = Locale(identifier: lang.rawValue)
        }
    }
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
