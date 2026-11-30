import Testing
import Foundation
@testable import PhotoSlimCore

/// String Catalog(Localizable.xcstrings)の網羅性検査。
/// 注: 実行時の解決はXcodeがxcstringsを.lprojへコンパイルして初めて行われる(Command Line Toolsのみの環境では不可)。
/// そのためここではカタログのJSONを直接検査する。
@Suite("ローカライズ・カタログ")
struct LocalizationTests {
    func catalog() throws -> [String: [String: Any]] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PhotoSlimUI/Resources/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(json["sourceLanguage"] as? String == "ja")
        return json["strings"] as! [String: [String: Any]]
    }

    func value(_ c: [String: [String: Any]], _ key: String, _ lang: String) -> String? {
        let locs = c[key]?["localizations"] as? [String: Any]
        return ((locs?[lang] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
    }

    @Test func dynamicKeysHaveJapaneseAndEnglish() throws {
        let c = try catalog()
        var keys: [String] = []
        keys += [ItemErrorCode.unsupportedFormat, .specialAsset, .iCloudNotAllowed, .networkUnavailable, .fetchFailed, .encodeFailed,
                 .validationFailed, .saveFailed, .deleteFailed, .insufficientStorage, .permissionLost, .targetUnreachable,
                 .notSmaller, .alreadySmallEnough, .cancelled, .metadataMismatch, .originalChanged, .unknown,
                 .alreadyProcessed, .noConversionNeeded, .thermalStop].map { "error.\($0.rawValue)" }
        keys += SpecialKind.allCases.map(\.reasonKey)
        keys += [ItemState.pending, .fetching, .encoding, .validating, .saving, .savedUnverified, .succeeded, .skipped, .targetUnreachable, .failed, .cancelled].map { "state.\($0.rawValue)" }
        keys += [OriginalDeletionState.notRequested, .eligible, .requested, .deleted, .denied, .failed, .ineligible].map { "deletion.\($0.rawValue)" }
        keys += [AuthorizationState.notDetermined, .denied, .restricted, .limited, .authorized].map { "auth.\($0.rawValue)" }
        keys += [Preservation.kept, .notPresent, .removedByUser, .lost, .unverified].map { "pres.\($0.rawValue)" }
        keys += ["mode.targetSize", "mode.reduction", "mode.auto", "mode.convertOnly", "wait.thermal.serious", "wait.memory.warning"]
        keys += [JobStatus.running, .completed, .cancelled, .interrupted].map { "jobstatus.\($0.rawValue)" }
        for k in keys {
            #expect(value(c, k, "ja") != nil, "missing ja: \(k)")
            #expect(value(c, k, "en") != nil, "missing en: \(k)")
        }
    }

    @Test func sourceKeysAreAllDefined() throws {
        let c = try catalog()
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PhotoSlimUI")
        let re = try NSRegularExpression(pattern: #"loc\("([^"\\]+)""#)
        var checked = 0
        for case let f as URL in FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)! where f.pathExtension == "swift" {
            let text = try String(contentsOf: f, encoding: .utf8)
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let key = String(text[Range(m.range(at: 1), in: text)!])
                #expect(value(c, key, "ja") != nil && value(c, key, "en") != nil, "undefined: \(key) in \(f.lastPathComponent)")
                checked += 1
            }
        }
        #expect(checked > 100)
    }
}
